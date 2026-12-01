//! 网格的对齐：轨道按 align-content / justify-content 摆放、项目在格子里定尺寸和位置、
//! 绝对定位子节点的格子（它的包含块）。移植自 Taffy 0.16 `compute/grid/alignment.rs` 和
//! `mod.rs` 的 `resolve_absolute_grid_axis`（MIT）。
//!
//! 和 Taffy 不同：这里只排流内项目（绝对定位子节点由 root.zig 交给 absolute.zig），所以去掉了项目对齐里
//! 绝对定位的分支；没有替换元素；绝对定位的格子直接从轨道数组算（上游先存成 DetailedGridInfo 再算）。
const std = @import("std");
const types = @import("../types.zig");
const g = @import("types.zig");
const tree_mod = @import("../tree.zig");
const alignment = @import("../alignment.zig");
const Size = types.Size;
const Rect = types.Rect;
const Point = types.Point;
const Line = types.Line;
const AvailableSpace = types.AvailableSpace;
const AlignItems = types.AlignItems;
const AlignContent = types.AlignContent;
const AlignContentKeyword = types.AlignContentKeyword;
const GridTrack = g.GridTrack;
const TrackCounts = g.TrackCounts;
const NodeId = tree_mod.NodeId;
const Error = tree_mod.Error;

// ─── 轨道 ───

/// RTL 时轨道从右往左摆：起点 / 终点互换（stretch 当 end，保持上游的处理）
fn reversedKeyword(k: AlignContentKeyword) AlignContentKeyword {
    return switch (k) {
        .start => .end,
        .end => .start,
        .flex_start => .flex_end,
        .flex_end => .flex_start,
        .stretch => .end,
        .normal, .center, .space_between, .space_evenly, .space_around => k,
    };
}

/// 按 align-content（行）/ justify-content（列）给每条轨道（含间隙）定偏移（相对容器边框盒）。
/// 间隙已经是轨道，所以对齐时不再加 gap；轨道按逻辑次序存，reversed（RTL）时从右往左排
pub fn alignTracks(content_box_size: f32, padding_start: f32, border_start: f32, tracks: []GridTrack, style: AlignContent, reversed: bool) void {
    var used: f32 = 0;
    for (tracks) |t| used += t.base_size;
    const free_space = content_box_size - used;
    // 不算间隙、不算折叠的轨道数
    var num_tracks: usize = 0;
    var i: usize = 1;
    while (i < tracks.len) : (i += 2) num_tracks += @intFromBool(!tracks[i].is_collapsed);

    var mode = alignment.applyAlignmentFallback(free_space, num_tracks, style);
    if (reversed) mode = reversedKeyword(mode);
    // 全部折叠时没有轨道拿对齐偏移，网格线本身仍要对齐（如 RTL 时靠右）
    const empty_offset: f32 = if (num_tracks == 0) alignment.computeAlignmentOffset(free_space, num_tracks, 0, mode, false, true) else 0;

    var total = padding_start + border_start + empty_offset;
    var seen = false;
    for (0..tracks.len) |k| {
        const t = &tracks[if (reversed) tracks.len - 1 - k else k];
        // 轨道数组长度是奇数、两头是间隙，倒着数奇偶性不变
        const is_track = k % 2 == 1 and !t.is_collapsed;
        const offset: f32 = if (is_track) alignment.computeAlignmentOffset(free_space, num_tracks, 0, mode, false, !seen) else 0;
        t.offset = total + offset;
        total += offset + t.base_size;
        if (is_track) seen = true;
    }
}

// ─── 项目 ───

pub const ItemResult = struct {
    /// 对容器可滚动溢出区的贡献（容器内边距盒坐标）
    overflow: Rect(f32),
    /// 不含相对偏移的 y（容器基线用）
    y: f32,
    height: f32,
    baseline: ?f32,
};

