//! 网格的结构：显式网格有几条轨道（含 repeat(auto-fill / auto-fit) 的次数）、隐式网格的估计、
//! 项目放置（规范 §8.5 的自动放置算法）、按样式建轨道数组（轨道和间隙交替）。
//! 移植自 Taffy 0.16 `compute/grid/explicit_grid.rs`、`implicit_grid.rs`、`placement.rs`（MIT）。
const std = @import("std");
const types = @import("../types.zig");
const g = @import("types.zig");
const Line = types.Line;
const AbsoluteAxis = types.AbsoluteAxis;
const Style = types.Style;
const TrackSizing = types.TrackSizing;
const Oz = g.Oz;
const OzPlacement = g.OzPlacement;
const TrackCounts = g.TrackCounts;
const GridTrack = g.GridTrack;
const GridItem = g.GridItem;
const CellOccupancyMatrix = g.CellOccupancyMatrix;
const Error = @import("../tree.zig").Error;

// ─── 显式网格 ───

/// auto-fill / auto-fit 怎么定次数
pub const AutoRepeatStrategy = enum {
    /// 容器在这个方向有确定的尺寸或最大尺寸：不溢出内容盒的最多次数
    max_repetitions_that_do_not_overflow,
    /// 只有确定的最小尺寸：满足最小尺寸的最少次数
    min_repetitions_that_do_overflow,
};

/// 显式网格这个方向：auto 重复的次数、轨道总数
pub fn explicitGridSizeInAxis(style: *const Style, auto_fit_container_size: ?f32, strategy: AutoRepeatStrategy, axis: AbsoluteAxis) struct { repetitions: u16, tracks: u16 } {
    const template = style.gridTemplateTracks(axis);
    if (template.len == 0) return .{ .repetitions = 0, .tracks = 0 };
    // repeat() 里没有轨道：整个定义无效
    for (template) |c| switch (c) {
        .repeat => |r| if (r.tracks.len == 0) return .{ .repetitions = 0, .tracks = 0 },
        else => {},
    };
    var non_auto: u32 = 0;
    var auto_count: u16 = 0;
    var all_fixed = true;
    for (template) |c| switch (c) {
        .single => |t| {
            non_auto +|= 1;
            all_fixed = all_fixed and t.hasFixedComponent();
        },
        .repeat => |r| {
            switch (r.count) {
                .count => |n| non_auto +|= @as(u32, n) * @as(u32, @intCast(r.tracks.len)),
                else => auto_count += 1,
            }
            for (r.tracks) |t| all_fixed = all_fixed and t.hasFixedComponent();
        },
    };
    const non_auto_count: u16 = @intCast(@min(non_auto, g.max_grid_tracks));
    // 多个 auto 重复，或者 auto 重复配了不是固定尺寸的轨道：无效
    if (!(auto_count == 0 or (auto_count == 1 and all_fixed))) return .{ .repetitions = 0, .tracks = 0 };
    if (auto_count == 0) return .{ .repetitions = 0, .tracks = non_auto_count };

    var insertion_point: u32 = 0;
    var rep_tracks: []const TrackSizing = &.{};
    for (template) |c| switch (c) {
        .single => insertion_point +|= 1,
        .repeat => |r| switch (r.count) {
            .count => |n| insertion_point +|= @as(u32, n) * @as(u32, @intCast(r.tracks.len)),
            else => {
                rep_tracks = r.tracks;
                break;
            },
        },
    };
    const rep_count: u16 = @intCast(@min(rep_tracks.len, std.math.maxInt(u16)));

    const num_repetitions: u32 = if (auto_fit_container_size) |inner| blk: {
        const parent: ?f32 = inner;
        var non_repeating_used: f32 = 0;
        for (template) |c| switch (c) {
            .single => |t| non_repeating_used += trackDefiniteValue(t, parent),
            .repeat => |r| switch (r.count) {
                .count => |n| {
                    var sum: f32 = 0;
                    for (r.tracks) |t| sum += trackDefiniteValue(t, parent);
                    non_repeating_used += sum * @as(f32, @floatFromInt(n));
                },
                else => {},
            },
        };
        const gap = style.gap.get(axis).resolveOrZero(inner);
        var per_rep_tracks: f32 = 0;
        for (rep_tracks) |t| per_rep_tracks += trackDefiniteValue(t, parent);
        // 第一次重复单独算：它的间隙数取决于不重复的轨道数
        const first = non_repeating_used + per_rep_tracks + @as(f32, @floatFromInt((@as(u32, non_auto_count) + rep_count) -| 1)) * gap;
        if (first > inner) break :blk 1;
        const per_rep = per_rep_tracks + @as(f32, @floatFromInt(rep_count)) * gap;
        const fit = (inner - first) / per_rep;
        break :blk switch (strategy) {
            .max_repetitions_that_do_not_overflow => saturatingU32(@floor(fit)) +| 1,
            .min_repetitions_that_do_overflow => saturatingU32(@ceil(fit)) +| 1,
        };
    } else 1;

    // 按插入点夹住次数：插入点之前的轨道保留，之后的按源码顺序截掉（规范：过大的网格）
    const remaining = @as(u32, g.max_grid_tracks) -| insertion_point;
    const reps: u16 = if (remaining == 0) 0 else @intCast(std.math.clamp(num_repetitions, 1, std.math.divCeil(u32, remaining, rep_count) catch unreachable));
    const total: u16 = @intCast(@min(@as(u32, non_auto_count) + @as(u32, rep_count) * reps, g.max_grid_tracks));
    return .{ .repetitions = reps, .tracks = total };
}

