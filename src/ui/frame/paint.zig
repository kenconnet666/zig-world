//! 把排好版的一帧画到画布上：按先序走节点，每个节点按交互状态求出这一帧的 look（`Div.lookFor`），画阴影、底色、边框、
//! 焦点环、文字；裁剪和滚动容器裁掉子树。文字颜色和不透明度沿树继承（同 CSS 的 color 和 opacity 的视觉效果；
//! 不透明度这里按颜色的透明度相乘近似，不做离屏合成）。
const std = @import("std");
const gfx2d = @import("../gfx2d/root.zig");
const node_tree = @import("../node_tree.zig");
const arrange_mod = @import("arrange.zig");
const values = @import("../style/values.zig");
const props = @import("../style/props.zig");
const t = @import("../style/tokens.zig");
const motion = @import("motion.zig");
const scrollbar = @import("../scrollbar.zig");
const inline_flow = @import("../inline_flow.zig");
const Core = node_tree.Core;
const Box = arrange_mod.Box;

pub const PaintOptions = struct {
    palette: *const values.Palette = &values.light_palette,
    metrics: *const values.Metrics,
    text: arrange_mod.TextBackend,
    /// 文字的默认颜色（根上的 color）
    default_foreground: t.Color = .text,
    /// 现在的时间（秒，单调）：颜色过渡按它算
    now: f64 = 0,
    /// 减少动效（系统设置）：过渡直接到位
    reduced_motion: bool = false,
    /// 宿主的位图缓存：位图节点按 key 取贴图（第一次画到时上传）；null 时不画位图（无头）
    bitmaps: ?*gfx2d.BitmapCache = null,
    /// 只画这个节点和它的子树（导出成图片，见 `paintSubtree`）：祖先的裁剪、别的浮层都不算；不动这一帧的文字命中数据和动画状态
    subtree: ?u64 = null,
};

/// 节点某个颜色通道这一帧显示的颜色（声明了颜色过渡的节点经过动画）
fn shown(core: *Core, o: PaintOptions, node: node_tree.Node, channel: motion.Channel, target: values.Rgba) values.Rgba {
    const m = node.props.motion;
    if (o.reduced_motion or (m.transition != .colors and m.transition != .all)) return target;
    return core.motion.color(core.gpa, node.id, channel, target, o.now, motion.durationSeconds(m.duration), m.easing);
}

/// 浮层指向锚点的箭头（同 vue-tsx-pro floatingStyles.arrow：边长 s 的方块转 45°，中心在对着锚点那条边的内边距盒边上，
/// 底色跟浮层、只有朝外的两条边画边框）。画法：朝外的半个菱形用边框色填满，再把缩进一个边框宽的菱形用底色盖上
///（也盖住浮层这一段自己的边框）。按“浮层在下、箭头朝上”的形状画，其他三边绕中心转。尖角的 2px 小圆角省了（自己定的）
fn paintArrow(canvas: *gfx2d.Canvas, box: Box, l: @import("../layout/root.zig").types.Layout, ar: arrange_mod.Arranged.Arrow, bg: gfx2d.Color, border: ?gfx2d.Color) void {
    const h = ar.size / std.math.sqrt2;
    // 菱形中心：沿边方向在内边距盒里的 offset + s/2（同对面的 left / top 相对内边距盒），垂直方向在那条边的内边距盒边上
    const along = ar.offset + ar.size / 2;
    const center: [2]f32, const angle: f32, const bw: f32 = switch (ar.side) {
        .bottom => .{ .{ box.x + l.border.left + along, box.y + l.border.top }, 0, l.border.top },
        .top => .{ .{ box.x + l.border.left + along, box.y + box.h - l.border.bottom }, std.math.pi, l.border.bottom },
        .right => .{ .{ box.x + l.border.left, box.y + l.border.top + along }, -std.math.pi / 2.0, l.border.left },
        .left => .{ .{ box.x + box.w - l.border.right, box.y + l.border.top + along }, std.math.pi / 2.0, l.border.right },
    };
    const sq = gfx2d.Rect.xywh(center[0] - h, center[1] - h, 2 * h, 2 * h);
    if (border) |bc| if (bw > 0) {
        const outer = [_]gfx2d.vector.Cmd{ .{ .move = .{ h, 0 } }, .{ .line = .{ 2 * h, h } }, .{ .line = .{ 0, h } }, .close };
        canvas.fillVector(&.{ .size = 2 * h, .cmds = &outer }, sq, bc, angle);
    };
    const d = h - (if (border != null) bw * std.math.sqrt2 else 0);
    const inner = [_]gfx2d.vector.Cmd{ .{ .move = .{ h, h - d } }, .{ .line = .{ h + d, h } }, .{ .line = .{ h, h + d } }, .{ .line = .{ h - d, h } }, .close };
    canvas.fillVector(&.{ .size = 2 * h, .cmds = &inner }, sq, bg, angle);
}

/// 记下可编辑文字各字素边界的字节偏移、x 和行顶（下一帧点击定位、上下移光标：`Core.textIndexAtPoint` 等）。
/// 单行时 lines 只有一行（整段文字）
fn recordTextHit(core: *Core, node: node_tree.Node, x0: f32, y0: f32, lines: []const inline_flow.Line, line_h: f32, style: arrange_mod.TextStyle, text: arrange_mod.TextBackend) void {
    const a = (core.text_hit_arena orelse return).allocator();
    // 先数边界，再按实数分配。交错扩容三个数组会在帧 arena 里留下每一轮的旧容量。
    const additive = @import("../headless.zig").hasIndependentAdvances(text);
    var count = lines.len;
    for (lines) |ln| {
        var it: @import("text").Graphemes = .{ .bytes = node.text[ln.start..ln.end] };
        while (it.next() != null) count += 1;
    }
    const offsets = a.alloc(u32, count) catch return;
    const xs = a.alloc(f32, count) catch return;
    const ys = a.alloc(f32, count) catch return;
    var index: usize = 0;
    for (lines) |ln| {
        const line_text = node.text[ln.start..ln.end];
        // 后端能整段给前进时一行只整形一次，按字素累加
        const adv: ?[]f32 = if (text.advances_fn != null) blk: {
            const buf = a.alloc(f32, line_text.len) catch return;
            text.advances(line_text, style, buf);
            break :blk buf;
        } else null;
        var it: @import("text").Graphemes = .{ .bytes = line_text };
        var advance: f32 = 0;
        while (true) {
            offsets[index] = ln.start + @as(u32, @intCast(it.index));
            xs[index] = x0 + ln.x + advance;
            ys[index] = y0 + ln.top;
            index += 1;
            const start = it.index;
            const cluster = it.next() orelse break;
            if (adv) |v| {
                for (v[start..it.index]) |x| advance += x;
            } else advance = if (additive) advance + text.width(cluster, style) else text.width(it.bytes[0..it.index], style);
        }
    }
    core.text_hits.put(a, node.id, .{ .offsets = offsets, .xs = xs, .ys = ys, .line_h = line_h }) catch {};
}

/// 行内排版容器里的可编辑文字（多行文本框）：按容器最终的内容宽再排一遍（和排版量高同一套折行），
/// 一行一行画选区、文字和光标，记下各边界的位置。空行、空文字也有行（光标要画在那里）
fn paintEditableFlow(a: std.mem.Allocator, core: *Core, arranged: arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions, node: node_tree.Node, i: usize, e: node_tree.EditMark, text_color: gfx2d.Color, alpha: f32) error{OutOfMemory}!void {
    const p = node.parent;
    const pl = arranged.layouts[p];
    const pb = arranged.boxes[p];
    // 容器自己滚动时内容跟着平移
    const off = core.scrollOffset(core.nodes.items[p].id);
    const cx = pb.x + pl.padding.left + pl.border.left - off[0];
    const cy = pb.y + pl.padding.top + pl.border.top - off[1];
    const cw = pb.w - pl.padding.left - pl.padding.right - pl.border.left - pl.border.right - pl.scrollbar_size.width;
    const style = arranged.text_style[i];
    var lines: std.ArrayList(inline_flow.Line) = .empty;
    const items = [_]inline_flow.Item{.{ .text = .{ .text = node.text, .style = style, .editable = true } }};
    _ = try inline_flow.flowLines(a, o.text, &items, arranged.text_style[p], cw + 0.5, arranged.text_style[p].alignment, null, &lines);
    const lo = @min(e.caret, e.anchor);
    const hi = @max(e.caret, e.anchor);
    const sel = color(o.palette.get(.selection), alpha);
    // 光标在哪一行：折行处同一个偏移取后一行
    var caret_line: usize = 0;
    for (lines.items, 0..) |ln, k| if (e.caret >= ln.start and e.caret <= ln.end) {
        caret_line = k;
    };
    for (lines.items, 0..) |ln, k| {
        const x = cx + ln.x;
        const y = cy + ln.top;
        if (hi > lo and hi > ln.start and lo < ln.end) {
            const s = @max(lo, ln.start);
            const t_ = @min(hi, ln.end);
            const xa = x + o.text.width(node.text[ln.start..s], style);
            const xb = x + o.text.width(node.text[ln.start..t_], style);
            canvas.fillRect(.xywh(xa, y, xb - xa, ln.height), sel, 0);
        }
        if (ln.end > ln.start) o.text.draw(canvas, node.text[ln.start..ln.end], .{ .x = x, .y = y, .w = std.math.floatMax(f32) / 4, .h = ln.height }, style, text_color);
        if (e.caret_visible and k == caret_line) {
            const xc = x + o.text.width(node.text[ln.start..@min(e.caret, ln.end)], style);
            canvas.fillRect(.xywh(@round(xc), y, @max(1, o.metrics.scale), ln.height), text_color, 0);
        }
    }
    if (o.subtree == null) recordTextHit(core, node, cx, cy, lines.items, style.size * style.line_height, style, o.text);
}

/// 可选的静态文字（text.selectable）：按内容宽排成行（不折行的一行），一行一行画选区底色和字，记下各字符边界的位置
///（下一帧按它把指针换成偏移，见 interact 的文字选择）
fn paintSelectable(a: std.mem.Allocator, core: *Core, canvas: *gfx2d.Canvas, o: PaintOptions, node: node_tree.Node, box: Box, style: arrange_mod.TextStyle, base: arrange_mod.TextStyle, nowrap: bool, text_color: gfx2d.Color, alpha: f32) error{OutOfMemory}!void {
    var lines: std.ArrayList(inline_flow.Line) = .empty;
    const items = [_]inline_flow.Item{.{ .text = .{ .text = node.text, .style = style } }};
    const width = if (nowrap) std.math.floatMax(f32) / 4 else box.w;
    _ = try inline_flow.flowLines(a, o.text, &items, base, width, if (nowrap) .start else base.alignment, null, &lines);
    const range = core.text_selection.rangeIn(node.id);
    const sel = color(o.palette.get(.selection), alpha);
    for (lines.items) |ln| {
        const x = box.x + ln.x;
        const y = box.y + ln.top;
        if (range) |r| if (r[1] > ln.start and r[0] < ln.end) {
            const xa = x + o.text.width(node.text[ln.start..@max(r[0], ln.start)], style);
            const xb = x + o.text.width(node.text[ln.start..@min(r[1], ln.end)], style);
            canvas.fillRect(.xywh(xa, y, xb - xa, ln.height), sel, 0);
        };
        if (ln.end > ln.start) o.text.draw(canvas, node.text[ln.start..ln.end], .{ .x = x, .y = y, .w = std.math.floatMax(f32) / 4, .h = ln.height }, style, text_color);
    }
    if (o.subtree == null) recordTextHit(core, node, box.x, box.y, lines.items, style.size * style.line_height, style, o.text);
}

