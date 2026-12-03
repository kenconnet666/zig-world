//! 网格排版（CSS Grid Level 1），移植自 Taffy 0.16 `compute/grid/`（MIT，C:\code\refs\taffy）。
//! 步骤：显式网格 → 放置项目（同时长出隐式网格）→ 建轨道 → 轨道尺寸（先列后行，必要时各重算一次）→
//! 容器尺寸 → 轨道对齐 → 项目定尺寸和位置 → 绝对定位子节点。各步骤在同目录的文件里（types / placement /
//! track_sizing / alignment）。
//!
//! 和 Taffy 不同（自己定的）：
//! - 没有具名网格线和网格区域（grid-template-areas、[name]）：界面里用不到，省掉整套名字解析；
//! - 没有 calc()、替换元素、contain、visibility: collapse、子网格、masonry；
//! - 绝对定位子节点由网格容器自己排（包含块总是父节点，同 flex.zig 开头），包含块是它的放置属性定的格子，
//!   不走上游的候选上浮。
const std = @import("std");
const types = @import("../types.zig");
const tree_mod = @import("../tree.zig");
const g = @import("types.zig");
const placement = @import("placement.zig");
const track_sizing = @import("track_sizing.zig");
const grid_align = @import("alignment.zig");
const absolute = @import("../absolute.zig");
const alignment = @import("../alignment.zig");
const Size = types.Size;
const Rect = types.Rect;
const Point = types.Point;
const AvailableSpace = types.AvailableSpace;
const AlignItems = types.AlignItems;
const AlignContent = types.AlignContent;
const LayoutInput = types.LayoutInput;
const LayoutOutput = types.LayoutOutput;
const GridItem = g.GridItem;
const GridTrack = g.GridTrack;
const NodeId = tree_mod.NodeId;
const Error = tree_mod.Error;
const maybeAdd = types.maybeAdd;
const maybeSub = types.maybeSub;
const maybeMax = types.maybeMax;
const maybeClamp = types.maybeClamp;

