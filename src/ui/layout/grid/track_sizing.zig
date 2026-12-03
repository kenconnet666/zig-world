//! 轨道尺寸算法（规范 §11.4～11.8）：初始化轨道尺寸、按内容定尺寸（项目的贡献分配到跨过的轨道）、
//! 把剩余空间分给有限的增长上限、展开弹性轨道（fr）、拉伸 auto 轨道。间隙当作固定尺寸的空轨道。
//! 移植自 Taffy 0.16 `compute/grid/track_sizing.rs`（MIT）。
const std = @import("std");
const types = @import("../types.zig");
const g = @import("types.zig");
const Size = types.Size;
const AbsoluteAxis = types.AbsoluteAxis;
const AvailableSpace = types.AvailableSpace;
const AlignContent = types.AlignContent;
const GridTrack = g.GridTrack;
const GridItem = g.GridItem;
const TrackCounts = g.TrackCounts;
const Error = @import("../tree.zig").Error;
const inf = std.math.inf(f32);

/// 量一个方向时，另一个方向的轨道尺寸怎么估计
pub const Estimate = enum {
    /// max 是确定值时用它（量列时估计行）
    max_definite,
    /// 用已经算出的基础尺寸（量行时估计列、重算时）
    base_size,

    pub fn f(e: Estimate, t: GridTrack, basis: ?f32) ?f32 {
        return switch (e) {
            .max_definite => t.max.definiteValue(basis),
            .base_size => t.base_size,
        };
    }
};

/// 量另一个方向的估计尺寸时，按 align-content / justify-content 给每条内部间隙加的量
/// （容器和那个方向的轨道都有确定尺寸时才有意义）
pub fn alignmentGutterAdjustment(alignment: AlignContent, axis_inner_size: ?f32, estimate: Estimate, tracks: []const GridTrack) f32 {
    if (tracks.len <= 1) return 0;
    // 项目从不跨最外面的间隙：start / end 一样处理
    const outer: usize = switch (alignment.keyword) {
        .start, .flex_start, .end, .flex_end, .center, .space_around, .space_evenly => 1,
        .normal, .stretch, .space_between => 0,
    };
    const inner: usize = switch (alignment.keyword) {
        .space_between, .space_evenly => 1,
        .space_around => 2,
        else => 0,
    };
    if (inner == 0) return 0;
    const size = axis_inner_size orelse return 0;
    var sum: f32 = 0;
    for (tracks) |t| sum += estimate.f(t, size) orelse {
        sum = size;
        break;
    };
    const free = @max(0, size - sum);
    const weighted = ((tracks.len - 3) / 2) * inner + 2 * outer;
    return free / @as(f32, @floatFromInt(weighted)) * @as(f32, @floatFromInt(inner));
}

/// 原点为零的放置 → 轨道数组的下标
pub fn resolveItemTrackIndexes(items: []GridItem, columns: TrackCounts, rows: TrackCounts) void {
    for (items) |*it| {
        it.column_indexes = .{ .start = @intCast(columns.trackVecIndex(it.column.start)), .end = @intCast(columns.trackVecIndex(it.column.end)) };
        it.row_indexes = .{ .start = @intCast(rows.trackVecIndex(it.row.start)), .end = @intCast(rows.trackVecIndex(it.row.end)) };
    }
}

/// 每个项目在两个方向上跨没跨弹性轨道、内容尺寸的轨道
pub fn determineIfItemCrossesFlexibleOrIntrinsicTracks(items: []GridItem, columns: []const GridTrack, rows: []const GridTrack) void {
    for (items) |*it| {
        it.crosses_flexible_column = false;
        it.crosses_intrinsic_column = false;
        it.crosses_flexible_row = false;
        it.crosses_intrinsic_row = false;
        for (it.spannedTracks(.horizontal, columns)) |t| {
            it.crosses_flexible_column = it.crosses_flexible_column or t.isFlexible();
            it.crosses_intrinsic_column = it.crosses_intrinsic_column or t.hasIntrinsicSizingFunction();
        }
        for (it.spannedTracks(.vertical, rows)) |t| {
            it.crosses_flexible_row = it.crosses_flexible_row or t.isFlexible();
            it.crosses_intrinsic_row = it.crosses_intrinsic_row or t.hasIntrinsicSizingFunction();
        }
    }
}

/// 量项目贡献时要的东西（同上游 IntrinsicSizeMeasurer）
fn Measurer(comptime Tree: type) type {
    return struct {
        tree: Tree,
        other_tracks: []const GridTrack,
        estimate: Estimate,
        axis: AbsoluteAxis,
        inner_node_size: Size(?f32),

        const Self = @This();

        fn gridAreaSize(m: *Self, it: *GridItem, axis_tracks: []const GridTrack) Size(?f32) {
            return it.gridAreaSizeCached(m.axis, axis_tracks, m.other_tracks, m.inner_node_size, m.estimate);
        }
        fn minContent(m: *Self, it: *GridItem, axis_tracks: []const GridTrack) Error!f32 {
            const area = m.gridAreaSize(it, axis_tracks);
            var avail = area;
            avail.set(m.axis, null);
            const margins = it.marginsAxisSumsWithBaselineShims(avail.width);
            return (try it.minContentContributionCached(m.tree, m.axis, area, avail)) + margins.get(m.axis);
        }
        fn maxContent(m: *Self, it: *GridItem, axis_tracks: []const GridTrack) Error!f32 {
            const area = m.gridAreaSize(it, axis_tracks);
            var avail = area;
            avail.set(m.axis, null);
            const margins = it.marginsAxisSumsWithBaselineShims(avail.width);
            return (try it.maxContentContributionCached(m.tree, m.axis, area, avail)) + margins.get(m.axis);
        }
        fn minimum(m: *Self, it: *GridItem, axis_tracks: []const GridTrack) Error!f32 {
            const area = m.gridAreaSize(it, axis_tracks);
            var avail = area;
            avail.set(m.axis, null);
            const margins = it.marginsAxisSumsWithBaselineShims(avail.width);
            return (try it.minimumContributionCached(m.tree, m.axis, axis_tracks, area, m.inner_node_size)) + margins.get(m.axis);
        }
    };
}

