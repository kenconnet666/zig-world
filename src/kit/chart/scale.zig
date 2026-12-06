//! 图表的比例尺与刻度：“好看”的刻度与取整的范围（d3-array 的 ticks、d3-scale 的 nice 的精简版）、堆叠、直方图分档。
//! 移植自 vue-tsx-pro charts/scale.ts、marks.tsx 的 stackValues、HistogramChart.tsx 的 histogramBins。
//!
//!   const d = niceDomain(.{ 0, 236 }, 5);        // { 0, 250 }
//!   const t = try linearTicks(a, 0, 250, 5);      // 0, 50, 100, 150, 200, 250
//!
//! 和对面的不同：JS 的 Math.round 是“.5 往大”，这边用 floor(x + 0.5) 照做（Zig 的 @round 是远离 0，负数时不同）。
const std = @import("std");

/// 同 JS 的 Math.round：.5 往大
fn jsRound(x: f64) f64 {
    return @floor(x + 0.5);
}

// 步长取 1、2、5 乘 10 的幂：误差超过这几个界时换大一档（同 d3-array）
const e10 = @sqrt(50.0);
const e5 = @sqrt(10.0);
const e2 = @sqrt(2.0);

/// 刻度的整数区间 [lo, hi] 与步长：inc 为正时刻度是 i × inc；为负时是 i / -inc
///（小数步长用除法表示，0.1 × 3 这类乘法会带进浮点误差）
const Spec = struct { lo: f64, hi: f64, inc: f64 };

fn tickSpec(start: f64, stop: f64, count: f64) Spec {
    const step = (stop - start) / @max(0, count);
    const power = @floor(std.math.log10(step));
    const err = step / std.math.pow(f64, 10, power);
    const factor: f64 = if (err >= e10) 10 else if (err >= e5) 5 else if (err >= e2) 2 else 1;
    var lo: f64 = undefined;
    var hi: f64 = undefined;
    var inc: f64 = undefined;
    if (power < 0) {
        inc = std.math.pow(f64, 10, -power) / factor;
        lo = jsRound(start * inc);
        hi = jsRound(stop * inc);
        if (lo / inc < start) lo += 1;
        if (hi / inc > stop) hi -= 1;
        inc = -inc;
    } else {
        inc = std.math.pow(f64, 10, power) * factor;
        lo = jsRound(start / inc);
        hi = jsRound(stop / inc);
        if (lo * inc < start) lo += 1;
        if (hi * inc > stop) hi -= 1;
    }
    if (hi < lo and count >= 0.5 and count < 2) return tickSpec(start, stop, count * 2);
    return .{ .lo = lo, .hi = hi, .inc = inc };
}

/// 约 count 格的刻度步长：正数是步长本身，负数 -k 表示步长 1 / k（同 d3 的 tickIncrement）
pub fn tickIncrement(start: f64, stop: f64, count: f64) f64 {
    return tickSpec(start, stop, count).inc;
}

/// [start, stop] 里约 count 格的“好看”刻度：1、2、5 乘 10 的幂的整数倍，从小到大（内存在 a 里）
pub fn linearTicks(a: std.mem.Allocator, start: f64, stop: f64, count: f64) ![]f64 {
    if (!(count > 0) or !std.math.isFinite(start) or !std.math.isFinite(stop)) return &.{};
    if (start == stop) {
        const one = try a.alloc(f64, 1);
        one[0] = start;
        return one;
    }
    const low = @min(start, stop);
    const high = @max(start, stop);
    const s = tickSpec(low, high, count);
    if (!(s.hi >= s.lo)) return &.{};
    const n: usize = @intFromFloat(s.hi - s.lo + 1);
    const out = try a.alloc(f64, n);
    for (out, 0..) |*t, k| {
        const i = s.lo + @as(f64, @floatFromInt(k));
        t.* = if (s.inc < 0) i / -s.inc else i * s.inc;
    }
    return out;
}

