//! 曲线 / 曲面的通用算法：预搜索（等分采样找最近点）、牛顿法找最近点 / 点的参数、自适应细分。
//! 对任何满足曲线接口的类型都能用（接口见 base.zig）。
//!
//! 移植自 truck 94a2088 truck-geotrait/src/algo/curve.rs、traits/search_parameter.rs（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base.zig");

/// 预搜索的等分数（truck 的 PRESEARCH_DIVISION）
pub const presearch_division = 50;

/// 搜曲线参数的提示（truck 的 `SPHint1D`）
pub const Hint1 = union(enum) {
    /// 答案附近的一个参数
    parameter: f64,
    /// 答案所在的参数范围（先等分预搜索）
    range: [2]f64,
    /// 没有提示：有界曲线在整个范围里预搜索
    none,
};

/// 把提示变成牛顿法的初值
pub fn hintParameter(curve: anytype, point: anytype, hint: Hint1) f64 {
    return switch (hint) {
        .parameter => |t| t,
        .range => |r| presearch(curve, point, r, presearch_division),
        .none => presearch(curve, point, base.range(curve), presearch_division),
    };
}

/// 把 [t0, t1] 分成 division 等份，返回离 point 最近的采样参数
pub fn presearch(curve: anytype, point: anytype, r: [2]f64, division: usize) f64 {
    var res = r[0];
    var min = std.math.inf(f64);
    for (0..division + 1) |i| {
        const p = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(division));
        const t = r[0] * (1 - p) + r[1] * p;
        const d = base.dist2(curve.subs(t), point);
        if (d < min) {
            min = d;
            res = t;
        }
    }
    return res;
}

fn dot(a: anytype, b: @TypeOf(a)) f64 {
    return if (@typeInfo(@TypeOf(a)) == .vector) @reduce(.Add, a * b) else a * b;
}

/// 牛顿法找 |curve(t) - point| 的极小（c'·(c - p) = 0）；可能收敛到局部解
pub fn searchNearestParameter(curve: anytype, point: anytype, hint: f64, trials: usize) ?f64 {
    const Ctx = struct {
        c: @TypeOf(curve),
        p: @TypeOf(point),
        pub fn eval(s: @This(), t: f64) base.NewtonStep(f64) {
            const diff = s.c.subs(t) - s.p;
            const d1 = s.c.der(t);
            const d2 = s.c.der2(t);
            return .{ .value = dot(d1, diff), .jacobian = dot(d2, diff) + dot(d1, d1) };
        }
    };
    return base.newton(f64, Ctx{ .c = curve, .p = point }, hint, trials) catch null;
}

/// 牛顿法找 curve(t) = point 的 t（找到的点离 point 超过容差就 null）
pub fn searchParameter(curve: anytype, point: anytype, hint: f64, trials: usize) ?f64 {
    const Ctx = struct {
        c: @TypeOf(curve),
        p: @TypeOf(point),
        pub fn eval(s: @This(), t: f64) base.NewtonStep(f64) {
            const diff = s.c.subs(t) - s.p;
            const d1 = s.c.der(t);
            return .{ .value = dot(d1, diff), .jacobian = dot(d1, d1) };
        }
    };
    const t = base.newton(f64, Ctx{ .c = curve, .p = point }, hint, trials) catch return null;
    return if (base.near(curve.subs(t), point)) t else null;
}

/// 自适应细分的结果：参数和对应的点（调用方 deinit）
pub fn Division(comptime P: type) type {
    return struct {
        params: std.ArrayList(f64) = .empty,
        points: std.ArrayList(P) = .empty,

        pub fn deinit(d: *@This(), gpa: Allocator) void {
            d.params.deinit(gpa);
            d.points.deinit(gpa);
        }
    };
}

/// 把曲线在 range 上细分到每段弦和曲线的距离小于 tol（tol ≥ tolerance）。
/// 每段在「中点 ± 10%」里由端点哈希出的一点检查（避开对称曲线刚好在中点重合的情况）
pub fn parameterDivision(gpa: Allocator, curve: anytype, r: [2]f64, tol: f64) Allocator.Error!Division(@TypeOf(curve.subs(0))) {
    std.debug.assert(tol >= base.tolerance);
    const P = @TypeOf(curve.subs(0));
    var d: Division(P) = .{};
    errdefer d.deinit(gpa);
    try d.params.append(gpa, r[0]);
    try d.points.append(gpa, curve.subs(r[0]));
    try subDivision(gpa, curve, r, .{ curve.subs(r[0]), curve.subs(r[1]) }, tol, 100, &d);
    return d;
}

/// 把 (range.0, range.1] 的细分点接在 d 后面（起点已经在里面）
fn subDivision(gpa: Allocator, curve: anytype, r: [2]f64, ends: [2]@TypeOf(curve.subs(0)), tol: f64, trials: usize, d: anytype) Allocator.Error!void {
    const mid_gen = base.mulS(ends[0] + ends[1], 0.5);
    const p = 0.5 + (0.2 * base.hash1(mid_gen) - 0.1);
    const t = r[0] * (1 - p) + r[1] * p;
    const mid = ends[0] + base.mulS(ends[1] - ends[0], p);
    if (base.dist2(curve.subs(t), mid) < tol * tol or trials == 0) {
        try d.params.append(gpa, r[1]);
        try d.points.append(gpa, ends[1]);
        return;
    }
    const mp = (r[0] + r[1]) / 2;
    const mv = curve.subs(mp);
    try subDivision(gpa, curve, .{ r[0], mp }, .{ ends[0], mv }, tol, trials - 1, d);
    try subDivision(gpa, curve, .{ mp, r[1] }, .{ mv, ends[1] }, tol, trials - 1, d);
}