/// 轨道尺寸算法。has_baseline_aligned_item 只在量列（行内方向）时生效；
/// table_columns：富余宽度按 HTML 表格（table-layout: auto）分，见 maximiseTableTracks / stretchTableTracks
pub fn trackSizingAlgorithm(
    tree: anytype,
    a: std.mem.Allocator,
    axis: AbsoluteAxis,
    axis_min_size: ?f32,
    axis_max_size: ?f32,
    axis_alignment: AlignContent,
    other_axis_alignment: AlignContent,
    available_grid_space: Size(AvailableSpace),
    inner_node_size: Size(?f32),
    axis_tracks: []GridTrack,
    other_tracks: []GridTrack,
    items: []GridItem,
    estimate: Estimate,
    has_baseline_aligned_item: bool,
    table_columns: bool,
) Error!void {
    // 11.4 初始化
    const percentage_basis = inner_node_size.get(axis) orelse axis_min_size;
    initializeTrackSizes(axis_tracks, percentage_basis);
    const axis_inner = inner_node_size.get(axis);
    for (axis_tracks) |*t| t.resolveFitContentLimit(axis_inner);
    // 11.5.1 基线对齐的垫片
    if (has_baseline_aligned_item) try resolveItemBaselines(tree, a, axis, items, inner_node_size);
    // 所有轨道的 min 都是固定值、基础尺寸等于增长上限：尺寸已经定了（min 是内容尺寸的轨道还能长过固定上限，不能跳）
    var all_final = true;
    for (axis_tracks) |t| {
        if (!(t.base_size == t.growth_limit and t.min.definiteValue(percentage_basis) != null)) {
            all_final = false;
            break;
        }
    }
    if (all_final) return;

    // 量另一个方向的估计尺寸时，按对齐方式给内部间隙加的量
    const adj = alignmentGutterAdjustment(other_axis_alignment, inner_node_size.get(axis.other()), estimate, other_tracks);
    if (other_tracks.len > 3) {
        var k: usize = 2;
        while (k < other_tracks.len) : (k += 2) other_tracks[k].content_alignment_adjustment = adj;
    }

    // 11.5 按内容定尺寸
    try resolveIntrinsicTrackSizes(tree, a, axis, axis_tracks, other_tracks, items, available_grid_space.get(axis), inner_node_size, estimate);
    // 11.6 把剩余空间分给有限的增长上限
    if (table_columns) maximiseTableTracks(axis_tracks, available_grid_space.get(axis)) else maximiseTracks(axis_tracks, available_grid_space.get(axis));

    // 最后两步（展开 fr、拉伸 auto）只往容器自己的尺寸（样式给的或父节点拉伸给的）里长，不往随便什么可用空间里长：
    // 内部尺寸不确定时把确定的可用空间当 max-content；块方向的 min-content 也当 max-content（网格容器的块方向 min-content 就是 max-content）
    const expansion: AvailableSpace = if (axis_inner) |s| .{ .definite = s } else switch (available_grid_space.get(axis)) {
        .min_content => if (axis == .horizontal) .min_content else .max_content,
        else => .max_content,
    };
    // 11.7 展开弹性轨道
    try expandFlexibleTracks(tree, axis, axis_tracks, other_tracks, items, axis_min_size, axis_max_size, expansion, inner_node_size, estimate);
    // 11.8 拉伸 auto 轨道
    if (axis_alignment.keyword == .stretch and axis_alignment.safety == .default) {
        if (table_columns) stretchTableTracks(axis_tracks, axis_min_size, expansion) else stretchAutoTracks(axis_tracks, axis_min_size, expansion);
    }
}

fn initializeTrackSizes(tracks: []GridTrack, basis: ?f32) void {
    for (tracks) |*t| {
        // min 是固定值：解析成长度当初始基础尺寸；内容尺寸：0
        t.base_size = t.min.definiteValue(basis) orelse 0;
        // max 是固定值：初始增长上限；内容尺寸或弹性：无穷大
        t.growth_limit = t.max.definiteValue(basis) orelse inf;
        if (t.growth_limit < t.base_size) t.growth_limit = t.base_size;
    }
}

