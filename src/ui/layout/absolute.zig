//! 绝对定位盒子在包含块里的尺寸和位置（css-position-3 §4），移植自 Taffy 0.16 `layout_oof_box`（MIT），弹性盒和网格共用。
//! 静态位置由容器给（弹性盒：内容盒里按 justify-content / align-self；网格：网格区域）。
const std = @import("std");
const types = @import("types.zig");
const tree_mod = @import("tree.zig");
const alignment = @import("alignment.zig");
const Size = types.Size;
const Rect = types.Rect;
const Point = types.Point;
const AvailableSpace = types.AvailableSpace;
const Style = types.Style;
const AlignSelf = types.AlignSelf;
const Layout = types.Layout;
const maybeMax = types.maybeMax;
const maybeAdd = types.maybeAdd;
const maybeClamp = types.maybeClamp;
const NodeId = tree_mod.NodeId;
const Error = tree_mod.Error;
const measureChildSize = tree_mod.measureChildSize;
const measureChildSizeBoth = tree_mod.measureChildSizeBoth;
const resolveSizingKeyword = tree_mod.resolveSizingKeyword;
const resolveSelfRelative = alignment.resolveSelfRelative;

const inf = std.math.inf(f32);

/// 静态位置里对齐到区域的哪一边（物理方向）
pub const Edge = enum { start, center, end };

/// 一个方向上的静态位置：对齐区域和对齐方式（safe 且溢出时用 fallback）
pub const StaticPosition = struct {
    start: f32,
    end: f32,
    edge: Edge,
    safe: bool = false,
    fallback: Edge = .start,
};

fn alignInLine(start: f32, end: f32, size: f32, edge: Edge) f32 {
    return switch (edge) {
        .start => start,
        .end => end - size,
        .center => (start + end - size) / 2,
    };
}

/// 绝对定位盒子自己在包含块里的对齐（align-self / justify-self 换算成相对包含块书写方向的）
const OofAlignment = enum {
    normal,
    stretch,
    start,
    center,
    end,

    fn fromResolved(a: AlignSelf) OofAlignment {
        return switch (a.keyword) {
            .normal => .normal,
            .stretch => .stretch,
            .center => .center,
            .end, .flex_end, .self_end => .end,
            // baseline 的退回对齐是 start
            .start, .flex_start, .self_start, .baseline => .start,
        };
    }
    fn physicalEdge(a: OofAlignment, reversed: bool) Edge {
        return switch (a) {
            .center => .center,
            .end => if (reversed) .start else .end,
            .normal, .stretch, .start => if (reversed) .end else .start,
        };
    }
};