/// 按网格算法排一个容器和它的直接子节点
pub fn compute(tree: anytype, node: NodeId, inputs: LayoutInput) Error!LayoutOutput {
    const a = tree.allocator();
    const style = tree.style(node);
    const known = inputs.known_dimensions;
    const parent_size = inputs.parent_size;
    const direction = style.direction;
    const rtl = direction.isRtl();

    // ─── 1. 容器的盒子和"可用网格空间" ───
    const ratio = style.aspect_ratio;
    const padding = types.resolveRectOrZero(style.padding, parent_size.width);
    const border = types.resolveRectOrZero(style.border, parent_size.width);
    const pb = padding.add(border).sumAxes();
    const adj = if (style.box_sizing == .content_box) pb else types.zero_size;
    const min_size = maybeAdd(types.applyAspectRatio(types.resolveSize(style.min_size, parent_size), ratio), adj);
    const max_size = maybeAdd(types.applyAspectRatio(types.resolveSize(style.max_size, parent_size), ratio), adj);
    const preferred: Size(?f32) = if (inputs.sizing_mode == .inherent_size) maybeAdd(types.applyAspectRatio(types.resolveSize(style.size, parent_size), ratio), adj) else types.none_size;

    // overflow: scroll 留滚动条槽（方向转置：竖着滚的占横向空间）
    const gutter = Point(f32){ .x = if (style.overflow.y == .scroll) style.scrollbar_width else 0, .y = if (style.overflow.x == .scroll) style.scrollbar_width else 0 };
    const is_scroll = style.overflow.x.isScrollContainer() or style.overflow.y.isScrollContainer();
    var cbi = padding.add(border);
    cbi.bottom += gutter.y;
    if (rtl) cbi.left += gutter.x else cbi.right += gutter.x;
    const cbi_sum = cbi.sumAxes();

    // normal 对网格容器是 stretch
    const align_content: AlignContent = if (style.align_content.keyword == .normal) .stretch else style.align_content;
    const justify_content: AlignContent = if (style.justify_content.keyword == .normal) .stretch else style.justify_content;
    const align_items = style.align_items;
    const justify_items = style.justify_items;

    const resolved_style_size = types.orSize(known, preferred);
    const constrained = maybeMax(maybeClamp(Size(AvailableSpace){
        .width = inputs.available_space.width.maybeSet(resolved_style_size.width),
        .height = inputs.available_space.height.maybeSet(resolved_style_size.height),
    }, min_size, max_size), pb);
    const available_grid_space = Size(AvailableSpace){
        .width = if (constrained.width.toOption()) |v| .{ .definite = v - cbi.horizontalSum() } else constrained.width,
        .height = if (constrained.height.toOption()) |v| .{ .definite = v - cbi.verticalSum() } else constrained.height,
    };
    const outer_node_size = maybeMax(maybeClamp(resolved_style_size, min_size, max_size), pb);
    // 轨道尺寸算法在内容盒里算，最小 / 最大尺寸换成内容盒的
    const inner_min = maybeSub(min_size, cbi_sum);
    const inner_max = maybeSub(max_size, cbi_sum);
    var inner_node_size = maybeSub(outer_node_size, cbi_sum);

    // 只要尺寸、尺寸又已经定了：不用排
    if (inputs.run_mode == .compute_size) {
        if (outer_node_size.width != null and outer_node_size.height != null) return .fromOuterSize(.{ .width = outer_node_size.width.?, .height = outer_node_size.height.? });
        if (inputs.axis == .horizontal) if (outer_node_size.width) |w| return .fromOuterSize(.{ .width = w, .height = 0 });
    }

    // ─── 2. 显式网格 ───
    // 和 inner_node_size 一样，只是尺寸不确定时用最大 / 最小尺寸代替（定 auto-fill / auto-fit 的次数）
    const auto_fit_size = maybeSub(maybeMax(maybeClamp(types.orSize(types.orSize(outer_node_size, max_size), min_size), min_size, max_size), pb), cbi_sum);
    const strategy_w: placement.AutoRepeatStrategy = if ((outer_node_size.width orelse max_size.width) != null) .max_repetitions_that_do_not_overflow else .min_repetitions_that_do_overflow;
    const strategy_h: placement.AutoRepeatStrategy = if ((outer_node_size.height orelse max_size.height) != null) .max_repetitions_that_do_not_overflow else .min_repetitions_that_do_overflow;
    const col_template = placement.explicitGridSizeInAxis(style, auto_fit_size.width, strategy_w, .horizontal);
    const row_template = placement.explicitGridSizeInAxis(style, auto_fit_size.height, strategy_h, .vertical);
    const explicit_cols = @min(col_template.tracks, g.max_grid_tracks);
    const explicit_rows = @min(row_template.tracks, g.max_grid_tracks);

    // ─── 3. 网格项目（文档顺序；绝对定位的不参加放置、不长隐式轨道） ───
    const child_count = tree.childCount(node);
    var items: std.ArrayList(GridItem) = try .initCapacity(a, child_count);
    var placements: std.ArrayList(placement.ItemPlacement) = try .initCapacity(a, child_count);
    for (0..child_count) |index| {
        const child = tree.childAt(node, index);
        const st = tree.style(child);
        if (st.display == .none or st.position.isOutOfFlow()) continue;
        placements.appendAssumeCapacity(.{ .horizontal = g.ozLine(st.grid_column, explicit_cols), .vertical = g.ozLine(st.grid_row, explicit_rows) });
        items.appendAssumeCapacity(.init(child, st, align_items, justify_items, @intCast(index)));
    }

    // ─── 4～5. 估计隐式网格、放置项目 ───
    const est = placement.gridSizeEstimate(explicit_cols, explicit_rows, placements.items);
    var matrix = try g.CellOccupancyMatrix.init(a, est.columns, est.rows);
    try placement.placeGridItems(&matrix, items.items, placements.items, style.grid_auto_flow);
    const col_counts = matrix.trackCounts(.horizontal);
    const row_counts = matrix.trackCounts(.vertical);

    // 建轨道（轨道和间隙交替），auto-fit 里没有项目的塌掉
    const Occupied = struct {
        m: *g.CellOccupancyMatrix,
        axis: types.AbsoluteAxis,
        pub fn f(s: @This(), i: anytype) bool {
            return if (s.axis == .horizontal) s.m.columnIsOccupied(@intCast(i)) else s.m.rowIsOccupied(@intCast(i));
        }
    };
    var columns: std.ArrayList(GridTrack) = .empty;
    var rows: std.ArrayList(GridTrack) = .empty;
    try placement.initializeGridTracks(a, &columns, col_counts, style, .horizontal, col_template.repetitions, Occupied{ .m = &matrix, .axis = .horizontal });
    try placement.initializeGridTracks(a, &rows, row_counts, style, .vertical, row_template.repetitions, Occupied{ .m = &matrix, .axis = .vertical });
    const cols = columns.items;
    const rws = rows.items;

    // ─── 6. 轨道尺寸 ───
    track_sizing.resolveItemTrackIndexes(items.items, col_counts, row_counts);
    track_sizing.determineIfItemCrossesFlexibleOrIntrinsicTracks(items.items, cols, rws);
    var has_baseline_item = false;
    for (items.items) |*it| has_baseline_item = has_baseline_item or it.participatesInBaselineAlignment();

    try track_sizing.trackSizingAlgorithm(tree, a, .horizontal, inner_min.width, inner_max.width, justify_content, align_content, available_grid_space, inner_node_size, cols, rws, items.items, .max_definite, has_baseline_item, style.grid_table_columns);
    const initial_col_sum = sumBaseSizes(cols);
    inner_node_size.width = inner_node_size.width orelse initial_col_sum;

    // 只要宽：不用量行（列尺寸在只量尺寸时不会重算）
    if (inputs.run_mode == .compute_size and inputs.axis == .horizontal) {
        const w = @max(maybeClamp(initial_col_sum + cbi.horizontalSum(), min_size.width, max_size.width), pb.width);
        return .fromOuterSize(.{ .width = w, .height = 0 });
    }

    for (items.items) |*it| it.grid_area_size_cache = null;
    // 块方向的基线对齐还没做（同上游）
    try track_sizing.trackSizingAlgorithm(tree, a, .vertical, inner_min.height, inner_max.height, align_content, justify_content, available_grid_space, inner_node_size, rws, cols, items.items, .base_size, false, false);
    const initial_row_sum = sumBaseSizes(rws);

    // ─── 7. 容器尺寸 ───
    var border_box = Size(f32){
        .width = @max(maybeClamp(resolved_style_size.width orelse (initial_col_sum + cbi.horizontalSum()), min_size.width, max_size.width), pb.width),
        .height = @max(maybeClamp(resolved_style_size.height orelse (initial_row_sum + cbi.verticalSum()), min_size.height, max_size.height), pb.height),
    };
    var content_box = Size(f32){ .width = @max(0, border_box.width - cbi.horizontalSum()), .height = @max(0, border_box.height - cbi.verticalSum()) };
    if (inputs.run_mode == .compute_size) return .fromOuterSize(border_box);

    // 容器尺寸定了：重算时百分比按内容盒解析
    inner_node_size = .{ .width = content_box.width, .height = content_box.height };

    // 列要重算一次：容器宽原来不确定且有百分比列；或跨内容尺寸列的项目的 min-content 宽变了
    const has_percent_col = anyUsesPercentage(cols);
    const has_percent_row = anyUsesPercentage(rws);
    var rerun_cols = outer_node_size.width == null and has_percent_col;
    var col_contribution_changed = false;
    if (!rerun_cols) {
        // 每个项目都要过一遍（更新缓存），不能短路
        for (items.items) |*it| {
            if (!it.crosses_intrinsic_column) continue;
            if (try refreshMinContentContribution(tree, it, .horizontal, cols, rws, inner_node_size)) col_contribution_changed = true;
        }
        rerun_cols = col_contribution_changed;
    } else {
        for (items.items) |*it| clearContributionCaches(it, .horizontal);
    }

    // 行要重算一次：容器高原来不确定且有百分比行；或列重算后跨内容尺寸行的项目的 min-content 高变了
    var rerun_rows = outer_node_size.height == null and has_percent_row;
    var row_contribution_changed = false;
    if (rerun_rows) for (items.items) |*it| clearContributionCaches(it, .vertical);

    if (rerun_cols) {
        try track_sizing.trackSizingAlgorithm(tree, a, .horizontal, inner_min.width, inner_max.width, justify_content, align_content, available_grid_space, inner_node_size, cols, rws, items.items, .base_size, has_baseline_item, style.grid_table_columns);
        // 列宽可能变了：重新量项目的 min-content 高（行要重算时缓存已经清了）
        if (!rerun_rows) {
            for (items.items) |*it| {
                if (!it.crosses_intrinsic_row) continue;
                if (try refreshMinContentContribution(tree, it, .vertical, rws, cols, inner_node_size)) row_contribution_changed = true;
            }
            rerun_rows = row_contribution_changed;
        }
    }
    if (rerun_rows) {
        try track_sizing.trackSizingAlgorithm(tree, a, .vertical, inner_min.height, inner_max.height, align_content, justify_content, available_grid_space, inner_node_size, rws, cols, items.items, .base_size, false, false);
    }
    // 内容贡献变了导致轨道变了：容器尺寸跟着变（有百分比轨道时不变，免得循环）
    if (col_contribution_changed and !has_percent_col) {
        border_box.width = @max(maybeClamp(resolved_style_size.width orelse (sumBaseSizes(cols) + cbi.horizontalSum()), min_size.width, max_size.width), pb.width);
        content_box.width = @max(0, border_box.width - cbi.horizontalSum());
    }
    if (row_contribution_changed and !has_percent_row) {
        border_box.height = @max(maybeClamp(resolved_style_size.height orelse (sumBaseSizes(rws) + cbi.verticalSum()), min_size.height, max_size.height), pb.height);
        content_box.height = @max(0, border_box.height - cbi.verticalSum());
    }

    // ─── 8. 轨道对齐 ───
    const inline_scrollbar = @min(gutter.x, @max(border_box.width - pb.width, 0));
    grid_align.alignTracks(content_box.width, padding.left + (if (rtl) inline_scrollbar else 0), border.left, cols, justify_content, rtl);
    grid_align.alignTracks(content_box.height, padding.top, border.top, rws, align_content, false);

    // ─── 9. 项目定尺寸和位置 ───
    const padding_box_inset = border.add(.{ .left = if (rtl) gutter.x else 0, .right = if (rtl) 0 else gutter.x, .top = 0, .bottom = gutter.y });
    const padding_box = Size(f32){ .width = border_box.width - padding_box_inset.horizontalSum(), .height = border_box.height - padding_box_inset.verticalSum() };
    const overflow_container: types.OverflowContainer = .{ .parent_is_scroll_container = is_scroll, .parent_size = padding_box, .reversed = .{ .x = rtl, .y = false }, .padding = padding };
    var overflow = types.zero_rect;
    for (items.items, 0..) |*it, index| {
        // 轨道按逻辑次序存；RTL 时物理左边来自逻辑终线、右边来自逻辑起线
        const area: Rect(f32) = .{
            .top = rws[it.row_indexes.start + 1].offset,
            .bottom = rws[it.row_indexes.end].offset,
            .left = if (rtl) cols[it.column_indexes.end - 1].offset else cols[it.column_indexes.start + 1].offset,
            .right = if (rtl) cols[it.column_indexes.start].offset else cols[it.column_indexes.end].offset,
        };
        const r = try grid_align.alignAndPositionItem(tree, it.node, @intCast(index), area, justify_items, align_items, it.baseline_shim, direction, padding_box_inset, overflow_container);
        it.y_position = r.y;
        it.height = r.height;
        it.baseline = r.baseline;
        overflow = types.unionRect(overflow, r.overflow);
    }
    // 滚动容器自己末端的内边距算进可滚动溢出区；非滚动容器不算
    const client_width = @max(border_box.width - border.horizontalSum() - gutter.x, 0);
    overflow = types.unionRect(overflow, if (is_scroll) .{
        .left = if (rtl) @min(client_width - padding.left, 0) else 0,
        .right = if (rtl) client_width else padding.right,
        .top = 0,
        .bottom = padding.bottom,
    } else .{ .left = 0, .right = if (rtl) client_width else 0, .top = 0, .bottom = 0 });

    // ─── 隐藏和绝对定位的子节点 ───
    const abs_overflow = try layoutOutOfFlowChildren(tree, node, @intCast(items.items.len), .{
        .direction = direction,
        .justify_items = justify_items,
        .align_items = align_items,
        .col_counts = col_counts,
        .row_counts = row_counts,
        .columns = cols,
        .rows = rws,
        .padding_box_inset = padding_box_inset,
        .padding_box = padding_box,
        .border_box = border_box,
        .is_scroll = is_scroll,
    });
    overflow = types.unionRect(overflow, abs_overflow);

    // 容器的第一条基线：第一个有项目的行里，第一个参加基线对齐的项目（没有就取第一个项目）
    var baseline: ?f32 = null;
    if (items.items.len > 0) {
        var first_row: u16 = std.math.maxInt(u16);
        for (items.items) |*it| first_row = @min(first_row, it.row_indexes.start);
        var chosen: ?*const GridItem = null;
        for (items.items) |*it| {
            if (it.row_indexes.start != first_row) continue;
            if (chosen == null) chosen = it;
            if (it.participatesInBaselineAlignment()) {
                chosen = it;
                break;
            }
        }
        const it = chosen.?;
        baseline = it.y_position + (it.baseline orelse it.height);
    }

    const scroll_area = Size(f32){ .width = border_box.width - border.horizontalSum() - gutter.x, .height = border_box.height - border.verticalSum() - gutter.y };
    return .{
        .size = border_box,
        .scrollable_overflow = types.finalizeOverflow(overflow, scroll_area, .{ .x = rtl, .y = false }, is_scroll),
        .baselines = .{ .first = baseline },
    };
}

