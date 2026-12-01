//! 给一帧的节点树排版：节点的 Div（档位）按 token 取值换成排版样式，交给弹性盒排版（layout/），算出每个节点的屏幕矩形。
//!
//! - 坐标是物理像素：token 的逻辑像素乘 `Metrics.scale`。
//! - 间距、控件尺寸、圆角是 em：节点的字号由 text.size 决定，没写就继承父节点（同 vue-tsx-pro）。
//! - 没有子节点、带文字的节点按文字量尺寸（`TextBackend`，由使用方给：整形做好之前用字形前进宽度的简单实现）。
//!   有子节点的节点的文字只是标识（测试、读屏用），不显示。
//! - 顶层节点（没有父节点的）放在一个看不见的根下面：根是视口大小的竖排容器。
//! - 跨帧复用：每个节点算子树散列（影响排版的分组、字号、叶子文字、孩子的散列），和上一帧同 id 的一样就接着用它的缓存；
//!   整棵树没变直接复制上一帧的最终布局。
const std = @import("std");
const core_mod = @import("core.zig");
const layout = @import("layout/root.zig");
const values = @import("style/values.zig");
const props = @import("style/props.zig");
const t = @import("style/tokens.zig");
const Core = core_mod.Core;
const Div = props.Div;
const lt = layout.types;
const gfx2d = @import("gfx2d");

/// 一段文字按什么样式量和画（沿树继承过的，同 CSS 的 font-size / font-weight / line-height / font-family 继承）
pub const TextStyle = struct {
    /// 字号（物理像素）
    size: f32,
    weight: t.Weight = .unset,
    /// 行高：字号的倍数
    line_height: f32 = 1.25,
    family: t.Family = .unset,
};

/// 文字的量和画（使用方实现；整形做好之前可以用字形前进宽度的简单实现）。坐标都是物理像素。
/// measure：给定最大宽度返回文字块尺寸（null 不换行；0 是每个换行机会都换）；
/// draw：在内容盒里画（左上对齐，按内容盒宽换行）
pub const TextBackend = struct {
    ctx: *anyopaque,
    measure_fn: *const fn (ctx: *anyopaque, text: []const u8, style: TextStyle, max_width: ?f32) lt.Size(f32),
    draw_fn: *const fn (ctx: *anyopaque, canvas: *gfx2d.Canvas, text: []const u8, content: Box, style: TextStyle, color: gfx2d.Color) void,

    pub fn measure(m: TextBackend, text: []const u8, style: TextStyle, max_width: ?f32) lt.Size(f32) {
        return m.measure_fn(m.ctx, text, style, max_width);
    }
    pub fn draw(m: TextBackend, canvas: *gfx2d.Canvas, text: []const u8, content: Box, style: TextStyle, color: gfx2d.Color) void {
        m.draw_fn(m.ctx, canvas, text, content, style, color);
    }
};

/// 一个节点排版后的矩形（物理像素，相对窗口左上角）
pub const Box = struct { x: f32, y: f32, w: f32, h: f32 };

/// 一帧的排版结果：数组和节点一一对应（在帧 arena 里，下一帧开始时失效）
pub const Arranged = struct {
    boxes: []Box,
    /// 每个节点的字号（物理像素）：绘制时换算 em 的圆角、文字大小
    font_px: []f32,
    /// 每个节点继承到的文字样式（字号、字重、行高、字体）：文字叶子按它量和画
    text_style: []TextStyle,
    /// 每个节点在排版里的布局（内边距、边框、滚动范围等）
    layouts: []lt.Layout,
    /// 每个节点能看见的范围：祖先里裁剪 / 滚动容器的内边距盒的交集（命中测试用）
    clips: []Box,
    /// 每个节点所在的层（没写就跟父节点，顶层是 base）：绘制按层从低到高、命中从高到低
    layers: []t.Layer,
    /// 最上面的模态浮层（input.scope = modal 的浮层根）：它外面的节点不参与命中
    modal: ?u32 = null,
    /// 节点在排版里没有子节点（只有浮层孩子的也算）：这样的节点按自己的文字量尺寸、画文字
    text_leaf: []bool,
    /// 在相连的容器（layout.attached）里的位置：绘制时去掉相邻一侧的圆角
    attach: []Attach,
    /// 文字不折行（text.wrap = off，沿树继承，同 CSS 的 white-space: nowrap）
    nowrap: []bool,
    /// 浮层滚动条的尺寸（交互拿上一帧的排版算滚动条在哪）
    scrollbar: @import("scrollbar.zig").Sizes = .{},

    /// start：前面还有兄弟（去掉起始一侧的圆角、往回叠一个边框）；end：后面还有兄弟；vertical：容器是竖排
    pub const Attach = packed struct(u8) { start: bool = false, end: bool = false, vertical: bool = false, _pad: u5 = 0 };

    /// 命中测试的次序：高层在前，同层里画在上面的（先序靠后的）在前
    pub fn hitOrder(r: *const Arranged) HitOrder {
        return .{ .r = r, .layer = 4, .i = r.boxes.len };
    }

    pub const HitOrder = struct {
        r: *const Arranged,
        layer: usize,
        i: usize,

        pub fn next(h: *HitOrder) ?u32 {
            while (h.layer > 0) {
                while (h.i > 0) {
                    h.i -= 1;
                    if (@max(@intFromEnum(h.r.layers[h.i]), 1) == h.layer) return @intCast(h.i);
                }
                h.layer -= 1;
                h.i = h.r.boxes.len;
            }
            return null;
        }
    };

    /// 模态浮层开着时这个节点能不能参与命中：在模态浮层里，或者在更高的层（对话框上的提示）
    pub fn reachable(r: *const Arranged, nodes: []const core_mod.Node, i: u32) bool {
        const m = r.modal orelse return true;
        if (@intFromEnum(r.layers[i]) > @intFromEnum(r.layers[m])) return true;
        var j = i;
        while (true) {
            if (j == m) return true;
            if (nodes[j].parent == core_mod.no_parent) return false;
            j = nodes[j].parent;
        }
    }

    /// 节点自己是不是浮层的根（脱离父节点的文档流）
    pub fn isOverlayRoot(d: *const Div) bool {
        return switch (d.layout.layer) {
            .raised, .overlay, .top => true,
            else => false,
        };
    }

    /// 节点是不是裁剪子树（overflow 不是 visible）
    pub fn clipsChildren(d: *const Div) bool {
        return d.layout.overflow != .unset and d.layout.overflow != .visible;
    }

    /// 节点按 overflow 能滚的方向
    pub fn scrollAxes(d: *const Div) [2]bool {
        return switch (d.layout.overflow) {
            .scroll_x => .{ true, false },
            .scroll_y => .{ false, true },
            .scroll => .{ true, true },
            else => .{ false, false },
        };
    }
};