/// 给一个流内项目在它的格子里定尺寸和位置并记下布局。百分比按格子解析（上下外边距也按格子的宽）
pub fn alignAndPositionItem(
    tree: anytype,
    node: NodeId,
    order: u32,
    area: Rect(f32),
    container_justify_items: AlignItems,
    container_align_items: AlignItems,
    baseline_shim: f32,
    direction: types.Direction,
    padding_box_inset: Rect(f32),
    overflow_container: types.OverflowContainer,
) Error!ItemResult {
    const cb = Size(f32){ .width = area.right - area.left, .height = area.bottom - area.top };
    const cb_opt = Size(?f32){ .width = cb.width, .height = cb.height };
    const st = tree.style(node);
    const ratio = st.aspect_ratio;
    // 自己没写就跟随容器的 justify-items / align-items，再按自己的方向解析 self-start / self-end（只有行内方向会翻）
    const justify_self = alignment.resolveSelfRelative(st.justify_self orelse container_justify_items, st.direction, direction, true);
    const align_self = alignment.resolveSelfRelative(st.align_self orelse container_align_items, st.direction, direction, false);

    const inset_h = Line(?f32){ .start = st.inset.left.resolve(cb.width), .end = st.inset.right.resolve(cb.width) };
    const inset_v = Line(?f32){ .start = st.inset.top.resolve(cb.height), .end = st.inset.bottom.resolve(cb.height) };
    const padding = types.resolveRectOrZero(st.padding, cb.width);
    const border = types.resolveRectOrZero(st.border, cb.width);
    const pb = padding.add(border).sumAxes();
    const adj = if (st.box_sizing == .content_box) pb else types.zero_size;
    const pb_opt = Size(?f32){ .width = pb.width, .height = pb.height };

    const inherent = types.maybeAdd(types.applyAspectRatio(types.resolveSize(st.size, cb_opt), ratio), adj);
    const min_size = types.applyAspectRatio(types.maybeMax(types.orSize(types.maybeAdd(types.resolveSize(st.min_size, cb_opt), adj), pb_opt), pb), ratio);
    const max_size = types.maybeAdd(types.applyAspectRatio(types.resolveSize(st.max_size, cb_opt), ratio), adj);

    // normal：定了尺寸（或写了尺寸关键字、高度方向有宽高比）按 start，否则 stretch（css-grid-1 §6.6）
    const h_align: AlignItems = if (justify_self.keyword == .normal)
        (if (inherent.width != null or st.size.width.isSizingKeyword()) .start else .stretch)
    else
        justify_self;
    const v_align: AlignItems = if (align_self.keyword == .normal)
        (if (inherent.height != null or st.size.height.isSizingKeyword() or ratio != null) .start else .stretch)
    else
        align_self;

    // 规范如此：上下外边距也按格子的宽解析
    const margin = Rect(?f32){ .left = st.margin.left.resolve(cb.width), .right = st.margin.right.resolve(cb.width), .top = st.margin.top.resolve(cb.width), .bottom = st.margin.bottom.resolve(cb.width) };
    const minus_margins = Size(f32){
        .width = @max(cb.width - (margin.left orelse 0) - (margin.right orelse 0), 0),
        .height = @max(cb.height - (margin.top orelse 0) - (margin.bottom orelse 0) - baseline_shim, 0),
    };

    // 尺寸关键字：直接是尺寸，或在对应的可用空间约束下量
    const kw_w = if (inherent.width == null) tree_mod.resolveSizingKeyword(st.size.width, minus_margins.width, cb.width) else null;
    const kw_h = if (inherent.height == null) tree_mod.resolveSizingKeyword(st.size.height, minus_margins.height, cb.height) else null;
    var both_measured = types.none_size;
    if (kw_w != null and kw_h != null and kw_w.? == .measure and kw_h.? == .measure) {
        const m = try tree_mod.measureChildSizeBoth(tree, node, types.none_size, cb_opt, .{ .width = kw_w.?.measure, .height = kw_h.?.measure }, .inherent_size);
        both_measured = .{ .width = m.width, .height = m.height };
    }

    var width: ?f32 = inherent.width orelse blk: {
        if (kw_w) |r| break :blk switch (r) {
            .exact => |v| v,
            .measure => |a| both_measured.width orelse try tree_mod.measureChildSize(tree, node, types.none_size, cb_opt, .{ .width = a, .height = .{ .definite = minus_margins.height } }, .inherent_size, .horizontal),
        };
        // stretch 且这个方向没有 auto 外边距：撑满格子
        if (margin.left != null and margin.right != null and h_align.eql(.stretch)) break :blk minus_margins.width;
        break :blk null;
    };
    // 拉伸之后再套一次宽高比
    var sz = types.applyAspectRatio(.{ .width = width, .height = inherent.height }, ratio);
    width = sz.width;
    const height: ?f32 = sz.height orelse blk: {
        if (kw_h) |r| break :blk switch (r) {
            .exact => |v| v,
            .measure => |a| both_measured.height orelse try tree_mod.measureChildSize(tree, node, .{ .width = width, .height = null }, cb_opt, .{ .width = .{ .definite = width orelse minus_margins.width }, .height = a }, .inherent_size, .vertical),
        };
        if (margin.top != null and margin.bottom != null and v_align.eql(.stretch)) break :blk minus_margins.height;
        break :blk null;
    };
    sz = types.maybeClamp(types.applyAspectRatio(.{ .width = width, .height = height }, ratio), min_size, max_size);

    const avail = Size(AvailableSpace){ .width = .{ .definite = minus_margins.width }, .height = .{ .definite = minus_margins.height } };
    const out = try tree.computeChildLayout(node, .{ .known_dimensions = sz, .parent_size = cb_opt, .available_space = avail, .sizing_mode = .inherent_size, .axis = .both, .run_mode = .perform_layout });
    const final = types.maybeClamp(types.unwrapOrSize(sz, out.size), min_size, max_size);

    const x = alignItemWithinArea(.{ .start = area.left, .end = area.right }, h_align, final.width, .{ .start = margin.left, .end = margin.right }, 0, direction);
    const y = alignItemWithinArea(.{ .start = area.top, .end = area.bottom }, v_align, final.height, .{ .start = margin.top, .end = margin.bottom }, baseline_shim, .ltr);
    // 相对偏移挪动项目，但不影响容器的基线（基线用不含偏移的 y）
    const loc = Point(f32){ .x = x.position + relativeOffset(st.position, inset_h, direction), .y = y.position + relativeOffset(st.position, inset_v, .ltr) };
    const resolved_margin: Rect(f32) = .{ .left = x.margin.start, .right = x.margin.end, .top = y.margin.start, .bottom = y.margin.end };

    tree.setUnroundedLayout(node, .{
        .order = order,
        .location = loc,
        .size = final,
        .scrollable_overflow = out.scrollable_overflow,
        .scrollbar_size = .{ .width = if (st.overflow.y == .scroll) st.scrollbar_width else 0, .height = if (st.overflow.x == .scroll) st.scrollbar_width else 0 },
        .padding = padding,
        .border = border,
        .margin = resolved_margin,
    });

    const in_padding_box = Point(f32){ .x = loc.x - padding_box_inset.left, .y = loc.y - padding_box_inset.top };
    return .{
        .overflow = types.overflowContribution(in_padding_box, final, out.scrollable_overflow.rect, border, st.overflow, overflow_container, resolved_margin),
        .y = y.position,
        .height = final.height,
        .baseline = alignment.childFirstBaseline(out.baselines.first, final.height, st.overflow.y),
    };
}

