//! 网格排版用的中间类型：网格线坐标、各方向的轨道数、轨道（含间隙）、格子占用矩阵、网格项目。
//! 移植自 Taffy 0.16 `compute/grid/types/`（MIT，C:\code\refs\taffy）。
//!
//! 两套网格线坐标（同上游）：
//! - CSS 线号（`GridPlacement.line`）：显式网格左（上）边是 1，往右递增；右（下）边是 -1，往左递减；0 无效；
//! - 原点为零（`Oz`）：显式网格左边是 0，往右 1、2…，往左 -1、-2…。算法内部都用它。
//! 两套轨道下标：格子占用矩阵只存轨道（0 是隐式网格最左边那条）；轨道数组（`GridTrack`）轨道和间隙交替，
//! 偶数下标是网格线（间隙）、奇数下标是轨道。
//!
//! 和 Taffy 不同：没有替换元素（is_replaced / is_compressible_replaced 恒为假）、没有 calc()、没有锚点定位的候选上浮。
const std = @import("std");
const types = @import("../types.zig");
const tree_mod = @import("../tree.zig");
const Size = types.Size;
const Rect = types.Rect;
const Point = types.Point;
const Line = types.Line;
const AbsoluteAxis = types.AbsoluteAxis;
const AvailableSpace = types.AvailableSpace;
const AlignSelf = types.AlignSelf;
const AlignItems = types.AlignItems;
const NodeId = @import("../tree.zig").NodeId;
const Error = @import("../tree.zig").Error;

// ─── 坐标 ───

/// 每个方向从显式网格起点往两边最多多少条轨道，也是单个项目最多能跨的轨道数（规范：过大的网格要夹住）
pub const max_grid_tracks: u16 = 10_000;
pub const min_oz_line: i16 = -@as(i16, max_grid_tracks);
pub const max_oz_line: i16 = max_grid_tracks;

/// 原点为零的网格线（见文件开头）
pub const Oz = i16;

/// 夹到合法范围
pub fn ozClamped(line: i32) Oz {
    return @intCast(std.math.clamp(line, min_oz_line, max_oz_line));
}

/// CSS 线号 → 原点为零（0 无效，调用方先排除）
pub fn cssLineToOz(line: i16, explicit_track_count: u16) Oz {
    const explicit_line_count: i32 = @as(i32, explicit_track_count) + 1;
    std.debug.assert(line != 0);
    return ozClamped(if (line > 0) @as(i32, line) - 1 else @as(i32, line) + explicit_line_count);
}

/// 两条线之间的轨道数
pub fn span(l: Line(Oz)) u16 {
    return @intCast(@max(l.end - l.start, 0));
}

/// 原点为零的放置：自动、某条线、跨几条
pub const OzPlacement = union(enum) {
    auto,
    line: Oz,
    span: u16,

    /// 样式里的放置 → 原点为零（线号 0 当自动；跨度夹到 1～最大轨道数）
    pub fn from(p: types.GridPlacement, explicit_track_count: u16) OzPlacement {
        return switch (p) {
            .auto => .auto,
            .span => |s| .{ .span = std.math.clamp(s, 1, max_grid_tracks) },
            .span_fit => |s| .{ .span = std.math.clamp(s, 1, @max(1, @min(explicit_track_count, max_grid_tracks))) },
            .line => |l| if (l == 0) .auto else .{ .line = cssLineToOz(l, explicit_track_count) },
        };
    }
};

pub fn ozLine(l: Line(types.GridPlacement), explicit_track_count: u16) Line(OzPlacement) {
    return .{ .start = .from(l.start, explicit_track_count), .end = .from(l.end, explicit_track_count) };
}

/// 至少有一端是线号：位置是确定的（不用自动放置）
pub fn isDefinite(l: Line(OzPlacement)) bool {
    return l.start == .line or l.end == .line;
}

/// 位置确定时求出起止线
pub fn resolveDefiniteGridLines(l: Line(OzPlacement)) Line(Oz) {
    return switch (l.start) {
        .line => |a| switch (l.end) {
            .line => |b| if (a == b) .{ .start = a, .end = a + 1 } else .{ .start = @min(a, b), .end = @max(a, b) },
            .span => |s| .{ .start = a, .end = a + @as(i16, @intCast(s)) },
            .auto => .{ .start = a, .end = a + 1 },
        },
        .span => |s| switch (l.end) {
            .line => |b| .{ .start = b - @as(i16, @intCast(s)), .end = b },
            else => unreachable,
        },
        .auto => switch (l.end) {
            .line => |b| .{ .start = b - 1, .end = b },
            else => unreachable,
        },
    };
}

/// 位置不确定时的跨度
pub fn indefiniteSpan(l: Line(OzPlacement)) u16 {
    return switch (l.start) {
        .line => switch (l.end) {
            .span => |s| s,
            .auto => 1,
            .line => unreachable,
        },
        .span => |s| s,
        .auto => switch (l.end) {
            .span => |s| s,
            else => 1,
        },
    };
}

/// 位置不确定的项目：起点由外面给（自动放置找到的），推出终点
pub fn resolveIndefiniteGridTracks(l: Line(OzPlacement), start: Oz) Line(Oz) {
    return .{ .start = start, .end = start + @as(i16, @intCast(indefiniteSpan(l))) };
}