/// 两个矩形的交集（没有交集时宽高为 0）
pub fn intersect(a: Box, b: Box) Box {
    const x0 = @max(a.x, b.x);
    const y0 = @max(a.y, b.y);
    const x1 = @min(a.x + a.w, b.x + b.w);
    const y1 = @min(a.y + a.h, b.y + b.h);
    return .{ .x = x0, .y = y0, .w = @max(x1 - x0, 0), .h = @max(y1 - y0, 0) };
}

/// 排版用的树：实现 layout 的树接口（见 layout/tree.zig 开头）。下标 n（节点数）是看不见的根
const Tree = struct {
    core: *Core,
    metrics: *const values.Metrics,
    text: TextBackend,
    arena: std.mem.Allocator,
    child_start: []u32,
    children: []u32,
    styles: []lt.Style,
    text_style: []TextStyle,
    nowrap: []bool,
    caches: []layout.Cache,
    unrounded: []lt.Layout,
    final: []lt.Layout,

    pub fn childCount(tr: *Tree, n: u32) usize {
        return tr.child_start[n + 1] - tr.child_start[n];
    }
    pub fn childAt(tr: *Tree, n: u32, i: usize) u32 {
        return tr.children[tr.child_start[n] + i];
    }
    pub fn style(tr: *Tree, n: u32) *const lt.Style {
        return &tr.styles[n];
    }
    pub fn setUnroundedLayout(tr: *Tree, n: u32, l: lt.Layout) void {
        tr.unrounded[n] = l;
    }
    pub fn unroundedLayout(tr: *Tree, n: u32) lt.Layout {
        return tr.unrounded[n];
    }
    pub fn setFinalLayout(tr: *Tree, n: u32, l: lt.Layout) void {
        tr.final[n] = l;
    }
    pub fn cache(tr: *Tree, n: u32) *layout.Cache {
        return &tr.caches[n];
    }
    pub fn allocator(tr: *Tree) std.mem.Allocator {
        return tr.arena;
    }
    pub fn computeChildLayout(tr: *Tree, n: u32, inputs: lt.LayoutInput) layout.Error!lt.LayoutOutput {
        return layout.computeCachedLayout(tr, n, inputs);
    }
    pub fn measureLeaf(tr: *Tree, n: u32, inputs: lt.LayoutInput) lt.LayoutOutput {
        const node = tr.core.nodes.items[n];
        return layout.computeLeaf(inputs, &tr.styles[n], TextLeaf{ .tree = tr, .text = node.text, .style = tr.text_style[n], .nowrap = tr.nowrap[n] });
    }
};

const TextLeaf = struct {
    tree: *Tree,
    text: []const u8,
    style: TextStyle,
    nowrap: bool,

    pub fn measure(m: TextLeaf, known: lt.Size(?f32), available: lt.Size(lt.AvailableSpace)) lt.Size(f32) {
        if (m.text.len == 0) return .{ .width = known.width orelse 0, .height = known.height orelse 0 };
        // 不折行：不管给多宽都量一行（最小内容宽度也是整行）
        const max_width: ?f32 = if (m.nowrap) null else known.width orelse switch (available.width) {
            .definite => |w| w,
            // 最小内容宽度：每个换行机会都换（宽度给 0，量出最长的不可断片段）
            .min_content => 0,
            .max_content => null,
        };
        const s = m.tree.text.measure(m.text, m.style, max_width);
        return .{ .width = known.width orelse s.width, .height = known.height orelse s.height };
    }
};

