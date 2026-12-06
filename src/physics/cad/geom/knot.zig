//! 节点向量和 B 样条基函数。
//!
//! 基函数按右开区间 [s, t) 的特征函数定义，但在最后一个节点处按左极限取（曲线在终点有值）。
//! 求值不分配：窗口里的非零基函数放在定长数组（次数上限 `max_degree`）。
//!
//! 移植自 truck 94a2088 truck-geometry/src/nurbs/knot_vec.rs、nurbs/mod.rs、errors.rs（Apache-2.0）。
//! 和 truck 不同（自己定的）：`floor` 用二分查找、`multiplicity` 只看相邻的一段（有序，结果一样）；
//! 次数超过 `max_degree` 报错（truck 超过 30 转用堆）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base.zig");

/// B 样条的最高次数（CAD 里实际很少超过 9）
pub const max_degree = 31;

/// 几何构造和修改的错误（truck-geometry 的 `Error`）
pub const Error = error{
    /// 节点向量的范围太小
    ZeroRange,
    /// 拼接时前一个的终点和后一个的起点不同
    DifferentBackFront,
    /// 节点向量没有夹紧（两端重数不到 degree + 1）
    NotClampedKnotVector,
    /// 节点没有按顺序排
    NotSortedVector,
    /// 次数对节点向量太大，或超过 max_degree
    TooLargeDegree,
    /// 节点去不掉
    CannotRemoveKnot,
    /// 没有控制点
    EmptyControlPoints,
    /// 节点向量比控制点要求的短
    TooShortKnotVector,
    /// 控制点网格不整齐
    IrregularControlPoints,
    /// 长度不一致
    DifferentLength,
    /// 高斯消元失败（插值方程奇异）
    GaussianEliminationFailure,
} || Allocator.Error;

/// 在点 t 可能非零的基函数：下标 `base ‥ base + len` 的值，其余都是 0（共 `total_len` 个，即控制点数）
pub const BasisWindow = struct {
    base: usize = 0,
    len: usize = 0,
    total_len: usize,
    values: [max_degree + 2]f64 = @splat(0),

    pub fn slice(w: *const BasisWindow) []const f64 {
        return w.values[0..w.len];
    }

    /// 第 i 个基函数的值（窗口外是 0）
    pub fn get(w: *const BasisWindow, i: usize) f64 {
        return if (i >= w.base and i < w.base + w.len) w.values[i - w.base] else 0;
    }

    /// 展开成全部 total_len 个值（测试和拟合用）
    pub fn toFull(w: *const BasisWindow, out: []f64) void {
        @memset(out[0..w.total_len], 0);
        @memcpy(out[w.base..][0..w.len], w.slice());
    }
};