/// 把一个节点的子树单独画进画布（导出成图片）：画布 begin 成要画的那一块乘 scale 的大小（向上取整），那一块的左上角对到原点
/// （见 Capture）。在这一帧的正常绘制之后调；节点不在、大小是 0 时返回 null
pub fn paintSubtree(core: *Core, arranged: arrange_mod.Arranged, cap: node_tree.Capture, canvas: *gfx2d.Canvas, o: PaintOptions) error{OutOfMemory}!?[2]u32 {
    const i = for (core.nodes.items, 0..) |n, k| {
        if (n.id == cap.node) break k;
    } else return null;
    const box = arranged.boxes[i];
    const r: [4]f32 = cap.region orelse .{ 0, 0, box.w, box.h };
    const k = if (std.math.isFinite(cap.scale) and cap.scale > 0) cap.scale else 1;
    const w: u32 = @intFromFloat(@ceil(@max(r[2] * k, 0)));
    const h: u32 = @intFromFloat(@ceil(@max(r[3] * k, 0)));
    if (w == 0 or h == 0) return null;
    canvas.begin(w, h);
    canvas.pushScaleAbout(.{ 0, 0 }, k);
    defer canvas.popTransform();
    canvas.pushOffset(.{ -(box.x + r[0]), -(box.y + r[1]) });
    defer canvas.popTransform();
    var opts = o;
    opts.subtree = cap.node;
    try paint(core, arranged, canvas, opts);
    return .{ w, h };
}

/// 画一帧（调用前画布已经 begin）
pub fn paint(core: *Core, arranged: arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions) error{OutOfMemory}!void {
    if (o.subtree != null) return paintOnly(core, arranged, canvas, o);
    // 字符边界和绘制临时数据都在下一次画之前重置。单独重画动画时保留构建帧的节点和排版。
    const a = core.beginTextHits();
    // 继承的文字色要用父节点这一帧显示的颜色（颜色过渡），动画状态按帧记
    core.motion.beginFrame();
    defer core.motion.endFrame(a);
    // 窗口这一帧变了大小：布局动画直接到位（拖窗口边框时不追赶）
    {
        const size = core.media.viewport_px;
        core.motion.resized = size[0] != core.motion.viewport[0] or size[1] != core.motion.viewport[1];
        core.motion.viewport = size;
    }
    defer scrollbar.sweep(core, a);
    try paintLayers(core, arranged, canvas, o, a, null);
}

/// 只画 o.subtree 这棵子树：不重置文字命中数据、不扫动画和滚动条的状态（这一帧的正常绘制已经做过）
fn paintOnly(core: *Core, arranged: arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions) error{OutOfMemory}!void {
    const nodes = core.nodes.items;
    const a = core.arena();
    const root = o.subtree.?;
    // 先序排列：父节点总在前面
    const inside = try a.alloc(bool, nodes.len);
    for (nodes, inside) |n, *in| in.* = n.id == root or (n.parent != node_tree.no_parent and inside[n.parent]);
    try paintLayers(core, arranged, canvas, o, a, inside);
}

/// 按层画节点；inside 不是 null 时只画里面标了 true 的
fn paintLayers(core: *Core, arranged: arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions, a: std.mem.Allocator, inside: ?[]const bool) error{OutOfMemory}!void {
    const nodes = core.nodes.items;
    // 半透明的底色、填充当它们叠在主题的表面色上换算（组件多半画在表面色上；见 Color.premultipliedOver）
    canvas.backdrop = color(o.palette.get(.surface), 1);
    // 每个节点继承下来的文字颜色和不透明度
    const fg = try a.alloc(values.Rgba, nodes.len);
    const alpha = try a.alloc(f32, nodes.len);
    // 进入效果的进度（0～1；没有进入效果是 1）
    const enter = try a.alloc(f32, nodes.len);
    // 打开的裁剪和变换：节点深度 ≤ 栈顶深度时弹出（先序遍历，深度回落说明子树结束了）
    var scopes: std.ArrayList(Scope) = .empty;
    defer scopes.deinit(a);

    // 继承的文字色和不透明度按逻辑上的父节点（和层无关）先算好；文字色继承的是父节点这一帧显示的颜色
    //（同 CSS：父节点的 color 在过渡，子节点跟着变）
    for (nodes, 0..) |node, i| {
        const look = node.props.lookFor(node.flags);
        const has_parent = node.parent != node_tree.no_parent;
        fg[i] = if (node.props.raw.foreground_rgba) |c| c else if (look.foreground != .unset and look.foreground != .current) shown(core, o, node, .foreground, o.palette.get(look.foreground)) else if (has_parent) fg[node.parent] else o.palette.get(o.default_foreground);
        // 进入效果：第一次画到时从 0 开始，所有效果都带淡入
        const m = node.props.motion;
        enter[i] = if (o.reduced_motion or m.enter == .unset or m.enter == .none) 1 else core.motion.enterProgress(core.gpa, node.id, o.now, motion.durationSeconds(if (m.duration == .unset) .normal else m.duration), if (m.easing == .unset) .enter else m.easing);
        // 离场：组件按时间给进度（关掉的模态、抽屉再画一小会儿），进场效果反着放（缩回、滑出、遮罩一起淡出）
        if (node.props.raw.leave) |l| enter[i] = @min(enter[i], 1 - std.math.clamp(l, 0, 1));
        alpha[i] = o.metrics.opacity.get(look.opacity) * (node.props.raw.opacity orelse 1) * (if (has_parent) alpha[node.parent] else 1) * enter[i];
    }

    // 按层从低到高各画一遍（浮层画在下层上面，不受下层祖先的裁剪）。
    // 焦点环放在这一层最后画（同 CSS 的 outline 在内容之后画）：相连的按钮、挤在一起的控件不会把它盖住
    var rings: std.ArrayList(Ring) = .empty;
    defer rings.deinit(a);
    for (1..5) |layer| {
        var start: usize = 0;
        for (0..nodes.len) |ordinal| {
            const i = arranged.paintIndex(ordinal);
            const node = nodes[i];
            if (@max(@backingInt(arranged.layers[i]), 1) != layer) continue;
            if (inside) |m| if (!m[i]) continue;
            if (arrange_mod.Arranged.isOverlayRoot(node.props)) {
                finishGroup(core, &arranged, canvas, o, alpha, inside, layer, start, ordinal, &scopes, &rings);
                start = ordinal;
            }
            // 模态浮层：先盖一层遮罩（同对面的 ::backdrop，跟着浮层的进场淡入）；不受祖先的裁剪
            const leaving_modal = node.props.raw.leave != null and node.props.input.scope == .modal and arrange_mod.Arranged.isOverlayRoot(node.props);
            if ((arranged.modal != null and arranged.modal.? == i) or leaving_modal) {
                canvas.fillRect(.xywh(-1e5, -1e5, 2e5, 2e5), color(o.palette.get(.backdrop), enter[i]), 0);
            }
            try paintNode(a, core, arranged, canvas, o, node, i, fg, alpha, enter, &scopes, &rings);
        }
        finishGroup(core, &arranged, canvas, o, alpha, inside, layer, start, nodes.len, &scopes, &rings);
    }
}

/// 浮层是独立绘制的子树。先结束前一棵树的裁剪、进场变换、滚动条和焦点环，再画下一棵。
fn finishGroup(core: *Core, arranged: *const arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions, alpha: []const f32, inside: ?[]const bool, layer: usize, start: usize, end: usize, scopes: *std.ArrayList(Scope), rings: *std.ArrayList(Ring)) void {
    while (scopes.items.len > 0) popScope(canvas, scopes);
    for (start..end) |ordinal| {
        const i = arranged.paintIndex(ordinal);
        if (inside) |m| if (!m[i]) continue;
        if (@max(@backingInt(arranged.layers[i]), 1) == layer) paintScrollbars(core, arranged, canvas, o, core.nodes.items[i], i, alpha[i]);
    }
    for (rings.items) |r| {
        canvas.pushClip(r.clip);
        canvas.rect(r.rect, .{ .fill = .{ .solid = .transparent }, .radii = r.radii, .border = .{ .width = r.width, .color = r.color } });
        canvas.popClip();
    }
    rings.clearRetainingCapacity();
}

/// 滚动容器的浮层滚动条（见 scrollbar.zig）：指针在容器看得见的部分里、刚滚动过、正在拖时显示；
/// 滑块是次要文字色的 50%，指针在滑块上（或正在拖）时 75%
fn paintScrollbars(core: *Core, arranged: *const arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions, node: node_tree.Node, i: usize, alpha: f32) void {
    const axes = arrange_mod.Arranged.scrollAxes(node.props);
    if (!axes[0] and !axes[1]) return;
    const mode: t.ScrollbarMode = if (node.props.look.scrollbar == .unset) .hover else node.props.look.scrollbar;
    const off = core.scrollOffset(node.id);
    const gy = scrollbar.geometry(arranged, node.props, i, .y, off);
    const gx = scrollbar.geometry(arranged, node.props, i, .x, off);
    if (gy == null and gx == null) return;
    const visible = arrange_mod.intersect(arranged.boxes[i], arranged.clips[i]);
    const p = core.input.pointer;
    const dragging = core.input.scroll_drag == node.id and node.id != 0;
    const k = scrollbar.opacity(core, node.id, mode, off, scrollbar.inside(visible, p), dragging, o.now, o.reduced_motion);
    if (k <= 0) return;
    canvas.pushClip(.xywh(visible.x, visible.y, visible.w, visible.h));
    defer canvas.popClip();
    for ([_]?scrollbar.Geometry{ gy, gx }) |g_| {
        const g = g_ orelse continue;
        const strong: f32 = if (dragging or scrollbar.inside(g.thumb, p)) 0.75 else 0.5;
        const r = @min(g.thumb.w, g.thumb.h) / 2;
        canvas.rect(.xywh(g.thumb.x, g.thumb.y, g.thumb.w, g.thumb.h), .{ .fill = .{ .solid = color(o.palette.get(.text_muted), alpha * k * strong) }, .radii = .all(r) });
    }
}

/// 行内段落里一个文字孩子的各块：带底色的（行内代码）每块一段底色，高度是字的上伸到下伸（同 CSS 行内元素的内容区），
/// 圆角和左右内边距只在开头、结尾的那块（box-decoration-break: slice）；文字画在块的行框里
fn paintRuns(core: *Core, arranged: arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions, node: node_tree.Node, look: props.Look, i: usize, runs: []const arrange_mod.Arranged.Run, text_color: gfx2d.Color, alpha: f32) void {
    const style = arranged.text_style[i];
    const lm = o.text.metrics(style);
    const pad = arranged.layouts[i].padding;
    const bg = shown(core, o, node, .background, o.palette.get(look.background));
    for (runs) |run| {
        const area: Box = .{ .x = run.x, .y = run.baseline - lm.ascent, .w = run.w, .h = lm.ascent + lm.descent };
        if ((bg & 0xFF) != 0) {
            var rr = cornerRadii(look.radius, area, arranged.font_px[i], o.metrics);
            if (!run.first) {
                rr.top_left = 0;
                rr.bottom_left = 0;
            }
            if (!run.last) {
                rr.top_right = 0;
                rr.bottom_right = 0;
            }
            canvas.rect(.xywh(area.x, area.y, area.w, area.h), .{ .fill = .{ .solid = color(bg, alpha) }, .radii = rr });
        }
        const x = run.x + (if (run.first) pad.left else 0);
        const w = run.w - (if (run.first) pad.left else 0) - (if (run.last) pad.right else 0);
        o.text.draw(canvas, node.text[run.start..run.end], .{ .x = x, .y = run.top, .w = std.math.floatMax(f32) / 4, .h = style.size * style.line_height }, style, text_color);
        // 段落多行截断：最后一块的末尾是“…”（块宽已经算上）
        if (run.ellipsis) {
            const ew = o.text.width(inline_flow.ellipsis_utf8, style);
            o.text.draw(canvas, inline_flow.ellipsis_utf8, .{ .x = x + w - ew, .y = run.top, .w = std.math.floatMax(f32) / 4, .h = style.size * style.line_height }, style, text_color);
        }
        switch (look.decoration) {
            .underline, .dotted => decorationLine(canvas, look.decoration, .{ x, run.baseline + lm.descent * 0.5 }, w, @max(1, o.metrics.scale), text_color),
            .strikethrough => decorationLine(canvas, .strikethrough, .{ x, run.baseline - lm.ascent * 0.35 }, w, @max(1, o.metrics.scale), text_color),
            else => {},
        }
    }
}