/// 算 auto 重复次数时每条轨道按多宽算：max 确定就用 max（不小于确定的 min），否则用 min
fn trackDefiniteValue(t: TrackSizing, parent: ?f32) f32 {
    const max = t.max.definiteValue(parent);
    const min = t.min.definiteValue(parent);
    if (max) |mx| return if (min) |mn| @max(mx, mn) else mx;
    return min.?;
}

fn saturatingU32(v: f32) u32 {
    if (!(v >= 0)) return 0;
    if (v >= @as(f32, @floatFromInt(std.math.maxInt(u32)))) return std.math.maxInt(u32);
    return @intFromFloat(v);
}

/// 按轨道数和样式建一个方向的轨道数组：间隙、负方向隐式轨道、显式轨道（auto-fit 的空轨道塌掉）、正方向隐式轨道；
/// 首尾两条网格线塌掉
pub fn initializeGridTracks(a: std.mem.Allocator, tracks: *std.ArrayList(GridTrack), counts: TrackCounts, style: *const Style, axis: AbsoluteAxis, auto_repetition_count: u16, track_has_items: anytype) Error!void {
    const template = style.gridTemplateTracks(axis);
    const auto_tracks = style.gridAutoTracks(axis);
    const gap = style.gap.get(axis);
    tracks.clearRetainingCapacity();
    try tracks.ensureTotalCapacity(a, counts.len() * 2 + 1);
    tracks.appendAssumeCapacity(.gutter(gap));

    if (counts.negative_implicit > 0) {
        if (auto_tracks.len == 0) {
            try createImplicitTracks(a, tracks, counts.negative_implicit, auto_tracks, 0, gap);
        } else {
            const offset = auto_tracks.len - (counts.negative_implicit % auto_tracks.len);
            try createImplicitTracks(a, tracks, counts.negative_implicit, auto_tracks, offset, gap);
        }
    }

    var current: usize = counts.negative_implicit;
    // 显式轨道数夹过了，模板建出来的轨道也要截到这里
    const explicit_limit: usize = @as(usize, counts.negative_implicit) + counts.explicit;
    if (counts.explicit > 0) {
        for (template) |c| switch (c) {
            .single => |t| if (current < explicit_limit) {
                try tracks.append(a, .track(t.min, t.max));
                try tracks.append(a, .gutter(gap));
                current += 1;
            },
            .repeat => |r| switch (r.count) {
                .count => |n| {
                    const k = @min(r.tracks.len * n, explicit_limit - current);
                    for (0..k) |i| {
                        const t = r.tracks[i % r.tracks.len];
                        try tracks.append(a, .track(t.min, t.max));
                        try tracks.append(a, .gutter(gap));
                        current += 1;
                    }
                },
                .auto_fill, .auto_fit => {
                    const k = @min(r.tracks.len * auto_repetition_count, explicit_limit - current);
                    for (0..k) |i| {
                        const t = r.tracks[i % r.tracks.len];
                        var track: GridTrack = .track(t.min, t.max);
                        var gutter: GridTrack = .gutter(gap);
                        // auto-fit 里没有项目的轨道塌掉
                        if (r.count == .auto_fit and !track_has_items.f(current)) {
                            track.collapse();
                            gutter.collapse();
                        }
                        try tracks.append(a, track);
                        try tracks.append(a, gutter);
                        current += 1;
                    }
                    // 塌掉的轨道后面的间隙也塌了，前面的没塌；auto-fit 在最末尾时后面没有不塌的轨道，
                    // 往回把间隙塌到第一条不塌的轨道为止
                    if (r.count == .auto_fit and current == counts.len()) {
                        var k2 = tracks.items.len;
                        while (k2 > 0) {
                            k2 -= 1;
                            const p = &tracks.items[k2];
                            if (p.kind == .track and !p.is_collapsed) break;
                            p.collapse();
                        }
                    }
                },
            },
        };
    }

    const grid_area_tracks: u16 = @intCast(@as(usize, counts.negative_implicit) + counts.explicit - current);
    try createImplicitTracks(a, tracks, counts.positive_implicit + grid_area_tracks, auto_tracks, 0, gap);
    tracks.items[0].collapse();
    tracks.items[tracks.items.len - 1].collapse();
}