/// 11.5.1 基线对齐的项目：同一行里参加基线对齐的项目按外边距盒顶到基线的距离对齐，补成垫片
fn resolveItemBaselines(tree: anytype, a: std.mem.Allocator, axis: AbsoluteAxis, items: []GridItem, inner_node_size: Size(?f32)) Error!void {
    const other = axis.other();
    const ptrs = try a.alloc(*GridItem, items.len);
    for (items, ptrs) |*it, *p| p.* = it;
    std.sort.pdq(*GridItem, ptrs, other, struct {
        fn lt(o: AbsoluteAxis, x: *GridItem, y: *GridItem) bool {
            return x.placement(o).start < y.placement(o).start;
        }
    }.lt);
    var i: usize = 0;
    while (i < ptrs.len) {
        const row = ptrs[i].placement(other).start;
        var j = i;
        while (j < ptrs.len and ptrs[j].placement(other).start == row) j += 1;
        const row_items = ptrs[i..j];
        i = j;
        var count: usize = 0;
        for (row_items) |it| count += @intFromBool(it.participatesInBaselineAlignment());
        // 一行里只有一个或没有：基线对齐什么也不做
        if (count <= 1) continue;
        for (row_items) |it| {
            if (!it.participatesInBaselineAlignment()) continue;
            const out = try tree.computeChildLayout(it.node, .{ .known_dimensions = types.none_size, .parent_size = inner_node_size, .available_space = types.min_content_size, .sizing_mode = .inherent_size, .axis = .both, .run_mode = .perform_layout });
            const h = out.size.height;
            it.baseline = @import("../alignment.zig").childFirstBaseline(out.baselines.first, h, it.overflow.y) orelse h;
        }
        var max_baseline: f32 = -inf;
        for (row_items) |it| if (it.participatesInBaselineAlignment()) {
            max_baseline = @max(max_baseline, (it.baseline orelse 0) + it.margin.top.resolveOrZero(inner_node_size.width));
        };
        for (row_items) |it| if (it.participatesInBaselineAlignment()) {
            it.baseline_shim = max_baseline - ((it.baseline orelse 0) + it.margin.top.resolveOrZero(inner_node_size.width));
            it.known_dimensions_cache = null;
        };
    }
}