/// 推迟到本层最后画的焦点环：都换算成画布的物理像素（画的时候变换已经弹完），带着当时的裁剪
const Ring = struct { rect: gfx2d.Rect, radii: gfx2d.Radii, width: f32, color: gfx2d.Color, clip: gfx2d.Rect };

/// 一个节点给它的子树打开的裁剪或变换
/// round：带圆角的裁剪容器（内边距盒和内圈圆角），见 roundedByClip
const Scope = struct { depth: u16, kind: enum { clip, transform, light }, round: ?RoundClip = null, light: ?LightScope = null };
/// 盖在子树上面的光（raw.light / light_top）：子树画完、自己的裁剪弹出之后画
/// colors：压进来时就按当前主题取好的每层 color / head_color
const LightScope = struct { rect: gfx2d.Rect, radii: gfx2d.Radii, layers: [2]?props.Light, colors: [2][2]values.Rgba, alpha: f32, em: f32, scale: f32 };
const RoundClip = struct { box: Box, radii: gfx2d.Radii };

/// 裁剪是矩形的（画布的图元只带一个裁剪矩形），圆角容器里贴着角的孩子（卡片里带底色的效果区、菜单的第一行）会用方角盖住容器的圆角边框。
/// 孩子的角和最里层圆角裁剪的角重合时，那个角用容器的内圈圆角（同 CSS overflow: hidden 按圆角裁的效果；自己定的：不在着色器里做圆角裁剪）
fn roundedByClip(scopes: []const Scope, box: Box, r: gfx2d.Radii) gfx2d.Radii {
    var k = scopes.len;
    const c: RoundClip = while (k > 0) {
        k -= 1;
        if (scopes[k].kind == .clip) break scopes[k].round orelse return r;
    } else return r;
    const near = struct {
        fn f(a: f32, b: f32) bool {
            return @abs(a - b) < 1;
        }
    }.f;
    var out = r;
    const left = near(box.x, c.box.x);
    const right = near(box.x + box.w, c.box.x + c.box.w);
    const top = near(box.y, c.box.y);
    const bottom = near(box.y + box.h, c.box.y + c.box.h);
    if (left and top) out.top_left = @max(out.top_left, c.radii.top_left);
    if (right and top) out.top_right = @max(out.top_right, c.radii.top_right);
    if (right and bottom) out.bottom_right = @max(out.bottom_right, c.radii.bottom_right);
    if (left and bottom) out.bottom_left = @max(out.bottom_left, c.radii.bottom_left);
    return out;
}

fn popScope(canvas: *gfx2d.Canvas, scopes: *std.ArrayList(Scope)) void {
    const s = scopes.pop() orelse return;
    switch (s.kind) {
        .clip => canvas.popClip(),
        .transform => canvas.popTransform(),
        .light => if (s.light) |l| for (l.layers, l.colors) |layer, c| if (layer) |x| paintLight(canvas, x, c, l),
    }
}

/// 节点扣掉祖先滚动偏移的位置（物理像素）：布局动画按它判断位置变没变，滚动不算。到浮层的根为止（浮层不跟着外面滚）
fn unscrolled(core: *const Core, arranged: arrange_mod.Arranged, i: usize) [2]f32 {
    const nodes = core.nodes.items;
    var p: [2]f32 = .{ arranged.boxes[i].x, arranged.boxes[i].y };
    var j = i;
    while (nodes[j].parent != node_tree.no_parent and !arrange_mod.Arranged.isOverlayRoot(nodes[j].props)) {
        j = nodes[j].parent;
        if (core.scroll_offsets.get(nodes[j].id)) |s| {
            p[0] += s.offset[0];
            p[1] += s.offset[1];
        }
    }
    return p;
}