/// 一个方向上在格子里对齐：返回边框盒起点和解析后的外边距（auto 外边距平分剩余空间）
fn alignItemWithinArea(area: Line(f32), a: AlignItems, size: f32, margin: Line(?f32), baseline_shim: f32, direction: types.Direction) struct { position: f32, margin: Line(f32) } {
    const fixed = Line(f32){ .start = (margin.start orelse 0) + baseline_shim, .end = margin.end orelse 0 };
    const area_size = @max(area.end - area.start, 0);
    const free_space = @max(area_size - size - fixed.start - fixed.end, 0);
    const auto_count: f32 = @floatFromInt(@as(u2, @intFromBool(margin.start == null)) + @intFromBool(margin.end == null));
    const auto_size = if (auto_count > 0) free_space / auto_count else 0;
    const m = Line(f32){ .start = (margin.start orelse auto_size) + baseline_shim, .end = margin.end orelse auto_size };

    const overflows = size + fixed.start + fixed.end > area_size;
    const offset: f32 = switch (alignment.resolveSelfAlignmentSafety(a, overflows)) {
        // 基线对齐靠垫片实现，这里按 start
        .start, .flex_start, .baseline, .stretch => if (direction.isRtl()) area_size - size - m.end else m.start,
        .end, .flex_end => if (direction.isRtl()) m.start else area_size - size - m.end,
        .center => (area_size - size + m.start - m.end) / 2,
        // normal 已经解析掉，self-start / self-end 已按项目自己的方向换成 start / end
        .normal, .self_start, .self_end => unreachable,
    };
    return .{ .position = area.start + offset, .margin = m };
}

/// position: relative 在一个方向上的偏移
fn relativeOffset(position: types.Position, inset: Line(?f32), direction: types.Direction) f32 {
    if (position != .relative) return 0;
    const v = if (direction.isRtl()) (if (inset.end) |e| -e else inset.start) else (inset.start orelse if (inset.end) |e| -e else null);
    return v orelse 0;
}

// ─── 绝对定位子节点的格子 ───