/// 11.5 按内容定尺寸
fn resolveIntrinsicTrackSizes(tree: anytype, a: std.mem.Allocator, axis: AbsoluteAxis, axis_tracks: []GridTrack, other_tracks: []const GridTrack, items: []GridItem, axis_space: AvailableSpace, inner_node_size: Size(?f32), estimate: Estimate) Error!void {
    // 按跨的轨道数从少到多处理；跨了弹性轨道的放最后一批一起处理（批内顺序不影响结果）
    const sorted = try a.alloc(*GridItem, items.len);
    var front: usize = 0;
    var back: usize = items.len;
    var needs_sort = false;
    for (items) |*it| {
        if (it.crossesFlexibleTrack(axis)) {
            back -= 1;
            sorted[back] = it;
        } else {
            needs_sort = needs_sort or it.spanCount(axis) > 1;
            sorted[front] = it;
            front += 1;
        }
    }
    // 上游的 FrontBackVecBuilder：弹性的一批按原顺序
    std.mem.reverse(*GridItem, sorted[front..]);
    if (needs_sort) std.sort.insertion(*GridItem, sorted[0..front], axis, struct {
        fn lt(ax: AbsoluteAxis, x: *GridItem, y: *GridItem) bool {
            return x.spanCount(ax) < y.spanCount(ax);
        }
    }.lt);

    const axis_inner = inner_node_size.get(axis);
    var m: Measurer(@TypeOf(tree)) = .{ .tree = tree, .other_tracks = other_tracks, .estimate = estimate, .axis = axis, .inner_node_size = inner_node_size };

    var offset: usize = 0;
    while (offset < sorted.len) {
        const first = sorted[offset];
        const batch_span = first.spanCount(axis);
        const is_flex = first.crossesFlexibleTrack(axis);
        var end = sorted.len;
        if (!is_flex) {
            end = offset;
            while (end < sorted.len and !sorted[end].crossesFlexibleTrack(axis) and sorted[end].spanCount(axis) <= batch_span) end += 1;
        }
        const batch = sorted[offset..end];
        offset = end;

        // 2. 只跨一条轨道的（不是弹性轨道）：简化的做法
        if (!is_flex and batch_span == 1) {
            for (batch) |it| {
                const ti = @as(usize, it.placementIndexes(axis).start) + 1;
                const track = axis_tracks[ti];
                const new_base: f32 = switch (track.min) {
                    .min_content => @max(track.base_size, try m.minContent(it, axis_tracks)),
                    .max_content => @max(track.base_size, try m.maxContent(it, axis_tracks)),
                    else => if (track.min.behavesAsAuto(axis_inner)) blk: {
                        // 怪癖：规范说在 min / max-content 约束下用受限的 min-content 贡献代替最小贡献，
                        // 但浏览器只对不是滚动容器的项目这么做（滚动容器的自动最小尺寸 0 优先）
                        const space: f32 = switch (axis_space) {
                            .min_content, .max_content => if (!it.overflow.get(axis).isScrollContainer()) s: {
                                const minimum = try m.minimum(it, axis_tracks);
                                const mc = try m.minContent(it, axis_tracks);
                                const limit = track.max.definiteLimit(axis_inner);
                                break :s @max(if (limit) |l| @min(mc, l) else mc, minimum);
                            } else try m.minimum(it, axis_tracks),
                            else => try m.minimum(it, axis_tracks),
                        };
                        break :blk @max(track.base_size, space);
                    } else track.base_size,
                };
                axis_tracks[ti].base_size = new_base;
                // 增长上限：贡献会调到子节点，只在用到时才算；内容尺寸轨道里的项目都算一下 min-content 贡献
                //（后面判断要不要重算列宽时要和这里缓存的比）
                const t2 = axis_tracks[ti];
                const mc: ?f32 = if (t2.hasIntrinsicSizingFunction()) try m.minContent(it, axis_tracks) else null;
                const planned: ?f32 = if (t2.max.isFitContent()) p: {
                    const maxc = @min(try m.maxContent(it, axis_tracks), t2.fit_content_limit);
                    break :p if (mc != null and !it.overflow.get(axis).isScrollContainer()) @max(mc.?, maxc) else maxc;
                } else if (t2.max.isMaxContentAlike() or (t2.max.usesPercentage() and axis_inner == null))
                    try m.maxContent(it, axis_tracks)
                else if (t2.max.isIntrinsic()) mc else null;
                if (planned) |p| axis_tracks[ti].growth_limit_planned_increase = @max(axis_tracks[ti].growth_limit_planned_increase, p);
            }
            for (axis_tracks) |*t| {
                if (t.growth_limit_planned_increase > 0) t.growth_limit = if (t.growth_limit == inf) t.growth_limit_planned_increase else @max(t.growth_limit, t.growth_limit_planned_increase);
                t.infinitely_growable = false;
                t.growth_limit_planned_increase = 0;
                if (t.growth_limit < t.base_size) t.growth_limit = t.base_size;
            }
            continue;
        }

        // 1. 内容尺寸的下限：按最小贡献给 min 是内容尺寸的轨道加基础尺寸
        for (batch) |it| {
            if (!it.crossesIntrinsicTrack(axis)) continue;
            const space: f32 = switch (axis_space) {
                .min_content, .max_content => if (!it.overflow.get(axis).isScrollContainer()) s: {
                    const minimum = try m.minimum(it, axis_tracks);
                    const mc = try m.minContent(it, axis_tracks);
                    const limit = it.spannedTrackLimit(axis, axis_tracks, axis_inner);
                    const limited = @max(if (limit) |l| @min(mc, l) else mc, minimum);
                    // 跨弹性轨道的项目：浏览器按跨过的 fr 之和（不超过 1）的比例把超出非弹性轨道的部分交给弹性轨道，
                    // 最小贡献兜底（Grid 2 §12.5；0fr 到 1fr 的折叠动画靠它）
                    if (is_flex) {
                        const spanned = it.spannedTracks(axis, axis_tracks);
                        var inflexible: f32 = 0;
                        for (spanned) |t| if (!t.isFlexible()) {
                            inflexible += t.base_size;
                        };
                        const scale = @min(crossedFlexFactorSum(spanned), 1);
                        break :s @max(minimum, inflexible + @max(limited - inflexible, 0) * scale);
                    }
                    break :s limited;
                } else try m.minimum(it, axis_tracks),
                else => try m.minimum(it, axis_tracks),
            };
            if (space > 0) {
                const r = it.trackRangeExcludingLines(axis);
                const affected: Affected = .{ .kind = .intrinsic_min, .basis = axis_inner };
                distributeItemSpaceToBaseSize(is_flex, space, axis_tracks[r.start..r.end], affected, if (it.overflow.get(axis).isScrollContainer()) .fit_content_limited_growth_limit else .growth_limit, .minimum);
            }
        }
        flushPlannedBaseSizeIncreases(axis_tracks);

        // 2. 基于内容的下限：min 是 min-content / max-content 的轨道按 min-content 贡献加
        for (batch) |it| {
            if (!spansMatching(it, axis, axis_tracks, .{ .kind = .min_or_max_content_min })) continue;
            const space = try m.minContent(it, axis_tracks);
            if (space > 0) {
                const r = it.trackRangeExcludingLines(axis);
                distributeItemSpaceToBaseSize(is_flex, space, axis_tracks[r.start..r.end], .{ .kind = .min_or_max_content_min }, if (it.overflow.get(axis).isScrollContainer()) .fit_content_limited_growth_limit else .growth_limit, .minimum);
            }
        }
        flushPlannedBaseSizeIncreases(axis_tracks);

        // 3. max-content 的下限：容器在 max-content 约束下时，min 是 auto 或 max-content 的轨道按受限的 max-content 贡献加
        if (axis_space == .max_content) {
            for (batch) |it| {
                if (!spansMatching(it, axis, axis_tracks, .{ .kind = .auto_or_max_content_min })) continue;
                const maxc = try m.maxContent(it, axis_tracks);
                const limit = it.spannedTrackLimit(axis, axis_tracks, axis_inner);
                var space = if (limit) |l| @min(maxc, l) else maxc;
                // 同上：超出非弹性轨道的部分按跨过的 fr 之和（不超过 1）缩放
                if (is_flex) {
                    const spanned = it.spannedTracks(axis, axis_tracks);
                    var inflexible: f32 = 0;
                    for (spanned) |t| if (!t.isFlexible()) {
                        inflexible += t.base_size;
                    };
                    const scale = @min(crossedFlexFactorSum(spanned), 1);
                    space = inflexible + @max(space - inflexible, 0) * scale;
                }
                if (space > 0) {
                    const r = it.trackRangeExcludingLines(axis);
                    const tracks = axis_tracks[r.start..r.end];
                    // 跨的轨道里有 min 是 max-content 的就只分给它们，否则分给 min 是 auto 的（和 Chrome、Firefox 一致）
                    var any_max_content = false;
                    for (tracks) |t| any_max_content = any_max_content or t.min == .max_content;
                    if (any_max_content) {
                        distributeItemSpaceToBaseSize(is_flex, space, tracks, .{ .kind = .max_content_min }, .infinity, .maximum);
                    } else {
                        distributeItemSpaceToBaseSize(is_flex, space, tracks, .{ .kind = .auto_min }, .fit_content_limited_growth_limit, .maximum);
                    }
                }
            }
            flushPlannedBaseSizeIncreases(axis_tracks);
        }

        // 不论约束：min 是 max-content 的轨道按 max-content 贡献加
        for (batch) |it| {
            if (!spansMatching(it, axis, axis_tracks, .{ .kind = .max_content_min })) continue;
            const space = try m.maxContent(it, axis_tracks);
            if (space > 0) {
                const r = it.trackRangeExcludingLines(axis);
                distributeItemSpaceToBaseSize(is_flex, space, axis_tracks[r.start..r.end], .{ .kind = .max_content_min }, .growth_limit, .maximum);
            }
        }
        flushPlannedBaseSizeIncreases(axis_tracks);

        // 4. 增长上限比基础尺寸小的补到基础尺寸
        for (axis_tracks) |*t| if (t.growth_limit < t.base_size) {
            t.growth_limit = t.base_size;
        };

        // 弹性轨道的 max 是 fr，不会再是内容尺寸，下面两步不适用
        if (!is_flex) {
            // 5. 内容尺寸的上限：max 是内容尺寸的轨道按 min-content 贡献加增长上限
            const intrinsic_max: Affected = .{ .kind = .intrinsic_max, .basis = axis_inner };
            for (batch) |it| {
                if (!spansMatching(it, axis, axis_tracks, intrinsic_max)) continue;
                const space = try m.minContent(it, axis_tracks);
                if (space > 0) {
                    const r = it.trackRangeExcludingLines(axis);
                    distributeItemSpaceToGrowthLimit(space, axis_tracks[r.start..r.end], intrinsic_max);
                }
            }
            // 这一步里增长上限从无穷变成有限的，下一步当作还能无限增长
            flushPlannedGrowthLimitIncreases(axis_tracks, true);
            // 6. max-content 的上限：max 是 max-content 类的按 max-content 贡献加（fit-content 被参数限住）
            const maxc_max: Affected = .{ .kind = .max_content_alike_max, .basis = axis_inner };
            for (batch) |it| {
                if (!spansMatching(it, axis, axis_tracks, maxc_max)) continue;
                const space = try m.maxContent(it, axis_tracks);
                if (space > 0) {
                    const r = it.trackRangeExcludingLines(axis);
                    distributeItemSpaceToGrowthLimit(space, axis_tracks[r.start..r.end], maxc_max);
                }
            }
            flushPlannedGrowthLimitIncreases(axis_tracks, false);
        }
    }

    // 5. 还是无穷大的增长上限（没有项目、或是弹性轨道）设成基础尺寸：这一步很重要，不然下一步会影响弹性轨道
    for (axis_tracks) |*t| if (t.growth_limit == inf) {
        t.growth_limit = t.base_size;
    };
}