fn paintNode(a: std.mem.Allocator, core: *Core, arranged: arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions, node: node_tree.Node, i: usize, fg: []const values.Rgba, alpha: []const f32, enter: []const f32, scopes: *std.ArrayList(Scope), rings: *std.ArrayList(Ring)) error{OutOfMemory}!void {
    {
        while (scopes.items.len > 0 and node.depth <= scopes.items[scopes.items.len - 1].depth) popScope(canvas, scopes);
        const look = node.props.lookFor(node.flags);
        const box = arranged.boxes[i];
        if (alpha[i] <= 0 or box.w <= 0 or box.h <= 0) {
            // 宽或高是 0 的裁剪容器（收起来的内容、展开动画的起点）：自己不画，但子树要裁成什么都不显示
            if (node.props.layout.overflow != .unset and node.props.layout.overflow != .visible) {
                canvas.pushClip(.xywh(box.x, box.y, 0, 0));
                try scopes.append(a, .{ .depth = node.depth, .kind = .clip });
            }
            return;
        }

        // 布局动画：排版位置变了，这个节点和它的子树从旧位置移过去
        if (node.props.motion.layout == .on) {
            const m = node.props.motion;
            const shift = core.motion.layoutShift(core.gpa, node.id, unscrolled(core, arranged, i), o.now, motion.durationSeconds(if (m.duration == .unset) .normal else m.duration), if (m.easing == .unset) .standard else m.easing, o.reduced_motion or core.motion.resized);
            if (shift[0] != 0 or shift[1] != 0) {
                canvas.pushOffset(shift);
                try scopes.append(a, .{ .depth = node.depth, .kind = .transform });
            }
        }

        // 组件给的缩放（raw.scale）：绕中心套在这个节点和它的子树上
        if (node.props.raw.scale) |s| if (s != 1) {
            canvas.pushScaleAbout(.{ box.x + box.w / 2, box.y + box.h / 2 }, s);
            try scopes.append(a, .{ .depth = node.depth, .kind = .transform });
        };

        // 进入效果的变换（缩放、滑入）套在这个节点和它的子树上
        if (enter[i] < 1) {
            const k = enter[i];
            const slide = 8 * o.metrics.scale * (1 - k);
            switch (node.props.motion.enter) {
                // 从 96% 放大到原大（vue-tsx-pro transitions.scale / pop 的 scale(0.96)）
                .scale => canvas.pushScaleAbout(.{ box.x + box.w / 2, box.y + box.h / 2 }, 0.96 + 0.04 * k),
                .slide_up => canvas.pushOffset(.{ 0, slide }),
                .slide_down => canvas.pushOffset(.{ 0, -slide }),
                // 整块从一边外滑进来（同 vue-tsx-pro Drawer 的 translate: ±100%）
                .from_start => canvas.pushOffset(.{ -box.w * (1 - k), 0 }),
                .from_end => canvas.pushOffset(.{ box.w * (1 - k), 0 }),
                .from_top => canvas.pushOffset(.{ 0, -box.h * (1 - k) }),
                .from_bottom => canvas.pushOffset(.{ 0, box.h * (1 - k) }),
                else => {},
            }
            switch (node.props.motion.enter) {
                .scale, .slide_up, .slide_down, .from_start, .from_end, .from_top, .from_bottom => try scopes.append(a, .{ .depth = node.depth, .kind = .transform }),
                else => {},
            }
        }

        // 行内排版容器里的可编辑文字（多行文本框）：一行一行画，空文字也要画光标
        if (node.edit) |e| if (node.parent != node_tree.no_parent and core.nodes.items[node.parent].props.layout.inline_flow == .on)
            return paintEditableFlow(a, core, arranged, canvas, o, node, i, e, color(fg[i], alpha[i]), alpha[i]);
        // 行内段落里的文字孩子：按排出的各块画（见 paintRuns），不按自己的外包围画底色和文字
        const runs = arranged.runsOf(i);
        if (runs.len > 0) return paintRuns(core, arranged, canvas, o, node, look, i, runs, color(fg[i], alpha[i]), alpha[i]);

        const r: gfx2d.Rect = .xywh(box.x, box.y, box.w, box.h);
        const radii = roundedByClip(scopes.items, box, attachedRadii(cornerRadii(look.radius, box, arranged.font_px[i], o.metrics), arranged.attach[i]));
        // 逻辑像素 → 物理像素；缩放的子树里再乘上它的缩放（盒子、布局、字号在排版里已经乘过）
        const scale = o.metrics.scale * arranged.zoomOf(i);

        // 外面一圈（同 box-shadow: 0 0 0 Npx，默认 1px）：圆角外扩同样的宽
        if (node.props.raw.halo_rgba != null or look.halo != .unset) {
            const spread = (node.props.raw.halo_px orelse 1) * scale;
            var hr = radii;
            inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }) |f| {
                if (@field(hr, f) > 0) @field(hr, f) += spread;
            }
            const k = std.math.clamp(node.props.raw.halo_opacity orelse 1, 0, 1);
            canvas.rect(r.inflate(spread), .{ .fill = .{ .solid = color(node.props.raw.halo_rgba orelse o.palette.get(look.halo), alpha[i] * k) }, .radii = hr });
        }

        // 阴影（从最底下一层开始画）
        for (o.metrics.shadows.get(look.shadow)) |layer| {
            const sr = r.translate(.{ layer.x * scale, layer.y * scale });
            canvas.shadow(sr, radii, color(layer.rgba, alpha[i]), layer.blur * scale, layer.spread * scale);
        }

        // 光晕：底色的一圈模糊（不偏移）
        if (node.props.raw.glow_px) |blur| if (blur > 0) {
            canvas.shadow(r, radii, color(colorOf(o, look.background, fg[i]), alpha[i]), blur * scale, 0);
        };

        // 背景模糊：盒子里先画下面已画好的内容模糊后的样子（同 CSS backdrop-filter），底色再叠在上面
        if (node.props.raw.backdrop_blur_px) |blur| if (blur > 0 and canvas.visible(r)) canvas.backdropBlur(r, radii, blur * scale);

        // 棋盘格垫在底色下面（半透明的颜色叠在上面看得出来）
        if (node.props.raw.checker_em) |cell| canvas.rect(r, .{ .fill = .{ .checker = .{
            .a = color(o.palette.get(.fill), alpha[i]),
            .b = color(o.palette.get(.surface), alpha[i]),
            .cell = cell * arranged.font_px[i],
        } }, .radii = radii });

        // 底色和边框
        const l = arranged.layouts[i];
        const bw = @max(@max(l.border.left, l.border.right), @max(l.border.top, l.border.bottom));
        const bg = node.props.raw.background_rgba orelse shown(core, o, node, .background, colorOf(o, look.background, fg[i]));
        const bc = node.props.raw.border_rgba orelse shown(core, o, node, .border, colorOf(o, look.border.color, fg[i]));
        const all_sides = switch (look.border.sides) {
            .unset, .all => true,
            else => false,
        };
        // 四边一样宽的边框交给画布；不一样宽（底边粗一档的按键）且底色不透明时：先用边框色画整块，再按各边的宽缩进画底色，
        // 内层圆角 = 外层减去相邻两边的宽（同 CSS 的画法）。底色透明时还是按最宽的一边画（自己定的：现在只有按键用，按键有底色）
        const uneven = all_sides and bw > 0 and (l.border.left != bw or l.border.right != bw or l.border.top != bw or l.border.bottom != bw);
        const dashed = look.border.dashed == .on;
        if (!dashed and uneven and (bg & 0xFF) == 0xFF and (bc & 0xFF) != 0) {
            canvas.rect(r, .{ .fill = .{ .solid = color(bc, alpha[i]) }, .radii = radii });
            const inner = gfx2d.Rect.xywh(box.x + l.border.left, box.y + l.border.top, box.w - l.border.left - l.border.right, box.h - l.border.top - l.border.bottom);
            canvas.rect(inner, .{ .fill = .{ .solid = color(bg, alpha[i]) }, .radii = .{
                .top_left = @max(radii.top_left - @max(l.border.left, l.border.top), 0),
                .top_right = @max(radii.top_right - @max(l.border.right, l.border.top), 0),
                .bottom_right = @max(radii.bottom_right - @max(l.border.right, l.border.bottom), 0),
                .bottom_left = @max(radii.bottom_left - @max(l.border.left, l.border.bottom), 0),
            } });
        } else if ((bg & 0xFF) != 0 or (bw > 0 and (bc & 0xFF) != 0)) {
            canvas.rect(r, .{
                .fill = if (node.props.motion.shimmer == .on and !o.reduced_motion and canvas.visible(r)) shimmerFill(core, o, node, bg, alpha[i]) else .{ .solid = color(bg, alpha[i]) },
                .radii = radii,
                .border = if (bw > 0 and all_sides and !(dashed and uneven)) .{ .width = bw, .color = color(bc, alpha[i]), .dashed = dashed } else null,
            });
            // 只有几边的边框：每边一条实底矩形（这类边框用在直角的栏、行上，不处理圆角）
            if (bw > 0 and (!all_sides or (dashed and uneven)) and (bc & 0xFF) != 0) {
                const c = color(bc, alpha[i]);
                const sides = [_]gfx2d.Rect{
                    .xywh(box.x, box.y, box.w, l.border.top),
                    .xywh(box.x, box.y + box.h - l.border.bottom, box.w, l.border.bottom),
                    .xywh(box.x, box.y, l.border.left, box.h),
                    .xywh(box.x + box.w - l.border.right, box.y, l.border.right, box.h),
                };
                for (sides, 0..) |side, j| if (!side.isEmpty()) {
                    if (dashed) canvas.dashedRule(side, j < 2, c) else canvas.fillRect(side, c, 0);
                };
            }
        }

        // 渐变层：底色上面、内容下面（同 CSS 的 background-image，多层时后写的在上面）
        inline for (.{ node.props.raw.gradient, node.props.raw.gradient_top }) |layer| if (layer) |g| canvas.rect(r, .{ .fill = gradientFill(g, alpha[i]), .radii = radii });

        // 网格线底纹：内边距盒里每隔一格一条 1px 淡边框色的横线和竖线（不压在边框上）
        if (node.props.raw.grid_lines_px) |cell| if (cell > 0) {
            const px = box.x + l.border.left;
            const py = box.y + l.border.top;
            const pw = box.w - l.border.left - l.border.right;
            const ph = box.h - l.border.top - l.border.bottom;
            const step = cell * scale;
            const c = color(o.palette.get(.border_muted), alpha[i]);
            canvas.pushClip(.xywh(px, py, pw, ph));
            defer canvas.popClip();
            // 圆角：靠近上下边的横线、靠近左右边的竖线两端各缩进一个半径，不画到圆角外面（CSS 按圆角裁背景）
            const rad = @max(@max(radii.top_left, radii.top_right), @max(radii.bottom_left, radii.bottom_right));
            var y = py;
            while (y < py + ph) : (y += step) {
                const k: f32 = if (y < py + rad or y + scale > py + ph - rad) rad else 0;
                canvas.fillRect(.xywh(px + k, y, pw - 2 * k, scale), c, 0);
            }
            var x = px;
            while (x < px + pw) : (x += step) {
                const k: f32 = if (x < px + rad or x + scale > px + pw - rad) rad else 0;
                canvas.fillRect(.xywh(x, py + k, scale, ph - 2 * k), c, 0);
            }
        };

        // 位图：铺满内容盒（cover），圆角跟节点；原图一个像素是一个逻辑像素（同网页的 img）
        if (node.bitmap) |b| if (o.bitmaps) |cache| {
            const content: gfx2d.Rect = .xywh(box.x + l.padding.left + l.border.left, box.y + l.padding.top + l.border.top, box.w - l.padding.left - l.padding.right - l.border.left - l.border.right, box.h - l.padding.top - l.padding.bottom - l.border.top - l.border.bottom);
            if (!content.isEmpty() and canvas.visible(content)) {
                if (cache.texture(b)) |tex| canvas.image(content, tex, .{ .fit = node.bitmap_fit }, scale, radii, alpha[i]);
            }
        };

        // 宿主的贴图（三维视口渲染的结果）：拉伸铺满内容盒，圆角跟节点；宿主按节点的物理像素尺寸渲染，正好一对一
        if (node.props.raw.texture) |tex| if (tex.width > 0 and tex.height > 0) {
            const content: gfx2d.Rect = .xywh(box.x + l.padding.left + l.border.left, box.y + l.padding.top + l.border.top, box.w - l.padding.left - l.padding.right - l.border.left - l.border.right, box.h - l.padding.top - l.padding.bottom - l.border.top - l.border.bottom);
            if (!content.isEmpty() and canvas.visible(content)) canvas.image(content, .{ .index = tex.index, .width = tex.width, .height = tex.height }, .{ .fit = .fill }, 1, radii, alpha[i]);
        };

        for (arranged.arrows) |ar| if (ar.index == i) paintArrow(canvas, box, l, ar, color(bg, alpha[i]), if (bw > 0) color(bc, alpha[i]) else null);

        // 波纹：从按下处（键盘从中心）扩到最远的角，按宿主的圆角裁，颜色是文字色的 22%（同 vue-tsx-pro utils/dom/ripple）。
        // 画在底色上、内容下（网页里波纹是定位元素，盖在文字上；同色的 22% 叠在文字上看不出差别，自己定的）
        if (node.props.motion.ripple == .on and !node.flags.disabled) {
            const in = &core.input;
            const held = node.flags.pressed and (in.press_keyboard or node.flags.hovered);
            const flash = in.flash == node.id and node.id != 0;
            const origin: [2]f32 = if (in.press_keyboard or flash) .{ box.w / 2, box.h / 2 } else .{ in.press_point[0] - box.x, in.press_point[1] - box.y };
            var buf: [motion.Animator.max_waves]motion.Animator.RippleSample = undefined;
            for (core.motion.ripples(core.gpa, node.id, o.now, held, flash, origin, o.reduced_motion, &buf)) |w| {
                const far = @sqrt(@max(w.origin[0], box.w - w.origin[0]) * @max(w.origin[0], box.w - w.origin[0]) + @max(w.origin[1], box.h - w.origin[1]) * @max(w.origin[1], box.h - w.origin[1]));
                canvas.ripple(r, radii, w.origin, far * w.progress, color(fg[i], alpha[i] * 0.22 * w.opacity));
            }
        }

        // 焦点环：边框外 offset 处一圈 width 宽的描边
        if (look.ring != .unset) {
            const w = o.metrics.focus_ring_width * scale;
            const off = switch (look.ring_place) {
                .unset, .outside => o.metrics.focus_ring_offset * scale,
                // 压住 1px 的边框（同对面 within 的 outline-offset: -1px）
                .within => -1 * scale,
                .inset => -w,
            };
            const grow = off + w;
            var rr = radii;
            inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }) |f| {
                if (@field(rr, f) > 0) @field(rr, f) += grow;
            }
            inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }) |f| @field(rr, f) *= canvas.scale;
            try rings.append(a, .{ .rect = canvas.mapRect(r.inflate(grow)), .radii = rr, .width = w * canvas.scale, .color = color(o.palette.get(look.ring), alpha[i]), .clip = canvas.clip() });
        }

        // 文字：只有没有子节点的节点显示自己的文字（有子节点的文字是标识）
        if (arranged.text_leaf[i] and (node.text.len > 0 or node.edit != null)) draw_text: {
            const content: Box = .{
                .x = box.x + l.padding.left + l.border.left,
                .y = box.y + l.padding.top + l.border.top,
                .w = box.w - l.padding.left - l.padding.right - l.border.left - l.border.right,
                .h = box.h - l.padding.top - l.padding.bottom - l.border.top - l.border.bottom,
            };
            const text_color = color(fg[i], alpha[i]);
            // 不折行的按一行画（内容盒窄了就溢出去，同 CSS）
            var draw_box = content;
            // 排版把尺寸取整到像素，内容宽可能比量文字时窄不到 1 像素：多给 1 像素，免得折出量的时候没有的行（同行内段落的余量）
            draw_box.w += 1;
            if (arranged.nowrap[i]) draw_box.w = std.math.floatMax(f32) / 4;
            var style = arranged.text_style[i];
            style.alignment_width = content.w;
            const truncate = node.edit == null and node.props.text.truncate == .on;
            var displayed = node.text;
            if (truncate) {
                const clip = gfx2d.Rect.xywh(content.x, content.y, content.w, content.h);
                if (clip.isEmpty() or !canvas.visible(clip)) break :draw_text;
                displayed = try ellipsize(a, o.text, try inline_flow.singleLine(a, node.text), style, content.w);
                draw_box.w = std.math.floatMax(f32) / 4;
                canvas.pushClip(clip);
            }
            defer if (truncate) canvas.popClip();
            // 可编辑的文字：选区底色在文字下面，光标在上面；记下各字素边界的 x（单行）
            if (node.edit) |e| {
                const line = style.size * style.line_height;
                const top = content.y + @max(0, (content.h - line) / 2);
                const clip = gfx2d.Rect.xywh(content.x, content.y, content.w, content.h);
                canvas.pushClip(clip);
                defer canvas.popClip();
                // 输入法正在组的字：组件给的，或者焦点就在这个叶子上时用输入里的；画在光标处，后面的字往右让
                const preedit = if (e.preedit.len > 0) e.preedit else if (node.id != 0 and core.input.focused == node.id) core.input.preedit else "";
                const pw = if (preedit.len > 0) o.text.width(preedit, style) else 0;
                const at = @min(e.caret, node.text.len);
                const total = o.text.width(node.text, style) + pw;
                const caret = o.text.width(node.text[0..at], style) + pw;
                const caret_width = @max(1, scale);
                var origin = content.x + @max(0, style.lineOffset(total));
                if (node.id != 0 and core.input.focused == node.id) {
                    const view = core.state(@import("../text_edit.zig").HorizontalView, node.id, .{});
                    const span = @max(0, content.w - caret_width);
                    var offset = std.math.clamp(view.offset * scale, 0, @max(0, total - span));
                    if (caret < offset) offset = caret else if (caret > offset + span) offset = caret - span;
                    view.offset = offset / scale;
                    origin -= offset;
                }
                style.alignment_width = null;
                draw_box.x = origin;
                draw_box.y = top;
                draw_box.w = std.math.floatMax(f32) / 4;
                const xc = origin + caret;
                // 字节偏移 → x（光标之后的加上预编辑的宽）
                const xOf = struct {
                    fn f(op: PaintOptions, txt: []const u8, st: anytype, org: f32, off: u32, cut: u32, extra: f32) f32 {
                        const k = @min(off, txt.len);
                        return org + op.text.width(txt[0..k], st) + (if (k > cut) extra else 0);
                    }
                }.f;
                // 下划线（预编辑、诊断）画在字脚下面
                const under_y = top + line / 2 + style.size * 0.55;
                for (e.marks) |mk| if (mk.background != .unset and mk.end > mk.start) {
                    const x0 = xOf(o, node.text, style, origin, mk.start, at, pw);
                    const x1 = xOf(o, node.text, style, origin, mk.end, at, pw);
                    canvas.fillRect(.xywh(x0, top, x1 - x0, line), color(o.palette.get(mk.background), alpha[i]), 0);
                };
                const sel = color(o.palette.get(.selection), alpha[i]);
                if (e.anchor != e.caret) {
                    const xa = origin + o.text.width(node.text[0..@min(e.anchor, node.text.len)], style) + (if (e.anchor > at) pw else 0);
                    canvas.fillRect(.xywh(@min(xa, xc), top, @abs(xc - xa), line), sel, 0);
                }
                // 多行选区里这一行的换行也选了：底色铺到右边
                if (e.select_eol) {
                    const from = xOf(o, node.text, style, origin, @max(e.anchor, e.caret), at, pw);
                    canvas.fillRect(.xywh(from, top, @max(0, content.x + content.w - from), line), sel, 0);
                }
                drawSpliced(canvas, o, node.text, e.runs, draw_box, style, text_color, alpha[i], at, preedit);
                if (pw > 0) canvas.line(.{ origin + caret - pw, under_y }, .{ origin + caret, under_y }, @max(1, scale), text_color);
                for (e.marks) |mk| if (mk.underline != .unset and mk.end > mk.start) {
                    const x0 = xOf(o, node.text, style, origin, mk.start, at, pw);
                    const x1 = xOf(o, node.text, style, origin, mk.end, at, pw);
                    canvas.line(.{ x0, under_y }, .{ x1, under_y }, @max(1, scale), color(o.palette.get(mk.underline), alpha[i]));
                };
                if (e.caret_visible) canvas.fillRect(.xywh(std.math.clamp(@round(xc), content.x, @max(content.x, content.x + content.w - caret_width)), top, caret_width, line), text_color, 0);
                if (o.subtree == null) recordTextHit(core, node, origin, top, &.{.{ .start = 0, .end = @intCast(node.text.len), .top = 0, .height = line, .x = 0 }}, line, style, o.text);
            } else if (node.props.text.selectable == .on and !truncate and node.id != 0) {
                try paintSelectable(a, core, canvas, o, node, draw_box, style, arranged.text_style[i], arranged.nowrap[i], text_color, alpha[i]);
            } else {
                // 文字的表面色描边（图表标注的 halo）：八个方向偏半个描边宽先画，圆角连接的样子（同 stroke-linejoin: round）
                if (node.props.raw.text_halo_px) |hw| if (hw > 0) {
                    const halo = color(o.palette.get(.surface), alpha[i]);
                    const rr = hw / 2 * scale;
                    const d = rr * std.math.sqrt1_2;
                    const offsets = [_][2]f32{ .{ rr, 0 }, .{ -rr, 0 }, .{ 0, rr }, .{ 0, -rr }, .{ d, d }, .{ -d, d }, .{ d, -d }, .{ -d, -d } };
                    for (offsets) |off| {
                        var hb = draw_box;
                        hb.x += off[0];
                        hb.y += off[1];
                        o.text.draw(canvas, displayed, hb, style, halo);
                    }
                };
                o.text.draw(canvas, displayed, draw_box, style, text_color);
            }
            if (look.decoration == .underline or look.decoration == .dotted or look.decoration == .strikethrough) {
                const size = o.text.measure(displayed, arranged.text_style[i], if (truncate) null else content.w);
                const y = content.y + (if (look.decoration == .strikethrough) size.height * 0.55 else size.height * 0.92);
                const x = content.x + style.lineOffset(size.width);
                decorationLine(canvas, look.decoration, .{ x, y }, size.width, @max(1, scale), text_color);
            }
        }

        // 矢量图标：画在内容盒里（取较短的边、居中），颜色跟文字色（同 SVG 的 currentColor）；
        // motion.spin 时匀速转：旋转本身就是“还在加载”的信息，减少动效时不停、转慢一倍（同 vue-tsx-pro Spinner）
        if (node.vector) |v| draw_vector: {
            const cw = box.w - l.padding.left - l.padding.right - l.border.left - l.border.right;
            const ch = box.h - l.padding.top - l.padding.bottom - l.border.top - l.border.bottom;
            const side = @min(cw, ch);
            if (side > 0) {
                const x = box.x + l.padding.left + l.border.left + (cw - side) / 2;
                const y = box.y + l.padding.top + l.border.top + (ch - side) / 2;
                const icon = gfx2d.Rect.xywh(x, y, side, side);
                const stroke = o.metrics.stroke.get(look.stroke);
                if (node.props.motion.spin == .on and !spinnerVisible(canvas, v, icon, stroke)) break :draw_vector;
                const turned: f32 = switch (look.rotate) {
                    .unset, .none => 0,
                    .quarter => std.math.pi / 2.0,
                    .half => std.math.pi,
                    .three_quarters => std.math.pi * 1.5,
                };
                const angle: f32 = if (node.props.motion.spin == .on) blk: {
                    core.motion.animating = true;
                    const period: f64 = if (o.reduced_motion) spin_period * 2 else spin_period;
                    break :blk @floatCast(@mod(o.now, period) / period * std.math.tau);
                } else core.motion.angle(core.gpa, node.id, turned, o.now, o.reduced_motion);
                if (node.props.raw.fill_vector orelse false) {
                    canvas.fillVector(v, icon, color(fg[i], alpha[i]), angle);
                    break :draw_vector;
                }
                if (node.props.raw.draw_progress) |p| if (p < 1 and angle == 0) {
                    canvas.vectorProgress(v, icon, stroke, color(fg[i], alpha[i]), p);
                    break :draw_vector;
                };
                canvas.vector(v, icon, stroke, color(fg[i], alpha[i]), angle);
            }
        }

        // 声明式路径：命令换算成内容盒里的物理像素（比例按宽高不等比），先填充再描边；轮廓按换算后的命令缓存
        if (node.shape) |s| draw_shape: {
            const content: gfx2d.Rect = .xywh(box.x + l.padding.left + l.border.left, box.y + l.padding.top + l.border.top, box.w - l.padding.left - l.padding.right - l.border.left - l.border.right, box.h - l.padding.top - l.padding.bottom - l.border.top - l.border.bottom);
            if (s.cmds.len == 0 or content.width() <= 0 or content.height() <= 0) break :draw_shape;
            const k: @Vector(2, f32) = switch (s.units) {
                .px => @splat(scale),
                .fraction => .{ content.width(), content.height() },
            };
            const cmds = try a.alloc(gfx2d.vector.Cmd, s.cmds.len);
            for (s.cmds, cmds) |src, *dst| dst.* = switch (src) {
                .move => |p| .{ .move = p * k },
                .line => |p| .{ .line = p * k },
                .cubic => |c3| .{ .cubic = .{ c3[0] * k, c3[1] * k, c3[2] * k } },
                .close => .close,
            };
            if (s.fill) |f| canvas.shapePath(cmds, content.min, null, shapeColor(o, f, fg[i], alpha[i]), 1, null);
            if (s.stroke) |st| {
                const dash: ?gfx2d.vector.Dash = if (st.dash) |d| .{ d[0] * scale, d[1] * scale } else null;
                canvas.shapePath(cmds, content.min, @max(st.width * scale, 0.5), shapeColor(o, st.paint, fg[i], alpha[i]), st.progress, dash);
            }
        }

        // 盖在子树上面的光：先压进作用域（在自己的裁剪下面），子树画完、裁剪弹出后画
        if (node.props.raw.light != null or node.props.raw.light_top != null) try scopes.append(a, .{ .depth = node.depth, .kind = .light, .light = .{
            .rect = r,
            .radii = radii,
            .layers = .{ node.props.raw.light, node.props.raw.light_top },
            .colors = blk: {
                var c: [2][2]values.Rgba = undefined;
                for (&c, [_]?props.Light{ node.props.raw.light, node.props.raw.light_top }) |*out, layer| {
                    const x = layer orelse props.Light{};
                    out.* = .{ colorOf(o, x.color, fg[i]), colorOf(o, x.head_color, fg[i]) };
                }
                break :blk c;
            },
            .alpha = alpha[i],
            .em = arranged.font_px[i],
            .scale = scale,
        } });

        // 裁剪 / 滚动容器：子树裁到内边距盒
        if (node.props.layout.overflow != .unset and node.props.layout.overflow != .visible) {
            const inner: Box = .{ .x = box.x + l.border.left, .y = box.y + l.border.top, .w = box.w - l.border.left - l.border.right, .h = box.h - l.border.top - l.border.bottom };
            if (node.props.raw.fade_x_em) |f| {
                // 两端渐隐：宽度按这个节点的字号算（画布的局部单位是物理像素）
                const em = arranged.font_px[i];
                canvas.pushClipFadeX(.xywh(inner.x, inner.y, inner.w, inner.h), f[0] * em, f[1] * em);
            } else canvas.pushClip(.xywh(inner.x, inner.y, inner.w, inner.h));
            const ir: gfx2d.Radii = .{
                .top_left = @max(radii.top_left - @max(l.border.left, l.border.top), 0),
                .top_right = @max(radii.top_right - @max(l.border.right, l.border.top), 0),
                .bottom_right = @max(radii.bottom_right - @max(l.border.right, l.border.bottom), 0),
                .bottom_left = @max(radii.bottom_left - @max(l.border.left, l.border.bottom), 0),
            };
            const rounded = ir.top_left > 0 or ir.top_right > 0 or ir.bottom_right > 0 or ir.bottom_left > 0;
            try scopes.append(a, .{ .depth = node.depth, .kind = .clip, .round = if (rounded) .{ .box = inner, .radii = ir } else null });
        }
    }
}