/// 隐式轨道按 grid-auto-* 循环取（没写时是 auto），从第 offset 个开始
fn createImplicitTracks(a: std.mem.Allocator, tracks: *std.ArrayList(GridTrack), count: u16, auto_tracks: []const TrackSizing, offset: usize, gap: types.LengthPercentage) Error!void {
    for (0..count) |i| {
        const t: TrackSizing = if (auto_tracks.len == 0) .auto else auto_tracks[(offset + i) % auto_tracks.len];
        try tracks.append(a, .track(t.min, t.max));
        try tracks.append(a, .gutter(gap));
    }
}

// ─── 隐式网格的估计 ───

/// 一个项目在两个方向上的放置（原点为零）
pub const ItemPlacement = struct {
    horizontal: Line(OzPlacement),
    vertical: Line(OzPlacement),

    pub fn get(p: ItemPlacement, axis: AbsoluteAxis) Line(OzPlacement) {
        return if (axis == .horizontal) p.horizontal else p.vertical;
    }
};

/// 估计行列数（预分配用，也是自动放置的必要一步）：显式和负方向的数是准的，正方向的是下界
pub fn gridSizeEstimate(explicit_cols: u16, explicit_rows: u16, placements: []const ItemPlacement) struct { columns: TrackCounts, rows: TrackCounts } {
    var col_min: Oz = 0;
    var col_max: Oz = 0;
    var col_span: u16 = 0;
    var row_min: Oz = 0;
    var row_max: Oz = 0;
    var row_span: u16 = 0;
    for (placements) |p| {
        const c = childMinMaxSpan(p.horizontal);
        const r = childMinMaxSpan(p.vertical);
        col_min = @min(col_min, c.min);
        col_max = @max(col_max, c.max);
        col_span = @max(col_span, c.span);
        row_min = @min(row_min, r.min);
        row_max = @max(row_max, r.max);
        row_span = @max(row_span, r.span);
    }
    const neg_cols = g.impliedNegativeImplicitTracks(col_min);
    var pos_cols = g.impliedPositiveImplicitTracks(col_max, explicit_cols);
    const neg_rows = g.impliedNegativeImplicitTracks(row_min);
    var pos_rows = g.impliedPositiveImplicitTracks(row_max, explicit_rows);
    // 有项目的跨度比估计的总轨道数还大：正方向补足
    if (neg_cols + explicit_cols + pos_cols < col_span) pos_cols = col_span - explicit_cols - neg_cols;
    if (neg_rows + explicit_rows + pos_rows < row_span) pos_rows = row_span - explicit_rows - neg_rows;
    return .{
        .columns = .{ .negative_implicit = neg_cols, .explicit = explicit_cols, .positive_implicit = pos_cols },
        .rows = .{ .negative_implicit = neg_rows, .explicit = explicit_rows, .positive_implicit = pos_rows },
    };
}