/// 绝对定位子节点在一个方向上的格子（物理坐标，相对容器边框盒）：
/// 放置解析成两条网格线，网格外的线当 auto；作起点的线取它后面那条轨道的起边，作终点的线取它前面那条轨道的终边；
/// auto 的一端取内边距盒的边。reversed（RTL）时轨道物理上从右往左
pub fn absoluteGridAxis(placement: Line(types.GridPlacement), counts: TrackCounts, tracks: []const GridTrack, padding_start: f32, padding_end: f32, reversed: bool) Line(f32) {
    const min_line: g.Oz = -@as(g.Oz, @intCast(counts.negative_implicit));
    const max_line: g.Oz = @intCast(counts.explicit + counts.positive_implicit);
    const lines = g.resolveAbsolutelyPositionedGridTracks(g.ozLine(placement, counts.explicit));
    // 线 → 后面那条轨道的序号（只数轨道，不数间隙）
    const Index = struct {
        fn of(l: ?g.Oz, c: TrackCounts, lo: g.Oz, hi: g.Oz) ?usize {
            const v = l orelse return null;
            if (v < lo or v > hi) return null;
            return (c.tryTrackVecIndex(v) orelse return null) / 2;
        }
    };
    const start_line = Index.of(lines.start, counts, min_line, max_line);
    const end_line = Index.of(lines.end, counts, min_line, max_line);
    const n = tracks.len / 2;
    // 没有轨道时这个方向只有一条网格线，位置是对齐后那条间隙的偏移
    const empty_line: ?f32 = if (n == 0 and tracks.len > 0) tracks[0].offset else null;

    const start_pos: f32 = blk: {
        const k = start_line orelse break :blk if (reversed) padding_end else padding_start;
        if (k < n) break :blk trackEdge(tracks, k, true, reversed);
        if (n > 0) break :blk physicalEdge(tracks, n - 1, !reversed);
        break :blk empty_line orelse (if (reversed) padding_end else padding_start);
    };
    const end_pos: f32 = blk: {
        const k = end_line orelse break :blk if (reversed) padding_start else padding_end;
        if (k >= 1 and k - 1 < n) break :blk trackEdge(tracks, k - 1, false, reversed);
        if (n > 0) break :blk physicalEdge(tracks, 0, reversed);
        break :blk empty_line orelse (if (reversed) padding_start else padding_end);
    };
    // 两条线落反了（终点在起点前）：格子尺寸为 0，贴在逻辑起点
    return if (reversed) .{ .start = @min(start_pos, end_pos), .end = start_pos } else .{ .start = start_pos, .end = @max(start_pos, end_pos) };
}

/// 第 k 条轨道（只数轨道）的物理左边（hi 为假）或右边
fn physicalEdge(tracks: []const GridTrack, k: usize, hi: bool) f32 {
    const t = tracks[2 * k + 1];
    return if (hi) t.offset + t.base_size else t.offset;
}

/// 作起点（is_start）或终点的第 k 条轨道的边。k 落在一段 auto-fit 折叠的轨道里时，折叠轨道两边的间隙是重叠的：
/// 起点取这段后面那条轨道、终点取前面那条（Chrome 的做法）
fn trackEdge(tracks: []const GridTrack, k: usize, is_start: bool, reversed: bool) f32 {
    var idx = k;
    if (tracks[2 * k + 1].is_collapsed) {
        const n = tracks.len / 2;
        var lo = k;
        while (lo > 0 and tracks[2 * (lo - 1) + 1].is_collapsed) lo -= 1;
        var hi = k + 1;
        while (hi < n and tracks[2 * hi + 1].is_collapsed) hi += 1;
        if (is_start) {
            if (hi < n) idx = hi;
        } else if (lo > 0) idx = lo - 1;
    }
    // 起点取逻辑起边、终点取逻辑终边；RTL 时逻辑起边是物理右边
    return physicalEdge(tracks, idx, is_start == reversed);
}

test "轨道对齐：center 把剩余空间分到两头，RTL 从右往左" {
    const lp = types.LengthPercentage{ .length = 0 };
    var tracks = [_]GridTrack{ .gutter(lp), .track(.auto, .auto), .gutter(lp), .track(.auto, .auto), .gutter(lp) };
    tracks[1].base_size = 10;
    tracks[3].base_size = 20;
    alignTracks(100, 5, 0, &tracks, .{ .keyword = .center }, false);
    try std.testing.expectEqual(@as(f32, 40), tracks[1].offset);
    try std.testing.expectEqual(@as(f32, 50), tracks[3].offset);
    alignTracks(100, 0, 0, &tracks, .{ .keyword = .start }, true);
    // RTL 的 start 在右边：第一条轨道（10 宽）贴右边
    try std.testing.expectEqual(@as(f32, 90), tracks[1].offset);
    try std.testing.expectEqual(@as(f32, 70), tracks[3].offset);
}