/// 节点向量（升序）。自己持有内存
pub const KnotVec = struct {
    knots: std.ArrayList(f64) = .empty,

    pub const empty: KnotVec = .{};

    pub fn deinit(k: *KnotVec, gpa: Allocator) void {
        k.knots.deinit(gpa);
        k.* = undefined;
    }

    /// 拷一份已排好序的节点（没排好报 `NotSortedVector`）
    pub fn fromSlice(gpa: Allocator, values: []const f64) Error!KnotVec {
        for (1..@max(values.len, 1)) |i| if (values[i - 1] > values[i]) return error.NotSortedVector;
        var k: KnotVec = .{};
        try k.knots.appendSlice(gpa, values);
        return k;
    }

    /// 拷一份并排序
    pub fn fromUnsorted(gpa: Allocator, values: []const f64) Allocator.Error!KnotVec {
        var k: KnotVec = .{};
        try k.knots.appendSlice(gpa, values);
        std.mem.sort(f64, k.knots.items, {}, std.sort.asc(f64));
        return k;
    }

    /// 从「不重复的节点 + 重数」构造
    pub fn fromSingleMulti(gpa: Allocator, knots: []const f64, mults: []const usize) Error!KnotVec {
        if (knots.len != mults.len) return error.DifferentLength;
        for (1..@max(knots.len, 1)) |i| if (knots[i - 1] > knots[i]) return error.NotSortedVector;
        var k: KnotVec = .{};
        errdefer k.deinit(gpa);
        for (knots, mults) |x, m| try k.knots.appendNTimes(gpa, x, m);
        return k;
    }

    /// 贝塞尔曲线的节点：degree + 1 个 0、degree + 1 个 1
    pub fn bezier(gpa: Allocator, degree: usize) Allocator.Error!KnotVec {
        var k: KnotVec = .{};
        errdefer k.deinit(gpa);
        try k.knots.appendNTimes(gpa, 0, degree + 1);
        try k.knots.appendNTimes(gpa, 1, degree + 1);
        return k;
    }

    /// 均匀夹紧节点：[0, 1] 分成 division 段
    pub fn uniform(gpa: Allocator, degree: usize, division: usize) Allocator.Error!KnotVec {
        var k: KnotVec = .{};
        errdefer k.deinit(gpa);
        try k.knots.ensureTotalCapacity(gpa, 2 * degree + 1 + division);
        k.knots.appendNTimesAssumeCapacity(0, degree + 1);
        for (1..@max(division, 1)) |i| k.knots.appendAssumeCapacity(@as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(division)));
        k.knots.appendNTimesAssumeCapacity(1, degree + 1);
        return k;
    }

    pub fn clone(k: *const KnotVec, gpa: Allocator) Allocator.Error!KnotVec {
        return .{ .knots = try k.knots.clone(gpa) };
    }

    pub fn items(k: *const KnotVec) []const f64 {
        return k.knots.items;
    }

    pub fn len(k: *const KnotVec) usize {
        return k.knots.items.len;
    }

    pub fn at(k: *const KnotVec, i: usize) f64 {
        return k.knots.items[i];
    }

    pub fn first(k: *const KnotVec) f64 {
        return k.knots.items[0];
    }

    pub fn last(k: *const KnotVec) f64 {
        return k.knots.items[k.knots.items.len - 1];
    }

    pub fn eql(a: *const KnotVec, b: *const KnotVec) bool {
        return std.mem.eql(f64, a.items(), b.items());
    }

    /// 范围的长度（空的是 0）
    pub fn rangeLength(k: *const KnotVec) f64 {
        return if (k.len() == 0) 0 else k.last() - k.first();
    }

    /// 两个节点向量的范围相同（都空也算）
    pub fn sameRange(a: *const KnotVec, b: *const KnotVec) bool {
        if (a.len() == 0 or b.len() == 0) return a.len() == b.len();
        return base.near(a.first(), b.first()) and base.near(a.rangeLength(), b.rangeLength());
    }

    /// 满足 knots[i] ≤ x 的最大 i；x 比第一个节点小或空时 null
    pub fn floor(k: *const KnotVec, x: f64) ?usize {
        const S = struct {
            // 不用 std.math.order：它碰到 NaN 是 unreachable（发散的牛顿法可能传进来 NaN）
            fn order(ctx: f64, item: f64) std.math.Order {
                return if (ctx < item) .lt else if (ctx > item) .gt else .eq;
            }
        };
        const n = std.sort.upperBound(f64, k.items(), x, S.order);
        return if (n == 0) null else n - 1;
    }

    /// 第 i 个节点的重数（差在容差以内的都算）
    pub fn multiplicity(k: *const KnotVec, i: usize) usize {
        const v = k.items();
        var lo = i;
        while (lo > 0 and base.near(v[lo - 1], v[i])) lo -= 1;
        var hi = i + 1;
        while (hi < v.len and base.near(v[hi], v[i])) hi += 1;
        return hi - lo;
    }

    /// 插入一个节点，返回它的下标（放在相等的节点之后）
    pub fn addKnot(k: *KnotVec, gpa: Allocator, knot: f64) Allocator.Error!usize {
        const idx = if (k.floor(knot)) |i| i + 1 else 0;
        try k.knots.insert(gpa, idx, knot);
        return idx;
    }

    pub fn remove(k: *KnotVec, idx: usize) f64 {
        return k.knots.orderedRemove(idx);
    }

    /// 在 t 处 degree 次基函数的 der_rank 阶导数（Cox–de Boor 递推；导数按求导公式在最后 der_rank 层做）
    pub fn basisFunctions(k: *const KnotVec, degree: usize, der_rank: usize, t: f64) Error!BasisWindow {
        const v = k.items();
        if (v.len == 0) return error.ZeroRange;
        const n = v.len - 1;
        if (base.near(v[0], v[n])) return error.ZeroRange;
        if (n < degree or degree > max_degree) return error.TooLargeDegree;
        if (degree < der_rank) return .{ .total_len = n - degree };

        // t 所在的区间 [v[idx], v[idx+1])；在终点时退到最后一个非空区间
        var idx = k.floor(t) orelse k.floor(v[0]).?;
        if (idx == n) idx = n - k.multiplicity(n);
        const global_base = idx -| degree;
        var w: BasisWindow = .{ .total_len = n - degree };
        const e = &w.values;
        e[idx - global_base] = 1;

        var kk: usize = 1;
        while (kk <= degree - der_rank) : (kk += 1) {
            const b0 = idx -| kk;
            var a = base.invOrZero(v[b0 + kk] - v[b0]) * (t - v[b0]);
            var i = b0;
            while (i <= idx and i + kk + 1 <= n) : (i += 1) {
                const b = base.invOrZero(v[i + kk + 1] - v[i + 1]) * (v[i + kk + 1] - t);
                const j = i - global_base;
                e[j] = a * e[j] + b * e[j + 1];
                a = 1 - b;
            }
        }
        kk = degree - der_rank + 1;
        while (kk <= degree) : (kk += 1) {
            const b0 = idx -| kk;
            var a = base.invOrZero(v[b0 + kk] - v[b0]);
            var i = b0;
            while (i <= idx and i + kk + 1 <= n) : (i += 1) {
                const b = base.invOrZero(v[i + kk + 1] - v[i + 1]);
                const j = i - global_base;
                e[j] = (a * e[j] - b * e[j + 1]) * @as(f64, @floatFromInt(kk));
                a = b;
            }
        }
        w.base = global_base;
        w.len = @min(degree + 1, n - degree - global_base);
        return w;
    }

    /// 每个基函数取最大值的大致参数（范围内采样 100 点；拟合的初始参数用）
    pub fn maximumPoints(k: *const KnotVec, gpa: Allocator, degree: usize) Error![]f64 {
        const m = k.len() - degree - 1;
        const res = try gpa.alloc(f64, m);
        errdefer gpa.free(res);
        const max = try gpa.alloc(f64, m);
        defer gpa.free(max);
        @memset(res, 0);
        @memset(max, 0);
        const samples = 100;
        for (1..samples) |i| {
            const t = k.first() + k.rangeLength() * @as(f64, @floatFromInt(i)) / samples;
            const w = try k.basisFunctions(degree, 0, t);
            for (w.slice(), 0..) |val, j| if (max[w.base + j] < val) {
                max[w.base + j] = val;
                res[w.base + j] = t;
            };
        }
        return res;
    }

    /// 仿射变换参数：t → scalar t + offset（scalar > 0）
    pub fn transform(k: *KnotVec, scalar: f64, offset: f64) void {
        std.debug.assert(scalar > 0);
        for (k.knots.items) |*x| x.* = x.* * scalar + offset;
    }

    /// 变成 [0, 1]
    pub fn normalize(k: *KnotVec) Error!void {
        const r = k.rangeLength();
        if (base.soSmall(r)) return error.ZeroRange;
        k.transform(1 / r, -k.first() / r);
    }

    pub fn translate(k: *KnotVec, x: f64) void {
        k.transform(1, x);
    }

    /// 反向：t → (起 + 止) - t，顺序跟着翻过来
    pub fn invert(k: *KnotVec) void {
        const v = k.knots.items;
        if (v.len == 0) return;
        const s = v[0] + v[v.len - 1];
        std.mem.reverse(f64, v);
        for (v) |*x| x.* = s - x.*;
    }

    /// 两端的重数都超过 degree
    pub fn isClamped(k: *const KnotVec, degree: usize) bool {
        return k.multiplicity(0) > degree and k.multiplicity(k.len() - 1) > degree;
    }

    /// 接上另一个夹紧的节点向量（自己的终点要等于对方的起点）
    pub fn concat(k: *KnotVec, gpa: Allocator, other: *const KnotVec, degree: usize) Error!void {
        if (!k.isClamped(degree) or !other.isClamped(degree)) return error.NotClampedKnotVector;
        const back_ = k.last();
        const front_ = other.first();
        if (front_ < back_ or !base.near(front_, back_)) return error.DifferentBackFront;
        k.knots.shrinkRetainingCapacity(k.len() - degree - 1);
        try k.knots.appendSlice(gpa, other.items());
    }

    /// 分解成「不重复的节点 + 重数」（结果归调用方）
    pub fn toSingleMulti(k: *const KnotVec, gpa: Allocator) Allocator.Error!struct { knots: []f64, mults: []usize } {
        var knots: std.ArrayList(f64) = .empty;
        errdefer knots.deinit(gpa);
        var mults: std.ArrayList(usize) = .empty;
        errdefer mults.deinit(gpa);
        const v = k.items();
        var mult: usize = 1;
        for (v, 0..) |x, i| {
            if (i + 1 < v.len and base.near(x, v[i + 1])) {
                mult += 1;
            } else {
                try knots.append(gpa, x);
                try mults.append(gpa, mult);
                mult = 1;
            }
        }
        return .{ .knots = try knots.toOwnedSlice(gpa), .mults = try mults.toOwnedSlice(gpa) };
    }
};