/// 一个项目保守估计用到的最小、最大网格线和跨度（规范 §8.3.1 的冲突处理：两线颠倒就交换、相同就去掉终线、两个跨度去掉终点的）
fn childMinMaxSpan(l: Line(OzPlacement)) struct { min: Oz, max: Oz, span: u16 } {
    var min: Oz = 0;
    var max: Oz = 0;
    switch (l.start) {
        .line => |a| switch (l.end) {
            .line => |b| {
                min = if (a == b) a else @min(a, b);
                max = if (a == b) a + 1 else @max(a, b);
            },
            .auto => {
                min = a;
                max = a + 1;
            },
            .span => |s| {
                min = a;
                max = a +| @as(i16, @intCast(s));
            },
        },
        else => switch (l.end) {
            .line => |b| {
                min = switch (l.start) {
                    .span => |s| b -| @as(i16, @intCast(s)),
                    else => b - 1,
                };
                max = b;
            },
            else => {},
        },
    }
    const sp: u16 = if (l.start != .line and l.end != .line) g.indefiniteSpan(l) else 1;
    return .{ .min = @max(min, g.min_oz_line), .max = @min(max, g.max_oz_line), .span = sp };
}

// ─── 放置 ───

/// 规范 §8.5：把项目放进网格，需要时长出隐式的行列。items 和 placements 一一对应（文档顺序）
pub fn placeGridItems(m: *CellOccupancyMatrix, items: []GridItem, placements: []const ItemPlacement, flow: types.GridAutoFlow) Error!void {
    const primary = flow.primaryAxis();
    const secondary = primary.other();
    // 1. 两个方向都确定的
    for (items, placements) |*it, p| {
        if (!(g.isDefinite(p.horizontal) and g.isDefinite(p.vertical))) continue;
        try record(m, it, primary, g.resolveDefiniteGridLines(p.get(primary)), g.resolveDefiniteGridLines(p.get(secondary)), .definitely_placed);
    }
    // 2. 只有副方向确定的
    for (items, placements) |*it, p| {
        if (!g.isDefinite(p.get(secondary)) or g.isDefinite(p.get(primary))) continue;
        const r = placeDefiniteSecondaryAxisItem(m, p, flow);
        try record(m, it, primary, r.primary, r.secondary, .auto_placed);
    }
    // 3. 隐式网格的列数在估计和 markAreaAs 的扩展里已经算进去了
    // 4. 其余的（只有主方向确定或两个方向都不确定）
    const start: [2]Oz = .{ m.trackCounts(primary).implicitStartLine(), m.trackCounts(secondary).implicitStartLine() };
    var pos = start;
    for (items, placements) |*it, p| {
        if (g.isDefinite(p.get(secondary))) continue;
        const r = placeIndefinitelyPositionedItem(m, p, flow, pos);
        try record(m, it, primary, r.primary, r.secondary, .auto_placed);
        // 紧凑放置每次都从头找，稀疏放置从这个项目之后接着找
        pos = if (flow.isDense()) start else .{ r.primary.end, r.secondary.start };
    }
}

fn advance(position: Oz) Oz {
    return position +| 1;
}

fn indefiniteGridSpan(position: Oz, sp: u16) Line(Oz) {
    const p: i32 = position;
    return .{ .start = @intCast(std.math.clamp(p, std.math.minInt(i16), std.math.maxInt(i16))), .end = @intCast(std.math.clamp(p + sp, std.math.minInt(i16), std.math.maxInt(i16))) };
}