fn sumBaseSizes(tracks: []const GridTrack) f32 {
    var s: f32 = 0;
    for (tracks) |t| s += t.base_size;
    return s;
}

fn anyUsesPercentage(tracks: []const GridTrack) bool {
    for (tracks) |t| if (t.usesPercentage()) return true;
    return false;
}

fn clearContributionCaches(it: *GridItem, axis: types.AbsoluteAxis) void {
    it.grid_area_size_cache = null;
    it.min_content_contribution_cache.set(axis, null);
    it.max_content_contribution_cache.set(axis, null);
    it.minimum_contribution_cache.set(axis, null);
}

/// 轨道定了之后重新量项目在这个方向的 min-content 贡献，更新缓存；返回和上次比变没变
fn refreshMinContentContribution(tree: anytype, it: *GridItem, axis: types.AbsoluteAxis, axis_tracks: []const GridTrack, other_tracks: []const GridTrack, inner_node_size: Size(?f32)) Error!bool {
    const area = it.gridAreaSize(axis, axis_tracks, other_tracks, inner_node_size, track_sizing.Estimate.base_size);
    var avail = area;
    avail.set(axis, null);
    const v = try it.minContentContribution(tree, axis, area, avail);
    const changed = if (it.min_content_contribution_cache.get(axis)) |old| old != v else true;
    it.grid_area_size_cache = area;
    it.min_content_contribution_cache.set(axis, v);
    it.max_content_contribution_cache.set(axis, null);
    it.minimum_contribution_cache.set(axis, null);
    return changed;
}