/// 判断整周旋转都在裁剪区外时才停画。自定义路径可以越出图标框，曲线仍在控制点的凸包内。
fn spinnerVisible(canvas: *const gfx2d.Canvas, vector: *const gfx2d.Vector, box: gfx2d.Rect, stroke: f32) bool {
    if (canvas.clip().isEmpty() or vector.cmds.len == 0) return false;
    if (canvas.visible(box)) return true;
    const center = vector.size * 0.5;
    var max_distance_sq: f32 = 0;
    for (vector.cmds) |*cmd| {
        const points: []const @Vector(2, f32) = switch (cmd.*) {
            .move, .line => |*p| @as(*const [1]@Vector(2, f32), @ptrCast(p)),
            .cubic => |*ps| ps,
            .close => continue,
        };
        for (points) |p| {
            const delta = p - @as(@Vector(2, f32), @splat(center));
            max_distance_sq = @max(max_distance_sq, @reduce(.Add, delta * delta));
        }
    }
    const radius = (@sqrt(max_distance_sq) + @abs(stroke)) * box.width() / vector.size;
    const pivot = box.center();
    return canvas.visible((gfx2d.Rect{ .min = pivot, .max = pivot }).inflate(radius));
}

/// 只改变交给绘制后端的字符串。用整个前缀量宽，在扩展字素簇的边界二分，组合音标、旗帜和 ZWJ 表情一起保留或移除。
fn ellipsize(a: std.mem.Allocator, text: arrange_mod.TextBackend, line: []const u8, style: arrange_mod.TextStyle, width: f32) ![]const u8 {
    if (text.width(line, style) <= width) return line;
    const mark = "…";
    const room = width - text.width(mark, style);
    if (room <= 0) return mark;
    var low: usize = 0;
    var high = line.len;
    while (low < high) {
        const mid = low + (high - low) / 2;
        var it: @import("text").Graphemes = .{ .bytes = line, .index = low };
        var before = low;
        while (it.index <= mid) {
            before = it.index;
            _ = it.next().?;
        }
        if (text.width(line[0..it.index], style) <= room) low = it.index else high = before;
    }
    if (low == 0) return mark;
    return a.print("{s}{s}", .{ line[0..low], mark });
}