const testing = std.testing;

test "节点向量：范围、floor、重数、插入" {
    const gpa = testing.allocator;
    var k0 = try KnotVec.fromSlice(gpa, &.{ 0, 6 });
    defer k0.deinit(gpa);
    try testing.expectEqual(6.0, k0.rangeLength());

    var e: KnotVec = .empty;
    var k1 = try KnotVec.fromSlice(gpa, &.{ 0, 0, 1, 1 });
    defer k1.deinit(gpa);
    var k2 = try KnotVec.fromSlice(gpa, &.{ 0, 0.5, 1 });
    defer k2.deinit(gpa);
    var k3 = try KnotVec.fromSlice(gpa, &.{ 0, 0, 2, 2 });
    defer k3.deinit(gpa);
    try testing.expect(e.sameRange(&KnotVec.empty));
    try testing.expect(!e.sameRange(&k1));
    try testing.expect(k1.sameRange(&k2));
    try testing.expect(!k1.sameRange(&k3));

    var k = try KnotVec.fromSlice(gpa, &.{ 0, 0, 1, 2, 3, 3 });
    defer k.deinit(gpa);
    try testing.expectEqual(2, k.floor(1.5).?);
    try testing.expectEqual(null, k.floor(-1));
    try testing.expectEqual(5, k.floor(3).?);
    try testing.expectEqual(3, try k.addKnot(gpa, 1.5));
    try testing.expectEqual(0, try k.addKnot(gpa, -1));
    try testing.expectEqualSlices(f64, &.{ -1, 0, 0, 1, 1.5, 2, 3, 3 }, k.items());

    var m = try KnotVec.fromSlice(gpa, &.{ 0, 0, 1, 2, 2, 2, 3, 3 });
    defer m.deinit(gpa);
    try testing.expectEqual(3, m.multiplicity(5));
    try testing.expectError(error.NotSortedVector, KnotVec.fromSlice(gpa, &.{ 1, 0 }));
}