/// 排绝对定位子节点用到的容器几何
const OofContext = struct {
    direction: types.Direction,
    justify_items: AlignItems,
    align_items: AlignItems,
    col_counts: g.TrackCounts,
    row_counts: g.TrackCounts,
    columns: []const GridTrack,
    rows: []const GridTrack,
    padding_box_inset: Rect(f32),
    padding_box: Size(f32),
    border_box: Size(f32),
    is_scroll: bool,
};

/// display: none 的子节点置零；绝对定位的子节点：包含块是它的 grid-row / grid-column 定的格子
/// （auto 的一端是内边距盒的边），静态位置是同一个格子里按 justify-self / align-self 对齐。返回它们的溢出贡献
fn layoutOutOfFlowChildren(tree: anytype, node: NodeId, first_order: u32, c: OofContext) Error!Rect(f32) {
    const rtl = c.direction.isRtl();
    const container_style = tree.style(node);
    const container: types.OverflowContainer = .{ .parent_is_scroll_container = c.is_scroll, .parent_size = c.padding_box, .reversed = .{ .x = c.is_scroll and rtl, .y = false }, .padding = types.zero_rect };
    var overflow = types.zero_rect;
    var order = first_order;
    for (0..tree.childCount(node)) |index| {
        const child = tree.childAt(node, index);
        const st = tree.style(child);
        if (st.display == .none) {
            tree.setUnroundedLayout(child, .withOrder(order));
            _ = try tree.computeChildLayout(child, LayoutInput.hidden);
            order += 1;
            continue;
        }
        if (!st.position.isOutOfFlow()) continue;

        const pbi = c.padding_box_inset;
        const x = grid_align.absoluteGridAxis(st.grid_column, c.col_counts, c.columns, pbi.left, c.border_box.width - pbi.right, rtl);
        const y = grid_align.absoluteGridAxis(st.grid_row, c.row_counts, c.rows, pbi.top, c.border_box.height - pbi.bottom, false);
        const area_offset = Point(f32){ .x = x.start, .y = y.start };
        const area_size = Size(f32){ .width = x.end - x.start, .height = y.end - y.start };

        // 静态位置：格子里按 justify-self / align-self（normal、stretch 当 start），坐标相对包含块
        const justify_self = alignment.resolveSelfRelative(st.justify_self orelse c.justify_items, st.direction, c.direction, true);
        const align_self = alignment.resolveSelfRelative(st.align_self orelse c.align_items, st.direction, c.direction, false);
        const sp_x = staticPosition(justify_self, 0, area_size.width, rtl);
        const sp_y = staticPosition(align_self, 0, area_size.height, false);

        const l = try absolute.layoutBox(tree, child, order, st, area_size, area_offset, c.direction, container_style.overflow, sp_x, sp_y);
        order += 1;
        overflow = types.unionRect(overflow, types.overflowContribution(.{ .x = l.location.x - pbi.left, .y = l.location.y - pbi.top }, l.size, l.scrollable_overflow.rect, l.border, st.overflow, container, types.zero_rect));
    }
    return overflow;
}

/// 自对齐换成静态位置对齐到区域的哪一边（Taffy `AxisStaticPosition::from_alignment`）
fn staticPosition(a: AlignItems, start: f32, end: f32, axis_is_rtl: bool) absolute.StaticPosition {
    const Edge = absolute.Edge;
    const edgeFor = struct {
        fn f(k: types.AlignItemsKeyword, is_rtl: bool) Edge {
            if (k == .center) return .center;
            const at_start = (k != .end and k != .flex_end) != is_rtl;
            return if (at_start) .start else .end;
        }
    }.f;
    return .{
        .start = start,
        .end = end,
        .edge = edgeFor(a.keyword, axis_is_rtl),
        .safe = a.safety == .safe,
        .fallback = edgeFor(if (a.safety == .safe) .start else a.keyword, axis_is_rtl),
    };
}