test "单行省略：原文合适时不分配，超宽时保留整簇并给省略号留宽" {
    const check = std.testing;
    var arena: std.heap.ArenaAllocator = .init(check.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const style: arrange_mod.TextStyle = .{ .size = 10 };
    const backend = FixedText.backend;
    const full: []const u8 = "A中";
    try check.expectEqual(full.ptr, (try ellipsize(a, backend, full, style, 15)).ptr);
    try check.expectEqualStrings("A…", try ellipsize(a, backend, "Ae\u{301}中国", style, 23));
    try check.expectEqualStrings("Ae\u{301}…", try ellipsize(a, backend, "Ae\u{301}中国", style, 30));
    try check.expectEqualStrings("…", try ellipsize(a, backend, "🇨🇳中国", style, 25));
    try check.expectEqualStrings("第一 第二", try inline_flow.singleLine(a, "第一\r\n第二"));
}

/// 转圈一周的时长（秒）：vue-tsx-pro Spinner 的 spin 动画（减少动效时 1.6）
const spin_period: f64 = 0.8;

/// 骨架屏扫光（同 vue-tsx-pro utils/style/shimmer）：2 秒一轮，前 70% 用 ease-in-out 从元素外的起始侧扫到结束侧、
/// 后 30% 停在外面；光带和元素一样宽，中心从 -0.5 走到 1.5（按宽度归一化）。光带的颜色是底色再叠一层
const shimmer_period: f64 = 2.0;

fn shimmerFill(core: *Core, o: PaintOptions, node: node_tree.Node, bg: values.Rgba, alpha: f32) gfx2d.Fill {
    core.motion.animating = true;
    const t0 = o.now - @as(f64, node.props.raw.shimmer_delay orelse 0);
    var center: f32 = -1;
    if (t0 >= 0) {
        const phase: f32 = @floatCast(@mod(t0, shimmer_period) / shimmer_period / 0.7);
        if (phase < 1) {
            // ease-in-out（CSS 的 cubic-bezier(0.42, 0, 0.58, 1)，用平滑曲线近似）
            const e = phase * phase * (3 - 2 * phase);
            center = -0.5 + 2 * e;
        }
    }
    const a: f32 = @as(f32, @floatFromInt(bg & 0xFF)) / 255;
    const doubled: u32 = @intFromFloat(@round((1 - (1 - a) * (1 - a)) * 255));
    return .{ .highlight_band = .{ .base = color(bg, alpha), .highlight = color((bg & 0xFFFF_FF00) | doubled, alpha), .center = center } };
}

/// 节点的圆角（物理像素）：档位按字号换算，相连时去掉相邻一侧（和绘制用的一样；调试工具对照用）
pub fn radiiOf(look: props.Look, box: Box, font_px: f32, m: *const values.Metrics, at: arrange_mod.Arranged.Attach) gfx2d.Radii {
    return attachedRadii(cornerRadii(look.radius, box, font_px, m), at);
}

/// 相连的控件：去掉和兄弟相邻一侧的圆角（两端照样保留自己的圆角）
fn attachedRadii(r: gfx2d.Radii, at: arrange_mod.Arranged.Attach) gfx2d.Radii {
    var out = r;
    if (at.start) {
        out.top_left = 0;
        if (at.vertical) out.top_right = 0 else out.bottom_left = 0;
    }
    if (at.end) {
        out.bottom_right = 0;
        if (at.vertical) out.bottom_left = 0 else out.top_right = 0;
    }
    return out;
}

/// 四个角的半径（物理像素）：em 档位乘字号；full 是全圆
fn cornerRadii(c: props.Corners(t.Radius), box: Box, font_px: f32, m: *const values.Metrics) gfx2d.Radii {
    const one = struct {
        fn f(v: t.Radius, b: Box, em: f32, mm: *const values.Metrics) f32 {
            return if (v == .full) @min(b.w, b.h) * 0.5 else mm.radius_em.get(v) * em;
        }
    }.f;
    const pick = struct {
        fn f(own: t.Radius, edge: t.Radius, all: t.Radius) t.Radius {
            return if (own != .unset) own else if (edge != .unset) edge else all;
        }
    }.f;
    return .{
        .top_left = one(pick(c.top_left, c.top, c.all), box, font_px, m),
        .top_right = one(pick(c.top_right, c.top, c.all), box, font_px, m),
        .bottom_right = one(pick(c.bottom_right, c.bottom, c.all), box, font_px, m),
        .bottom_left = one(pick(c.bottom_left, c.bottom, c.all), box, font_px, m),
    };
}

/// 渐变层 → 画布的填充：CSS 的角度（0 朝上、顺时针）换成画布的弧度（0 朝右、y 向下）
fn gradientFill(g: props.Gradient, alpha: f32) gfx2d.Fill {
    const angle = (g.angle - 90) * std.math.pi / 180;
    return switch (g.kind) {
        .linear => .{ .linear = .{ .from = color(g.from, alpha), .to = color(g.to, alpha), .angle = angle } },
        .hue => .{ .hue = angle },
    };
}

/// 一层光 → 画布：径向的光斑按 CSS radial-gradient(size circle at x% y%, color, transparent stop)；流光沿圆角矩形的周长走
fn paintLight(canvas: *gfx2d.Canvas, l: props.Light, colors: [2]values.Rgba, s: LightScope) void {
    const a = s.alpha * std.math.clamp(l.opacity, 0, 1);
    if (a <= 0) return;
    const r = s.rect;
    const main = color(colors[0], a * std.math.clamp(l.color_alpha, 0, 1));
    const ring: ?f32 = if (l.ring_px > 0) l.ring_px * s.scale else null;
    switch (l.kind) {
        .radial => {
            const c: [2]f32 = .{ r.min[0] + r.width() * l.x_pct / 100, r.min[1] + r.height() * l.y_pct / 100 };
            // farthest-corner：中心到四个角里最远的
            const dx = @max(c[0] - r.min[0], r.max[0] - c[0]);
            const dy = @max(c[1] - r.min[1], r.max[1] - c[1]);
            const size = if (l.size_em > 0) l.size_em * s.em else @sqrt(dx * dx + dy * dy);
            canvas.rect(r, .{ .fill = .{ .radial = .{ .from = main, .to = color(0, a), .center = c, .radius = @max(size * l.stop, 1e-3) } }, .radii = s.radii, .ring = ring });
        },
        .beam => canvas.rect(r, .{ .fill = .{ .beam = .{ .head_color = color(colors[1], a), .color = main, .head = l.head, .length = l.length_px * s.scale } }, .radii = s.radii, .ring = ring }),
    }
}

/// 文字的装饰线：下划线、删除线是一条线，点状下划线是一串圆点（同浏览器的 dotted：点径等于线粗、间隔等于线粗）
fn decorationLine(canvas: *gfx2d.Canvas, d: t.Decoration, from: [2]f32, w: f32, thickness: f32, c: gfx2d.Color) void {
    if (d != .dotted) return canvas.line(from, .{ from[0] + w, from[1] }, thickness, c);
    var x = from[0];
    while (x + thickness <= from[0] + w + 0.01) : (x += thickness * 2) {
        canvas.rect(.xywh(x, from[1] - thickness / 2, thickness, thickness), .{ .fill = .{ .solid = c }, .radii = .all(thickness / 2) });
    }
}

/// 单行文字按 runs 分段上色画（代码编辑器的语法高亮）：每段接着上一段的宽往右画；没有 runs 时整段用文字色
fn drawColored(canvas: *gfx2d.Canvas, o: PaintOptions, text: []const u8, runs: []const node_tree.ColorRun, box: anytype, style: anytype, text_color: gfx2d.Color, alpha: f32) void {
    if (runs.len == 0) return o.text.draw(canvas, text, box, style, text_color);
    var b = box;
    var start: usize = 0;
    for (runs) |run| {
        const end = @min(text.len, @max(start, run.end));
        if (end > start) {
            const c = if (run.color == .unset) text_color else color(o.palette.get(run.color), alpha);
            o.text.draw(canvas, text[start..end], b, style, c);
            b.x += o.text.width(text[start..end], style);
        }
        start = end;
    }
    if (start < text.len) o.text.draw(canvas, text[start..], b, style, text_color);
}

/// 同 drawColored，另在字节偏移 at 处插进 insert（输入法正在组的字，用文字色），后面的字往右让
fn drawSpliced(canvas: *gfx2d.Canvas, o: PaintOptions, text: []const u8, runs: []const node_tree.ColorRun, box: anytype, style: anytype, text_color: gfx2d.Color, alpha: f32, at: usize, insert: []const u8) void {
    if (insert.len == 0) return drawColored(canvas, o, text, runs, box, style, text_color, alpha);
    const cut = @min(at, text.len);
    // 光标前的按原来的分段画；插入的字；光标后的分段偏移成从 cut 起算
    drawColored(canvas, o, text[0..cut], runs, box, style, text_color, alpha);
    var b = box;
    b.x += o.text.width(text[0..cut], style);
    o.text.draw(canvas, insert, b, style, text_color);
    b.x += o.text.width(insert, style);
    var start: usize = 0;
    for (runs) |run| {
        const end = @min(text.len, @max(start, run.end));
        if (end > cut) {
            const s0 = @max(start, cut);
            if (end > s0) {
                const c = if (run.color == .unset) text_color else color(o.palette.get(run.color), alpha);
                o.text.draw(canvas, text[s0..end], b, style, c);
                b.x += o.text.width(text[s0..end], style);
            }
        }
        start = end;
    }
    const rest = @max(start, cut);
    if (rest < text.len) o.text.draw(canvas, text[rest..], b, style, text_color);
}

/// 颜色 token 的取值：current 是这个节点的文字色（同 CSS 的 currentColor）
fn colorOf(o: PaintOptions, c: t.Color, fg: values.Rgba) values.Rgba {
    return if (c == .current) fg else o.palette.get(c);
}

/// 路径的颜色：rgba 优先，其次 token（unset / current 是节点的文字色），再乘 opacity 和继承的不透明度
fn shapeColor(o: PaintOptions, p: node_tree.Shape.Paint, fg: values.Rgba, alpha: f32) gfx2d.Color {
    const rgba = p.rgba orelse if (p.color == .unset) fg else colorOf(o, p.color, fg);
    return color(rgba, alpha * std.math.clamp(p.opacity, 0, 1));
}

/// sRGB RGBA → 画布的线性颜色，乘上继承的不透明度
fn color(rgba: values.Rgba, alpha: f32) gfx2d.Color {
    const a: f32 = @floatFromInt(rgba & 0xFF);
    return .srgb(@truncate(rgba >> 24), @truncate(rgba >> 16), @truncate(rgba >> 8), a / 255 * alpha);
}

const recipe_mod = @import("../style/recipe.zig");
const meta = @import("../style/meta.zig");
const FixedText = @import("../headless.zig").FixedText;

/// 测试用：悬停变底色、带颜色过渡的盒子
const TestHover = struct {
    pub const Part = enum {
        root,
        pub const component = "test_hover";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{ .root = .{
        .layout = .{ .width = .xl, .height = .xl },
        .look = .{ .background = .surface },
        .motion = .{ .transition = .colors, .duration = .fast },
        .states = .{ .hover = .{ .background = .accent } },
    } } };
};

test "普通文字继承居中和右对齐，输入命中坐标与显示文字同起点" {
    var core: Core = .init(std.testing.allocator);
    defer core.deinit();
    var canvas: gfx2d.Canvas = .init(std.testing.allocator);
    defer canvas.deinit();
    const metrics: values.Metrics = .{};
    for ([_]t.TextAlign{ .center, .end }) |alignment| {
        core.beginFrame(.{});
        const outer_props: TestHover.Props = .{ .text = .{ .@"align" = alignment }, .raw = .{ .width_px = 120 } };
        const parent = core.open(TestHover, "", &outer_props, core.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{}));
        const leaf_props: TestHover.Props = .{ .text = .{ .wrap = .off }, .raw = .{ .width_px = 100 } };
        const leaf = core.open(TestHover, "ab", &leaf_props, core.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{}));
        leaf.node().edit = .{ .caret = 2, .anchor = 0 };
        const id = leaf.id();
        leaf.close();
        parent.close();
        core.endFrame();
        const r = try arrange_mod.arrange(&core, .{ .width = 200, .height = 200 }, &metrics, FixedText.backend);
        canvas.begin(200, 200);
        try paint(&core, r, &canvas, .{ .metrics = &metrics, .text = FixedText.backend });
        const style = r.text_style[1];
        const advance = FixedText.backend.width("ab", style);
        try std.testing.expectEqual(alignment, style.alignment);
        const x = r.boxes[1].x + (100 - advance) * (if (alignment == .center) @as(f32, 0.5) else 1);
        const hit = core.text_hits.get(id).?;
        try std.testing.expectApproxEqAbs(x, hit.xs[0], 0.01);
        try std.testing.expectApproxEqAbs(x + advance, hit.xs[2], 0.01);
    }
}

