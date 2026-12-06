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
const node_tree = @import("../node_tree.zig");
const layout = @import("../layout/root.zig");
const values = @import("../style/values.zig");
const props = @import("../style/props.zig");
const t = @import("../style/tokens.zig");
const Core = node_tree.Core;
const Div = props.Div;
const lt = layout.types;
const gfx2d = @import("../gfx2d/root.zig");
const inline_flow = @import("../inline_flow.zig");
const floating = @import("../floating.zig");

/// 一段文字按什么样式量和画（沿树继承过的，同 CSS 的 font-size / font-weight / line-height / font-family 继承）
pub const TextStyle = struct {
    /// 字号（物理像素）
    size: f32,
    weight: t.Weight = .unset,
    /// 行高：字号的倍数
    line_height: f32 = 1.25,
    family: t.Family = .unset,
    italic: bool = false,
    tabular: bool = false,
    /// 字距：字号的倍数，加在每个簇的前进上（同 CSS letter-spacing）
    letter_spacing: f32 = 0,
    wrap_style: t.WrapStyle = .unset,
    /// 最多几行，超出的在最后一行末尾省略（0 不限）
    max_lines: u16 = 0,
    alignment: t.TextAlign = .start,
    /// 绘制独立文字节点时的内容宽。行内片段的位置已由排版器算好，此时保留 null。
    alignment_width: ?f32 = null,

    pub fn lineOffset(style: TextStyle, advance: f32) f32 {
        const width = style.alignment_width orelse return 0;
        return switch (style.alignment) {
            .center => (width - advance) * 0.5,
            .end => width - advance,
            else => 0,
        };
    }
};

/// 一种文字样式的行内度量（物理像素）：基线以上、以下的高（首选字体的上伸、下伸）。
/// 行框里文字的基线 = 行框顶 + (行高 - (上伸 + 下伸)) / 2 + 上伸（CSS 的半行距）
pub const LineMetrics = struct { ascent: f32, descent: f32 };