/// 排版：节点树 → 每个节点的屏幕矩形
pub fn arrange(core: *Core, viewport: lt.Size(f32), metrics: *const values.Metrics, text: TextBackend) layout.Error!Arranged {
    const a = core.arena();
    const nodes = core.nodes.items;
    const n: u32 = @intCast(nodes.len);
    const root = n;

    // 子节点表：按父节点计数、前缀和、填进去（节点按先序追加，子节点保持原来的次序）。
    // 浮层的根排版时挂在看不见的根下面（不占父节点的文档流），字号、文字色还是从逻辑上的父节点继承
    const child_start = try a.alloc(u32, n + 2);
    @memset(child_start, 0);
    for (nodes) |node| child_start[layoutParent(node, root) + 1] += 1;
    for (1..child_start.len) |i| child_start[i] += child_start[i - 1];
    const children = try a.alloc(u32, n);
    const fill = try a.dupe(u32, child_start);
    for (nodes, 0..) |node, i| {
        const p = layoutParent(node, root);
        children[fill[p]] = @intCast(i);
        fill[p] += 1;
    }
    // 每个节点所在的层；最上面的模态浮层
    const layers = try a.alloc(t.Layer, n);
    var modal: ?u32 = null;
    for (nodes, 0..) |node, i| {
        const own = node.props.layout.layer;
        layers[i] = if (own != .unset) own else if (node.parent == core_mod.no_parent) .base else layers[node.parent];
        if (Arranged.isOverlayRoot(node.props) and node.props.input.scope == .modal) {
            if (modal == null or @intFromEnum(layers[i]) >= @intFromEnum(layers[modal.?])) modal = @intCast(i);
        }
    }

    // 字号和控件高度（先序：父节点总在前面）：都跟着 text.size 走，没写就继承父节点（控件高度按档位取，不只是字号的倍数）
    const font_px = try a.alloc(f32, n + 1);
    const control_px = try a.alloc(f32, n + 1);
    const nowrap = try a.alloc(bool, n + 1);
    const rem_px = try a.alloc(f32, n + 1);
    const text_style = try a.alloc(TextStyle, n + 1);
    font_px[root] = metrics.font_size.get(.md) * metrics.scale;
    text_style[root] = .{ .size = font_px[root], .line_height = metrics.line_height.get(.unset) };
    control_px[root] = metrics.control(.md) * metrics.scale;
    nowrap[root] = false;
    rem_px[root] = metrics.font_size.get(metrics.rem) * metrics.scale;
    core.media = .{ .width_rem = viewport.width / rem_px[root], .height_rem = viewport.height / rem_px[root], .size_rem = metrics.size_rem };
    for (nodes, 0..) |node, i| {
        const size = node.props.text.size;
        const p = parentOf(node, root);
        nowrap[i] = if (node.props.text.wrap != .unset) node.props.text.wrap == .off else nowrap[p];
        rem_px[i] = if (node.props.text.rem != .unset) metrics.font_size.get(node.props.text.rem) * metrics.scale else rem_px[p];
        font_px[i] = if (node.props.raw.font_px) |f| f * metrics.scale else if (node.props.raw.font_scale) |s| font_px[p] * s else switch (size) {
            .unset => font_px[p],
            .code => font_px[p] * metrics.code_scale,
            else => metrics.font_size.get(size) * metrics.scale,
        };
        control_px[i] = switch (size) {
            .unset, .code => control_px[p],
            else => metrics.control(size) * metrics.scale,
        };
        // 字重、行高、字体：没写就继承父节点（按钮的文字叶子拿到按钮根上写的 medium）
        const tx = node.props.text;
        const ps = text_style[p];
        text_style[i] = .{
            .size = font_px[i],
            .weight = if (tx.weight != .unset) tx.weight else ps.weight,
            .line_height = if (tx.line_height != .unset) metrics.line_height.get(tx.line_height) else ps.line_height,
            .family = if (tx.family != .unset) tx.family else ps.family,
        };
    }

    // 跨帧复用：子树散列和上一帧同一个 id 的一样，就接着用它的缓存和布局。
    // 倒序算（子节点总在父节点后面），看不见的根在下标 n、它的孩子在前面，所以最后算
    const hashes = try a.alloc(u64, n + 1);
    // 排版用到的取值表（换主题、换 DPI 会变）作种子：变了就全部重排
    const seed = blk: {
        var h: std.hash.Wyhash = .init(0);
        h.update(std.mem.asBytes(&metrics.scale));
        h.update(std.mem.asBytes(&metrics.font_size));
        h.update(std.mem.asBytes(&metrics.space_em));
        h.update(std.mem.asBytes(&metrics.border_px));
        h.update(std.mem.asBytes(&metrics.size_em));
        h.update(std.mem.asBytes(&metrics.size_rem));
        h.update(std.mem.asBytes(&metrics.control_em));
        h.update(std.mem.asBytes(&metrics.min_target));
        h.update(std.mem.asBytes(&metrics.line_height));
        h.update(std.mem.asBytes(&metrics.code_scale));
        break :blk h.final();
    };
    var i_rev: usize = n + 1;
    while (i_rev > 0) {
        i_rev -= 1;
        const i: u32 = if (i_rev == 0) root else @intCast(i_rev - 1);
        var h: std.hash.Wyhash = .init(seed);
        if (i == root) {
            h.update(std.mem.asBytes(&viewport.width));
            h.update(std.mem.asBytes(&viewport.height));
        } else {
            const d = nodes[i].props;
            h.update(std.mem.asBytes(&d.layout));
            h.update(std.mem.asBytes(&d.text));
            h.update(std.mem.asBytes(&d.look.border.width));
            h.update(std.mem.asBytes(&d.look.border.width_bottom));
            h.update(std.mem.asBytes(&d.look.border.sides));
            h.update(std.mem.asBytes(&rawBits(d.raw.width_px)));
            h.update(std.mem.asBytes(&rawBits(d.raw.height_px)));
            h.update(std.mem.asBytes(&rawBits(d.raw.gap_px)));
            h.update(std.mem.asBytes(&rawBits(d.raw.min_height_px)));
            h.update(std.mem.asBytes(&rawBits(d.raw.min_width_em)));
            if (d.raw.padding_px) |p| h.update(std.mem.asBytes(&p));
            h.update(std.mem.asBytes(&font_px[i]));
            h.update(std.mem.asBytes(&control_px[i]));
            h.update(std.mem.asBytes(&rem_px[i]));
            h.update(std.mem.asBytes(&nowrap[i]));
            h.update(std.mem.asBytes(&text_style[i]));
            if (child_start[i + 1] == child_start[i]) h.update(nodes[i].text);
        }
        for (children[child_start[i]..child_start[i + 1]]) |c| h.update(std.mem.asBytes(&hashes[c]));
        hashes[i] = h.final();
    }

    // 相连的容器：文档流里的孩子（不算绝对定位、浮层）按前后有没有兄弟记下位置（同 vue-tsx-pro utils/style/attached）
    const attach = try a.alloc(Arranged.Attach, n);
    @memset(attach, .{});
    for (nodes, 0..) |node, p| if (node.props.layout.attached == .on) {
        const vertical = node.props.layout.direction == .column;
        var prev: ?u32 = null;
        for (children[child_start[p]..child_start[p + 1]]) |c| {
            if (nodes[c].props.layout.position == .absolute or Arranged.isOverlayRoot(nodes[c].props)) continue;
            attach[c].vertical = vertical;
            if (prev) |q| {
                attach[q].end = true;
                attach[c].start = true;
            }
            prev = c;
        }
    };

    const final = try a.alloc(lt.Layout, n + 1);
    if (hashes[root] == core.last_tree_hash and core.last_final.items.len == n + 1) {
        // 整棵树和上一帧一样（界面稳定时的常见情况）：直接用上一帧的最终布局，不换算样式、不排版、不取整
        @memcpy(final, core.last_final.items);
    } else {
        const styles = try a.alloc(lt.Style, n + 1);
        for (nodes, 0..) |node, i| {
            styles[i] = try styleOf(a, node.props, .{ .font = font_px[i], .control = control_px[i], .rem = rem_px[i] }, metrics);
            // 浮层的根：绝对定位（按内容定尺寸、不占文档流），位置排完再靠父节点放
            if (Arranged.isOverlayRoot(node.props)) {
                styles[i].position = .absolute;
                styles[i].inset = .splat(.auto);
            }
            // 相连：不是第一个的往回叠自己的一个边框宽（两条边框叠成一条，不显得加粗）
            if (attach[i].start) {
                const bw: lt.LengthPercentageAuto = .{ .length = -metrics.border_px.get(node.props.look.border.width) * metrics.scale };
                if (attach[i].vertical) styles[i].margin.top = bw else styles[i].margin.left = bw;
            }
        }
        styles[root] = .{ .flex_direction = .column, .size = .{ .width = .{ .length = viewport.width }, .height = .{ .length = viewport.height } } };
        const caches = try a.alloc(layout.Cache, n + 1);
        @memset(caches, .{});
        const unrounded = try a.alloc(lt.Layout, n + 1);
        @memset(unrounded, .{});
        @memset(final, .{});
        const prev = &core.layout_memo[core.layout_memo_current];
        for (0..n + 1) |i| {
            if (prev.get(memoKey(nodes, i, root))) |m| if (m.hash == hashes[i]) {
                caches[i] = m.cache;
                unrounded[i] = m.unrounded;
            };
        }
        var tr: Tree = .{ .core = core, .metrics = metrics, .text = text, .arena = a, .child_start = child_start, .children = children, .styles = styles, .text_style = text_style, .nowrap = nowrap, .caches = caches, .unrounded = unrounded, .final = final };
        try layout.computeRootLayout(&tr, root, .{ .width = .{ .definite = viewport.width }, .height = .{ .definite = viewport.height } });
        layout.roundLayout(&tr, root);

        // 留给下一帧：另一张表清空后填这一帧的（这一帧没出现的节点自然没了），再互换
        const next_index = core.layout_memo_current +% 1;
        const next = &core.layout_memo[next_index];
        next.clearRetainingCapacity();
        try next.ensureTotalCapacity(core.gpa, n + 1);
        for (0..n + 1) |i| next.putAssumeCapacity(memoKey(nodes, i, root), .{ .hash = hashes[i], .cache = caches[i], .unrounded = unrounded[i] });
        core.layout_memo_current = next_index;
        core.last_tree_hash = hashes[root];
        try core.last_final.resize(core.gpa, n + 1);
        @memcpy(core.last_final.items, final);
    }

    // 相对父节点的位置累加成屏幕坐标（先序）；滚动容器的子树按偏移平移，偏移先按滚动范围夹紧
    const boxes = try a.alloc(Box, n);
    const clips = try a.alloc(Box, n);
    const offsets = try a.alloc([2]f32, n);
    const view: Box = .{ .x = 0, .y = 0, .w = viewport.width, .h = viewport.height };
    for (nodes, 0..) |node, i| {
        const l = final[i];
        const p = parentOf(node, root);
        if (Arranged.isOverlayRoot(node.props)) {
            // 浮层的根：靠逻辑上的父节点（没有就是视口）放，可见范围是整个视口（不被下层祖先裁掉）
            const anchor = if (p == root) view else boxes[p];
            const pos = place(node.props.layout.placement, anchor, l.size.width, l.size.height, view, 4 * metrics.scale);
            boxes[i] = .{ .x = pos[0], .y = pos[1], .w = l.size.width, .h = l.size.height };
            clips[i] = view;
        } else {
            const px: f32, const py: f32 = if (p == root) .{ 0, 0 } else .{ boxes[p].x - offsets[p][0], boxes[p].y - offsets[p][1] };
            boxes[i] = .{ .x = px + l.location.x, .y = py + l.location.y, .w = l.size.width, .h = l.size.height };
            // 能看见的范围：父节点裁剪子树时是它的内边距盒和它自己的可见范围的交集
            clips[i] = if (p == root) view else if (Arranged.clipsChildren(nodes[p].props)) intersect(clips[p], paddingBox(boxes[p], final[p])) else clips[p];
        }
        offsets[i] = .{ 0, 0 };
        const axes = Arranged.scrollAxes(node.props);
        if (axes[0] or axes[1]) {
            const gop = core.scroll_offsets.getOrPut(core.gpa, node.id) catch continue;
            if (!gop.found_existing) gop.value_ptr.* = .{};
            const max: [2]f32 = .{ if (axes[0]) l.scrollWidth() else 0, if (axes[1]) l.scrollHeight() else 0 };
            for (0..2) |k| gop.value_ptr.offset[k] = std.math.clamp(gop.value_ptr.offset[k], 0, max[k]);
            gop.value_ptr.max = max;
            gop.value_ptr.seen = core.frame_index;
            offsets[i] = gop.value_ptr.offset;
        }
    }
    // 按 id 记下这一帧的矩形（下一帧的组件拿来算位置：本页目录的当前节、滚到某个标题）
    core.last_rects.clearRetainingCapacity();
    try core.last_rects.ensureTotalCapacity(core.gpa, @intCast(n));
    for (nodes, boxes) |node, b| {
        if (node.id != 0) core.last_rects.putAssumeCapacity(node.id, .{ b.x, b.y, b.w, b.h });
    }
    // 这一帧没出现的滚动容器不再记它的偏移
    var stale: std.ArrayList(u64) = .empty;
    var it = core.scroll_offsets.iterator();
    while (it.next()) |e| if (e.value_ptr.seen != core.frame_index) try stale.append(a, e.key_ptr.*);
    for (stale.items) |id| _ = core.scroll_offsets.remove(id);
    const text_leaf = try a.alloc(bool, n);
    for (text_leaf, 0..) |*b, i| b.* = child_start[i + 1] == child_start[i];
    return .{ .boxes = boxes, .font_px = font_px[0..n], .text_style = text_style[0..n], .layouts = final[0..n], .clips = clips, .layers = layers, .modal = modal, .text_leaf = text_leaf, .attach = attach, .nowrap = nowrap[0..n], .scrollbar = .of(metrics) };
}