test "可编辑的单行文字按 runs 分段上色：每段接着前一段的宽画，unset 和最后一段之后用文字色" {
    const Rec = struct {
        const Call = struct { text: []const u8, x: f32, color: gfx2d.Color };
        var calls: [8]Call = undefined;
        var n: usize = 0;
        fn draw(_: *anyopaque, _: *gfx2d.Canvas, s: []const u8, box: Box, _: arrange_mod.TextStyle, c: gfx2d.Color) void {
            calls[n] = .{ .text = s, .x = box.x, .color = c };
            n += 1;
        }
    };
    var backend = FixedText.backend;
    backend.draw_fn = Rec.draw;
    var core: Core = .init(std.testing.allocator);
    defer core.deinit();
    var canvas: gfx2d.Canvas = .init(std.testing.allocator);
    defer canvas.deinit();
    const metrics: values.Metrics = .{};
    core.beginFrame(.{});
    const props_: TestHover.Props = .{ .text = .{ .wrap = .off }, .raw = .{ .width_px = 150 } };
    const leaf = core.open(TestHover, "const x = 1;", &props_, core.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{}));
    leaf.node().edit = .{ .caret = 0, .anchor = 0, .runs = &.{ .{ .end = 6, .color = .code_keyword }, .{ .end = 10, .color = .unset }, .{ .end = 11, .color = .code_number } } };
    leaf.close();
    core.endFrame();
    const r = try arrange_mod.arrange(&core, .{ .width = 200, .height = 100 }, &metrics, backend);
    canvas.begin(200, 100);
    Rec.n = 0;
    try paint(&core, r, &canvas, .{ .metrics = &metrics, .text = backend, .palette = &values.light_palette });
    const c = Rec.calls[0..Rec.n];
    try std.testing.expectEqual(@as(usize, 4), c.len);
    try std.testing.expectEqualStrings("const ", c[0].text);
    try std.testing.expectEqualStrings("x = ", c[1].text);
    try std.testing.expectEqualStrings("1", c[2].text);
    try std.testing.expectEqualStrings(";", c[3].text);
    // 定宽假字 ASCII 0.5em：每段从前面各段的宽开始
    const em = r.font_px[0] * 0.5;
    try std.testing.expectApproxEqAbs(c[0].x + 6 * em, c[1].x, 0.01);
    try std.testing.expectApproxEqAbs(c[0].x + 11 * em, c[3].x, 0.01);
    try std.testing.expect(!std.meta.eql(c[0].color, c[1].color));
    try std.testing.expectEqual(c[1].color, c[3].color);
    try std.testing.expectEqual(color(values.light_palette.get(.code_number), 1), c[2].color);
}

test "光标位置沿用自定义后端整段量宽，包括连字调整" {
    var core: Core = .init(std.testing.allocator);
    defer core.deinit();
    _ = core.beginTextHits();
    var backend = FixedText.backend;
    backend.width_fn = struct {
        fn width(_: *anyopaque, str: []const u8, _: arrange_mod.TextStyle) f32 {
            const total: f32 = @floatFromInt(str.len * 10);
            return if (std.mem.startsWith(u8, str, "fi")) total - 3 else total;
        }
    }.width;
    const node: node_tree.Node = .{ .id = 1, .parent = node_tree.no_parent, .depth = 0, .component = "input", .part = "text", .text = "fit", .props = &.{} };
    recordTextHit(&core, node, 0, 0, &.{.{ .start = 0, .end = 3, .top = 0, .height = 16, .x = 0 }}, 16, .{ .size = 16 }, backend);
    try std.testing.expectEqualSlices(f32, &.{ 0, 10, 17, 27 }, core.text_hits.get(1).?.xs);
}

test "转圈：屏外停止请求动画，回到视口重新绘制，越出图标框的路径仍按整周判断" {
    var core: Core = .init(std.testing.allocator);
    defer core.deinit();
    var canvas: gfx2d.Canvas = .init(std.testing.allocator);
    defer canvas.deinit();
    const vector: gfx2d.Vector = .{ .cmds = &.{ .{ .move = .{ 3, 12 } }, .{ .line = .{ 21, 12 } } } };
    core.beginFrame(.{});
    const el = core.open(TestHover, "", &.{ .motion = .{ .spin = .on } }, core.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{}));
    el.node().vector = &vector;
    el.close();
    core.endFrame();
    const metrics: values.Metrics = .{};
    const scene = try arrange_mod.arrange(&core, .{ .width = 200, .height = 160 }, &metrics, FixedText.backend);
    for ([_]f32{ 300, 0, 300 }) |y| {
        canvas.begin(200, 160);
        canvas.pushOffset(.{ 0, y });
        try paint(&core, scene, &canvas, .{ .metrics = &metrics, .text = FixedText.backend, .now = 0.2 });
        canvas.popTransform();
        try std.testing.expectEqual(y == 0, core.motion.animating);
    }
    const outside: gfx2d.Vector = .{ .cmds = &.{ .{ .move = .{ -90, 10 } }, .{ .cubic = .{ .{ -60, 10 }, .{ 0, 10 }, .{ 2, 4 } } } } };
    try std.testing.expect(spinnerVisible(&canvas, &outside, .xywh(220, 20, 24, 24), 2));
}

test "声明式路径：比例坐标按内容盒不等比铺开，先填充再描边；数据不变不重算轮廓，描边进度 0 不画" {
    var core: Core = .init(std.testing.allocator);
    defer core.deinit();
    var canvas: gfx2d.Canvas = .init(std.testing.allocator);
    defer canvas.deinit();
    const metrics: values.Metrics = .{};
    // 折线下面的面积：从左下到右上，再封回底边
    const area = [_]gfx2d.vector.Cmd{ .{ .move = .{ 0, 1 } }, .{ .line = .{ 0.5, 0.25 } }, .{ .line = .{ 1, 0 } }, .{ .line = .{ 1, 1 } }, .close };
    var shape: node_tree.Shape = .{ .cmds = &area, .units = .fraction, .fill = .{ .color = .accent, .opacity = 0.2 }, .stroke = .{ .width = 2 } };
    const props_: TestHover.Props = .{ .raw = .{ .width_px = 200, .height_px = 50 } };
    var outline_bytes: usize = 0;
    for (0..3) |frame| {
        if (frame == 2) shape.stroke.?.progress = 0;
        core.beginFrame(.{});
        const el = core.open(TestHover, "", &props_, core.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{}));
        el.node().shape = &shape;
        el.close();
        core.endFrame();
        const scene = try arrange_mod.arrange(&core, .{ .width = 300, .height = 100 }, &metrics, FixedText.backend);
        canvas.begin(300, 100);
        try paint(&core, scene, &canvas, .{ .metrics = &metrics, .text = FixedText.backend });
        var paths: [2]gfx2d.Prim = undefined;
        var n: usize = 0;
        for (canvas.prims.items) |p| if (p.info[0] == gfx2d.kind_path) {
            paths[n] = p;
            n += 1;
        };
        if (frame == 2) {
            try std.testing.expectEqual(@as(usize, 1), n);
            continue;
        }
        try std.testing.expectEqual(@as(usize, 2), n);
        // 填充铺满 200×50（不等比），描边去掉了底边的半线宽也大致是这个范围
        try std.testing.expectApproxEqAbs(@as(f32, 200), paths[0].rect[2] - paths[0].rect[0], 0.5);
        try std.testing.expectApproxEqAbs(@as(f32, 50), paths[0].rect[3] - paths[0].rect[1], 0.5);
        // 半透明的填充：预乘色按表面色换算好、着色器只乘覆盖率（info.z = 1）；描边是不透明的
        try std.testing.expect(paths[0].color[3] > 0 and paths[0].color[3] < 1 and paths[0].info[2] == 1);
        try std.testing.expect(paths[1].color[3] > 0.9 and paths[1].info[2] == 0);
        if (frame == 0) outline_bytes = canvas.outlines.bytes() else try std.testing.expectEqual(outline_bytes, canvas.outlines.bytes());
    }
}

test "反复重画同一份排版：构建帧保留原容量，每次仍能按字符命中" {
    var core: Core = .init(std.testing.allocator);
    defer core.deinit();
    var canvas: gfx2d.Canvas = .init(std.testing.allocator);
    defer canvas.deinit();
    const metrics: values.Metrics = .{};
    core.beginFrame(.{});
    const el = core.open(TestHover, "abc", &.{}, core.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{}));
    const id = el.id();
    el.node().edit = .{ .caret = 2, .anchor = 0 };
    el.close();
    core.endFrame();
    const arranged = try arrange_mod.arrange(&core, .{ .width = 200, .height = 200 }, &metrics, FixedText.backend);
    const capacity = core.frame_arena.queryCapacity();
    for (0..1024) |i| {
        canvas.begin(200, 200);
        try paint(&core, arranged, &canvas, .{ .metrics = &metrics, .text = FixedText.backend, .now = @as(f64, @floatFromInt(i)) / 120 });
        try std.testing.expectEqual(@as(u32, 3), core.textIndexAt(id, 500).?);
    }
    try std.testing.expectEqual(capacity, core.frame_arena.queryCapacity());
}