/// 文字的量和画（使用方实现；整形做好之前可以用字形前进宽度的简单实现）。坐标都是物理像素。
/// measure：给定最大宽度返回文字块尺寸（null 不换行；0 是每个换行机会都换）；
/// width：一段文字不换行的精确宽度（不取整；行内排版逐段累加）；metrics：这种样式的上伸、下伸；
/// draw：在内容盒里画（左上对齐，按内容盒宽换行；只画一行时给足宽度）；
/// advances（可选）：整段整形后每个簇的前进，写在簇的第一个字节上（其余字节是 0），含字距和连字；行内排版和光标定位用。
/// 没给的后端退回逐码点量宽
pub const TextBackend = struct {
    ctx: *anyopaque,
    measure_fn: *const fn (ctx: *anyopaque, text: []const u8, style: TextStyle, max_width: ?f32) lt.Size(f32),
    width_fn: *const fn (ctx: *anyopaque, text: []const u8, style: TextStyle) f32,
    metrics_fn: *const fn (ctx: *anyopaque, style: TextStyle) LineMetrics,
    draw_fn: *const fn (ctx: *anyopaque, canvas: *gfx2d.Canvas, text: []const u8, content: Box, style: TextStyle, color: gfx2d.Color) void,
    advances_fn: ?*const fn (ctx: *anyopaque, text: []const u8, style: TextStyle, out: []f32) void = null,

    /// 每个字节位置的前进（out.len == text.len）
    pub fn advances(m: TextBackend, text: []const u8, style: TextStyle, out: []f32) void {
        std.debug.assert(out.len == text.len);
        if (m.advances_fn) |f| return f(m.ctx, text, style, out);
        @memset(out, 0);
        var it: std.unicode.Utf8Iterator = .{ .bytes = text, .i = 0 };
        while (true) {
            const at = it.i;
            _ = it.nextCodepoint() orelse break;
            out[at] = m.width(text[at..it.i], style);
        }
    }

    pub fn measure(m: TextBackend, text: []const u8, style: TextStyle, max_width: ?f32) lt.Size(f32) {
        return m.measure_fn(m.ctx, text, style, max_width);
    }
    pub fn width(m: TextBackend, text: []const u8, style: TextStyle) f32 {
        return m.width_fn(m.ctx, text, style);
    }
    pub fn metrics(m: TextBackend, style: TextStyle) LineMetrics {
        return m.metrics_fn(m.ctx, style);
    }
    /// 行框里第一行文字的基线离行框顶多远
    pub fn baseline(m: TextBackend, style: TextStyle) f32 {
        const lm = m.metrics(style);
        return (style.size * style.line_height - (lm.ascent + lm.descent)) / 2 + lm.ascent;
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
    /// 有原地抬高的节点时，按兄弟间的绘制顺序遍历；排版、Tab 和读屏仍用文档顺序。
    paint_order: ?[]const u32 = null,
    /// 最上面的模态浮层（input.scope = modal 的浮层根）：它外面的节点不参与命中
    modal: ?u32 = null,
    /// 节点在排版里没有子节点（只有浮层孩子的也算）：这样的节点按自己的文字量尺寸、画文字
    text_leaf: []bool,
    /// 在相连的容器（layout.attached）里的位置：绘制时去掉相邻一侧的圆角
    attach: []Attach,
    /// 文字不折行（text.wrap = off，沿树继承，同 CSS 的 white-space: nowrap）
    nowrap: []bool,
    /// 浮层滚动条的尺寸（交互拿上一帧的排版算滚动条在哪）
    scrollbar: @import("../scrollbar.zig").Sizes = .{},
    /// 行内段落里文字孩子排出的各块（屏幕坐标）：run_range[i] 是节点 i 的块在 runs 里的范围（不是这种孩子的为空）
    runs: []const Run = &.{},
    run_range: []const [2]u32 = &.{},
    /// 带箭头的浮层（layout.arrow）：箭头在哪一边、沿边离浮层起点多远、边长（物理像素）
    arrows: []const Arrow = &.{},
    /// 每个节点累计的子树缩放（raw.zoom，没有是 1）：盒子、布局、字号已经乘过，画的时候按逻辑像素换算的也要乘
    zoom: []const f32 = &.{},

    /// 节点 i 的缩放（没排版过时是 1）
    pub fn zoomOf(r: *const Arranged, i: usize) f32 {
        return if (i < r.zoom.len) r.zoom[i] else 1;
    }

    /// side 是浮层在锚点的哪一侧（箭头画在对着锚点的那条边上）；offset 是箭头方块的起点（上下弹出时是横向、左右时是纵向）
    pub const Arrow = struct { index: u32, side: floating.Side, offset: f32, size: f32 };

    /// 行内段落里一个文字孩子在一行里的那一块：x、宽含装饰的内边距（first / last 时）；top 是这块文字行框的顶
    pub const Run = struct { x: f32, w: f32, top: f32, baseline: f32, start: u32, end: u32, first: bool, last: bool, ellipsis: bool = false };

    /// 节点 i 排出的文字块（不在行内段落里的文字没有）
    pub fn runsOf(r: *const Arranged, i: usize) []const Run {
        if (r.run_range.len == 0) return &.{};
        const rg = r.run_range[i];
        return r.runs[rg[0]..rg[1]];
    }

    /// start：前面还有兄弟（去掉起始一侧的圆角、往回叠一个边框）；end：后面还有兄弟；vertical：容器是竖排
    pub const Attach = packed struct(u8) { start: bool = false, end: bool = false, vertical: bool = false, _pad: u5 = 0 };

    pub fn paintIndex(r: *const Arranged, ordinal: usize) u32 {
        return if (r.paint_order) |order| order[ordinal] else @intCast(ordinal);
    }

    /// 命中测试的次序：高层在前，同层内从最后画的子树往前找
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
                    const index = h.r.paintIndex(h.i);
                    if (@max(@backingInt(h.r.layers[index]), 1) == h.layer) return index;
                }
                h.layer -= 1;
                h.i = h.r.boxes.len;
            }
            return null;
        }
    };

    /// 模态浮层开着时这个节点能不能参与命中：在模态浮层里，或者在更高的层（对话框上的提示）
    pub fn reachable(r: *const Arranged, nodes: []const node_tree.Node, i: u32) bool {
        const m = r.modal orelse return true;
        if (@backingInt(r.layers[i]) > @backingInt(r.layers[m])) return true;
        var j = i;
        while (true) {
            if (j == m) return true;
            if (nodes[j].parent == node_tree.no_parent) return false;
            j = nodes[j].parent;
        }
    }

    /// 节点自己是不是浮层的根（脱离父节点的文档流）
    pub fn isOverlayRoot(d: *const Div) bool {
        return node_tree.isOverlayRootDiv(d);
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
    /// 行内段落（layout.inline_flow）：有孩子也当叶子量，孩子由段落自己排（见 measureInline）
    pub fn measuresChildren(tr: *Tree, n: u32) bool {
        return n < tr.core.nodes.items.len and tr.core.nodes.items[n].props.layout.inline_flow == .on;
    }
    pub fn measureLeaf(tr: *Tree, n: u32, inputs: lt.LayoutInput) lt.LayoutOutput {
        // 空帧只有代表视口的排版根；它有尺寸，但没有对应的界面节点和文字样式。
        if (n == tr.core.nodes.items.len) return .fromOuterSize(lt.unwrapOrSize(lt.resolveSize(tr.styles[n].size, inputs.parent_size), lt.zero_size));
        if (tr.measuresChildren(n)) return tr.measureInline(n, inputs) catch @panic("OOM");
        const node = tr.core.nodes.items[n];
        const truncate = node.edit == null and node.props.text.truncate == .on;
        const label = if (truncate) inline_flow.singleLine(tr.arena, node.text) catch @panic("OOM") else node.text;
        var out = layout.computeLeaf(inputs, &tr.styles[n], TextLeaf{ .tree = tr, .text = label, .style = tr.text_style[n], .nowrap = tr.nowrap[n] or truncate, .editable = node.edit != null });
        // 文字叶子的第一条基线：内边距 + 边框 + 首行的半行距 + 上伸（弹性盒按基线对齐、行内段落放盒子都用它）
        if (node.text.len > 0 and tr.childCount(n) == 0) {
            const inset = tr.contentInset(n, inputs.parent_size.width);
            out.baselines.first = inset.top + tr.text.baseline(tr.text_style[n]);
        }
        return out;
    }

    /// 内边距 + 边框（物理像素）
    fn contentInset(tr: *Tree, n: u32, parent_width: ?f32) lt.Rect(f32) {
        const st = &tr.styles[n];
        return lt.resolveRectOrZero(st.padding, parent_width).add(lt.resolveRectOrZero(st.border, parent_width));
    }

    /// 段落的孩子 → 行内条目：只有文字的叶子是文字片段（有底色、内边距的是带装饰的片段，如行内代码），
    /// 别的孩子是盒子（先按最大内容量出尺寸和基线，外边距算在盒子里）。display: none 的孩子置零、不进条目
    fn inlineItems(tr: *Tree, n: u32, parent_width: ?f32) !InlineItems {
        const kids = tr.children[tr.child_start[n]..tr.child_start[n + 1]];
        const items = try tr.arena.alloc(inline_flow.Item, kids.len);
        const owner = try tr.arena.alloc(u32, kids.len);
        var count: usize = 0;
        for (kids) |c| {
            const st = &tr.styles[c];
            if (st.display == .none) {
                _ = try layout.computeHiddenLayout(tr, c);
                continue;
            }
            const node = tr.core.nodes.items[c];
            if (inlineText(&node, tr.childCount(c) == 0)) {
                const inset = tr.contentInset(c, parent_width);
                items[count] = .{ .text = .{ .text = node.text, .style = tr.text_style[c], .editable = node.edit != null, .pad_start = inset.left, .pad_end = inset.right, .shift = shiftOf(node.props, tr.text_style[c]) } };
            } else {
                const out = try layout.computeCachedLayout(tr, c, .{ .known_dimensions = lt.none_size, .parent_size = .{ .width = parent_width, .height = null }, .available_space = lt.max_content_size, .sizing_mode = .inherent_size, .axis = .both, .run_mode = .perform_layout });
                const m = lt.resolveRectOrZero(st.margin, parent_width);
                items[count] = .{ .box = .{ .w = out.size.width + m.left + m.right, .h = out.size.height + m.top + m.bottom, .baseline = if (out.baselines.first) |b| b + m.top else null } };
            }
            owner[count] = c;
            count += 1;
        }
        return .{ .items = items[0..count], .owner = owner[0..count] };
    }

    /// 行内段落：按孩子排出的行量尺寸；正式排版时给每个孩子设好位置（盒子孩子还要按量出的尺寸排它自己的子树）
    fn measureInline(tr: *Tree, n: u32, inputs: lt.LayoutInput) !lt.LayoutOutput {
        const inset = tr.contentInset(n, inputs.parent_size.width);
        // 孩子的百分比按段落的内容盒宽解析（宽度确定时）
        const content_width: ?f32 = if (inputs.known_dimensions.width) |w| w - inset.left - inset.right else null;
        const ii = try tr.inlineItems(n, content_width);
        const m: InlineMeasure = .{ .tree = tr, .items = ii.items, .strut = tr.text_style[n], .text_align = tr.text_style[n].alignment };
        var out = layout.computeLeaf(inputs, &tr.styles[n], m);
        const width = out.size.width - inset.left - inset.right;
        var pieces: std.ArrayList(inline_flow.Piece) = .empty;
        const perform = inputs.run_mode == .perform_layout;
        const r = try inline_flow.flow(tr.arena, tr.text, ii.items, m.strut, width, m.text_align, if (perform) &pieces else null);
        if (r.first_baseline) |b| out.baselines.first = inset.top + b;
        if (!perform) return out;

        // 文字孩子的布局是它各块的外包围（命中、读屏用；画的时候按块画），盒子孩子按块的位置排
        const Bounds = struct { x0: f32 = std.math.inf(f32), y0: f32 = std.math.inf(f32), x1: f32 = -std.math.inf(f32), y1: f32 = -std.math.inf(f32) };
        const bounds = try tr.arena.alloc(Bounds, ii.items.len);
        @memset(bounds, .{});
        // 多行截断掉的行里的盒子孩子不显示
        const placed = try tr.arena.alloc(bool, ii.items.len);
        @memset(placed, false);
        for (pieces.items) |p| placed[p.item] = true;
        for (ii.items, ii.owner, placed) |it, c, on| if (it == .box and !on) {
            _ = try layout.computeHiddenLayout(tr, c);
        };
        for (pieces.items) |p| switch (ii.items[p.item]) {
            .text => |tx| {
                const b = &bounds[p.item];
                b.x0 = @min(b.x0, p.x);
                b.x1 = @max(b.x1, p.x + p.w);
                b.y0 = @min(b.y0, p.top);
                b.y1 = @max(b.y1, p.top + tx.style.size * tx.style.line_height);
            },
            .box => |bx| {
                const c = ii.owner[p.item];
                const st = &tr.styles[c];
                const mg = lt.resolveRectOrZero(st.margin, width);
                const size: lt.Size(f32) = .{ .width = bx.w - mg.left - mg.right, .height = bx.h - mg.top - mg.bottom };
                const co = try layout.computeCachedLayout(tr, c, .{ .known_dimensions = .{ .width = size.width, .height = size.height }, .parent_size = .{ .width = width, .height = null }, .available_space = .{ .width = .{ .definite = size.width }, .height = .{ .definite = size.height } }, .sizing_mode = .inherent_size, .axis = .both, .run_mode = .perform_layout });
                tr.setUnroundedLayout(c, .{
                    .order = p.item,
                    .location = .{ .x = inset.left + p.x + mg.left, .y = inset.top + p.top + mg.top },
                    .size = size,
                    .scrollable_overflow = co.scrollable_overflow,
                    .scrollbar_size = .{ .width = if (st.overflow.y == .scroll) st.scrollbar_width else 0, .height = if (st.overflow.x == .scroll) st.scrollbar_width else 0 },
                    .padding = lt.resolveRectOrZero(st.padding, width),
                    .border = lt.resolveRectOrZero(st.border, width),
                    .margin = mg,
                    .first_baseline = if (bx.baseline) |b| b - mg.top else null,
                });
            },
        };
        for (ii.items, ii.owner, bounds, 0..) |it, c, b, k| if (it == .text) {
            const has = b.x1 >= b.x0;
            const pad = tr.contentInset(c, width);
            tr.setUnroundedLayout(c, .{
                .order = @intCast(k),
                .location = if (has) .{ .x = inset.left + b.x0, .y = inset.top + b.y0 } else .{ .x = inset.left, .y = inset.top },
                .size = if (has) .{ .width = b.x1 - b.x0, .height = b.y1 - b.y0 } else lt.zero_size,
                // 装饰片段的左右内边距记在这里（画之前重排段落时要用）
                .padding = .{ .left = pad.left, .right = pad.right, .top = 0, .bottom = 0 },
            });
        };
        return out;
    }
};

