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
    const count: f64 = @floatFromInt(bins orelse @as(usize, @intFromFloat(@ceil(std.math.log2(@as(f64, @floatFromInt(n)))))) + 1);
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