/// 范围的两端扩到刻度上（同 d3 的 linear.nice）：[0, 236] → [0, 250]
pub fn niceDomain(domain: [2]f64, count: f64) [2]f64 {
    var start = @min(domain[0], domain[1]);
    var stop = @max(domain[0], domain[1]);
    var previous: ?f64 = null;
    for (0..10) |_| {
        const step = tickIncrement(start, stop, count);
        if ((previous != null and step == previous.?) or !std.math.isFinite(step)) break;
        if (step > 0) {
            start = @floor(start / step) * step;
            stop = @ceil(stop / step) * step;
        } else if (step < 0) {
            start = @ceil(start * step) / step;
            stop = @floor(stop * step) / step;
        } else break;
        previous = step;
    }
    return .{ start, stop };
}

/// 不小于 raw 的“好看”步长：1、2、2.5、5 乘 10 的整数次幂
pub fn niceStep(raw: f64) f64 {
    if (!(raw > 0)) return 1;
    const power = std.math.pow(f64, 10, @floor(std.math.log10(raw)));
    const fraction = raw / power;
    const nice: f64 = if (fraction <= 1) 1 else if (fraction <= 2) 2 else if (fraction <= 2.5) 2.5 else if (fraction <= 5) 5 else 10;
    return nice * power;
}

/// 数值轴上约几格：每格不少于 45px（横着的轴 90px），2～6 格（同对面）
pub fn tickCount(length: f32, horizontal: bool) f64 {
    return @max(2, @min(6, jsRound(length / (if (horizontal) @as(f64, 90) else 45))));
}

/// 对齐的两条数值轴（组合图）：主轴按数据取好看的刻度，第二数值轴取同样多的格、每格也是好看的步长，
/// 两边的刻度落在同一组网格线上（同对面 alignedTicks、ECharts 的 alignTicks）。第二轴上的值换算到主轴的坐标里画
pub const Aligned = struct {
    primary: [2]f64,
    primary_ticks: []f64,
    secondary: [2]f64,
    secondary_ticks: []f64,

    /// 第二轴的值在主轴坐标里的位置
    pub fn toPrimary(x: Aligned, v: f64) f64 {
        const span = x.secondary[1] - x.secondary[0];
        if (span == 0) return x.primary[0];
        return x.primary[0] + (v - x.secondary[0]) / span * (x.primary[1] - x.primary[0]);
    }
};

/// 两条轴要包含的范围（都含 0）：主轴约 count 格（范围扩到刻度上），第二轴取同样多的格
pub fn alignedTicks(a: std.mem.Allocator, primary: [2]f64, secondary: [2]f64, count: f64) !Aligned {
    const p_low = @min(primary[0], 0);
    const p_high = @max(primary[1], 0);
    const p = niceDomain(.{ p_low, if (p_high == p_low) p_low + 1 else p_high }, count);
    const ticks = try linearTicks(a, p[0], p[1], count);
    for (ticks) |*t| t.* = tidy(t.*);
    const gaps: f64 = @floatFromInt(@max(ticks.len, 2) - 1);
    const low = @min(secondary[0], 0);
    const top = @max(secondary[1], 0);
    const high = if (top == low) low + 1 else top;
    var step = niceStep((high - low) / gaps);
    var start = @floor(low / step) * step;
    // 起点向下取整后可能盖不住最大值：换下一档步长
    var guard: usize = 0;
    while (start + gaps * step < high and guard < 10) : (guard += 1) {
        step = niceStep(step * 1.01);
        start = @floor(low / step) * step;
    }
    const s_ticks = try a.alloc(f64, @intFromFloat(gaps + 1));
    for (s_ticks, 0..) |*t, i| t.* = tidy(start + @as(f64, @floatFromInt(i)) * step);
    return .{ .primary = p, .primary_ticks = ticks, .secondary = .{ s_ticks[0], s_ticks[s_ticks.len - 1] }, .secondary_ticks = s_ticks };
}

/// 浮点误差：0.1 + 0.2 这类算出来的刻度取到 12 位有效数字（同对面 toPrecision(12)）
fn tidy(x: f64) f64 {
    if (x == 0 or !std.math.isFinite(x)) return x;
    const digits = 11 - @floor(std.math.log10(@abs(x)));
    const p = std.math.pow(f64, 10, digits);
    return @round(x * p) / p;
}