test "节点向量：基函数是单位分解，窗口位置对" {
    const gpa = testing.allocator;
    var k = try KnotVec.fromSlice(gpa, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8 });
    defer k.deinit(gpa);
    const degree = 2;
    const n_ctrl = k.len() - degree - 1;
    for (0..100) |i| {
        const t = 2.0 + 4.0 / 100.0 * @as(f64, @floatFromInt(i));
        const w = try k.basisFunctions(degree, 0, t);
        var sum: f64 = 0;
        for (w.slice()) |x| sum += x;
        try testing.expect(base.near2(sum, 1.0));
    }
    for (0..80) |i| {
        const t = 8.0 / 80.0 * @as(f64, @floatFromInt(i));
        const w = try k.basisFunctions(degree, 0, t);
        try testing.expectEqual(@as(usize, @intFromFloat(@max(0, t - 2))), w.base);
        try testing.expect(w.len == degree + 1 or w.base + w.len == n_ctrl);
    }
}

test "节点向量：贝塞尔节点的基函数就是 Bernstein 多项式（含二阶导）" {
    const gpa = testing.allocator;
    var k = try KnotVec.bezier(gpa, 3);
    defer k.deinit(gpa);
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, k.items());
    var full: [4]f64 = undefined;
    for (0..101) |i| {
        const t = @as(f64, @floatFromInt(i)) / 100;
        (try k.basisFunctions(3, 0, t)).toFull(&full);
        const ans = [4]f64{ (1 - t) * (1 - t) * (1 - t), 3 * t * (1 - t) * (1 - t), 3 * t * t * (1 - t), t * t * t };
        for (full, ans) |a, b| try testing.expect(base.near2(a, b));
        (try k.basisFunctions(3, 2, t)).toFull(&full);
        const ans2 = [4]f64{ 6 * (1 - t), 6 * (3 * t - 2), 6 * (1 - 3 * t), 6 * t };
        for (full, ans2) |a, b| try testing.expect(base.near2(a, b));
    }
}