/// 绝对定位的项目：线号定的两端求出来，跨度只在另一端是线号时才算，其余是 null（贴容器的边框盒）
pub fn resolveAbsolutelyPositionedGridTracks(l: Line(OzPlacement)) Line(?Oz) {
    return switch (l.start) {
        .line => |a| switch (l.end) {
            .line => |b| if (a == b) .{ .start = a, .end = a + 1 } else .{ .start = @min(a, b), .end = @max(a, b) },
            .span => |s| .{ .start = a, .end = a + @as(i16, @intCast(s)) },
            .auto => .{ .start = a, .end = null },
        },
        .span => |s| switch (l.end) {
            .line => |b| .{ .start = b - @as(i16, @intCast(s)), .end = b },
            else => .{ .start = null, .end = null },
        },
        .auto => switch (l.end) {
            .line => |b| .{ .start = null, .end = b },
            else => .{ .start = null, .end = null },
        },
    };
}

// ─── 轨道数 ───

/// 一个方向上隐式网格在显式网格前、显式网格本身、隐式网格在后的轨道数
pub const TrackCounts = struct {
    negative_implicit: u16 = 0,
    explicit: u16 = 0,
    positive_implicit: u16 = 0,

    pub fn len(c: TrackCounts) usize {
        return @as(usize, c.negative_implicit) + c.explicit + c.positive_implicit;
    }
    pub fn implicitStartLine(c: TrackCounts) Oz {
        return -@as(i16, @intCast(c.negative_implicit));
    }
    pub fn implicitEndLine(c: TrackCounts) Oz {
        return @intCast(@as(u32, c.explicit) + c.positive_implicit);
    }
    /// 网格线 → 紧跟在它后面的轨道（占用矩阵的下标）
    pub fn ozLineToNextTrack(c: TrackCounts, line: Oz) i16 {
        return line + @as(i16, @intCast(c.negative_implicit));
    }
    /// 占用矩阵的轨道 → 它前面那条网格线
    pub fn trackToPrevOzLine(c: TrackCounts, index: u16) Oz {
        return @as(i16, @intCast(index)) - @as(i16, @intCast(c.negative_implicit));
    }
    /// 网格线 → 轨道数组（轨道和间隙交替）里这条线的下标；超出现有网格时 null
    pub fn tryTrackVecIndex(c: TrackCounts, line: Oz) ?usize {
        if (line < -@as(i16, @intCast(c.negative_implicit))) return null;
        if (line > @as(i16, @intCast(@as(u32, c.explicit) + c.positive_implicit))) return null;
        return 2 * @as(usize, @intCast(line + @as(i16, @intCast(c.negative_implicit))));
    }
    pub fn trackVecIndex(c: TrackCounts, line: Oz) usize {
        return c.tryTrackVecIndex(line).?;
    }
};

/// 一个项目从这条线开始时至少要有几条负方向的隐式轨道
pub fn impliedNegativeImplicitTracks(line: Oz) u16 {
    return if (line < 0) @abs(line) else 0;
}

/// 一个项目在这条线结束时至少要有几条正方向的隐式轨道
pub fn impliedPositiveImplicitTracks(line: Oz, explicit_track_count: u16) u16 {
    return if (line > @as(i16, @intCast(explicit_track_count))) @as(u16, @intCast(line)) - explicit_track_count else 0;
}

// ─── 轨道 ───

pub const GridTrackKind = enum { track, gutter };

/// 一条轨道（或间隙）排版时的状态
pub const GridTrack = struct {
    kind: GridTrackKind,
    /// 塌掉的轨道（auto-fit 的空轨道）：尺寸当 0，两边的间隙也塌掉
    is_collapsed: bool = false,
    min: types.MinTrackSizing,
    max: types.MaxTrackSizing,
    /// 到容器起点的距离
    offset: f32 = 0,
    base_size: f32 = 0,
    /// 可能是无穷大
    growth_limit: f32 = 0,
    /// 量另一个方向时给可用空间估计加的量（对齐方式带来的）
    content_alignment_adjustment: f32 = 0,
    item_incurred_increase: f32 = 0,
    base_size_planned_increase: f32 = 0,
    growth_limit_planned_increase: f32 = 0,
    infinitely_growable: bool = false,
    /// max 是 fit-content() 时解析出来的上限（不是或解析不了时是无穷大），每轮轨道尺寸计算前解析一次
    fit_content_limit: f32 = std.math.inf(f32),

    pub fn track(min: types.MinTrackSizing, max: types.MaxTrackSizing) GridTrack {
        return .{ .kind = .track, .min = min, .max = max };
    }
    pub fn gutter(size: types.LengthPercentage) GridTrack {
        return switch (size) {
            .length => |v| .{ .kind = .gutter, .min = .{ .length = v }, .max = .{ .length = v } },
            .percent => |v| .{ .kind = .gutter, .min = .{ .percent = v }, .max = .{ .percent = v } },
        };
    }
    pub fn collapse(t: *GridTrack) void {
        t.is_collapsed = true;
        t.min = .{ .length = 0 };
        t.max = .{ .length = 0 };
        t.fit_content_limit = std.math.inf(f32);
    }
    pub fn isFlexible(t: GridTrack) bool {
        return t.max == .fr;
    }
    pub fn usesPercentage(t: GridTrack) bool {
        return t.min.usesPercentage() or t.max.usesPercentage();
    }
    pub fn hasIntrinsicSizingFunction(t: GridTrack) bool {
        return t.min.isIntrinsic() or t.max.isIntrinsic();
    }
    pub fn resolveFitContentLimit(t: *GridTrack, axis_inner_size: ?f32) void {
        t.fit_content_limit = t.max.fitContentLimit(axis_inner_size) orelse std.math.inf(f32);
    }
    pub fn fitContentLimitedGrowthLimit(t: GridTrack) f32 {
        return @min(t.growth_limit, t.fit_content_limit);
    }
    pub fn flexFactor(t: GridTrack) f32 {
        return switch (t.max) {
            .fr => |f| f,
            else => 0,
        };
    }
};