/// 浮层靠锚点放：按 placement 摆在锚点旁边（隔 gap），放不下就翻到对面，再挪进视口里。
/// 简单版（自己定的）：Z9 移植 floating-ui 后换成完整的（中间件、箭头、尺寸限制）
pub fn place(pl: t.Placement, anchor: Box, w: f32, h: f32, view: Box, gap: f32) [2]f32 {
    const below = anchor.y + anchor.h + gap;
    const above = anchor.y - gap - h;
    const right = anchor.x + anchor.w + gap;
    const left = anchor.x - gap - w;
    var x: f32 = anchor.x;
    var y: f32 = below;
    switch (pl) {
        .unset, .bottom_start, .bottom, .bottom_end => {
            y = if (below + h > view.y + view.h and above >= view.y) above else below;
            x = switch (pl) {
                .bottom => anchor.x + (anchor.w - w) / 2,
                .bottom_end => anchor.x + anchor.w - w,
                else => anchor.x,
            };
        },
        .top_start, .top, .top_end => {
            y = if (above < view.y and below + h <= view.y + view.h) below else above;
            x = switch (pl) {
                .top => anchor.x + (anchor.w - w) / 2,
                .top_end => anchor.x + anchor.w - w,
                else => anchor.x,
            };
        },
        .right_start => {
            x = if (right + w > view.x + view.w and left >= view.x) left else right;
            y = anchor.y;
        },
        .left_start => {
            x = if (left < view.x and right + w <= view.x + view.w) right else left;
            y = anchor.y;
        },
        .center => return .{ view.x + (view.w - w) / 2, view.y + (view.h - h) / 2 },
    }
    // 挪进视口（比视口还大时贴着左 / 上边）
    x = @max(@min(x, view.x + view.w - w), view.x);
    y = @max(@min(y, view.y + view.h - h), view.y);
    return .{ x, y };
}