fn crossedFlexFactorSum(tracks: []const GridTrack) f32 {
    var s: f32 = 0;
    for (tracks) |t| if (t.isFlexible()) {
        s += t.flexFactor();
    };
    return s;
}

/// 哪些轨道受影响（上游用闭包）
const Affected = struct {
    kind: enum { intrinsic_min, min_or_max_content_min, auto_or_max_content_min, auto_min, max_content_min, intrinsic_max, max_content_alike_max, all },
    basis: ?f32 = null,

    fn covers(s: Affected, t: GridTrack) bool {
        return switch (s.kind) {
            // min 不是确定值（内容尺寸，或者基准不确定的百分比）
            .intrinsic_min => t.min.definiteValue(s.basis) == null,
            .min_or_max_content_min => t.min.isMinOrMaxContent(),
            // min 是 auto 且 max 不是 min-content（和 Chrome 一致：max 比 min 小时 max 被 min 托底）
            .auto_min => t.min == .auto and t.max != .min_content,
            .max_content_min => t.min == .max_content,
            .auto_or_max_content_min => (t.min == .auto and t.max != .min_content) or t.min == .max_content,
            .intrinsic_max => !t.max.hasDefiniteValue(s.basis),
            .max_content_alike_max => t.max.isMaxContentAlike() or (t.max.usesPercentage() and s.basis == null),
            .all => true,
        };
    }
};

fn spansMatching(it: *const GridItem, axis: AbsoluteAxis, tracks: []const GridTrack, affected: Affected) bool {
    for (it.spannedTracks(axis, tracks)) |t| if (affected.covers(t)) return true;
    return false;
}

/// 分配空间时每条轨道的上限
const Limit = enum {
    growth_limit,
    fit_content_limited_growth_limit,
    fit_content_limit,
    infinity,

    fn of(l: Limit, t: GridTrack) f32 {
        return switch (l) {
            .growth_limit => t.growth_limit,
            .fit_content_limited_growth_limit => t.fitContentLimitedGrowthLimit(),
            .fit_content_limit => t.fit_content_limit,
            .infinity => inf,
        };
    }
};

const ContributionType = enum { minimum, maximum };