/// 一个系列在一行上叠出的一段
pub const Segment = struct {
    low: f64,
    high: f64,
    /// 原值；空值时 low、high 都在当前的正向累计处（高度为 0）
    value: ?f64,
};

/// 堆叠：各系列在同一类目上依次叠起，正值从 0 往上叠、负值从 0 往下叠（同 d3 的 stackOffsetDiverging）。
/// values[系列][行] → 每个系列在每一行的一段
pub fn stack(a: std.mem.Allocator, values: []const []const ?f64) ![][]Segment {
    var rows: usize = 0;
    for (values) |v| rows = @max(rows, v.len);
    const positive = try a.alloc(f64, rows);
    const negative = try a.alloc(f64, rows);
    @memset(positive, 0);
    @memset(negative, 0);
    const out = try a.alloc([]Segment, values.len);
    for (values, out) |list, *segs| {
        segs.* = try a.alloc(Segment, rows);
        for (segs.*, 0..) |*seg, r| {
            const v = if (r < list.len) list[r] else null;
            if (v == null or !std.math.isFinite(v.?)) {
                seg.* = .{ .low = positive[r], .high = positive[r], .value = null };
            } else if (v.? >= 0) {
                seg.* = .{ .low = positive[r], .high = positive[r] + v.?, .value = v };
                positive[r] += v.?;
            } else {
                seg.* = .{ .low = negative[r] + v.?, .high = negative[r], .value = v };
                negative[r] += v.?;
            }
        }
    }
    return out;
}

/// 直方图的一档：下界（含）、上界（不含；最后一档含）、落在里面的个数
pub const Bin = struct { from: f64, to: f64, count: usize };

/// 把数值分档：档数默认按 Sturges 规则（⌈log₂ n⌉ + 1），档宽取好看的步长、起点对齐到档宽的整数倍；
/// bin_width 给了就按它分。非有限的值不算
pub fn histogramBins(a: std.mem.Allocator, values: []const f64, bins: ?usize, bin_width: ?f64) ![]Bin {
    var low = std.math.inf(f64);
    var high = -std.math.inf(f64);
    var n: usize = 0;
    for (values) |v| if (std.math.isFinite(v)) {
        low = @min(low, v);
        high = @max(high, v);
        n += 1;
    };
    if (n == 0) return &.{};
    const count: f64 = @floatFromInt(bins orelse (@as(usize, @intFromFloat(@ceil(std.math.log2(@as(f64, @floatFromInt(n)))))) + 1));
    const width = if (bin_width) |w| (if (w > 0) w else niceStep((high - low) / count)) else niceStep((if (high - low == 0) 1 else high - low) / count);
    const start = @floor(low / width) * width;
    // 最大值正好落在档的边界上时归最后一档，不多出一个空档（减去一点浮点误差）
    const total: usize = @max(1, @as(usize, @intFromFloat(@max(0, @ceil((high - start) / width - 1e-9)))));
    const out = try a.alloc(Bin, total);
    for (out, 0..) |*b, i| {
        const fi: f64 = @floatFromInt(i);
        b.* = .{ .from = start + fi * width, .to = start + (fi + 1) * width, .count = 0 };
    }
    for (values) |v| if (std.math.isFinite(v)) {
        const i: usize = @min(@as(usize, @intFromFloat(@max(0, @floor((v - start) / width)))), total - 1);
        out[i].count += 1;
    };
    return out;
}

// ───────────── 时间（墙上时间的毫秒：不做时区换算，按公历换算日期） ─────────────

pub const second_ms: i64 = 1000;
pub const minute_ms: i64 = 60 * second_ms;
pub const hour_ms: i64 = 60 * minute_ms;
pub const day_ms: i64 = 24 * hour_ms;