/// 绝对定位模型（css-position-3 §4）在一个方向上的输入；坐标相对包含块的定位区域起点
const OofAxis = struct {
    cb_size: f32,
    inset_start: ?f32,
    inset_end: ?f32,
    margin_start: ?f32,
    margin_end: ?f32,
    static_position: StaticPosition,
    alignment: OofAlignment,
    safety: types.AlignmentSafety,
    is_inline: bool,
    /// 包含块的逻辑起始边是这个方向的物理末端（RTL 的行内方向）
    reversed: bool,
    is_scroll_axis: bool,

    fn startEdge(a: OofAxis) Edge {
        return if (a.reversed) .end else .start;
    }
    fn endEdge(a: OofAxis) Edge {
        return if (a.reversed) .start else .end;
    }

    /// 偏移修正后的包含块（IMCB）
    fn imcb(a: OofAxis) [2]f32 {
        var lo: f32 = 0;
        var hi: f32 = 0;
        var weaker: Edge = .end;
        if (a.inset_start != null and a.inset_end != null) {
            lo = a.inset_start.?;
            hi = a.cb_size - a.inset_end.?;
            weaker = a.endEdge();
        } else if (a.inset_start) |s| {
            // 单独一个 auto 偏移当 0，而且是弱的一边
            lo = s;
            hi = a.cb_size;
            weaker = .end;
        } else if (a.inset_end) |e| {
            lo = 0;
            hi = a.cb_size - e;
            weaker = .start;
        } else {
            // 两个偏移都是 auto：由静态位置区域和其中的对齐决定
            const sp = a.static_position;
            switch (sp.edge) {
                .start => {
                    lo = sp.start;
                    hi = a.cb_size;
                },
                .end => {
                    lo = 0;
                    hi = sp.end;
                },
                .center => {
                    // 以静态位置区域的中心为中心，受较近的包含块边限制
                    const center = (sp.start + sp.end) / 2;
                    const end_distance = a.cb_size - center;
                    if (@abs(center) <= @abs(end_distance)) {
                        lo = 0;
                        hi = 2 * center;
                    } else {
                        lo = a.cb_size - 2 * end_distance;
                        hi = a.cb_size;
                    }
                },
            }
            weaker = a.endEdge();
        }
        // 偏移过约束：弱的一边让步，让 IMCB 不小于 0
        if (hi < lo) {
            if (weaker == .start) lo = hi else hi = lo;
        }
        return .{ lo, hi };
    }

    /// 拉伸适配尺寸：IMCB 减掉非 auto 的外边距
    fn stretchFitSize(a: OofAxis) f32 {
        const r = a.imcb();
        return @max(r[1] - r[0] - (a.margin_start orelse 0) - (a.margin_end orelse 0), 0);
    }

    /// auto 尺寸是不是拉伸适配（两个偏移都不是 auto，对齐是 stretch 或 normal）
    fn isStretchSized(a: OofAxis) bool {
        return a.inset_start != null and a.inset_end != null and (a.alignment == .stretch or a.alignment == .normal);
    }

    /// 定下尺寸后解析 auto 外边距
    fn resolveMargins(a: OofAxis, size: f32) [2]f32 {
        const both = a.inset_start != null and a.inset_end != null;
        const r = a.imcb();
        const free_space = r[1] - r[0] - size;
        if (a.margin_start != null and a.margin_end != null) return .{ a.margin_start.?, a.margin_end.? };
        // 有一个偏移是 auto 时 auto 外边距是 0
        if (!both) return .{ a.margin_start orelse 0, a.margin_end orelse 0 };
        if (a.margin_start) |s| return .{ s, free_space - s };
        if (a.margin_end) |e| return .{ free_space - e, e };
        // 行内方向的负剩余空间全给末端外边距
        if (free_space < 0 and a.is_inline) return if (a.reversed) .{ free_space, 0 } else .{ 0, free_space };
        return .{ free_space / 2, free_space / 2 };
    }

    /// 边框盒的物理起点
    fn position(a: OofAxis, size: f32, margin: [2]f32) f32 {
        const r = a.imcb();
        const margin_box = size + margin[0] + margin[1];
        if (a.inset_start == null and a.inset_end == null) {
            // 静态对齐；safe 溢出按 IMCB 判断
            const sp = a.static_position;
            const off = if (sp.safe and margin_box > r[1] - r[0]) alignInLine(r[0], r[1], margin_box, a.startEdge()) else alignInLine(sp.start, sp.end, margin_box, sp.edge);
            return off + margin[0];
        }
        if (a.inset_end == null) return r[0] + margin[0];
        if (a.inset_start == null) return r[1] - size - margin[1];
        // auto 外边距已经吃掉了剩余空间
        if (a.margin_start == null or a.margin_end == null) return r[0] + margin[0];
        const imcb_size = r[1] - r[0];
        const edge = a.alignment.physicalEdge(a.reversed);
        const start = switch (a.safety) {
            .unsafe => alignInLine(r[0], r[1], margin_box, edge),
            .safe => alignInLine(r[0], r[1], margin_box, if (margin_box > imcb_size) a.startEdge() else edge),
            // 绝对定位盒子的默认溢出对齐（css-align-3 §4.4）
            .default => blk: {
                if (margin_box <= imcb_size or a.alignment == .normal) break :blk alignInLine(r[0], r[1], margin_box, edge);
                // 溢出限制区：IMCB 和包含块的外包围，滚动容器在可滚动方向上无限延伸
                var lim_lo = @min(r[0], 0);
                var lim_hi = @max(r[1], a.cb_size);
                if (a.is_scroll_axis) {
                    if (a.reversed) lim_lo = -inf else lim_hi = inf;
                }
                if (margin_box <= lim_hi - lim_lo) {
                    const s = alignInLine(r[0], r[1], margin_box, edge);
                    break :blk @max(@min(s, lim_hi - margin_box), lim_lo);
                }
                break :blk alignInLine(lim_lo, lim_hi, margin_box, a.startEdge());
            },
        };
        return start + margin[0];
    }
};