fn flushPlannedBaseSizeIncreases(tracks: []GridTrack) void {
    for (tracks) |*t| {
        t.base_size += t.base_size_planned_increase;
        t.base_size_planned_increase = 0;
    }
}

fn flushPlannedGrowthLimitIncreases(tracks: []GridTrack, set_infinitely_growable: bool) void {
    for (tracks) |*t| {
        if (t.growth_limit_planned_increase > 0) {
            t.growth_limit = if (t.growth_limit == inf) t.base_size + t.growth_limit_planned_increase else t.growth_limit + t.growth_limit_planned_increase;
            t.infinitely_growable = set_infinitely_growable;
        } else t.infinitely_growable = false;
        t.growth_limit_planned_increase = 0;
    }
}

/// 11.5.1 把一个项目的空间分到跨过的轨道的基础尺寸
fn distributeItemSpaceToBaseSize(is_flex: bool, space: f32, tracks: []GridTrack, affected: Affected, limit: Limit, contribution: ContributionType) void {
    if (is_flex) {
        // 受影响的弹性轨道 fr 之和大于 0 时按 fr 的比例分，否则平分（规范说按跨过的所有弹性轨道算、小于 1 时混合，
        // Chrome 只算受影响的、和非零就按比例，照 Chrome）
        var sum: f32 = 0;
        for (tracks) |t| if (t.isFlexible() and affected.covers(t)) {
            sum += t.flexFactor();
        };
        distributeToBaseSizeInner(space, tracks, affected, true, sum > 0, limit, contribution);
    } else distributeToBaseSizeInner(space, tracks, affected, false, false, limit, contribution);
}

fn distributeToBaseSizeInner(space: f32, tracks: []GridTrack, affected: Affected, flex_only: bool, by_flex_factor: bool, limit: Limit, contribution: ContributionType) void {
    const Pred = struct {
        affected: Affected,
        flex_only: bool,
        beyond: ?ContributionType = null,
        fn ok(p: @This(), t: GridTrack) bool {
            if (p.flex_only and !t.isFlexible()) return false;
            if (!p.affected.covers(t)) return false;
            if (p.beyond) |b| return switch (b) {
                .minimum => t.max.isIntrinsic(),
                .maximum => t.max.isMaxOrFitContent(),
            };
            return true;
        }
    };
    var pred: Pred = .{ .affected = affected, .flex_only = flex_only };
    if (space == 0) return;
    var any = false;
    for (tracks) |t| any = any or pred.ok(t);
    if (!any) return;
    // 1. 要分的空间
    var sizes: f32 = 0;
    for (tracks) |t| sizes += t.base_size;
    var extra = @max(0, space - sizes);
    // 2. 分到上限为止
    extra = distributeSpaceUpToLimits(extra, tracks, pred, by_flex_factor, .base_size, limit);
    // 3. 剩下的超过上限再分：最小贡献给 max 是内容尺寸的，max-content 贡献给 max 是 max-content / fit-content 的；
    //    没有这样的轨道就给所有受影响的。超过上限时不看增长上限，但 fit-content() 的参数仍然限住
    if (extra > 0.000001) {
        pred.beyond = contribution;
        var n: usize = 0;
        for (tracks) |t| n += @intFromBool(pred.ok(t));
        if (n == 0) pred.beyond = null;
        _ = distributeSpaceUpToLimits(extra, tracks, pred, by_flex_factor, .base_size, .fit_content_limit);
    }
    // 4. 项目带来的增量比计划的大就更新计划
    for (tracks) |*t| {
        if (t.item_incurred_increase > t.base_size_planned_increase) t.base_size_planned_increase = t.item_incurred_increase;
        t.item_incurred_increase = 0;
    }
}

/// 11.5.1 分给增长上限的简化版
fn distributeItemSpaceToGrowthLimit(space: f32, tracks: []GridTrack, affected: Affected) void {
    if (space == 0) return;
    var any = false;
    for (tracks) |t| any = any or affected.covers(t);
    if (!any) return;
    var sizes: f32 = 0;
    for (tracks) |t| sizes += if (t.growth_limit == inf) t.base_size else t.growth_limit;
    var extra = @max(0, space - sizes);
    // 增长上限的上限就是它自己，除非标了还能无限增长（或还是无穷大）：这时是 fit-content() 的参数（没有就无穷大）
    const Growable = struct {
        affected: Affected,
        fn ok(p: @This(), t: GridTrack) bool {
            return p.affected.covers(t) and (t.infinitely_growable or t.growth_limit == inf);
        }
    };
    extra = distributeSpaceUpToLimits(extra, tracks, Growable{ .affected = affected }, false, .growth_limit_or_base_size, .fit_content_limit);
    // 所有轨道都冻住了还有剩：解冻、接着分给所有受影响的
    if (extra > 0) {
        const All = struct {
            affected: Affected,
            fn ok(p: @This(), t: GridTrack) bool {
                return p.affected.covers(t);
            }
        };
        _ = distributeSpaceUpToLimits(extra, tracks, All{ .affected = affected }, false, .growth_limit_or_base_size, .fit_content_limit);
    }
    for (tracks) |*t| {
        if (t.item_incurred_increase > t.growth_limit_planned_increase) t.growth_limit_planned_increase = t.item_incurred_increase;
        t.item_incurred_increase = 0;
    }
}