test "节点向量：变换、归一、平移、反向、夹紧、拼接" {
    const gpa = testing.allocator;
    var k = try KnotVec.fromSlice(gpa, &.{ 1, 1, 2, 3, 4, 5, 5 });
    defer k.deinit(gpa);
    k.transform(2, 3);
    try testing.expectEqualSlices(f64, &.{ 5, 5, 7, 9, 11, 13, 13 }, k.items());
    try k.normalize();
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0.25, 0.5, 0.75, 1, 1 }, k.items());
    k.translate(3);
    try testing.expectEqualSlices(f64, &.{ 3, 3, 3.25, 3.5, 3.75, 4, 4 }, k.items());

    var r = try KnotVec.fromSlice(gpa, &.{ 1, 1, 1, 3, 5, 6 });
    defer r.deinit(gpa);
    r.invert();
    try testing.expectEqualSlices(f64, &.{ 1, 2, 4, 6, 6, 6 }, r.items());

    var c = try KnotVec.fromSlice(gpa, &.{ 0, 0, 0, 0.25, 0.5, 0.75, 1, 1, 1 });
    defer c.deinit(gpa);
    try testing.expect(c.isClamped(2));
    try testing.expect(!c.isClamped(3));

    var a = try KnotVec.fromSlice(gpa, &.{ 0, 0, 0, 1, 1, 1 });
    defer a.deinit(gpa);
    var b = try KnotVec.fromSlice(gpa, &.{ 1, 1, 1, 2, 2, 2 });
    defer b.deinit(gpa);
    try a.concat(gpa, &b, 2);
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 1, 1, 1, 2, 2, 2 }, a.items());
}

test "节点向量：单点 + 重数的互转、均匀节点、排序构造" {
    const gpa = testing.allocator;
    var k = try KnotVec.fromSlice(gpa, &.{ 0, 0, 0, 1, 2, 2, 2, 2, 3, 3 });
    defer k.deinit(gpa);
    const sm = try k.toSingleMulti(gpa);
    defer gpa.free(sm.knots);
    defer gpa.free(sm.mults);
    try testing.expectEqualSlices(f64, &.{ 0, 1, 2, 3 }, sm.knots);
    try testing.expectEqualSlices(usize, &.{ 3, 1, 4, 2 }, sm.mults);
    var back_ = try KnotVec.fromSingleMulti(gpa, sm.knots, sm.mults);
    defer back_.deinit(gpa);
    try testing.expect(back_.eql(&k));

    var u = try KnotVec.uniform(gpa, 2, 5);
    defer u.deinit(gpa);
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 0.2, 0.4, 0.6, 0.8, 1, 1, 1 }, u.items());

    var s = try KnotVec.fromUnsorted(gpa, &.{ 1, 0, 3, 2 });
    defer s.deinit(gpa);
    try testing.expectEqualSlices(f64, &.{ 0, 1, 2, 3 }, s.items());
}