const Spans = struct { primary: Line(Oz), secondary: Line(Oz) };

fn placeDefiniteSecondaryAxisItem(m: *CellOccupancyMatrix, p: ItemPlacement, flow: types.GridAutoFlow) Spans {
    const primary = flow.primaryAxis();
    const secondary = primary.other();
    const grid_start = m.trackCounts(primary).implicitStartLine();
    const sec = g.resolveDefiniteGridLines(p.get(secondary));
    var position = if (flow.isDense()) grid_start else m.autoPlacementCursor(primary, sec.start) orelse grid_start;
    const sp = g.indefiniteSpan(p.get(primary));
    while (true) {
        const prim = indefiniteGridSpan(position, sp);
        position = m.lineAreaCollisionJump(primary, prim, sec) orelse return .{ .primary = prim, .secondary = sec };
    }
}

fn placeIndefinitelyPositionedItem(m: *CellOccupancyMatrix, p: ItemPlacement, flow: types.GridAutoFlow, pos: [2]Oz) Spans {
    const primary = flow.primaryAxis();
    const secondary = primary.other();
    const ps = p.get(primary);
    const sec_span = g.indefiniteSpan(p.get(secondary));
    const prim_start = m.trackCounts(primary).implicitStartLine();
    const prim_end = m.trackCounts(primary).implicitEndLine();
    const sec_start = m.trackCounts(secondary).implicitStartLine();
    var pi = pos[0];
    var si = pos[1];
    if (g.isDefinite(ps)) {
        const prim = g.resolveDefiniteGridLines(ps);
        si = if (flow.isDense()) sec_start else if (prim.start < pi) advance(si) else si;
        // 主方向定了：沿副方向找空位
        while (true) {
            const sec = indefiniteGridSpan(si, sec_span);
            si = m.lineAreaCollisionJump(secondary, sec, prim) orelse return .{ .primary = prim, .secondary = sec };
        }
    }
    const prim_sp = g.indefiniteSpan(ps);
    // 跨满主方向所有轨道的项目只能放在主方向起点、而且副方向那几条轨道要全空
    const spans_all = prim_sp >= m.trackCounts(primary).len();
    // 沿主方向找到现有轨道的末尾，再回到起点、副方向进一格，直到找到放得下的地方
    while (true) {
        const prim = indefiniteGridSpan(pi, prim_sp);
        const sec = indefiniteGridSpan(si, sec_span);
        if (prim.end > prim_end) {
            // 在起点都放不下就永远放不下（越找离起点越远）：交给 record 夹进有限的网格
            if (pi == prim_start) return .{ .primary = prim, .secondary = sec };
            si = advance(si);
            pi = prim_start;
            continue;
        }
        if (spans_all) {
            if (m.occupiedTrackJump(secondary, sec)) |next| {
                si = next;
                pi = prim_start;
                continue;
            }
            return .{ .primary = prim, .secondary = sec };
        }
        if (m.lineAreaCollisionJump(primary, prim, sec)) |next| {
            pi = next;
            continue;
        }
        return .{ .primary = prim, .secondary = sec };
    }
}

/// 夹进有限的网格，至少保留一条轨道（规范：过大的网格）
fn clampSpanToLimitedGrid(sp: Line(Oz)) Line(Oz) {
    const s = std.math.clamp(sp.start, g.min_oz_line, g.max_oz_line - 1);
    const e = std.math.clamp(sp.end, s + 1, g.max_oz_line);
    return .{ .start = s, .end = e };
}

/// 定下位置后记进占用矩阵和项目
fn record(m: *CellOccupancyMatrix, it: *GridItem, primary: AbsoluteAxis, primary_span: Line(Oz), secondary_span: Line(Oz), state: g.CellOccupancyState) Error!void {
    const ps = clampSpanToLimitedGrid(primary_span);
    const ss = clampSpanToLimitedGrid(secondary_span);
    try m.markAreaAs(primary, ps, ss, state);
    if (primary == .horizontal) {
        it.column = ps;
        it.row = ss;
    } else {
        it.column = ss;
        it.row = ps;
    }
}