/// 排版里的父节点：浮层的根挂在看不见的根下面
fn layoutParent(node: core_mod.Node, root: u32) u32 {
    return if (Arranged.isOverlayRoot(node.props)) root else parentOf(node, root);
}

/// 内边距盒（边框盒减边框和滚动条）
pub fn paddingBox(b: Box, l: lt.Layout) Box {
    return .{ .x = b.x + l.border.left, .y = b.y + l.border.top, .w = @max(b.w - l.border.left - l.border.right - l.scrollbar_size.width, 0), .h = @max(b.h - l.border.top - l.border.bottom - l.scrollbar_size.height, 0) };
}

/// 跨帧缓存的键：节点 id；看不见的根用一个固定值
fn memoKey(nodes: []const core_mod.Node, i: usize, root: u32) u64 {
    return if (i == root) std.math.maxInt(u64) else nodes[i].id;
}

fn rawBits(v: ?f32) u32 {
    return if (v) |x| @bitCast(x) else 0xFFFF_FFFF;
}

fn parentOf(node: core_mod.Node, root: u32) u32 {
    return if (node.parent == core_mod.no_parent) root else node.parent;
}

/// 节点的三个尺度（物理像素）：字号（em）、这一档的控件高度、子树的基准字号（rem）
const Em = struct { font: f32, control: f32, rem: f32 };