const InlineItems = struct { items: []inline_flow.Item, owner: []u32 };

/// 段落的内容尺寸：按可用宽度（最小内容是 0、最大内容不折行）排一遍
const InlineMeasure = struct {
    tree: *Tree,
    items: []const inline_flow.Item,
    strut: TextStyle,
    text_align: t.TextAlign,

    pub fn measure(m: InlineMeasure, known: lt.Size(?f32), available: lt.Size(lt.AvailableSpace)) lt.Size(f32) {
        // computeLeaf 的 available 已经扣除了内边距和边框，known 仍是外框尺寸。
        const max_width: ?f32 = switch (available.width) {
            .definite => |w| w,
            .min_content => 0,
            .max_content => null,
        };
        const r = inline_flow.flow(m.tree.arena, m.tree.text, m.items, m.strut, max_width, m.text_align, null) catch @panic("OOM");
        return .{ .width = known.width orelse r.width, .height = known.height orelse r.height };
    }
};

const TextLeaf = struct {
    tree: *Tree,
    text: []const u8,
    style: TextStyle,
    nowrap: bool,
    /// 可编辑的文字（输入区）：空的也占一行高
    editable: bool = false,

    pub fn measure(m: TextLeaf, known: lt.Size(?f32), available: lt.Size(lt.AvailableSpace)) lt.Size(f32) {
        if (m.text.len == 0) {
            // 可编辑的空文字（没有占位文字的输入框）照样占一行高（同 CSS 里空的 input）
            const h: f32 = if (m.editable) m.tree.text.measure(" ", m.style, null).height else 0;
            return .{ .width = known.width orelse 0, .height = known.height orelse h };
        }
        // 不折行：不管给多宽都量一行（最小内容宽度也是整行）
        const given: ?f32 = if (m.nowrap) null else switch (available.width) {
            .definite => |w| w,
            // 最小内容宽度：每个换行机会都换（宽度给 0，量出最长的不可断片段）
            .min_content => 0,
            .max_content => null,
        };
        // 给定宽度时多给半像素：弹性盒分出来的宽度可能比按一行量的宽窄一点点（浮点），不能因此量成两行
        //（画字时也多给 1 像素、行内段落多给半像素，同一个道理）
        const max_width: ?f32 = if (given) |w| (if (w > 0) w + 0.5 else w) else null;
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
    var has_raised = false;
    for (nodes, 0..) |node, i| {
        const own = node.props.layout.layer;
        layers[i] = if (own != .unset) own else if (node.parent == node_tree.no_parent) .base else layers[node.parent];
        // 同层嵌套的浮层也按排版树顺序绘制与命中：子菜单排到父菜单的全部行之后。
        has_raised = has_raised or raisedProps(node.props) or
            (node.parent != node_tree.no_parent and Arranged.isOverlayRoot(node.props) and own == layers[node.parent]);
        // 离场中的模态（raw.leave）已经关了：不再挡住背后（遮罩照样画，跟着淡出）
        if (Arranged.isOverlayRoot(node.props) and node.props.input.scope == .modal and node.props.raw.leave == null) {
            if (modal == null or @backingInt(layers[i]) >= @backingInt(layers[modal.?])) modal = @intCast(i);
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
    core.media = .{ .width_rem = viewport.width / rem_px[root], .height_rem = viewport.height / rem_px[root], .size_rem = metrics.size_rem, .scale = metrics.scale, .viewport_px = .{ viewport.width, viewport.height } };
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
            .italic = if (tx.italic != .unset) tx.italic == .on else ps.italic,
            .tabular = if (tx.tabular != .unset) tx.tabular == .on else ps.tabular,
            .letter_spacing = if (tx.letter_spacing != .unset) tx.letter_spacing.em() else ps.letter_spacing,
            .wrap_style = if (tx.wrap_style != .unset) tx.wrap_style else ps.wrap_style,
            .max_lines = tx.line_clamp orelse 0,
            .alignment = if (tx.@"align" != .unset) tx.@"align" else ps.alignment,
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
    // 属性的散列按指针记住（一帧里指针指的内容不变）：多数节点共用配方缓存里的同一份属性，只算一次
    var memo = try PropsMemo.init(a, n);
    var i_rev: usize = n + 1;
    while (i_rev > 0) {
        i_rev -= 1;
        const i: u32 = if (i_rev == 0) root else @intCast(i_rev - 1);
        var h: u64 = undefined;
        if (i == root) {
            h = std.hash.Wyhash.hash(seed, std.mem.asBytes(&[2]f32{ viewport.width, viewport.height }));
        } else {
            const node = &nodes[i];
            const leaf = child_start[i + 1] == child_start[i];
            const ts = text_style[i];
            // 节点自己的取值装进一个小数组一次算（只放数值，没有填充字节）
            const words = [_]u64{
                memo.get(node.props, seed),
                (@as(u64, @as(u32, @bitCast(font_px[i]))) << 32) | @as(u32, @bitCast(control_px[i])),
                (@as(u64, @as(u32, @bitCast(rem_px[i]))) << 32) | @intFromBool(nowrap[i]),
                (@as(u64, @as(u32, @bitCast(ts.size))) << 32) | @as(u32, @bitCast(ts.line_height)),
                (@as(u64, ts.max_lines) << 32) | (@as(u64, @backingInt(ts.wrap_style)) << 28) | (@as(u64, @intFromBool(ts.tabular)) << 25) | (@as(u64, @intFromBool(ts.italic)) << 24) | (@as(u64, @backingInt(ts.weight)) << 16) | (@as(u64, @backingInt(ts.family)) << 8) | @backingInt(ts.alignment),
                if (leaf) std.hash.Wyhash.hash(0, node.text) else 0,
                // 均衡的网格：列数跟着上一帧的宽度变
                if (balanceOf(core, node.*, 0)) |b| @as(u32, @bitCast(b.width)) else 0,
                // 自己的 id：复用一棵子树时子孙的布局按 id 取回，子孙换了 id（没写 key、按位置算的随滚动变）就不能复用
                node.id,
            };
            h = std.hash.Wyhash.hash(seed, std.mem.sliceAsBytes(&words));
        }
        for (children[child_start[i]..child_start[i + 1]]) |c| h = foldChild(h, hashes[c]);
        hashes[i] = h;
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

    // 整棵树复用上一帧的最终布局是按下标对应的：除了排版树的散列，节点的先序（id 序列）也要一样。
    // 浮层的根挂在看不见的根下，换一个逻辑父节点（右键菜单从这个链接换到那个按钮）时排版树不变、下标却变了
    const tree_key = blk: {
        var ids: std.hash.Wyhash = .init(seed);
        for (nodes) |node| ids.update(std.mem.asBytes(&node.id));
        break :blk foldChild(hashes[root], ids.final());
    };
    const final = try a.alloc(lt.Layout, n + 1);
    if (tree_key == core.last_tree_hash and core.last_final.items.len == n + 1) {
        // 整棵树和上一帧一样（界面稳定时的常见情况）：直接用上一帧的最终布局，不换算样式、不排版、不取整
        @memcpy(final, core.last_final.items);
    } else {
        const styles = try a.alloc(lt.Style, n + 1);
        for (nodes, 0..) |node, i| {
            styles[i] = try styleOf(a, node.props, .{ .font = font_px[i], .control = control_px[i], .rem = rem_px[i], .balance = balanceOf(core, node, inFlowCount(nodes, children[child_start[i]..child_start[i + 1]])) }, metrics);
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
        for (0..n + 1) |i| {
            if (core.layout_memo.get(memoKey(nodes, i, root))) |m| if (m.hash == hashes[i]) {
                caches[i] = m.cache;
                unrounded[i] = m.unrounded;
            };
        }
        var tr: Tree = .{ .core = core, .metrics = metrics, .text = text, .arena = a, .child_start = child_start, .children = children, .styles = styles, .text_style = text_style, .nowrap = nowrap, .caches = caches, .unrounded = unrounded, .final = final };
        try layout.computeRootLayout(&tr, root, .{ .width = .{ .definite = viewport.width }, .height = .{ .definite = viewport.height } });
        layout.roundLayout(&tr, root);

        // 上一帧的命中项已读完。扩容成功后一次写回，消失的节点随之删掉。
        try core.layout_memo.ensureTotalCapacity(core.gpa, n + 1);
        try core.last_final.resize(core.gpa, n + 1);
        core.layout_memo.clearRetainingCapacity();
        for (0..n + 1) |i| core.layout_memo.putAssumeCapacity(memoKey(nodes, i, root), .{ .hash = hashes[i], .cache = caches[i], .unrounded = unrounded[i] });
        @memcpy(core.last_final.items, final);
        core.last_tree_hash = tree_key;
    }

    // 相对父节点的位置累加成屏幕坐标（先序）；滚动容器的子树按偏移平移，偏移先按滚动范围夹紧。
    // 子树缩放（raw.zoom）：raw 是排版坐标（孩子按它定位），xf 是每个节点从排版坐标到屏幕的变换，
    // boxes / clips 是屏幕坐标（绘制、命中、读屏、lastRect 都用它）
    const raw = try a.alloc(Box, n);
    const xf = try a.alloc(Zoom, n);
    var zoomed = false;
    const boxes = try a.alloc(Box, n);
    const clips = try a.alloc(Box, n);
    const offsets = try a.alloc([2]f32, n);
    const view: Box = .{ .x = 0, .y = 0, .w = viewport.width, .h = viewport.height };
    // 指定了锚点的浮层根：锚点的 id → 下标（锚点先建，算到浮层时它的盒子已经有了）
    var anchors: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    var arrows: std.ArrayList(Arranged.Arrow) = .empty;
    for (nodes) |node| if (node.anchor != 0) {
        try anchors.put(a, node.anchor, std.math.maxInt(u32));
    };
    if (anchors.count() > 0) for (nodes, 0..) |node, i| if (anchors.getPtr(node.id)) |p| {
        p.* = @intCast(i);
    };
    for (nodes, 0..) |node, i| {
        const l = final[i];
        const p = parentOf(node, root);
        if (Arranged.isOverlayRoot(node.props)) {
            // 浮层的根：靠锚点（没指定是逻辑上的父节点，没有父节点是视口）放，可见范围是整个视口（不被下层祖先裁掉）
            const pinned: ?u32 = if (node.anchor != 0) if (anchors.get(node.anchor)) |k| (if (k < i) k else null) else null else null;
            // 浮层靠锚点在屏幕上的位置放（锚点在缩放的子树里也对）；浮层自己不跟着缩
            const anchor: Box = if (node.anchor_point) |pt| .{ .x = pt[0], .y = pt[1], .w = 0, .h = 0 } else if (pinned) |k| boxes[k] else if (p == root) view else boxes[p];
            const arrow_px: ?f32 = if (node.props.layout.arrow == .on) arrow_em * font_px[i] else null;
            const r = place(node.props.layout.placement, anchor, l.size.width, l.size.height, view, metrics.scale, arrow_px);
            raw[i] = .{ .x = r.x, .y = r.y, .w = l.size.width, .h = l.size.height };
            // 贴着视口放的：外边距把它从那条边挪开（同 CSS 里 position: fixed 加 margin：命令面板停在视口 12% 处）
            switch (node.props.layout.placement) {
                .screen_top_start, .screen_top, .screen_top_end => raw[i].y += l.margin.top,
                .screen_bottom_start, .screen_bottom, .screen_bottom_end => raw[i].y -= l.margin.bottom,
                else => {},
            }
            switch (node.props.layout.placement) {
                .screen_top_start, .screen_bottom_start => raw[i].x += l.margin.left,
                .screen_top_end, .screen_bottom_end => raw[i].x -= l.margin.right,
                else => {},
            }
            // 放好之后再平移（同 CSS translate 对 fixed 元素也生效：拖动的对话框）
            if (node.props.raw.translate_pct) |tp| {
                raw[i].x += tp[0] / 100 * l.size.width;
                raw[i].y += tp[1] / 100 * l.size.height;
            }
            if (node.props.raw.translate_px) |tp| {
                raw[i].x += tp[0] * metrics.scale;
                raw[i].y += tp[1] * metrics.scale;
            }
            if (r.arrow) |off| try arrows.append(a, .{ .index = @intCast(i), .side = r.side, .offset = off, .size = arrow_px.? });
            clips[i] = view;
            xf[i] = .{};
        } else {
            const px: f32, const py: f32 = if (p == root) .{ 0, 0 } else .{ raw[p].x - offsets[p][0], raw[p].y - offsets[p][1] };
            raw[i] = .{ .x = px + l.location.x, .y = py + l.location.y, .w = l.size.width, .h = l.size.height };
            if (node.props.raw.translate_pct) |tp| {
                raw[i].x += tp[0] / 100 * l.size.width;
                raw[i].y += tp[1] / 100 * l.size.height;
            }
            if (node.props.raw.translate_px) |tp| {
                raw[i].x += tp[0] * metrics.scale;
                raw[i].y += tp[1] * metrics.scale;
            }
            if ((node.props.raw.sticky_top orelse false) or (node.props.raw.sticky_left orelse false)) stick(nodes, raw, final, root, @intCast(i));
            // 能看见的范围：父节点裁剪子树时是它的内边距盒（换算到屏幕）和它自己的可见范围的交集
            clips[i] = if (p == root) view else if (Arranged.clipsChildren(nodes[p].props)) intersect(clips[p], xf[p].box(paddingBox(raw[p], final[p]))) else clips[p];
            xf[i] = if (p == root) .{} else xf[p];
        }
        // 这个节点和它的子树绕它自己的左上角缩放（同 CSS transform: scale(s)，transform-origin: 0 0）
        if (node.props.raw.zoom) |s| if (s > 0 and s != 1) {
            xf[i] = xf[i].about(raw[i].x, raw[i].y, s);
            zoomed = true;
        };
        boxes[i] = xf[i].box(raw[i]);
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
    // 缩放的子树：尺寸、边框、内外边距、滚动范围、字号都乘上缩放（画的时候文字按放大后的字号重新整形，不拉伸）；
    // 排版缓存（core.last_final）上面已经存好了，这里只改这一帧的副本
    const zoom = try a.alloc(f32, n);
    for (xf, zoom) |x, *z| z.* = x.k;
    if (zoomed) for (xf, 0..) |x, i| if (x.k != 1) {
        final[i] = scaleLayout(final[i], x.k);
        font_px[i] *= x.k;
        text_style[i].size *= x.k;
    };
    // 按 id 记下这一帧的矩形（下一帧的组件拿来算位置：本页目录的当前节、滚到某个标题）
    // 均衡的网格：这一帧是按上一帧的宽度定的列数，宽度变了（或第一次出现）就再排一帧
    for (nodes, boxes) |node, b| if (node.props.layout.balanced == .on) {
        const prev = core.last_rects.get(node.id);
        if (prev == null or prev.?[2] != b.w) core.wakeAt(core.input.time);
    };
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
    // 行内段落按最终的内容宽度再排一遍，记下文字孩子各块的位置（段落命中缓存时排版没有重排，这里总能算出来）
    const run_range = try a.alloc([2]u32, n);
    @memset(run_range, .{ 0, 0 });
    var runs: std.ArrayList(Arranged.Run) = .empty;
    for (nodes, 0..) |node, i| if (node.props.layout.inline_flow == .on) try inlineRuns(a, text, nodes, children, child_start, final, boxes, text_style, @intCast(i), &runs, run_range);
    const order = if (has_raised) try raisedOrder(a, nodes, children, child_start) else null;
    return .{ .paint_order = order, .arrows = arrows.items, .boxes = boxes, .zoom = zoom, .font_px = font_px[0..n], .text_style = text_style[0..n], .layouts = final[0..n], .clips = clips, .layers = layers, .modal = modal, .text_leaf = text_leaf, .attach = attach, .nowrap = nowrap[0..n], .scrollbar = .of(metrics), .runs = runs.items, .run_range = run_range };
}

/// 从排版坐标到屏幕的变换：x' = k·x + bx（y 同理），只有等比缩放和平移
const Zoom = struct {
    k: f32 = 1,
    bx: f32 = 0,
    by: f32 = 0,

    fn box(z: Zoom, b: Box) Box {
        if (z.k == 1 and z.bx == 0 and z.by == 0) return b;
        return .{ .x = z.k * b.x + z.bx, .y = z.k * b.y + z.by, .w = z.k * b.w, .h = z.k * b.h };
    }

    /// 先绕排版坐标里的 (ox, oy) 缩放 s，再套上自己
    fn about(z: Zoom, ox: f32, oy: f32, s: f32) Zoom {
        return .{ .k = z.k * s, .bx = z.k * (1 - s) * ox + z.bx, .by = z.k * (1 - s) * oy + z.by };
    }
};

/// 一个节点的最终布局乘上缩放（尺寸、边框、内外边距、滚动条、溢出范围、基线）
fn scaleLayout(l: lt.Layout, k: f32) lt.Layout {
    var o = l;
    o.location = .{ .x = l.location.x * k, .y = l.location.y * k };
    o.size = .{ .width = l.size.width * k, .height = l.size.height * k };
    o.scrollbar_size = .{ .width = l.scrollbar_size.width * k, .height = l.scrollbar_size.height * k };
    inline for (.{ "border", "padding", "margin" }) |f| {
        const r = @field(l, f);
        @field(o, f) = .{ .left = r.left * k, .right = r.right * k, .top = r.top * k, .bottom = r.bottom * k };
    }
    const so = l.scrollable_overflow.rect;
    o.scrollable_overflow.rect = .{ .left = so.left * k, .right = so.right * k, .top = so.top * k, .bottom = so.bottom * k };
    if (l.first_baseline) |b| o.first_baseline = b * k;
    return o;
}

/// 按排版树先序输出，每个父节点里把抬高的子树整块放到普通兄弟之后。浮层根仍归各自所在的层。
fn raisedOrder(a: std.mem.Allocator, nodes: []const node_tree.Node, children: []const u32, child_start: []const u32) ![]u32 {
    const root: u32 = @intCast(nodes.len);
    const order = try a.alloc(u32, nodes.len);
    var pending: std.ArrayList(u32) = .empty;
    try pending.append(a, root);
    var written: usize = 0;
    while (pending.pop()) |parent| {
        if (parent != root) {
            order[written] = parent;
            written += 1;
        }
        const kids = children[child_start[parent]..child_start[parent + 1]];
        // 栈后进先出，同一组倒着压栈，出栈时就是原来的兄弟顺序。
        inline for (.{ true, false }) |raised| {
            var i = kids.len;
            while (i != 0) {
                i -= 1;
                const child = kids[i];
                if (raisedProps(nodes[child].props) == raised) try pending.append(a, child);
            }
        }
    }
    return order;
}

/// 整棵子树画在同层普通兄弟之后：写了 raised，或者是粘住的（滚动的内容从它下面过去）
fn raisedProps(d: *const Div) bool {
    return (d.raw.raised orelse false) or (d.raw.sticky_top orelse false) or (d.raw.sticky_left orelse false);
}

/// 粘住的节点：最近的滚动祖先滚过它时，把它推回滚动区的上边 / 左边（内边距盒的边，同 CSS sticky 的 top / left: 0），
/// 但不出父节点的内容盒（父节点就是滚动容器时不限：它的盒子不跟着滚）
fn stick(nodes: []const node_tree.Node, boxes: []Box, final: []const lt.Layout, root: u32, i: u32) void {
    const d = nodes[i].props;
    const p = nodes[i].parent;
    if (p == node_tree.no_parent or p == root) return;
    // 最近的滚动祖先
    var j = p;
    const scroller: u32 = while (true) {
        const axes = Arranged.scrollAxes(nodes[j].props);
        if (axes[0] or axes[1]) break j;
        if (nodes[j].parent == node_tree.no_parent or nodes[j].parent == root) return;
        j = nodes[j].parent;
    };
    const sb = boxes[scroller];
    const sl = final[scroller];
    const pb = boxes[p];
    const pl = final[p];
    const b = &boxes[i];
    inline for (.{ .{ "sticky_top", "y", "h", 1 }, .{ "sticky_left", "x", "w", 0 } }) |axis| {
        if (@field(d.raw, axis[0]) orelse false) {
            const edge = @field(sb, axis[1]) + (if (axis[3] == 1) sl.border.top else sl.border.left);
            var delta = edge - @field(b.*, axis[1]);
            if (delta > 0) {
                if (p != scroller) {
                    const end = @field(pb, axis[1]) + @field(pb, axis[2]) - (if (axis[3] == 1) pl.border.bottom + pl.padding.bottom else pl.border.right + pl.padding.right);
                    delta = @min(delta, @max(0, end - (@field(b.*, axis[1]) + @field(b.*, axis[2]))));
                }
                @field(b.*, axis[1]) += delta;
            }
        }
    }
}

/// 行内段落里的孩子按文字排（能跨行、底色每行一段）还是当一个行内块：没有孩子的文字叶子按文字，
/// 但带边框的（按键）当行内块：边框、内边距、最小宽都算上（同 CSS 的 inline-flex）；可编辑的总是按文字
fn inlineText(node: *const node_tree.Node, childless: bool) bool {
    if (!childless or (node.text.len == 0 and node.edit == null)) return false;
    if (node.edit != null) return true;
    return switch (node.props.look.border.width) {
        .unset, .none => true,
        else => false,
    };
}

/// 行内段落 i 的文字孩子在屏幕上的各块：条目和排版时一样（文字用继承的样式和记下的装饰内边距，盒子用最终尺寸和记下的基线），
/// 宽度用最终的内容宽（取整可能比排版时窄零点几像素，多给半像素免得折出不同的行）
fn inlineRuns(a: std.mem.Allocator, text: TextBackend, nodes: []const node_tree.Node, children: []const u32, child_start: []const u32, final: []const lt.Layout, boxes: []const Box, text_style: []const TextStyle, i: u32, runs: *std.ArrayList(Arranged.Run), run_range: [][2]u32) !void {
    const kids = children[child_start[i]..child_start[i + 1]];
    const items = try a.alloc(inline_flow.Item, kids.len);
    for (kids, items) |c, *it| {
        const l = final[c];
        it.* = if (inlineText(&nodes[c], child_start[c + 1] == child_start[c]))
            .{ .text = .{ .text = nodes[c].text, .style = text_style[c], .editable = nodes[c].edit != null, .pad_start = l.padding.left, .pad_end = l.padding.right, .shift = shiftOf(nodes[c].props, text_style[c]) } }
        else
            .{ .box = .{ .w = l.size.width + l.margin.left + l.margin.right, .h = l.size.height + l.margin.top + l.margin.bottom, .baseline = if (l.first_baseline) |b| b + l.margin.top else null } };
    }
    const l = final[i];
    const b = boxes[i];
    const cx = b.x + l.padding.left + l.border.left;
    const cy = b.y + l.padding.top + l.border.top;
    const cw = b.w - l.padding.left - l.padding.right - l.border.left - l.border.right;
    var pieces: std.ArrayList(inline_flow.Piece) = .empty;
    _ = try inline_flow.flow(a, text, items, text_style[i], cw + 0.5, text_style[i].alignment, &pieces);
    for (pieces.items) |p| {
        if (items[p.item] != .text) continue;
        const c = kids[p.item];
        if (run_range[c][1] == 0) run_range[c] = .{ @intCast(runs.items.len), @intCast(runs.items.len) };
        try runs.append(a, .{ .x = cx + p.x, .w = p.w, .top = cy + p.top, .baseline = cy + p.baseline, .start = p.start, .end = p.end, .first = p.first, .last = p.last, .ellipsis = p.ellipsis });
        run_range[c][1] = @intCast(runs.items.len);
    }
}

/// 段落里的文字把基线上移多少像素（raw.baseline_shift_em 按自己的字号换算）
fn shiftOf(d: *const props.Div, style: TextStyle) ?f32 {
    return if (d.raw.baseline_shift_em) |e| e * style.size else null;
}

/// 箭头边长（浮层字号的倍数，同 vue-tsx-pro floatingStyles.arrow 的 0.625em）
pub const arrow_em = 0.625;

/// 浮层靠锚点放（ui/floating.zig，同 vue-tsx-pro 的 computePlacement）：离锚点 6、离视口边缘 8 逻辑像素（同对面的默认值），
/// 放不下翻到对侧再挪回视口；没写 placement 是 bottom_start；center 在视口里居中（对话框）。
/// 有箭头（arrow 是边长）时离锚点多留 0.7 倍边长、箭头离浮层两端至少一个边长（同对面 anchorFloating）
pub fn place(pl: t.Placement, anchor: Box, w: f32, h: f32, view: Box, scale: f32, arrow: ?f32) floating.Result {
    if (pl == .center) return .{ .x = @round(view.x + (view.w - w) / 2), .y = @round(view.y + (view.h - h) / 2), .side = .bottom, .@"align" = .center, .available_height = view.h };
    // 贴着视口：角上或边的中间（间距由浮层自己的内边距给）
    switch (pl) {
        .screen_top_start, .screen_top, .screen_top_end, .screen_bottom_start, .screen_bottom, .screen_bottom_end => {
            const x = switch (pl) {
                .screen_top_start, .screen_bottom_start => view.x,
                .screen_top, .screen_bottom => @round(view.x + (view.w - w) / 2),
                else => view.x + view.w - w,
            };
            const top = pl == .screen_top_start or pl == .screen_top or pl == .screen_top_end;
            return .{ .x = x, .y = if (top) view.y else view.y + view.h - h, .side = if (top) .bottom else .top, .@"align" = .center, .available_height = view.h };
        },
        else => {},
    }
    const p: floating.Placement = switch (pl) {
        .unset, .bottom_start => .{ .side = .bottom, .@"align" = .start },
        .bottom => .{ .side = .bottom },
        .bottom_end => .{ .side = .bottom, .@"align" = .end },
        .top_start => .{ .side = .top, .@"align" = .start },
        .top => .{ .side = .top },
        .top_end => .{ .side = .top, .@"align" = .end },
        .right_start => .{ .side = .right, .@"align" = .start },
        .right => .{ .side = .right },
        .right_end => .{ .side = .right, .@"align" = .end },
        .left_start => .{ .side = .left, .@"align" = .start },
        .left => .{ .side = .left },
        .left_end => .{ .side = .left, .@"align" = .end },
        .center, .screen_top_start, .screen_top, .screen_top_end, .screen_bottom_start, .screen_bottom, .screen_bottom_end => unreachable,
    };
    const r = floating.computePlacement(.{
        .anchor = .{ .x = anchor.x, .y = anchor.y, .w = anchor.w, .h = anchor.h },
        .w = w,
        .h = h,
        .viewport = .{ .x = view.x, .y = view.y, .w = view.w, .h = view.h },
        .placement = p,
        .gap = 6 * scale + (if (arrow) |s| s * 0.7 else 0),
        .padding = 8 * scale,
        .arrow = if (arrow) |s| .{ .size = s, .padding = s } else null,
    });
    return r;
}
/// 排版里的父节点：浮层的根挂在看不见的根下面
fn layoutParent(node: node_tree.Node, root: u32) u32 {
    return if (Arranged.isOverlayRoot(node.props)) root else parentOf(node, root);
}

/// 内边距盒（边框盒减边框和滚动条）
pub fn paddingBox(b: Box, l: lt.Layout) Box {
    return .{ .x = b.x + l.border.left, .y = b.y + l.border.top, .w = @max(b.w - l.border.left - l.border.right - l.scrollbar_size.width, 0), .h = @max(b.h - l.border.top - l.border.bottom - l.scrollbar_size.height, 0) };
}

/// 跨帧缓存的键：节点 id；看不见的根用一个固定值
fn memoKey(nodes: []const node_tree.Node, i: usize, root: u32) u64 {
    return if (i == root) std.math.maxInt(u64) else nodes[i].id;
}

/// 子节点的散列按顺序折进父节点（wyhash 的 mum 混合：顺序不同结果不同）
fn foldChild(h: u64, c: u64) u64 {
    const x: u128 = @as(u128, h ^ 0xa0761d6478bd642f) *% @as(u128, c ^ 0xe7037ed1a0b428db);
    return @as(u64, @truncate(x)) ^ @as(u64, @truncate(x >> 64));
}

/// 一帧里属性指针 → 排版用到的那部分属性的散列（开放寻址、线性探测，内存在帧 arena 里）
const PropsMemo = struct {
    keys: []usize,
    vals: []u64,
    mask: usize,

    fn init(a: std.mem.Allocator, n: usize) !PropsMemo {
        const cap = std.math.ceilPowerOfTwo(usize, @max(16, n * 2)) catch return error.OutOfMemory;
        const keys = try a.alloc(usize, cap);
        @memset(keys, 0);
        return .{ .keys = keys, .vals = try a.alloc(u64, cap), .mask = cap - 1 };
    }

    fn get(m: *PropsMemo, d: *const props.Div, seed: u64) u64 {
        const key = @intFromPtr(d);
        var i = ((((key >> 4) *% 0x9E3779B97F4A7C15) >> 7) & m.mask);
        while (true) : (i = (i + 1) & m.mask) {
            if (m.keys[i] == key) return m.vals[i];
            if (m.keys[i] == 0) break;
        }
        var h: std.hash.Wyhash = .init(seed);
        h.update(std.mem.asBytes(&d.layout));
        h.update(std.mem.asBytes(&d.text));
        h.update(std.mem.asBytes(&d.look.border.width));
        h.update(std.mem.asBytes(&d.look.border.width_bottom));
        h.update(std.mem.asBytes(&d.look.border.sides));
        hashRaw(&h, &d.raw);
        m.keys[i] = key;
        m.vals[i] = h.final();
        return m.vals[i];
    }
};

/// 按字段散列逃生舱（不碰可空值的填充字节）。平移与兄弟绘制顺序在排版后应用，让位动画不清排版缓存。
/// 这是每帧每个节点都要走的路径：全空时（绝大多数节点）只写一个标记；有值时先编码进栈上的缓冲区、一次送进散列。
/// 之前每个字段各调一次 update（四十几次小调用），占了稳定帧排版的一半时间（2026-12-01 VTune）
fn hashRaw(h: *std.hash.Wyhash, raw: *const props.Raw) void {
    const names = @typeInfo(props.Raw).@"struct".field_names;
    const max = comptime blk: {
        var n: usize = 0;
        for (names) |name| n += 1 + @sizeOf(@typeInfo(@FieldType(props.Raw, name)).optional.child);
        break :blk n;
    };
    var buf: [max]u8 = undefined;
    var len: usize = 0;
    inline for (names, 0..) |name, k| {
        if (comptime std.mem.eql(u8, name, "translate_px") or std.mem.eql(u8, name, "translate_pct") or std.mem.eql(u8, name, "raised")) continue;
        if (@field(raw.*, name)) |v| {
            buf[len] = k;
            len += 1;
            @memcpy(buf[len..][0..@sizeOf(@TypeOf(v))], std.mem.asBytes(&v));
            len += @sizeOf(@TypeOf(v));
        }
    }
    if (len == 0) h.update("-") else h.update(buf[0..len]);
}

fn parentOf(node: node_tree.Node, root: u32) u32 {
    return if (node.parent == node_tree.no_parent) root else node.parent;
}

/// 节点的三个尺度（物理像素）：字号（em）、这一档的控件高度、子树的基准字号（rem）
/// 换算档位用的尺寸（物理像素）；balance 是均衡的网格算列数用的上一帧宽度（边框盒）和文档流里的孩子数
const Em = struct { font: f32, control: f32, rem: f32, balance: ?Balance = null };
const Balance = struct { width: f32, items: u32 };

/// 放得下 fits 列、共 count 项时排几列：最后一行最多空一格（同 vue-tsx-pro balancedColumns）
pub fn balancedColumns(count: u32, fits: u32) u32 {
    var c = @min(fits, count);
    while (c > 1) : (c -= 1) {
        const last = count % c;
        if (last == 0 or last >= c - 1) return c;
    }
    return 1;
}

/// 文档流里的孩子数（不算绝对定位、浮层）
fn inFlowCount(nodes: []const node_tree.Node, kids: []const u32) u32 {
    var n: u32 = 0;
    for (kids) |c| {
        if (nodes[c].props.layout.position == .absolute or Arranged.isOverlayRoot(nodes[c].props)) continue;
        n += 1;
    }
    return n;
}

/// 均衡的网格节点这一帧用的上一帧宽度：没有就是 null（先按自动换列排）
fn balanceOf(core: *const Core, node: node_tree.Node, items: u32) ?Balance {
    const L = node.props.layout;
    if (L.balanced != .on or (L.min_item == .unset and node.props.raw.min_item_em == null)) return null;
    const r = core.last_rects.get(node.id) orelse return null;
    return .{ .width = r[2], .items = items };
}

/// Div（档位）→ 排版样式（物理像素）。边框宽度虽然在 look 里，但占空间，所以也在这里（状态样式改不了它）。
/// 网格的轨道列表分配在帧 arena 里
fn styleOf(a: std.mem.Allocator, d: *const Div, sz: Em, m: *const values.Metrics) layout.Error!lt.Style {
    const L = d.layout;
    const em = sz.font;
    var s: lt.Style = .{};
    // 逃生舱里的像素宽高优先
    s.size = .{
        .width = if (d.raw.width_px) |w| .{ .length = w * m.scale } else if (d.raw.width_em) |e| .{ .length = e * em } else if (d.raw.width_pct) |p| .{ .percent = p / 100 } else dimension(L.width, sz, m),
        .height = if (d.raw.height_px) |h| .{ .length = h * m.scale } else if (d.raw.height_em) |e| .{ .length = e * em } else if (d.raw.height_pct) |p| .{ .percent = p / 100 } else dimension(L.height, sz, m),
    };
    s.min_size = .{ .width = if (d.raw.min_width_px) |w| .{ .length = w * m.scale } else if (d.raw.min_width_em) |e| .{ .length = e * sz.font } else lengthAuto(L.min_width, sz, m), .height = if (d.raw.min_height_px) |h| .{ .length = h * m.scale } else if (d.raw.min_height_em) |e| .{ .length = e * sz.font } else lengthAuto(L.min_height, sz, m) };
    s.max_size = .{ .width = if (d.raw.max_width_px) |w| .{ .length = w * m.scale } else if (d.raw.max_width_em) |e| .{ .length = e * sz.font } else lengthAuto(L.max_width, sz, m), .height = if (d.raw.max_height_px) |h| .{ .length = h * m.scale } else if (d.raw.max_height_em) |e| .{ .length = e * sz.font } else lengthAuto(L.max_height, sz, m) };
    s.aspect_ratio = if (d.raw.aspect_ratio) |r| r else switch (L.aspect) {
        .unset => null,
        .square => 1,
        .video => 16.0 / 9.0,
        // 自己定的：wide 取 21:9
        .wide => 21.0 / 9.0,
    };
    s.padding = edges(lt.LengthPercentage, L.padding, em, m);
    if (d.raw.padding_px) |p| s.padding = .{ .top = .{ .length = p[0] * m.scale }, .right = .{ .length = p[1] * m.scale }, .bottom = .{ .length = p[2] * m.scale }, .left = .{ .length = p[3] * m.scale } };
    if (d.raw.padding_x_em) |e| {
        s.padding.left = .{ .length = e * em };
        s.padding.right = .{ .length = e * em };
    }
    if (d.raw.padding_right_em) |e| s.padding.right = .{ .length = e * em };
    if (d.raw.padding_y_em) |e| {
        s.padding.top = .{ .length = e * em };
        s.padding.bottom = .{ .length = e * em };
    }
    s.margin = edges(lt.LengthPercentageAuto, L.margin, em, m);
    if (d.raw.margin_px) |p| s.margin = .{ .top = .{ .length = p[0] * m.scale }, .right = .{ .length = p[1] * m.scale }, .bottom = .{ .length = p[2] * m.scale }, .left = .{ .length = p[3] * m.scale } };
    if (d.raw.margin_x_em) |e| {
        s.margin.left = .{ .length = e * em };
        s.margin.right = .{ .length = e * em };
    }
    if (d.raw.margin_left_em) |e| s.margin.left = .{ .length = e * em };
    if (d.raw.margin_top_em) |e| s.margin.top = .{ .length = e * em };
    if (d.raw.margin_pct) |p| s.margin = .{ .left = .{ .percent = p / 100 }, .right = .{ .percent = p / 100 }, .top = .{ .percent = p / 100 }, .bottom = .{ .percent = p / 100 } };
    if (L.push_end == .on) s.margin.left = .auto;
    if (L.position == .absolute) {
        s.position = .absolute;
        s.inset = insets(L.inset, em, m);
    }
    if (d.raw.left_pct) |p| {
        s.position = .absolute;
        s.inset.left = .{ .percent = p / 100 };
        s.inset.top = .{ .length = 0 };
    }
    if (d.raw.top_pct) |p| {
        s.position = .absolute;
        s.inset.top = .{ .percent = p / 100 };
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
    const row_gap = if (d.raw.row_gap_px) |g| g * m.scale else if (L.row_gap != .unset) m.space_em.get(L.row_gap) * em else gap;
    s.gap = .{ .width = .{ .length = gap }, .height = .{ .length = row_gap } };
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
    if (d.raw.grow) |w| {
        s.flex_grow = w;
        // 没写宽时基准取 0（按比例分，同 CSS 的 fr）；写了宽就是基准（同 flex: 1 1 14rem）
        if (d.raw.width_px == null and d.raw.width_em == null) s.flex_basis = .{ .length = 0 };
    }
    if (L.shrink == .off) s.flex_shrink = 0;
    s.overflow = switch (L.overflow) {
        .unset, .visible => .{ .x = .visible, .y = .visible },
        .clip => .{ .x = .clip, .y = .clip },
        .scroll_x => .{ .x = .scroll, .y = .clip },
        .scroll_y => .{ .x = .clip, .y = .scroll },
        .scroll => .{ .x = .scroll, .y = .scroll },
    };
    try gridOf(a, &s, L, &d.raw, sz, m);
    return s;
}

/// 网格的字段（同 vue-tsx-pro Grid / GridItem）：columns 是 repeat(n, minmax(0, 1fr))（tracks = auto 时 repeat(n, auto)），
/// min_item（或 raw.min_item_em）是 repeat(auto-fit, minmax(min(宽, 100%), 1fr))；span 是 span n，full 是 1 / -1
fn gridOf(a: std.mem.Allocator, s: *lt.Style, L: props.Layout, raw: *const props.Raw, sz: Em, m: *const values.Metrics) layout.Error!void {
    if (raw.column_span) |n| {
        s.grid_column.start = .{ .span_fit = @max(n, 1) };
    } else if (L.span == .full) s.grid_column = .{ .start = .{ .line = 1 }, .end = .{ .line = -1 } } else if (L.span.value() > 1) s.grid_column.start = .{ .span_fit = L.span.value() };
    const row_span = raw.row_span orelse L.row_span.value();
    if (row_span > 1) s.grid_row.start = .{ .span = row_span };
    var min_item: ?f32 = if (raw.min_item_em) |e| e * sz.font else if (L.min_item != .unset) sizePx(L.min_item, sz, m) else null;
    if (L.columns == .unset and raw.grid_columns == null and min_item == null) return;
    s.display = .grid;
    var count: u16 = raw.grid_columns orelse L.columns.value();
    // 均衡：按上一帧的内容宽算放得下几列，再均衡成固定的列数
    if (sz.balance) |b| if (min_item) |w| {
        const lp = struct {
            fn px(v: lt.LengthPercentage) f32 {
                return switch (v) {
                    .length => |x| x,
                    else => 0,
                };
            }
        }.px;
        const content = b.width - lp(s.padding.left) - lp(s.padding.right) - lp(s.border.left) - lp(s.border.right);
        const gap = lp(s.gap.width);
        const fits: u32 = @intFromFloat(@max(1, @floor((content + gap) / (w + gap))));
        count = @intCast(balancedColumns(@max(b.items, 1), fits));
        min_item = null;
    };
    const tracks = try a.alloc(lt.TrackSizing, 1);
    tracks[0] = if (min_item) |w| .{ .min = .{ .length_capped = w }, .max = .{ .fr = 1 } } else if (L.tracks == .auto or L.tracks == .table) .auto else .{ .min = .{ .length = 0 }, .max = .{ .fr = 1 } };
    const template = try a.alloc(lt.GridTemplateComponent, 1);
    template[0] = .{ .repeat = .{ .count = if (min_item != null) (if (L.auto_fill == .on) .auto_fill else .auto_fit) else .{ .count = count }, .tracks = tracks } };
    s.grid_template_columns = template;
    s.grid_table_columns = L.tracks == .table and min_item == null;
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

const recipe_mod = @import("../style/recipe.zig");
const meta = @import("../style/meta.zig");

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

const FixedText = @import("../headless.zig").FixedText;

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
    pub const backend: TextBackend = .{ .ctx = &FixedText.dummy, .measure_fn = measure, .width_fn = FixedText.width, .metrics_fn = FixedText.metrics, .draw_fn = FixedText.draw };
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

/// 两张卡片，浮层跟在第一张（或第二张）后面：排版树里浮层挂在看不见的根下，两种写法的排版树一样、节点下标不一样
fn buildCardsWithOverlay(c: *Core, after_first: bool) void {
    c.beginFrame(.{});
    const props_: TestCard.Props = .{};
    const parts = c.recipeParts(@TypeOf(TestCard.recipe), &TestCard.recipe, .{});
    // 外面包一层：浮层的逻辑父节点是它，排版时却挂到看不见的根下
    const outer = c.open(TestCard, "outer", &props_, parts);
    for ([_][]const u8{ "A", "B" }, 0..) |title, k| {
        const el = c.open(TestCard, title, &props_, parts);
        el.leaf(.title, title);
        el.close();
        if ((k == 0) == after_first) {
            const pop = c.open(TestCard, "pop", &props_, parts);
            pop.patchRoot(&.{ .layout = .{ .layer = .overlay } });
            pop.leaf(.title, "Pop");
            pop.leaf(.action, "OK");
            pop.close();
        }
    }
    outer.close();
    c.endFrame();
}

test "跨帧复用排版：浮层换了逻辑父节点（排版树不变、节点下标变了）时不按下标复用上一帧的布局" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    const m: values.Metrics = .{};
    const vp: lt.Size(f32) = .{ .width = 400, .height = 300 };
    buildCardsWithOverlay(&c, true);
    _ = try arrange(&c, vp, &m, FixedText.backend);
    buildCardsWithOverlay(&c, false);
    const r = try arrange(&c, vp, &m, FixedText.backend);
    // 先序：外层、A、A 的标题、B、B 的标题、浮层……（上一帧下标 3 是浮层）
    try std.testing.expectEqualStrings("B", c.nodes.items[3].text);
    try std.testing.expectEqual(r.boxes[1].w, r.boxes[3].w);
    try std.testing.expectEqual(r.boxes[1].h, r.boxes[3].h);
    try std.testing.expect(r.boxes[3].y >= r.boxes[1].y + r.boxes[1].h);
}

/// 外层卡片里一张内层卡片，内层的 id 按 key 算：换 key 时排版树和属性都不变，只有子孙的 id 变
fn buildKeyedInner(c: *Core, key: u64) void {
    c.beginFrame(.{});
    const props_: TestCard.Props = .{};
    const parts = c.recipeParts(@TypeOf(TestCard.recipe), &TestCard.recipe, .{});
    const outer = c.open(TestCard, "outer", &props_, parts);
    _ = c.key(key);
    const el = c.open(TestCard, "inner", &props_, parts);
    el.leaf(.title, "Title");
    el.close();
    outer.close();
    c.endFrame();
}

test "跨帧复用排版：子树的属性没变、子孙换了 id 时重新排（不留下 0 大小的子孙）" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    const m: values.Metrics = .{};
    const vp: lt.Size(f32) = .{ .width = 400, .height = 300 };
    buildKeyedInner(&c, 1);
    const before = try arrange(&c, vp, &m, FixedText.backend);
    const inner_h = before.boxes[1].h;
    try std.testing.expect(inner_h > 0);
    buildKeyedInner(&c, 2);
    const r = try arrange(&c, vp, &m, FixedText.backend);
    try std.testing.expectEqual(inner_h, r.boxes[1].h);
    try std.testing.expect(r.boxes[2].w > 0);
}

test "子树缩放：盒子、内边距、字号绕节点左上角放大，排版不变；裁剪和 lastRect 跟着换算" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    const m: values.Metrics = .{};
    const vp: lt.Size(f32) = .{ .width = 400, .height = 300 };
    buildCard(&c, "Title");
    const plain = try arrange(&c, vp, &m, FixedText.backend);
    const b0 = plain.boxes[0];
    const b2 = plain.boxes[2];
    const font = plain.font_px[1];
    const pad = plain.layouts[0].padding.left;
    const size = plain.text_style[1].size;
    c.beginFrame(.{});
    const props_: TestCard.Props = .{};
    const el = c.open(TestCard, "card", &props_, c.recipeParts(@TypeOf(TestCard.recipe), &TestCard.recipe, .{}));
    el.patchRoot(&.{ .raw = .{ .zoom = 2 } });
    el.leaf(.title, "Title");
    const action = el.leafId(.action, "OK", null);
    el.close();
    c.endFrame();
    const z = try arrange(&c, vp, &m, FixedText.backend);
    const tt = std.testing;
    // 自己的左上角不动、宽高翻倍；孩子离左上角的距离翻倍
    try tt.expectEqual(b0.x, z.boxes[0].x);
    try tt.expectEqual(b0.y, z.boxes[0].y);
    try tt.expectApproxEqAbs(b0.w * 2, z.boxes[0].w, 0.01);
    try tt.expectApproxEqAbs(b0.x + (b2.x - b0.x) * 2, z.boxes[2].x, 0.01);
    try tt.expectApproxEqAbs(b0.y + (b2.y - b0.y) * 2, z.boxes[2].y, 0.01);
    try tt.expectApproxEqAbs(b2.h * 2, z.boxes[2].h, 0.01);
    // 字号、内边距、缩放系数
    try tt.expectApproxEqAbs(font * 2, z.font_px[1], 0.01);
    try tt.expectApproxEqAbs(size * 2, z.text_style[1].size, 0.01);
    try tt.expectApproxEqAbs(pad * 2, z.layouts[0].padding.left, 0.01);
    try tt.expectEqual(@as(f32, 2), z.zoomOf(2));
    // lastRect 是屏幕上的（组件拿它算指针在哪里）
    const r = c.last_rects.get(action).?;
    try tt.expectApproxEqAbs(z.boxes[2].x, r[0], 0.01);
    try tt.expectApproxEqAbs(z.boxes[2].w, r[2], 0.01);
}

test "空帧只排视口根，前后切换有内容的帧不残留节点" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    const viewport: lt.Size(f32) = .{ .width = 320, .height = 160 };
    const metrics: values.Metrics = .{};
    for ([_]bool{ false, true, false, false }) |has_content| {
        if (has_content) {
            buildCard(&c, "Title");
        } else {
            c.beginFrame(.{});
            c.endFrame();
        }
        const frame = try arrange(&c, viewport, &metrics, FixedText.backend);
        try std.testing.expectEqual(if (has_content) @as(usize, 3) else 0, frame.boxes.len);
        if (!has_content) try std.testing.expectEqual(@as(usize, 0), c.last_rects.count());
    }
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