/// 按包含块给一个绝对定位盒子定尺寸和位置并记下布局（也返回它）
pub fn layoutBox(tree: anytype, child: NodeId, order: u32, st: *const Style, area_size: Size(f32), area_offset: Point(f32), direction: types.Direction, container_overflow: Point(types.Overflow), sp_x: StaticPosition, sp_y: StaticPosition) Error!Layout {
    const w = area_size.width;
    const h = area_size.height;
    const ratio = st.aspect_ratio;
    const margin: Rect(?f32) = .{ .left = st.margin.left.resolve(w), .right = st.margin.right.resolve(w), .top = st.margin.top.resolve(w), .bottom = st.margin.bottom.resolve(w) };
    const padding = types.resolveRectOrZero(st.padding, w);
    const border = types.resolveRectOrZero(st.border, w);
    const pb = padding.add(border).sumAxes();
    const adj = if (st.box_sizing == .content_box) pb else types.zero_size;
    const area_opt = Size(?f32){ .width = w, .height = h };

    const style_size = maybeAdd(types.applyAspectRatio(types.resolveSize(st.size, area_opt), ratio), adj);
    const min_size = maybeMax(types.orSize(maybeAdd(types.applyAspectRatio(types.resolveSize(st.min_size, area_opt), ratio), adj), .{ .width = pb.width, .height = pb.height }), pb);
    const max_size = maybeAdd(types.applyAspectRatio(types.resolveSize(st.max_size, area_opt), ratio), adj);
    var known = maybeClamp(style_size, min_size, max_size);

    // auto 对绝对定位盒子是 normal（不跟随包含块的 *-items）
    const justify_self = AlignSelf.normal;
    const align_self = resolveSelfRelative(st.align_self orelse .normal, st.direction, direction, false);
    const horizontal: OofAxis = .{
        .cb_size = w,
        .inset_start = st.inset.left.resolve(w),
        .inset_end = st.inset.right.resolve(w),
        .margin_start = margin.left,
        .margin_end = margin.right,
        .static_position = sp_x,
        .alignment = .fromResolved(justify_self),
        .safety = justify_self.safety,
        .is_inline = true,
        .reversed = direction.isRtl(),
        .is_scroll_axis = container_overflow.x.isScrollContainer(),
    };
    const vertical: OofAxis = .{
        .cb_size = h,
        .inset_start = st.inset.top.resolve(h),
        .inset_end = st.inset.bottom.resolve(h),
        .margin_start = margin.top,
        .margin_end = margin.bottom,
        .static_position = sp_y,
        .alignment = .fromResolved(align_self),
        .safety = align_self.safety,
        .is_inline = false,
        .reversed = false,
        .is_scroll_axis = container_overflow.y.isScrollContainer(),
    };
    const stretch_fit = Size(f32){ .width = horizontal.stretchFitSize(), .height = vertical.stretchFitSize() };
    const clamped_avail = maybeClamp(stretch_fit, min_size, max_size);
    const available_space = Size(AvailableSpace){ .width = .{ .definite = clamped_avail.width }, .height = .{ .definite = clamped_avail.height } };

    // 尺寸样式里的尺寸关键字；明确定了尺寸的方向优先于下面的自动尺寸
    if (st.size.width.isSizingKeyword() or st.size.height.isSizingKeyword()) {
        try resolveAbsoluteSizingKeywords(tree, child, &known, st.size, area_size, .{ .left = horizontal.inset_start, .right = horizontal.inset_end, .top = vertical.inset_start, .bottom = vertical.inset_end }, margin);
        known = maybeClamp(types.applyAspectRatio(known, ratio), min_size, max_size);
    }

    // 自动尺寸：两个偏移都不是 auto 且对齐是 stretch / normal 时是拉伸适配，否则 fit-content（下面量）。
    // 先定拉伸方向，好把另一边经宽高比转过去；块方向是依赖比例的方向
    const stretch_w = known.width == null and horizontal.isStretchSized();
    const stretch_h = known.height == null and vertical.isStretchSized();
    const both_explicit = horizontal.alignment == .stretch and vertical.alignment == .stretch;
    const stretch_ratio = if (stretch_w and stretch_h and both_explicit) null else ratio;
    if (stretch_w) {
        known.width = stretch_fit.width;
        known = maybeClamp(types.applyAspectRatio(known, stretch_ratio), min_size, max_size);
    }
    if (known.height == null and stretch_h) {
        known.height = stretch_fit.height;
        known = maybeClamp(types.applyAspectRatio(known, stretch_ratio), min_size, max_size);
    }

    const final_size = maybeClamp(if (known.width != null and known.height != null)
        Size(f32){ .width = known.width.?, .height = known.height.? }
    else blk: {
        const measured = try measureChildSizeBoth(tree, child, known, area_opt, available_space, .content_size);
        break :blk types.unwrapOrSize(known, measured);
    }, min_size, max_size);

    const out = try tree.computeChildLayout(child, .{ .known_dimensions = .{ .width = final_size.width, .height = final_size.height }, .parent_size = area_opt, .available_space = available_space, .sizing_mode = .content_size, .axis = .both, .run_mode = .perform_layout });

    const hm = horizontal.resolveMargins(final_size.width);
    const vm = vertical.resolveMargins(final_size.height);
    const layout: Layout = .{
        .order = order,
        .size = final_size,
        .scrollable_overflow = out.scrollable_overflow,
        .scrollbar_size = .{ .width = if (st.overflow.y == .scroll) st.scrollbar_width else 0, .height = if (st.overflow.x == .scroll) st.scrollbar_width else 0 },
        .location = .{ .x = horizontal.position(final_size.width, hm) + area_offset.x, .y = vertical.position(final_size.height, vm) + area_offset.y },
        .padding = padding,
        .border = border,
        .margin = .{ .left = hm[0], .right = hm[1], .top = vm[0], .bottom = vm[1] },
    };
    tree.setUnroundedLayout(child, layout);
    return layout;
}