/// 11.6 把剩余空间分给有限的增长上限（不超过上限）
fn maximiseTracks(tracks: []GridTrack, space: AvailableSpace) void {
    var used: f32 = 0;
    for (tracks) |t| used += t.base_size;
    const free = space.computeFreeSpace(used);
    if (free == inf) {
        for (tracks) |*t| t.base_size = t.growth_limit;
    } else if (free > 0) {
        const All = struct {
            fn ok(_: @This(), _: GridTrack) bool {
                return true;
            }
        };
        _ = distributeSpaceUpToLimits(free, tracks, All{}, false, .base_size, .fit_content_limited_growth_limit);
        for (tracks) |*t| {
            t.base_size += t.item_incurred_increase;
            t.item_incurred_increase = 0;
        }
    }
}

/// 11.7 展开弹性轨道：给 fr 一个不超出可用空间的最大值
fn expandFlexibleTracks(tree: anytype, axis: AbsoluteAxis, tracks: []GridTrack, other_tracks: []const GridTrack, items: []GridItem, axis_min_size: ?f32, axis_max_size: ?f32, space: AvailableSpace, inner_node_size: Size(?f32), estimate: Estimate) Error!void {
    var m: Measurer(@TypeOf(tree)) = .{ .tree = tree, .other_tracks = other_tracks, .estimate = estimate, .axis = axis, .inner_node_size = inner_node_size };
    const flex_fraction: f32 = switch (space) {
        // 剩余空间是确定的：用所有轨道和可用空间求 fr 的大小（没有剩余空间时是 0）
        .definite => |avail| blk: {
            var used: f32 = 0;
            for (tracks) |t| used += t.base_size;
            break :blk if (avail - used <= 0) 0 else findSizeOfFr(tracks, avail);
        },
        // min-content 约束下是 0
        .min_content => 0,
        // 不确定：各弹性轨道的 基础尺寸 / fr（fr 大于 1 时）和跨弹性轨道的项目按 max-content 贡献求的 fr 取大的
        .max_content => blk: {
            var ff: f32 = 0;
            for (tracks) |t| if (t.max == .fr) {
                const f = t.flexFactor();
                ff = @max(ff, if (f > 1) t.base_size / f else t.base_size);
            };
            for (items) |*it| {
                if (!it.crossesFlexibleTrack(axis)) continue;
                const maxc = try m.maxContent(it, tracks);
                ff = @max(ff, findSizeOfFr(it.spannedTracks(axis, tracks), maxc));
            }
            // 用这个 fr 网格比容器的最小尺寸小（或比最大尺寸大）：按最小（最大）尺寸重算（最小尺寸优先）
            var hypothetical: f32 = 0;
            for (tracks) |t| hypothetical += if (t.max == .fr) @max(t.base_size, t.flexFactor() * ff) else t.base_size;
            const mn = axis_min_size orelse 0;
            const mx = axis_max_size orelse inf;
            break :blk if (hypothetical < mn) findSizeOfFr(tracks, mn) else if (hypothetical > mx) findSizeOfFr(tracks, mx) else ff;
        },
    };
    for (tracks) |*t| if (t.max == .fr) {
        t.base_size = @max(t.base_size, t.flexFactor() * flex_fraction);
    };
}

/// 11.7.1 求 fr 的大小：不超出要填的空间的最大值
fn findSizeOfFr(tracks: []const GridTrack, space_to_fill: f32) f32 {
    if (space_to_fill == 0) return 0;
    // 某条弹性轨道 fr × 假设值比它的基础尺寸小：把这类轨道当非弹性重来；第一轮用无穷大保证不触发。
    // 每轮至少多一条当非弹性，tracks.len + 1 轮内一定找到（非有限的输入会破坏这一点，所以限次数）
    var hypothetical: f32 = inf;
    for (0..tracks.len + 1) |_| {
        var used: f32 = 0;
        var flex_sum: f32 = 0;
        for (tracks) |t| {
            if (t.max == .fr and t.flexFactor() * hypothetical >= t.base_size) flex_sum += t.flexFactor() else used += t.base_size;
        }
        const leftover = space_to_fill - used;
        const previous = hypothetical;
        hypothetical = leftover / @max(flex_sum, 1);
        var valid = true;
        for (tracks) |t| if (t.max == .fr) {
            const f = t.flexFactor();
            if (!(f * hypothetical >= t.base_size or f * previous < t.base_size)) {
                valid = false;
                break;
            }
        };
        if (valid) break;
    }
    return hypothetical;
}

/// 11.8 拉伸 auto 轨道：剩余的正的确定空间平分给 max 是 auto 的轨道
fn stretchAutoTracks(tracks: []GridTrack, axis_min_size: ?f32, space: AvailableSpace) void {
    var n: usize = 0;
    for (tracks) |t| n += @intFromBool(t.max == .auto);
    if (n == 0) return;
    var used: f32 = 0;
    for (tracks) |t| used += t.base_size;
    // 剩余空间不确定但容器有确定的最小宽 / 高：按它算
    const free: f32 = if (space == .definite) space.computeFreeSpace(used) else if (axis_min_size) |s| s - used else 0;
    if (free > 0) {
        const per = free / @as(f32, @floatFromInt(n));
        for (tracks) |*t| if (t.max == .auto) {
            t.base_size += per;
        };
    }
}