// ─── 格子占用 ───

pub const CellOccupancyState = enum { unoccupied, definitely_placed, auto_placed };

/// 一条轨道里一段连续占用的格子（沿轨道方向的网格线范围，原点为零）
const OccupiedInterval = struct {
    start: i16,
    end: i16,
    state: CellOccupancyState,

    fn overlaps(i: OccupiedInterval, s: i16, e: i16) bool {
        return i.start < e and i.end > s;
    }
};

/// 一条轨道里占用的格子：有序、不相交的区间（挨着且状态相同的合并）
const TrackIntervals = struct {
    intervals: std.ArrayList(OccupiedInterval) = .empty,
    /// 从这条（副方向的）轨道开始的自动放置项目最远到哪条线
    auto_placement_cursor: ?Oz = null,

    fn isEmpty(t: *const TrackIntervals) bool {
        return t.intervals.items.len == 0;
    }

    /// 把 [s, e) 的格子设成 state（覆盖已有的）
    fn paint(t: *TrackIntervals, a: std.mem.Allocator, s: i16, e: i16, state: CellOccupancyState) Error!void {
        if (s >= e) return;
        const items = t.intervals.items;
        // 常见情况：画在所有区间后面
        if (items.len == 0) return t.intervals.append(a, .{ .start = s, .end = e, .state = state });
        const last = &items[items.len - 1];
        if (last.end <= s) {
            if (last.state == state and last.end == s) last.end = e else try t.intervals.append(a, .{ .start = s, .end = e, .state = state });
            return;
        }
        var result: std.ArrayList(OccupiedInterval) = .empty;
        for (items) |i| {
            if (i.end <= s) try result.append(a, i) else if (i.start < s) try result.append(a, .{ .start = i.start, .end = s, .state = i.state });
        }
        if (result.items.len > 0 and result.items[result.items.len - 1].state == state and result.items[result.items.len - 1].end == s) {
            result.items[result.items.len - 1].end = e;
        } else try result.append(a, .{ .start = s, .end = e, .state = state });
        for (items) |i| {
            const trimmed: OccupiedInterval = if (i.start >= e) i else if (i.end > e) .{ .start = e, .end = i.end, .state = i.state } else continue;
            const prev = &result.items[result.items.len - 1];
            if (prev.state == trimmed.state and prev.end == trimmed.start) prev.end = trimmed.end else try result.append(a, trimmed);
        }
        t.intervals = result;
    }

    /// 沿轨道找 [s, e) 时最后会撞上的那个区间的末格；整段都空时 null
    fn collisionExtent(t: *const TrackIntervals, s: i16, e: i16) ?i16 {
        var k = t.intervals.items.len;
        while (k > 0) {
            k -= 1;
            const i = t.intervals.items[k];
            if (i.end <= s) break;
            if (i.overlaps(s, e)) return i.end - 1;
        }
        return null;
    }
};