test "颜色过渡：悬停后底色在 120 ms 里从白缓到品牌色；减少动效时直接到位" {
    const gpa = std.testing.allocator;
    var c: Core = .init(gpa);
    defer c.deinit();
    var canvas: gfx2d.Canvas = .init(gpa);
    defer canvas.deinit();
    const m: values.Metrics = .{};
    const backend = FixedText.backend;
    const Frame = struct {
        /// 画一帧，返回盒子底色的红分量（线性、预乘）
        fn run(core: *Core, cv: *gfx2d.Canvas, mm: *const values.Metrics, be: arrange_mod.TextBackend, hovered: bool, now: f64, reduced: bool) !f32 {
            var id: u64 = 0;
            for (0..2) |pass| {
                // 第一遍只为拿到 id（悬停按 id 判断）
                core.beginFrame(.{ .hovered = if (hovered and pass == 1) id else 0 });
                const p: TestHover.Props = .{};
                const el = core.open(TestHover, "box", &p, core.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{}));
                id = el.id();
                el.close();
                core.endFrame();
            }
            const r = try arrange_mod.arrange(core, .{ .width = 200, .height = 200 }, mm, be);
            cv.begin(200, 200);
            try paint(core, r, cv, .{ .metrics = mm, .text = be, .now = now, .reduced_motion = reduced });
            return cv.prims.items[0].color[0];
        }
    };
    const white = try Frame.run(&c, &canvas, &m, backend, false, 0, false);
    const start = try Frame.run(&c, &canvas, &m, backend, true, 1.0, false);
    const mid = try Frame.run(&c, &canvas, &m, backend, true, 1.05, false);
    const done = try Frame.run(&c, &canvas, &m, backend, true, 1.2, false);
    try std.testing.expectEqual(white, start);
    try std.testing.expect(mid < white and mid > done);
    try std.testing.expect(!c.motion.animating);
    // 减少动效：离开悬停立刻是白色
    try std.testing.expectEqual(white, try Frame.run(&c, &canvas, &m, backend, false, 1.3, true));
}

test "颜色 current：底色跟着节点的文字色（自己写的或继承来的）" {
    const gpa = std.testing.allocator;
    var c: Core = .init(gpa);
    defer c.deinit();
    var canvas: gfx2d.Canvas = .init(gpa);
    defer canvas.deinit();
    const m: values.Metrics = .{};
    c.beginFrame(.{});
    const p: TestHover.Props = .{};
    const parts = c.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{});
    const outer = c.open(TestHover, "outer", &p, parts);
    outer.patchRoot(&.{ .look = .{ .background = .current, .foreground = .danger_text } });
    const inner = c.open(TestHover, "inner", &p, parts);
    inner.patchRoot(&.{ .look = .{ .background = .current } });
    inner.close();
    outer.close();
    // 对照：直接写同一个颜色的底色
    const ref = c.open(TestHover, "ref", &p, parts);
    ref.patchRoot(&.{ .look = .{ .background = .danger_text } });
    ref.close();
    c.endFrame();
    const r = try arrange_mod.arrange(&c, .{ .width = 200, .height = 200 }, &m, FixedText.backend);
    canvas.begin(200, 200);
    try paint(&c, r, &canvas, .{ .metrics = &m, .text = FixedText.backend });
    const prims = canvas.prims.items;
    try std.testing.expectEqual(@as(usize, 3), prims.len);
    try std.testing.expectEqual(prims[2].color, prims[0].color);
    // 里面的没写文字色：继承外面的，底色也是它
    try std.testing.expectEqual(prims[2].color, prims[1].color);
}

/// 测试用：带缩放进入效果的盒子
const TestPop = struct {
    pub const Part = enum {
        root,
        pub const component = "test_pop";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{ .root = .{
        .layout = .{ .width = .xl, .height = .xl },
        .look = .{ .background = .accent },
        .motion = .{ .enter = .scale, .duration = .normal },
    } } };
};

test "进入效果：第一次画到时看不见，200 ms 里淡入并从 96% 放大到原大" {
    const gpa = std.testing.allocator;
    var c: Core = .init(gpa);
    defer c.deinit();
    var canvas: gfx2d.Canvas = .init(gpa);
    defer canvas.deinit();
    const m: values.Metrics = .{};
    const backend = FixedText.backend;
    const Frame = struct {
        /// 画一帧，返回盒子的图元（没画返回 null）
        fn run(core: *Core, cv: *gfx2d.Canvas, mm: *const values.Metrics, be: arrange_mod.TextBackend, now: f64) !?gfx2d.Prim {
            core.beginFrame(.{});
            const p: TestPop.Props = .{};
            core.open(TestPop, "pop", &p, core.recipeParts(@TypeOf(TestPop.recipe), &TestPop.recipe, .{})).close();
            core.endFrame();
            const r = try arrange_mod.arrange(core, .{ .width = 200, .height = 200 }, mm, be);
            cv.begin(200, 200);
            try paint(core, r, cv, .{ .metrics = mm, .text = be, .now = now });
            return if (cv.prims.items.len > 0) cv.prims.items[0] else null;
        }
    };
    const tst = std.testing;
    try tst.expectEqual(@as(?gfx2d.Prim, null), try Frame.run(&c, &canvas, &m, backend, 1.0));
    const mid = (try Frame.run(&c, &canvas, &m, backend, 1.05)).?;
    const done = (try Frame.run(&c, &canvas, &m, backend, 1.25)).?;
    // 淡入：预乘后的透明度在中间
    try tst.expect(mid.color[3] > 0 and mid.color[3] < done.color[3]);
    // 缩放：中间那帧的矩形比最终的小、中心不变
    const mw = mid.rect[2] - mid.rect[0];
    const dw = done.rect[2] - done.rect[0];
    try tst.expect(mw < dw and mw > dw * 0.95);
    try tst.expectApproxEqAbs((mid.rect[0] + mid.rect[2]) / 2, (done.rect[0] + done.rect[2]) / 2, 0.01);
    try tst.expect(!c.motion.animating);
}

test "光层：在子树后面画、不被自己的裁剪裁掉；径向光斑按百分比和大小算中心和半径，流光只画外边一圈" {
    const gpa = std.testing.allocator;
    var c: Core = .init(gpa);
    defer c.deinit();
    var canvas: gfx2d.Canvas = .init(gpa);
    defer canvas.deinit();
    const m: values.Metrics = .{};
    const backend = FixedText.backend;
    c.beginFrame(.{});
    const p: TestHover.Props = .{ .layout = .{ .overflow = .clip }, .raw = .{
        .width_px = 100,
        .height_px = 50,
        .light = .{ .color = .accent, .x_pct = 25, .y_pct = 50, .size_em = 2, .stop = 0.5 },
        .light_top = .{ .kind = .beam, .color = .accent, .head_color = .chart5, .ring_px = 4, .head = 0.25, .length_px = 80 },
    } };
    const el = c.open(TestHover, "lit", &p, c.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{}));
    const kid: TestHover.Props = .{ .look = .{ .background = .danger } };
    c.open(TestHover, "kid", &kid, c.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{})).close();
    el.close();
    c.endFrame();
    const r = try arrange_mod.arrange(&c, .{ .width = 200, .height = 200 }, &m, backend);
    canvas.begin(200, 200);
    try paint(&c, r, &canvas, .{ .metrics = &m, .text = backend, .now = 10 });
    const prims = canvas.prims.items;
    const tst = std.testing;
    // 底色、孩子、径向、流光：光在孩子后面，裁剪是父级的（整张画布）而不是卡片自己的内边距盒
    try tst.expect(prims.len >= 4);
    const radial = prims[prims.len - 2];
    const beam = prims[prims.len - 1];
    try tst.expectEqual(@as(u32, 5), radial.info[2]);
    try tst.expectEqual(@as(u32, 6), beam.info[2]);
    try tst.expectEqual(@as(u32, 4), beam.info[1]);
    try tst.expectApproxEqAbs(@as(f32, 4), beam.params[0], 0.01);
    try tst.expectApproxEqAbs(@as(f32, 0.25), beam.params[2], 1e-4);
    // 径向：中心在左起 25%、竖直居中（相对矩形左上角），半径 = 2em × 0.5
    try tst.expectApproxEqAbs(@as(f32, 25), radial.params[2], 0.01);
    try tst.expectApproxEqAbs(@as(f32, 25), radial.params[3], 0.01);
    try tst.expect(radial.clip[2] >= 200);
}

test "波纹：按住时从按下处画出一圈（文字色 22%），半径随时间变大；松开后淡出消失" {
    const gpa = std.testing.allocator;
    var c: Core = .init(gpa);
    defer c.deinit();
    var canvas: gfx2d.Canvas = .init(gpa);
    defer canvas.deinit();
    const m: values.Metrics = .{};
    const backend = FixedText.backend;
    const Frame = struct {
        /// 画一帧，返回波纹图元的半径（没画返回 null）
        fn run(core: *Core, cv: *gfx2d.Canvas, mm: *const values.Metrics, be: arrange_mod.TextBackend, held: bool, now: f64) !?f32 {
            var id: u64 = 0;
            for (0..2) |pass| {
                const on = held and pass == 1;
                core.beginFrame(.{ .hovered = if (on) id else 0, .pressed = if (on) id else 0, .press_point = .{ 10, 10 } });
                const p: TestHover.Props = .{ .motion = .{ .ripple = .on }, .look = .{ .foreground = .text } };
                const el = core.open(TestHover, "box", &p, core.recipeParts(@TypeOf(TestHover.recipe), &TestHover.recipe, .{}));
                id = el.id();
                el.close();
                core.endFrame();
            }
            const r = try arrange_mod.arrange(core, .{ .width = 200, .height = 200 }, mm, be);
            cv.begin(200, 200);
            try paint(core, r, cv, .{ .metrics = mm, .text = be, .now = now });
            // 波纹是 rect 图元里 info[3] == 1 的那种（params[2] 是半径）
            for (cv.prims.items) |pr| if (pr.info[3] == 1 and pr.params[2] > 0) return pr.params[2];
            return null;
        }
    };
    const tst = std.testing;
    try tst.expectEqual(@as(?f32, null), try Frame.run(&c, &canvas, &m, backend, false, 0));
    _ = try Frame.run(&c, &canvas, &m, backend, true, 1.0); // 按下的那一帧半径是 0
    const early = (try Frame.run(&c, &canvas, &m, backend, true, 1.05)).?;
    const late = (try Frame.run(&c, &canvas, &m, backend, true, 1.4)).?;
    try tst.expect(early < late);
    try tst.expect(c.motion.animating == false);
    _ = (try Frame.run(&c, &canvas, &m, backend, false, 1.5)).?; // 刚松开：还在，开始淡出
    try tst.expectEqual(@as(?f32, null), try Frame.run(&c, &canvas, &m, backend, false, 1.8));
}

test "圆角：档位按字号换算，full 是短边的一半，具体的角盖过边和全部" {
    const m: values.Metrics = .{};
    const r = cornerRadii(.{ .all = .md, .top_left = .full }, .{ .x = 0, .y = 0, .w = 100, .h = 40 }, 10, &m);
    try std.testing.expectEqual(@as(f32, 20), r.top_left);
    try std.testing.expectEqual(@as(f32, 4), r.bottom_right);
}