/// 公历的年月日 → 从 1970-01-01 起的天数（Howard Hinnant 的 days_from_civil）
pub fn daysFromCivil(year: i64, month: i64, day: i64) i64 {
    const y = if (month <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = @mod(month + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

pub const Civil = struct { year: i64, month: i64, day: i64 };

/// 天数 → 公历的年月日（civil_from_days）
pub fn civilFromDays(days: i64) Civil {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = if (mp < 10) mp + 3 else mp - 9;
    return .{ .year = yoe + era * 400 + @intFromBool(m <= 2), .month = m, .day = d };
}

/// 解析 ISO 的日期（“2026-03-01”）或日期时间（“2026-10-24T08:00”、带秒），返回墙上时间的毫秒和是不是只有日期
pub fn parseIso(s: []const u8) ?struct { ms: i64, date_only: bool } {
    if (s.len < 10 or s[4] != '-' or s[7] != '-') return null;
    const y = std.fmt.parseInt(i64, s[0..4], 10) catch return null;
    const mo = std.fmt.parseInt(i64, s[5..7], 10) catch return null;
    const d = std.fmt.parseInt(i64, s[8..10], 10) catch return null;
    if (mo < 1 or mo > 12 or d < 1 or d > 31) return null;
    var ms = daysFromCivil(y, mo, d) * day_ms;
    if (s.len == 10) return .{ .ms = ms, .date_only = true };
    if (s.len < 16 or (s[10] != 'T' and s[10] != ' ') or s[13] != ':') return null;
    const h = std.fmt.parseInt(i64, s[11..13], 10) catch return null;
    const mi = std.fmt.parseInt(i64, s[14..16], 10) catch return null;
    ms += h * hour_ms + mi * minute_ms;
    if (s.len >= 19 and s[16] == ':') ms += (std.fmt.parseInt(i64, s[17..19], 10) catch return null) * second_ms;
    return .{ .ms = ms, .date_only = false };
}

/// 时间刻度的单位
pub const TimeUnit = enum { second, minute, hour, day, week, month, year };

const year_ms: i64 = 365 * day_ms;
/// 可选的间隔：单位、几个单位一格、大约多少毫秒（同 d3 的 tickIntervals）
const intervals = [_]struct { unit: TimeUnit, every: i64, ms: i64 }{
    .{ .unit = .second, .every = 1, .ms = second_ms },
    .{ .unit = .second, .every = 5, .ms = 5 * second_ms },
    .{ .unit = .second, .every = 15, .ms = 15 * second_ms },
    .{ .unit = .second, .every = 30, .ms = 30 * second_ms },
    .{ .unit = .minute, .every = 1, .ms = minute_ms },
    .{ .unit = .minute, .every = 5, .ms = 5 * minute_ms },
    .{ .unit = .minute, .every = 15, .ms = 15 * minute_ms },
    .{ .unit = .minute, .every = 30, .ms = 30 * minute_ms },
    .{ .unit = .hour, .every = 1, .ms = hour_ms },
    .{ .unit = .hour, .every = 3, .ms = 3 * hour_ms },
    .{ .unit = .hour, .every = 6, .ms = 6 * hour_ms },
    .{ .unit = .hour, .every = 12, .ms = 12 * hour_ms },
    .{ .unit = .day, .every = 1, .ms = day_ms },
    .{ .unit = .day, .every = 2, .ms = 2 * day_ms },
    .{ .unit = .week, .every = 1, .ms = 7 * day_ms },
    .{ .unit = .month, .every = 1, .ms = 30 * day_ms },
    .{ .unit = .month, .every = 3, .ms = 90 * day_ms },
    .{ .unit = .year, .every = 1, .ms = year_ms },
};

/// 这个单位的起点：月取 1 日 0 点、周取周日 0 点
fn floorTime(t: i64, unit: TimeUnit) i64 {
    const days = @divFloor(t, day_ms);
    return switch (unit) {
        .second => t - @mod(t, second_ms),
        .minute => t - @mod(t, minute_ms),
        .hour => t - @mod(t, hour_ms),
        .day => days * day_ms,
        // 1970-01-01 是周四
        .week => (days - @mod(days + 4, 7)) * day_ms,
        .month => blk: {
            const c = civilFromDays(days);
            break :blk daysFromCivil(c.year, c.month, 1) * day_ms;
        },
        .year => daysFromCivil(civilFromDays(days).year, 1, 1) * day_ms,
    };
}

/// 往后数一个单位（按日历走：大小月都对）
fn nextTime(t: i64, unit: TimeUnit) i64 {
    return switch (unit) {
        .second => t + second_ms,
        .minute => t + minute_ms,
        .hour => t + hour_ms,
        .day => t + day_ms,
        .week => t + 7 * day_ms,
        .month, .year => blk: {
            const days = @divFloor(t, day_ms);
            const c = civilFromDays(days);
            const rest = t - days * day_ms;
            const n = if (unit == .month) daysFromCivil(c.year + @divFloor(c.month, 12), @mod(c.month, 12) + 1, c.day) else daysFromCivil(c.year + 1, c.month, c.day);
            break :blk n * day_ms + rest;
        },
    };
}

/// 几个单位一格时按哪个字段取整：每 3 个月取 1、4、7、10 月，每 6 小时取 0、6、12、18 点
fn timeField(t: i64, unit: TimeUnit) i64 {
    const c = civilFromDays(@divFloor(t, day_ms));
    return switch (unit) {
        .second => @divFloor(@mod(t, minute_ms), second_ms),
        .minute => @divFloor(@mod(t, hour_ms), minute_ms),
        .hour => @divFloor(@mod(t, day_ms), hour_ms),
        .day => c.day - 1,
        .week => 0,
        .month => c.month - 1,
        .year => c.year,
    };
}

/// [start, stop]（毫秒）之间约 count 个整齐的时间刻度：整秒、整分、整点、日、周日、月初、年初（同对面 timeTicks）
pub fn timeTicks(a: std.mem.Allocator, start: i64, stop: i64, count: f64) ![]i64 {
    if (stop < start) return &.{};
    const target = @as(f64, @floatFromInt(stop - start)) / count;
    var unit: TimeUnit = .second;
    var every: i64 = 1;
    var index: ?usize = null;
    for (intervals, 0..) |iv, k| if (@as(f64, @floatFromInt(iv.ms)) > target) {
        index = k;
        break;
    };
    if (index) |k| {
        if (k > 0) {
            // 取与目标间隔之比更接近 1 的那一档
            const before = intervals[k - 1];
            const after = intervals[k];
            const pick = if (target / @as(f64, @floatFromInt(before.ms)) < @as(f64, @floatFromInt(after.ms)) / target) before else after;
            unit = pick.unit;
            every = pick.every;
        }
    } else {
        // 比一年还长：年份按“好看”的步长
        unit = .year;
        const yf: f64 = @floatFromInt(year_ms);
        every = @max(1, @as(i64, @intFromFloat(tickIncrement(@as(f64, @floatFromInt(start)) / yf, @as(f64, @floatFromInt(stop)) / yf, count))));
    }
    var out: std.ArrayList(i64) = .empty;
    var t = floorTime(start, unit);
    while (t <= stop) : (t = nextTime(t, unit)) {
        if (t >= start and @mod(timeField(t, unit), every) == 0) try out.append(a, t);
    }
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "刻度：好看的步长、小数步长没有浮点尾差、范围扩到刻度上（同 d3）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualSlices(f64, &.{ 0, 50, 100, 150, 200, 250 }, try linearTicks(a, 0, 250, 5));
    try testing.expectEqualSlices(f64, &.{ 0, 0.2, 0.4, 0.6, 0.8, 1 }, try linearTicks(a, 0, 1, 5));
    try testing.expectEqualSlices(f64, &.{ -10, -5, 0, 5, 10 }, try linearTicks(a, -12, 11, 5));
    try testing.expectEqual([2]f64{ 0, 250 }, niceDomain(.{ 0, 236 }, 5));
    try testing.expectEqual([2]f64{ 0, 500 }, niceDomain(.{ 0, 438.4 }, 5));
    try testing.expectEqual([2]f64{ -0.2, 1 }, niceDomain(.{ -0.13, 0.97 }, 5));
    try testing.expectEqual(@as(f64, 2.5), niceStep(2.1));
    try testing.expectEqual(@as(f64, 50), niceStep(41));
    try testing.expectEqual(@as(f64, 4), tickCount(200, false));
    try testing.expectEqual(@as(f64, 6), tickCount(1000, true));
}

test "双数值轴：第二轴和主轴同样多的格，范围盖住数据，换算两端对齐；起点取整盖不住最大值时换下一档步长（同对面）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const x = try alignedTicks(arena.allocator(), .{ 0, 236 }, .{ 0.72, 1.12 }, 5);
    try testing.expectEqual([2]f64{ 0, 250 }, x.primary);
    try testing.expectEqualSlices(f64, &.{ 0, 50, 100, 150, 200, 250 }, x.primary_ticks);
    try testing.expectEqualSlices(f64, &.{ 0, 0.25, 0.5, 0.75, 1, 1.25 }, x.secondary_ticks);
    try testing.expectEqual(@as(f64, 250), x.toPrimary(1.25));
    try testing.expectEqual(@as(f64, 100), x.toPrimary(0.5));
    const y = try alignedTicks(arena.allocator(), .{ 0, 100 }, .{ 0, 99 }, 5);
    try testing.expectEqual(y.primary_ticks.len, y.secondary_ticks.len);
    try testing.expect(y.secondary[1] >= 99);
}

test "时间刻度：公历换算、ISO 解析；跨几个月是各月 1 日、一天之内是整点" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(@as(i64, 0), daysFromCivil(1970, 1, 1));
    try testing.expectEqual(Civil{ .year = 2026, .month = 2, .day = 28 }, civilFromDays(daysFromCivil(2026, 3, 1) - 1));
    const p = parseIso("2026-10-24T08:30").?;
    try testing.expect(!p.date_only);
    try testing.expectEqual(daysFromCivil(2026, 10, 24) * day_ms + 8 * hour_ms + 30 * minute_ms, p.ms);
    try testing.expect(parseIso("2026-3-1") == null);
    // 2026-03-01～2027-01-31，约 6 格（一格 56 天）：离 3 个月更近 → 4、7、10、1 月的 1 日；约 12 格 → 每月 1 日
    const ticks = try timeTicks(a, parseIso("2026-03-01").?.ms, parseIso("2027-01-31").?.ms, 6);
    try testing.expectEqual(@as(usize, 4), ticks.len);
    try testing.expectEqual(Civil{ .year = 2026, .month = 4, .day = 1 }, civilFromDays(@divFloor(ticks[0], day_ms)));
    try testing.expectEqual(Civil{ .year = 2027, .month = 1, .day = 1 }, civilFromDays(@divFloor(ticks[3], day_ms)));
    const monthly = try timeTicks(a, parseIso("2026-03-01").?.ms, parseIso("2027-01-31").?.ms, 12);
    try testing.expectEqual(Civil{ .year = 2026, .month = 3, .day = 1 }, civilFromDays(@divFloor(monthly[0], day_ms)));
    try testing.expectEqual(@as(usize, 11), monthly.len);
    const hours = try timeTicks(a, parseIso("2026-10-24T08:00").?.ms, parseIso("2026-10-24T20:00").?.ms, 6);
    // 12 小时约 6 格（一格 2 小时）：离 3 小时更近 → 9、12、15、18 点
    try testing.expectEqual(@as(usize, 4), hours.len);
    try testing.expectEqual(@as(i64, 12), @divFloor(@mod(hours[1], day_ms), hour_ms));
}

test "堆叠与直方图分档：正负分开叠；档宽好看、最大值落在边界时不多一档" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const st = try stack(a, &.{ &.{ 3, 5 }, &.{ 2, -1 } });
    try testing.expectEqual(Segment{ .low = 3, .high = 5, .value = 2 }, st[1][0]);
    try testing.expectEqual(Segment{ .low = -1, .high = 0, .value = -1 }, st[1][1]);
    // 0～100 共 9 个数：⌈log₂ 9⌉ + 1 = 5 档，档宽 20；100 归最后一档
    const bins = try histogramBins(a, &.{ 0, 12, 25, 37, 50, 62, 75, 87, 100 }, null, null);
    try testing.expectEqual(@as(usize, 5), bins.len);
    try testing.expectEqual(@as(f64, 20), bins[0].to);
    try testing.expectEqual(@as(usize, 2), bins[4].count);
    const fixed = try histogramBins(a, &.{ 1, 2, 3 }, null, 10);
    try testing.expectEqual(@as(usize, 1), fixed.len);
}