/// 自动放置时记录哪些格子被占了（按轨道存区间，两个方向各一份），也记着显式、隐式各有几条轨道
pub const CellOccupancyMatrix = struct {
    a: std.mem.Allocator,
    columns: TrackCounts,
    rows: TrackCounts,
    /// 每一行：这一行里被占的列区间
    row_intervals: std.ArrayList(TrackIntervals),
    /// 每一列：这一列里被占的行区间
    column_intervals: std.ArrayList(TrackIntervals),

    pub fn init(a: std.mem.Allocator, columns: TrackCounts, rows: TrackCounts) Error!CellOccupancyMatrix {
        var m: CellOccupancyMatrix = .{ .a = a, .columns = columns, .rows = rows, .row_intervals = .empty, .column_intervals = .empty };
        try m.row_intervals.appendNTimes(a, .{}, rows.len());
        try m.column_intervals.appendNTimes(a, .{}, columns.len());
        return m;
    }

    /// 某个方向的轨道各自的区间（行轨道的区间是列坐标，反之亦然）
    fn trackLists(m: *CellOccupancyMatrix, track_axis: AbsoluteAxis) []TrackIntervals {
        return if (track_axis == .horizontal) m.column_intervals.items else m.row_intervals.items;
    }

    pub fn trackCounts(m: *const CellOccupancyMatrix, axis: AbsoluteAxis) TrackCounts {
        return if (axis == .horizontal) m.columns else m.rows;
    }

    fn expandToFitRange(m: *CellOccupancyMatrix, row_span: Line(Oz), col_span: Line(Oz)) Error!void {
        const req_neg_rows: u16 = @intCast(@max(-@as(i16, @intCast(m.rows.negative_implicit)) - row_span.start, 0));
        const req_pos_rows: u16 = @intCast(@max(row_span.end - m.rows.implicitEndLine(), 0));
        const req_neg_cols: u16 = @intCast(@max(-@as(i16, @intCast(m.columns.negative_implicit)) - col_span.start, 0));
        const req_pos_cols: u16 = @intCast(@max(col_span.end - m.columns.implicitEndLine(), 0));
        // 区间存的是原点为零的坐标，前面加轨道不用平移
        if (req_neg_rows > 0) try m.row_intervals.insertSlice(m.a, 0, try emptyTracks(m.a, req_neg_rows));
        if (req_pos_rows > 0) try m.row_intervals.appendNTimes(m.a, .{}, req_pos_rows);
        if (req_neg_cols > 0) try m.column_intervals.insertSlice(m.a, 0, try emptyTracks(m.a, req_neg_cols));
        if (req_pos_cols > 0) try m.column_intervals.appendNTimes(m.a, .{}, req_pos_cols);
        m.rows.negative_implicit += req_neg_rows;
        m.rows.positive_implicit += req_pos_rows;
        m.columns.negative_implicit += req_neg_cols;
        m.columns.positive_implicit += req_pos_cols;
    }

    fn emptyTracks(a: std.mem.Allocator, n: u16) Error![]TrackIntervals {
        const s = try a.alloc(TrackIntervals, n);
        @memset(s, .{});
        return s;
    }

    /// 把一块区域标成占用（不够大就扩）
    pub fn markAreaAs(m: *CellOccupancyMatrix, primary_axis: AbsoluteAxis, primary_span: Line(Oz), secondary_span: Line(Oz), value: CellOccupancyState) Error!void {
        const row_span = if (primary_axis == .horizontal) secondary_span else primary_span;
        const col_span = if (primary_axis == .horizontal) primary_span else secondary_span;
        try m.expandToFitRange(row_span, col_span);
        if (value == .auto_placed and primary_span.start < primary_span.end and secondary_span.start < secondary_span.end) {
            m.advanceAutoPlacementCursor(primary_axis, secondary_span.start, primary_span.end);
        }
        var r = m.rows.ozLineToNextTrack(row_span.start);
        while (r < m.rows.ozLineToNextTrack(row_span.end)) : (r += 1) try m.row_intervals.items[@intCast(r)].paint(m.a, col_span.start, col_span.end, value);
        var c = m.columns.ozLineToNextTrack(col_span.start);
        while (c < m.columns.ozLineToNextTrack(col_span.end)) : (c += 1) try m.column_intervals.items[@intCast(c)].paint(m.a, row_span.start, row_span.end, value);
    }

    /// 查一块区域有没有被占：全空时 null；否则返回沿主方向下一个不一定还会撞上的位置（让搜索直接跳过去）
    pub fn lineAreaCollisionJump(m: *CellOccupancyMatrix, primary_axis: AbsoluteAxis, primary_span: Line(Oz), secondary_span: Line(Oz)) ?Oz {
        const lists = m.trackLists(primary_axis.other());
        const counts = m.trackCounts(primary_axis.other());
        // 越界的格子当空的
        const s0 = @max(counts.ozLineToNextTrack(secondary_span.start), 0);
        const s1 = @min(counts.ozLineToNextTrack(secondary_span.end), @as(i16, @intCast(lists.len)));
        var extent: ?i16 = null;
        var i = s0;
        while (i < s1) : (i += 1) {
            const cell = lists[@intCast(i)].collisionExtent(primary_span.start, primary_span.end) orelse continue;
            extent = if (extent) |e| @max(e, cell) else cell;
        }
        return if (extent) |e| e + 1 else null;
    }

    /// 某方向一段轨道里有被占的：返回越过最后一条非空轨道的位置；全空时 null（给跨满另一个方向所有轨道的项目用）
    pub fn occupiedTrackJump(m: *CellOccupancyMatrix, axis: AbsoluteAxis, sp: Line(Oz)) ?Oz {
        const counts = m.trackCounts(axis);
        const lists = m.trackLists(axis);
        const start = @max(counts.ozLineToNextTrack(sp.start), 0);
        var k = @min(counts.ozLineToNextTrack(sp.end), @as(i16, @intCast(lists.len)));
        while (k > start) {
            k -= 1;
            if (!lists[@intCast(k)].isEmpty()) return counts.trackToPrevOzLine(@intCast(k)) + 1;
        }
        return null;
    }

    pub fn rowIsOccupied(m: *CellOccupancyMatrix, row_index: usize) bool {
        const lists = m.trackLists(.vertical);
        return row_index < lists.len and !lists[row_index].isEmpty();
    }
    pub fn columnIsOccupied(m: *CellOccupancyMatrix, column_index: usize) bool {
        const lists = m.trackLists(.horizontal);
        return column_index < lists.len and !lists[column_index].isEmpty();
    }

    /// 从副方向某条轨道开始的稀疏放置游标
    pub fn autoPlacementCursor(m: *CellOccupancyMatrix, track_type: AbsoluteAxis, start_at: Oz) ?Oz {
        const counts = m.trackCounts(track_type.other());
        const idx = counts.ozLineToNextTrack(start_at);
        const lists = m.trackLists(track_type.other());
        if (idx < 0 or idx >= lists.len) return null;
        return lists[@intCast(idx)].auto_placement_cursor;
    }

    fn advanceAutoPlacementCursor(m: *CellOccupancyMatrix, primary_axis: AbsoluteAxis, secondary_start: Oz, primary_end: Oz) void {
        const idx: usize = @intCast(m.trackCounts(primary_axis.other()).ozLineToNextTrack(secondary_start));
        const lists = if (primary_axis == .horizontal) m.row_intervals.items else m.column_intervals.items;
        const cur = &lists[idx].auto_placement_cursor;
        cur.* = if (cur.*) |c| @max(c, primary_end) else primary_end;
    }
};