/// 绝对定位盒子尺寸样式里的尺寸关键字：拉伸尺寸是包含块减掉偏移和外边距
fn resolveAbsoluteSizingKeywords(tree: anytype, node: NodeId, known: *Size(?f32), size_style: Size(types.Dimension), area_size: Size(f32), inset: Rect(?f32), margin: Rect(?f32)) Error!void {
    const stretch = Size(f32){
        .width = @max(area_size.width - (inset.left orelse 0) - (inset.right orelse 0) - (margin.left orelse 0) - (margin.right orelse 0), 0),
        .height = @max(area_size.height - (inset.top orelse 0) - (inset.bottom orelse 0) - (margin.top orelse 0) - (margin.bottom orelse 0), 0),
    };
    const area_opt = Size(?f32){ .width = area_size.width, .height = area_size.height };
    const kw = if (known.width == null) resolveSizingKeyword(size_style.width, stretch.width, area_size.width) else null;
    const kh = if (known.height == null) resolveSizingKeyword(size_style.height, stretch.height, area_size.height) else null;
    // 两个方向都要量时一次量完
    if (kw != null and kh != null and kw.? == .measure and kh.? == .measure) {
        const m = try measureChildSizeBoth(tree, node, types.none_size, area_opt, .{ .width = kw.?.measure, .height = kh.?.measure }, .content_size);
        known.* = .{ .width = m.width, .height = m.height };
        return;
    }
    if (kw) |r| known.width = switch (r) {
        .exact => |v| v,
        .measure => |a| try measureChildSize(tree, node, known.*, area_opt, .{ .width = a, .height = .{ .definite = stretch.height } }, .content_size, .horizontal),
    };
    if (kh) |r| known.height = switch (r) {
        .exact => |v| v,
        .measure => |a| try measureChildSize(tree, node, known.*, area_opt, .{ .width = .{ .definite = known.width orelse stretch.width }, .height = a }, .content_size, .vertical),
    };
}