/// Div（档位）→ 排版样式（物理像素）。边框宽度虽然在 look 里，但占空间，所以也在这里（状态样式改不了它）。
/// 网格的轨道列表分配在帧 arena 里
fn styleOf(a: std.mem.Allocator, d: *const Div, sz: Em, m: *const values.Metrics) layout.Error!lt.Style {
    const L = d.layout;
    const em = sz.font;
    var s: lt.Style = .{};
    // 逃生舱里的像素宽高优先
    s.size = .{
        .width = if (d.raw.width_px) |w| .{ .length = w * m.scale } else dimension(L.width, sz, m),
        .height = if (d.raw.height_px) |h| .{ .length = h * m.scale } else dimension(L.height, sz, m),
    };
    s.min_size = .{ .width = if (d.raw.min_width_em) |e| .{ .length = e * sz.font } else lengthAuto(L.min_width, sz, m), .height = if (d.raw.min_height_px) |h| .{ .length = h * m.scale } else lengthAuto(L.min_height, sz, m) };
    s.max_size = .{ .width = lengthAuto(L.max_width, sz, m), .height = lengthAuto(L.max_height, sz, m) };
    s.aspect_ratio = switch (L.aspect) {
        .unset => null,
        .square => 1,
        .video => 16.0 / 9.0,
        // 自己定的：wide 取 21:9
        .wide => 21.0 / 9.0,
    };
    s.padding = edges(lt.LengthPercentage, L.padding, em, m);
    if (d.raw.padding_px) |p| s.padding = .{ .top = .{ .length = p[0] * m.scale }, .right = .{ .length = p[1] * m.scale }, .bottom = .{ .length = p[2] * m.scale }, .left = .{ .length = p[3] * m.scale } };
    s.margin = edges(lt.LengthPercentageAuto, L.margin, em, m);
    if (L.position == .absolute) {
        s.position = .absolute;
        s.inset = insets(L.inset, em, m);
    }
    const bw = m.border_px.get(d.look.border.width) * m.scale;
    const sides = d.look.border.sides;
    s.border = .{
        .top = .{ .length = if (sides.has(.top)) bw else 0 },
        .right = .{ .length = if (sides.has(.right)) bw else 0 },
        .bottom = .{ .length = if (!sides.has(.bottom)) 0 else if (d.look.border.width_bottom != .unset) m.border_px.get(d.look.border.width_bottom) * m.scale else bw },
        .left = .{ .length = if (sides.has(.left)) bw else 0 },
    };
    // gap 是两个方向的，row_gap 单独改行之间的
    const gap = if (d.raw.gap_px) |g| g * m.scale else m.space_em.get(L.gap) * em;
    s.gap = .{ .width = .{ .length = gap }, .height = .{ .length = if (L.row_gap != .unset) m.space_em.get(L.row_gap) * em else gap } };
    s.flex_direction = if (L.direction == .column) .column else .row;
    if (L.wrap == .on) s.flex_wrap = .wrap;
    s.align_items = alignItems(L.align_items) orelse .normal;
    s.align_self = alignItems(L.align_self);
    s.justify_content = switch (L.justify) {
        .unset, .start, .stretch, .baseline => .flex_start,
        .center => .{ .keyword = .center },
        .end => .{ .keyword = .flex_end },
        .between => .{ .keyword = .space_between },
        .around => .{ .keyword = .space_around },
        .evenly => .{ .keyword = .space_evenly },
    };
    if (L.grow == .on) s.flex_grow = 1;
    if (L.shrink == .off) s.flex_shrink = 0;
    s.overflow = switch (L.overflow) {
        .unset, .visible => .{ .x = .visible, .y = .visible },
        .clip => .{ .x = .clip, .y = .clip },
        .scroll_x => .{ .x = .scroll, .y = .clip },
        .scroll_y => .{ .x = .clip, .y = .scroll },
        .scroll => .{ .x = .scroll, .y = .scroll },
    };
    try gridOf(a, &s, L, sz, m);
    return s;
}