/// 表格版的 11.6：宽度在各列 min-content 和 max-content 之间时，每列按自己的（max − min）等比例长（同浏览器的
/// 自动表格布局，css-tables-3 的尺寸猜测之间线性插值）；内容短的列不会像网格那样和长文字列平分出一大片空白
fn maximiseTableTracks(tracks: []GridTrack, space: AvailableSpace) void {
    var used: f32 = 0;
    var range: f32 = 0;
    for (tracks) |t| {
        used += t.base_size;
        if (t.growth_limit != inf) range += t.growth_limit - t.base_size;
    }
    const free = space.computeFreeSpace(used);
    if (free <= 0 or range <= 0) return;
    const k = @min(1, free / range);
    for (tracks) |*t| if (t.growth_limit != inf) {
        t.base_size += (t.growth_limit - t.base_size) * k;
    };
}

/// 表格版的 11.8：各列长到 max-content 后还有富余，按各列宽度的比例分给 auto 列（同浏览器：按 max-content 的比例）；
/// 都是 0 宽时平分
fn stretchTableTracks(tracks: []GridTrack, axis_min_size: ?f32, space: AvailableSpace) void {
    var n: usize = 0;
    var weight: f32 = 0;
    var used: f32 = 0;
    for (tracks) |t| {
        used += t.base_size;
        if (t.max != .auto) continue;
        n += 1;
        weight += t.base_size;
    }
    if (n == 0) return;
    const free: f32 = if (space == .definite) space.computeFreeSpace(used) else if (axis_min_size) |s| s - used else 0;
    if (free <= 0) return;
    for (tracks) |*t| if (t.max == .auto) {
        t.base_size += if (weight > 0) free * t.base_size / weight else free / @as(f32, @floatFromInt(n));
    };
}

/// 分空间时增加的是哪个量
const Property = enum {
    base_size,
    growth_limit_or_base_size,

    fn of(p: Property, t: GridTrack) f32 {
        return switch (p) {
            .base_size => t.base_size,
            .growth_limit_or_base_size => if (t.growth_limit == inf) t.base_size else t.growth_limit,
        };
    }
};

/// 平均（或按 fr 比例）把空间分给受影响的轨道，不超过各自的上限；返回没分完的
fn distributeSpaceUpToLimits(space_to_distribute: f32, tracks: []GridTrack, affected: anytype, by_flex_factor: bool, property: Property, limit: Limit) f32 {
    // 舍入误差不让它死循环：小于这个就停
    const threshold: f32 = 0.01;
    var space = space_to_distribute;
    // 每轮至少冻住一条轨道；非有限的输入可能一点也分不出去，所以限次数
    for (0..tracks.len + 1) |_| {
        if (space <= threshold) break;
        var proportion_sum: f32 = 0;
        var min_limit: f32 = inf;
        for (tracks) |t| {
            if (!(property.of(t) + t.item_incurred_increase < limit.of(t)) or !affected.ok(t)) continue;
            const prop = proportion(t, by_flex_factor);
            proportion_sum += prop;
            min_limit = @min(min_limit, (limit.of(t) - property.of(t) - t.item_incurred_increase) / prop);
        }
        if (proportion_sum == 0) break;
        const per = @min(min_limit, space / proportion_sum);
        for (tracks) |*t| {
            if (!affected.ok(t.*)) continue;
            const inc = per * proportion(t.*, by_flex_factor);
            if (inc > 0 and property.of(t.*) + t.item_incurred_increase + inc <= limit.of(t.*) + threshold) {
                t.item_incurred_increase += inc;
                space -= inc;
            }
        }
    }
    return space;
}

fn proportion(t: GridTrack, by_flex_factor: bool) f32 {
    return if (by_flex_factor) t.flexFactor() else 1;
}

test "表格列：富余先按（max − min）的比例长到 max-content，再按 max-content 的比例分" {
    const t = std.testing;
    var tracks = [_]GridTrack{ .track(.auto, .auto), .track(.auto, .auto) };
    tracks[0].base_size = 10;
    tracks[0].growth_limit = 30;
    tracks[1].base_size = 20;
    tracks[1].growth_limit = 100;
    // 富余 40，差额 20 + 80：各长到差额的 40%（网格会各分 20）
    maximiseTableTracks(&tracks, .{ .definite = 70 });
    try t.expectApproxEqAbs(@as(f32, 18), tracks[0].base_size, 0.01);
    try t.expectApproxEqAbs(@as(f32, 52), tracks[1].base_size, 0.01);
    // 够宽：都到 max-content，剩下的 130 按 30 : 100 分
    maximiseTableTracks(&tracks, .{ .definite = 260 });
    try t.expectEqual(@as(f32, 30), tracks[0].base_size);
    stretchTableTracks(&tracks, null, .{ .definite = 260 });
    try t.expectApproxEqAbs(@as(f32, 60), tracks[0].base_size, 0.01);
    try t.expectApproxEqAbs(@as(f32, 200), tracks[1].base_size, 0.01);
}

test "求 fr 的大小：比基础尺寸小的弹性轨道当非弹性重算" {
    var tracks = [_]GridTrack{ .track(.auto, .{ .fr = 1 }), .track(.auto, .{ .fr = 1 }) };
    tracks[0].base_size = 80;
    // 要填 100：假设 50 时第一条的 50 < 80，它当非弹性，剩 20 给第二条
    try std.testing.expectEqual(@as(f32, 20), findSizeOfFr(&tracks, 100));
    tracks[0].base_size = 0;
    try std.testing.expectEqual(@as(f32, 50), findSizeOfFr(&tracks, 100));
}