// ─── 网格项目 ───

/// 一个网格项目排版时的状态
pub const GridItem = struct {
    node: NodeId,
    /// 在子节点里的次序
    source_order: u16,
    /// 放置算法定下来的起止线（原点为零）
    row: Line(Oz) = .{ .start = 0, .end = 0 },
    column: Line(Oz) = .{ .start = 0, .end = 0 },
    overflow: Point(types.Overflow),
    box_sizing: types.BoxSizing,
    size: Size(types.Dimension),
    min_size: Size(types.LengthPercentageAuto),
    max_size: Size(types.LengthPercentageAuto),
    aspect_ratio: ?f32,
    padding: Rect(types.LengthPercentage),
    border: Rect(types.LengthPercentage),
    margin: Rect(types.LengthPercentageAuto),
    /// 自己的 align-self，没写时是父节点的 align-items
    align_self: AlignSelf,
    /// 自己的 justify-self，没写时是父节点的 justify-items
    justify_self: AlignSelf,
    /// 第一条基线（横排），从边框盒顶边量
    baseline: ?f32 = null,
    /// 基线对齐的垫片：当作多出来的上外边距
    baseline_shim: f32 = 0,
    /// 同 row / column，换成轨道数组的下标
    row_indexes: Line(u16) = .{ .start = 0, .end = 0 },
    column_indexes: Line(u16) = .{ .start = 0, .end = 0 },
    crosses_flexible_row: bool = false,
    crosses_flexible_column: bool = false,
    crosses_intrinsic_row: bool = false,
    crosses_intrinsic_column: bool = false,
    // 一轮轨道尺寸计算里有效的缓存
    grid_area_size_cache: ?Size(?f32) = null,
    known_dimensions_cache: ?struct { area: Size(?f32), known: Size(?f32) } = null,
    min_content_contribution_cache: Size(?f32) = types.none_size,
    minimum_contribution_cache: Size(?f32) = types.none_size,
    max_content_contribution_cache: Size(?f32) = types.none_size,
    /// 最终的 y 位置（不含相对偏移）和高度：算容器的基线用
    y_position: f32 = 0,
    height: f32 = 0,

    pub fn init(node: NodeId, style: *const types.Style, parent_align_items: AlignItems, parent_justify_items: AlignItems, source_order: u16) GridItem {
        return .{
            .node = node,
            .source_order = source_order,
            .overflow = style.overflow,
            .box_sizing = style.box_sizing,
            .size = style.size,
            .min_size = style.min_size,
            .max_size = style.max_size,
            .aspect_ratio = style.aspect_ratio,
            .padding = style.padding,
            .border = style.border,
            .margin = style.margin,
            .align_self = style.align_self orelse parent_align_items,
            .justify_self = style.justify_self orelse parent_justify_items,
        };
    }

    pub fn hasAutoBlockMargin(it: *const GridItem) bool {
        return it.margin.top == .auto or it.margin.bottom == .auto;
    }

    /// 高度是百分比、又跨了内容尺寸或弹性的行：和基线对齐互相依赖，不参加基线对齐（规范 §10.6）
    pub fn hasCyclicBlockSizeDependency(it: *const GridItem) bool {
        return it.size.height == .percent and (it.crosses_intrinsic_row or it.crosses_flexible_row);
    }

    pub fn participatesInBaselineAlignment(it: *const GridItem) bool {
        return it.align_self.keyword == .baseline and !it.hasAutoBlockMargin() and !it.hasCyclicBlockSizeDependency();
    }

    pub fn placement(it: *const GridItem, axis: AbsoluteAxis) Line(Oz) {
        return if (axis == .vertical) it.row else it.column;
    }
    pub fn placementIndexes(it: *const GridItem, axis: AbsoluteAxis) Line(u16) {
        return if (axis == .vertical) it.row_indexes else it.column_indexes;
    }
    /// 轨道数组里这个项目跨过的轨道和中间的线（不含两边的线）
    pub fn trackRangeExcludingLines(it: *const GridItem, axis: AbsoluteAxis) struct { start: usize, end: usize } {
        const ix = it.placementIndexes(axis);
        return .{ .start = @as(usize, ix.start) + 1, .end = ix.end };
    }
    pub fn spannedTracks(it: *const GridItem, axis: AbsoluteAxis, tracks: []const GridTrack) []const GridTrack {
        const r = it.trackRangeExcludingLines(axis);
        return tracks[r.start..r.end];
    }
    pub fn spanCount(it: *const GridItem, axis: AbsoluteAxis) u16 {
        return span(it.placement(axis));
    }
    pub fn crossesFlexibleTrack(it: *const GridItem, axis: AbsoluteAxis) bool {
        return if (axis == .horizontal) it.crosses_flexible_column else it.crosses_flexible_row;
    }
    pub fn crossesIntrinsicTrack(it: *const GridItem, axis: AbsoluteAxis) bool {
        return if (axis == .horizontal) it.crosses_intrinsic_column else it.crosses_intrinsic_row;
    }

    /// 跨多条轨道时算受限的 min / max-content 贡献用的上限：跨的轨道 max 都是固定值（含 fit-content 的参数）时是它们的和
    pub fn spannedTrackLimit(it: *const GridItem, axis: AbsoluteAxis, tracks: []const GridTrack, axis_parent_size: ?f32) ?f32 {
        var sum: f32 = 0;
        for (it.spannedTracks(axis, tracks)) |t| sum += t.max.definiteLimit(axis_parent_size) orelse return null;
        return sum;
    }

    /// 同上，但不算 fit-content 的参数：夹自动最小贡献用
    pub fn spannedFixedTrackLimit(it: *const GridItem, axis: AbsoluteAxis, tracks: []const GridTrack, axis_parent_size: ?f32) ?f32 {
        var sum: f32 = 0;
        for (it.spannedTracks(axis, tracks)) |t| sum += t.max.definiteValue(axis_parent_size) orelse return null;
        return sum;
    }

    fn isStretchAligned(_: *const GridItem, alignment: AlignSelf) bool {
        return alignment.keyword == .stretch or alignment.keyword == .normal;
    }

    fn knownDimensionsCached(it: *GridItem, grid_area_size: Size(?f32)) Size(?f32) {
        if (it.known_dimensions_cache) |e| if (eqlOptSize(e.area, grid_area_size)) return e.known;
        const k = it.knownDimensions(grid_area_size);
        it.known_dimensions_cache = .{ .area = grid_area_size, .known = k };
        return k;
    }

    /// 量子节点时给的已知尺寸：主要是按 stretch 对齐把格子的尺寸给它（下面的百分比才解析得了）
    fn knownDimensions(it: *const GridItem, grid_area_size: Size(?f32)) Size(?f32) {
        const margins = it.marginsAxisSumsWithBaselineShims(grid_area_size.width);
        const ratio = it.aspect_ratio;
        // 百分比的内边距、边框按格子的宽解析
        const padding = types.resolveRectOrZero(it.padding, grid_area_size.width);
        const border = types.resolveRectOrZero(it.border, grid_area_size.width);
        const pb = padding.add(border).sumAxes();
        const adj = if (it.box_sizing == .content_box) pb else types.zero_size;
        const inherent = types.maybeAdd(types.applyAspectRatio(types.resolveSize(it.size, grid_area_size), ratio), adj);
        const min_size = types.maybeMax(types.orSize(types.maybeAdd(types.applyAspectRatio(types.resolveSize(it.min_size, grid_area_size), ratio), adj), .{ .width = pb.width, .height = pb.height }), pb);
        const max_size = types.maybeAdd(types.applyAspectRatio(types.resolveSize(it.max_size, grid_area_size), ratio), adj);
        const area_minus_margins = types.maybeMax(types.maybeSub(grid_area_size, margins), types.zero_size);

        var width = inherent.width orelse blk: {
            // 尺寸关键字不是 auto，不拉伸：stretch 直接是确定的宽，其余在量内容时处理
            if (it.size.width.isSizingKeyword()) {
                if (tree_mod.resolveSizingKeyword(it.size.width, area_minus_margins.width, grid_area_size.width)) |r| switch (r) {
                    .exact => |w| break :blk w,
                    else => {},
                };
                break :blk null;
            }
            // stretch / normal 对齐、两边外边距都不是 auto：拉满格子
            if (it.margin.left != .auto and it.margin.right != .auto and it.isStretchAligned(it.justify_self)) break :blk area_minus_margins.width;
            break :blk null;
        };
        var sz = types.applyAspectRatio(.{ .width = width, .height = inherent.height }, ratio);
        width = sz.width;
        const height = sz.height orelse blk: {
            if (it.size.height.isSizingKeyword()) {
                if (tree_mod.resolveSizingKeyword(it.size.height, area_minus_margins.height, grid_area_size.height)) |r| switch (r) {
                    .exact => |h| break :blk h,
                    else => {},
                };
                break :blk null;
            }
            if (it.margin.top != .auto and it.margin.bottom != .auto and it.isStretchAligned(it.align_self)) break :blk area_minus_margins.height;
            break :blk null;
        };
        sz = types.applyAspectRatio(.{ .width = width, .height = height }, ratio);
        return types.maybeClamp(sz, min_size, max_size);
    }

    /// 一个方向上跨的轨道都定了固定尺寸时，格子在这个方向的尺寸；另一个方向用估计值（见规范 §11.1 的概述）
    pub fn gridAreaSize(it: *const GridItem, axis: AbsoluteAxis, axis_tracks: []const GridTrack, other_tracks: []const GridTrack, available: Size(?f32), estimate: anytype) Size(?f32) {
        var out = types.none_size;
        out.set(axis, blk: {
            var sum: f32 = 0;
            for (it.spannedTracks(axis, axis_tracks)) |t| {
                const mn = t.min.definiteValue(available.get(axis)) orelse break :blk null;
                const mx = t.max.definiteValue(available.get(axis)) orelse break :blk null;
                if (mn != mx) break :blk null;
                sum += t.base_size;
            }
            break :blk sum;
        });
        out.set(axis.other(), blk: {
            var sum: f32 = 0;
            for (it.spannedTracks(axis.other(), other_tracks)) |t| {
                const s = estimate.f(t, available.get(axis.other())) orelse break :blk null;
                sum += s + t.content_alignment_adjustment;
            }
            break :blk sum;
        });
        return out;
    }

    pub fn gridAreaSizeCached(it: *GridItem, axis: AbsoluteAxis, axis_tracks: []const GridTrack, other_tracks: []const GridTrack, available: Size(?f32), estimate: anytype) Size(?f32) {
        if (it.grid_area_size_cache) |c| return c;
        const s = it.gridAreaSize(axis, axis_tracks, other_tracks, available, estimate);
        it.grid_area_size_cache = s;
        return s;
    }

    /// 量尺寸贡献时的外边距（左右的百分比总按 0 算：容器宽度不确定时会循环依赖）
    pub fn marginsAxisSumsWithBaselineShims(it: *const GridItem, inner_node_width: ?f32) Size(f32) {
        const r: Rect(f32) = .{
            .left = it.margin.left.resolveOrZero(0),
            .right = it.margin.right.resolveOrZero(0),
            .top = it.margin.top.resolveOrZero(inner_node_width) + it.baseline_shim,
            .bottom = it.margin.bottom.resolveOrZero(inner_node_width),
        };
        return r.sumAxes();
    }

    fn contribution(it: *GridItem, tree: anytype, axis: AbsoluteAxis, grid_area_size: Size(?f32), available: Size(?f32), fallback: AvailableSpace) Error!f32 {
        const known = it.knownDimensionsCached(grid_area_size);
        if (known.get(axis)) |s| return s;
        const minus = it.availableSpaceMinusMargins(grid_area_size, available);
        const avail: Size(AvailableSpace) = .{
            .width = if (minus.width) |w| .{ .definite = w } else fallback,
            .height = if (minus.height) |h| .{ .definite = h } else fallback,
        };
        return tree_mod.measureChildSize(tree, it.node, known, grid_area_size, it.keywordAdjustedAvailableSpace(grid_area_size, avail), .inherent_size, axis);
    }

    pub fn minContentContribution(it: *GridItem, tree: anytype, axis: AbsoluteAxis, grid_area_size: Size(?f32), available: Size(?f32)) Error!f32 {
        return it.contribution(tree, axis, grid_area_size, available, .min_content);
    }
    pub fn minContentContributionCached(it: *GridItem, tree: anytype, axis: AbsoluteAxis, grid_area_size: Size(?f32), available: Size(?f32)) Error!f32 {
        if (it.min_content_contribution_cache.get(axis)) |s| return s;
        const s = try it.minContentContribution(tree, axis, grid_area_size, available);
        it.min_content_contribution_cache.set(axis, s);
        return s;
    }
    pub fn maxContentContribution(it: *GridItem, tree: anytype, axis: AbsoluteAxis, grid_area_size: Size(?f32), available: Size(?f32)) Error!f32 {
        return it.contribution(tree, axis, grid_area_size, available, .max_content);
    }
    pub fn maxContentContributionCached(it: *GridItem, tree: anytype, axis: AbsoluteAxis, grid_area_size: Size(?f32), available: Size(?f32)) Error!f32 {
        if (it.max_content_contribution_cache.get(axis)) |s| return s;
        const s = try it.maxContentContribution(tree, axis, grid_area_size, available);
        it.max_content_contribution_cache.set(axis, s);
        return s;
    }

    /// 给项目外边距盒的可用空间减掉外边距（和基线垫片）：外边距按格子的宽解析，auto 当 0
    fn availableSpaceMinusMargins(it: *const GridItem, grid_area_size: Size(?f32), available: Size(?f32)) Size(?f32) {
        if (available.width == null and available.height == null) return available;
        const m = types.resolveRectOrZero(it.margin, grid_area_size.width);
        return .{
            .width = if (available.width) |w| @max(w - m.horizontalSum(), 0) else null,
            .height = if (available.height) |h| @max(h - m.verticalSum() - it.baseline_shim, 0) else null,
        };
    }

    /// 尺寸样式是 min-content / max-content / fit-content 时，在那个方向上换成对应的可用空间约束
    fn keywordAdjustedAvailableSpace(it: *const GridItem, grid_area_size: Size(?f32), available: Size(AvailableSpace)) Size(AvailableSpace) {
        if (!it.size.width.isSizingKeyword() and !it.size.height.isSizingKeyword()) return available;
        const margins = it.marginsAxisSumsWithBaselineShims(grid_area_size.width);
        var out = available;
        for ([_]AbsoluteAxis{ .horizontal, .vertical }) |axis| {
            const st = it.size.get(axis);
            if (!st.isSizingKeyword()) continue;
            const stretch: ?f32 = if (grid_area_size.get(axis)) |g| @max(g - margins.get(axis), 0) else null;
            if (tree_mod.resolveSizingKeyword(st, stretch, grid_area_size.get(axis))) |r| switch (r) {
                .measure => |a| out.set(axis, a),
                else => {},
            };
        }
        return out;
    }

    /// 最小贡献：项目能有的最小外尺寸（规范 §6.6 自动最小尺寸）
    pub fn minimumContribution(it: *GridItem, tree: anytype, axis: AbsoluteAxis, axis_tracks: []const GridTrack, grid_area_size: Size(?f32), inner_node_size: Size(?f32)) Error!f32 {
        const padding = types.resolveRectOrZero(it.padding, grid_area_size.width);
        const border = types.resolveRectOrZero(it.border, grid_area_size.width);
        const pb = padding.add(border).sumAxes();
        const adj = if (it.box_sizing == .content_box) pb else types.zero_size;
        // 确定的首选尺寸：夹在最小、最大尺寸之间
        if (types.maybeAdd(types.applyAspectRatio(types.resolveSize(it.size, grid_area_size), it.aspect_ratio), adj).get(axis)) |s| {
            const min_st = it.min_size.get(axis);
            const max_st = it.max_size.get(axis);
            if (min_st == .auto and max_st == .auto) return s;
            const basis = grid_area_size.get(axis);
            const a = adj.get(axis);
            return types.maybeClamp(s, types.maybeAdd(min_st.resolve(basis), a), types.maybeAdd(max_st.resolve(basis), a));
        }
        // 尺寸关键字（stretch 以外）不算 auto：最小贡献就是 min-content 贡献
        const st = it.size.get(axis);
        if (st.isSizingKeyword() and !st.isStretch()) return it.minContentContributionCached(tree, axis, grid_area_size, grid_area_size);
        const zero_area: Size(?f32) = .{ .width = grid_area_size.width orelse 0, .height = grid_area_size.height orelse 0 };
        if (types.maybeAdd(types.applyAspectRatio(types.resolveSize(it.min_size, zero_area), it.aspect_ratio), adj).get(axis)) |m| return m;
        if (it.overflow.get(axis).automaticMinSize()) |m| return m;
        // 自动最小尺寸：跨了 min 是 auto 的轨道、而且跨多条时都不是弹性轨道，才用基于内容的最小尺寸，否则是 0
        const spanned = it.spannedTracks(axis, axis_tracks);
        var spans_auto_min = false;
        var any_fr = false;
        for (spanned) |t| {
            if (t.min.behavesAsAuto(inner_node_size.get(axis))) spans_auto_min = true;
            if (t.max == .fr) any_fr = true;
        }
        if (!(spans_auto_min and (spanned.len == 1 or !any_fr))) return 0;
        const mc = try it.minContentContributionCached(tree, axis, grid_area_size, grid_area_size);
        // 基于内容的最小尺寸还要被跨过的轨道的固定 max 之和夹住（外边距盒按拉伸放进去，不小于内边距加边框）
        const limit = it.spannedFixedTrackLimit(axis, axis_tracks, inner_node_size.get(axis));
        const margins = it.marginsAxisSumsWithBaselineShims(grid_area_size.width);
        return if (limit) |l| @min(mc, @max(l - margins.get(axis), pb.get(axis))) else mc;
    }

    pub fn minimumContributionCached(it: *GridItem, tree: anytype, axis: AbsoluteAxis, axis_tracks: []const GridTrack, grid_area_size: Size(?f32), inner_node_size: Size(?f32)) Error!f32 {
        if (it.minimum_contribution_cache.get(axis)) |s| return s;
        const s = try it.minimumContribution(tree, axis, axis_tracks, grid_area_size, inner_node_size);
        it.minimum_contribution_cache.set(axis, s);
        return s;
    }
};