/// 网格的字段（同 vue-tsx-pro Grid / GridItem）：columns 是 repeat(n, minmax(0, 1fr))，
/// min_item 是 repeat(auto-fit, minmax(min(宽, 100%), 1fr))；span 是 span n，full 是 1 / -1
fn gridOf(a: std.mem.Allocator, s: *lt.Style, L: props.Layout, sz: Em, m: *const values.Metrics) layout.Error!void {
    if (L.span == .full) s.grid_column = .{ .start = .{ .line = 1 }, .end = .{ .line = -1 } } else if (L.span.value() > 1) s.grid_column.start = .{ .span = L.span.value() };
    if (L.row_span.value() > 1) s.grid_row.start = .{ .span = L.row_span.value() };
    if (L.columns == .unset and L.min_item == .unset) return;
    s.display = .grid;
    const tracks = try a.alloc(lt.TrackSizing, 1);
    tracks[0] = .{ .min = if (L.min_item != .unset) .{ .length_capped = sizePx(L.min_item, sz, m) } else .{ .length = 0 }, .max = .{ .fr = 1 } };
    const template = try a.alloc(lt.GridTemplateComponent, 1);
    template[0] = .{ .repeat = .{ .count = if (L.min_item != .unset) .auto_fit else .{ .count = L.columns.value() }, .tracks = tracks } };
    s.grid_template_columns = template;
    s.grid_auto_flow = switch (L.flow) {
        .unset, .row => .row,
        .column => .column,
        .row_dense => .row_dense,
        .column_dense => .column_dense,
    };
    s.justify_items = alignItems(L.justify_items) orelse .normal;
    // 网格的 justify（列在容器里的分布）没写时是 normal（拉伸 auto 列），不是弹性盒的靠起点
    if (L.justify == .unset) s.justify_content = .normal;
}

fn sizePx(v: t.Size, sz: Em, m: *const values.Metrics) f32 {
    return switch (v) {
        .control => sz.control,
        .line => m.border_px.get(.xxs) * m.scale,
        else => if (v.isRem()) m.size_rem.get(v) * sz.rem else m.size_em.get(v) * sz.font,
    };
}

fn dimension(v: t.Size, sz: Em, m: *const values.Metrics) lt.Dimension {
    return switch (v) {
        .unset, .auto => .auto,
        .fill => .{ .percent = 1 },
        else => .{ .length = sizePx(v, sz, m) },
    };
}

fn lengthAuto(v: t.Size, sz: Em, m: *const values.Metrics) lt.LengthPercentageAuto {
    return switch (v) {
        .unset, .auto => .auto,
        .fill => .{ .percent = 1 },
        else => .{ .length = sizePx(v, sz, m) },
    };
}

fn edges(comptime T: type, e: props.Edges(t.Space), em: f32, m: *const values.Metrics) lt.Rect(T) {
    return .{
        .top = .{ .length = m.space_em.get(e.get(.top)) * em },
        .right = .{ .length = m.space_em.get(e.get(.right)) * em },
        .bottom = .{ .length = m.space_em.get(e.get(.bottom)) * em },
        .left = .{ .length = m.space_em.get(e.get(.left)) * em },
    };
}

/// 绝对定位的偏移：没写的边是 auto
fn insets(e: props.Edges(t.Space), em: f32, m: *const values.Metrics) lt.Rect(lt.LengthPercentageAuto) {
    const one = struct {
        fn f(v: t.Space, emv: f32, mm: *const values.Metrics) lt.LengthPercentageAuto {
            return if (v == .unset) .auto else .{ .length = mm.space_em.get(v) * emv };
        }
    }.f;
    return .{ .top = one(e.get(.top), em, m), .right = one(e.get(.right), em, m), .bottom = one(e.get(.bottom), em, m), .left = one(e.get(.left), em, m) };
}

fn alignItems(a: t.Align) ?lt.AlignItems {
    return switch (a) {
        .unset => null,
        .start => lt.AlignItems.flex_start,
        .center => lt.AlignItems.center,
        .end => lt.AlignItems.flex_end,
        .baseline => lt.AlignItems.baseline,
        // between / around / evenly 对交叉轴对齐没有意义，当 stretch
        .stretch, .between, .around, .evenly => lt.AlignItems.stretch,
    };
}

// ─── 测试 ───

const recipe_mod = @import("style/recipe.zig");
const meta = @import("style/meta.zig");

/// 测试用的最小组件：竖排的卡片，里面一个标题和一个按钮大小的盒子
const TestCard = struct {
    pub const Part = enum {
        root,
        title,
        action,
        pub const component = "test_card";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .root = .{ .layout = .{ .direction = .column, .padding = .{ .all = .md }, .gap = .sm, .align_items = .start }, .look = .{ .border = .{ .width = .xxs } } },
        .title = .{ .text = .{ .size = .lg } },
        .action = .{ .layout = .{ .height = .control, .padding = .{ .x = .lg } } },
    } };
};