fn eqlOptSize(a: Size(?f32), b: Size(?f32)) bool {
    return std.meta.eql(a.width, b.width) and std.meta.eql(a.height, b.height);
}

test "网格线坐标：CSS 线号和原点为零互换；确定的放置求出起止线" {
    const t = std.testing;
    try t.expectEqual(@as(Oz, 0), cssLineToOz(1, 3));
    try t.expectEqual(@as(Oz, 3), cssLineToOz(-1, 3));
    try t.expectEqual(@as(Oz, -1), cssLineToOz(-5, 3));
    const l = ozLine(.{ .start = .{ .line = 2 }, .end = .{ .span = 3 } }, 4);
    try t.expect(isDefinite(l));
    try t.expectEqual(Line(Oz){ .start = 1, .end = 4 }, resolveDefiniteGridLines(l));
    try t.expectEqual(@as(u16, 2), indefiniteSpan(ozLine(.{ .start = .{ .span = 2 }, .end = .auto }, 4)));
}

test "格子占用：画区间时合并挨着的同状态区间；撞上时跳到最后一个占用格之后" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tr: TrackIntervals = .{};
    try tr.paint(a, 0, 2, .auto_placed);
    try tr.paint(a, 4, 6, .auto_placed);
    try tr.paint(a, 2, 4, .auto_placed);
    try t.expectEqual(@as(usize, 1), tr.intervals.items.len);
    try t.expectEqual(@as(i16, 6), tr.intervals.items[0].end);
    var m: CellOccupancyMatrix = try .init(a, .{ .explicit = 3 }, .{ .explicit = 2 });
    try m.markAreaAs(.horizontal, .{ .start = 0, .end = 2 }, .{ .start = 0, .end = 1 }, .auto_placed);
    try t.expectEqual(@as(?Oz, 2), m.lineAreaCollisionJump(.horizontal, .{ .start = 1, .end = 2 }, .{ .start = 0, .end = 1 }));
    try t.expectEqual(@as(?Oz, null), m.lineAreaCollisionJump(.horizontal, .{ .start = 2, .end = 3 }, .{ .start = 0, .end = 1 }));
    // 超出现有网格时扩出隐式轨道
    try m.markAreaAs(.horizontal, .{ .start = -1, .end = 0 }, .{ .start = 2, .end = 3 }, .definitely_placed);
    try t.expectEqual(@as(u16, 1), m.columns.negative_implicit);
    try t.expectEqual(@as(u16, 1), m.rows.positive_implicit);
}