const FixedText = @import("headless.zig").FixedText;

/// 数量了多少次文字
const CountingText = struct {
    var calls: usize = 0;
    /// 量“OK”（按钮文字）的次数
    var ok_calls: usize = 0;
    fn measure(ctx: *anyopaque, text: []const u8, style: TextStyle, mw: ?f32) lt.Size(f32) {
        calls += 1;
        if (std.mem.eql(u8, text, "OK")) ok_calls += 1;
        return FixedText.measure(ctx, text, style, mw);
    }
    pub const backend: TextBackend = .{ .ctx = &FixedText.dummy, .measure_fn = measure, .draw_fn = FixedText.draw };
};

fn buildCard(c: *Core, title: []const u8) void {
    c.beginFrame(.{});
    const props_: TestCard.Props = .{};
    const el = c.open(TestCard, "card", &props_, c.recipeParts(@TypeOf(TestCard.recipe), &TestCard.recipe, .{}));
    el.leaf(.title, title);
    el.leaf(.action, "OK");
    el.close();
    c.endFrame();
}

test "跨帧复用排版：没变的树不再量文字；改一个叶子只重量它，结果跟着变" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    const m: values.Metrics = .{};
    const vp: lt.Size(f32) = .{ .width = 800, .height = 600 };
    const tst = std.testing;
    buildCard(&c, "Title");
    CountingText.calls = 0;
    const r1 = try arrange(&c, vp, &m, CountingText.backend);
    try tst.expect(CountingText.calls > 0);
    // 排版结果在帧 arena 里，下一帧开始就失效：先复制出来
    const b1 = r1.boxes[1];
    const b2 = r1.boxes[2];

    buildCard(&c, "Title");
    CountingText.calls = 0;
    const r2 = try arrange(&c, vp, &m, CountingText.backend);
    try tst.expectEqual(@as(usize, 0), CountingText.calls);
    try tst.expectEqual(b2, r2.boxes[2]);
    try tst.expectEqual(b1, r2.boxes[1]);

    buildCard(&c, "Longer title");
    CountingText.calls = 0;
    CountingText.ok_calls = 0;
    const r3 = try arrange(&c, vp, &m, CountingText.backend);
    // 标题重量了；按钮的文字没变，走缓存
    try tst.expect(CountingText.calls > 0);
    try tst.expectEqual(@as(usize, 0), CountingText.ok_calls);
    try tst.expectEqual(@as(f32, 12 * 16 * 0.5), r3.boxes[1].w);
    try tst.expectEqual(b2.w, r3.boxes[2].w);
    // 改回去也一样：只重量标题，结果和第一帧一致
    buildCard(&c, "Title");
    CountingText.ok_calls = 0;
    const r4 = try arrange(&c, vp, &m, CountingText.backend);
    try tst.expectEqual(@as(usize, 0), CountingText.ok_calls);
    try tst.expectEqual(b1, r4.boxes[1]);
    try tst.expectEqual(b2, r4.boxes[2]);
    // 换主题改了 token 取值（按钮的左右内边距 lg）：整棵树没变也要重排
    var m2 = m;
    m2.space_em.set(.lg, 2);
    buildCard(&c, "Title");
    const r5 = try arrange(&c, vp, &m2, CountingText.backend);
    try tst.expect(r5.boxes[2].w > b2.w);
}

test "排版桥接：档位按 em 换算、字号继承、控件高度取整、有子节点的文字不量" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    c.beginFrame(.{});
    const props_: TestCard.Props = .{};
    const el = c.open(TestCard, "卡片标识不显示", &props_, c.recipeParts(@TypeOf(TestCard.recipe), &TestCard.recipe, .{}));
    el.leaf(.title, "Title");
    el.leaf(.action, "OK");
    el.close();
    c.endFrame();
    const m: values.Metrics = .{ .scale = 2 };
    const r = try arrange(&c, .{ .width = 800, .height = 600 }, &m, FixedText.backend);
    const tst = std.testing;
    // 字号：根继承 md 14 × 2 = 28；标题 lg 16 × 2 = 32
    try tst.expectEqual(@as(f32, 28), r.font_px[0]);
    try tst.expectEqual(@as(f32, 32), r.font_px[1]);
    // 内边距 md = 0.75em = 21，边框 1 × 2 = 2：标题在 (23, 23)，尺寸 5 字 × 16 = 80 宽、高 40
    try tst.expectEqual(Box{ .x = 23, .y = 23, .w = 80, .h = 40 }, r.boxes[1]);
    // 按钮：高度 control(14) = 32 × 2 = 64；宽 = 文字 2 × 14 + 左右内边距 lg 1em × 2 = 28 + 56 = 84；在标题下方间距 sm 0.5em = 14
    try tst.expectEqual(Box{ .x = 23, .y = 23 + 40 + 14, .w = 84, .h = 64 }, r.boxes[2]);
    // 根：横向拉满视口（看不见的根是竖排 + stretch），高 = 内容 + 内边距 + 边框
    try tst.expectEqual(@as(f32, 800), r.boxes[0].w);
    try tst.expectEqual(@as(f32, 23 + 40 + 14 + 64 + 23), r.boxes[0].h);
}
