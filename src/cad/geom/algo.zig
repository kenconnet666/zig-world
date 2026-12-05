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

// ─── 曲面 ───

/// 搜曲面参数的提示（truck 的 `SPHint2D`）
pub const Hint2 = union(enum) {
    parameter: [2]f64,
    range: [2][2]f64,
    none,
};

pub fn hintParameter2(surface: anytype, point: anytype, hint: Hint2) [2]f64 {
    return switch (hint) {
        .parameter => |p| p,
        .range => |r| presearch2(surface, point, r, presearch_division),
        .none => presearch2(surface, point, base.surfaceRange(surface), presearch_division),
    };
}

/// 参数域分成 division × division 的格子，返回离 point 最近的格点
pub fn presearch2(surface: anytype, point: anytype, r: [2][2]f64, division: usize) [2]f64 {
    var res: [2]f64 = .{ 0, 0 };
    var min = std.math.inf(f64);
    const n: f64 = @floatFromInt(division);
    for (0..division + 1) |i| for (0..division + 1) |j| {
        const p = @as(f64, @floatFromInt(i)) / n;
        const q = @as(f64, @floatFromInt(j)) / n;
        const u = r[0][0] * (1 - p) + r[0][1] * p;
        const v = r[1][0] * (1 - q) + r[1][1] * q;
        const d = base.dist2(surface.subs(u, v), point);
        if (d < min) {
            min = d;
            res = .{ u, v };
        }
    };
    return res;
}

fn cross(a: @Vector(3, f64), b: @Vector(3, f64)) @Vector(3, f64) {
    return @import("core").math.cross(a, b);
}

/// 离 point 最近的曲面参数（牛顿法）。二维曲面直接解 S(u, v) = p；三维曲面解 S(u, v) + w (Sᵤ × Sᵥ) = p（点在法线上）
pub fn searchNearestParameter2(surface: anytype, point: anytype, hint: [2]f64, trials: usize) ?[2]f64 {
    const P = @TypeOf(point);
    const dim = @typeInfo(P).vector.len;
    if (dim == 2) {
        const Ctx = struct {
            s: @TypeOf(surface),
            p: P,
            pub fn eval(c: @This(), x: @Vector(2, f64)) base.NewtonStep(@Vector(2, f64)) {
                return .{ .value = c.s.subs(x[0], x[1]) - c.p, .jacobian = .{ c.s.uder(x[0], x[1]), c.s.vder(x[0], x[1]) } };
            }
        };
        const r = base.newton(@Vector(2, f64), Ctx{ .s = surface, .p = point }, hint, trials) catch return null;
        return r;
    }
    const Ctx = struct {
        s: @TypeOf(surface),
        p: P,
        pub fn eval(c: @This(), x: @Vector(3, f64)) base.NewtonStep(@Vector(3, f64)) {
            const u = x[0];
            const v = x[1];
            const w = x[2];
            const su = c.s.uder(u, v);
            const sv = c.s.vder(u, v);
            const suu = c.s.uuder(u, v);
            const suv = c.s.uvder(u, v);
            const svv = c.s.vvder(u, v);
            const n = cross(su, sv);
            return .{ .value = c.s.subs(u, v) - c.p + base.mulS(n, w), .jacobian = .{
                su + base.mulS(cross(suu, sv) + cross(su, suv), w),
                sv + base.mulS(cross(suv, sv) + cross(su, svv), w),
                n,
            } };
        }
    };
    const r = base.newton(@Vector(3, f64), Ctx{ .s = surface, .p = point }, .{ hint[0], hint[1], 0 }, trials) catch return null;
    return .{ r[0], r[1] };
}

/// S(u, v) = point 的参数（最小二乘的牛顿法；找到的点不在容差内就 null）
pub fn searchParameter2(surface: anytype, point: anytype, hint: [2]f64, trials: usize) ?[2]f64 {
    const Ctx = struct {
        s: @TypeOf(surface),
        p: @TypeOf(point),
        pub fn eval(c: @This(), x: @Vector(2, f64)) base.NewtonStep(@Vector(2, f64)) {
            const diff = c.s.subs(x[0], x[1]) - c.p;
            const su = c.s.uder(x[0], x[1]);
            const sv = c.s.vder(x[0], x[1]);
            const uu = dot(su, su);
            const uv = dot(su, sv);
            const vv = dot(sv, sv);
            return .{ .value = .{ dot(su, diff), dot(sv, diff) }, .jacobian = .{ .{ uu, uv }, .{ uv, vv } } };
        }
    };
    const r = base.newton(@Vector(2, f64), Ctx{ .s = surface, .p = point }, hint, trials) catch return null;
    return if (base.near(surface.subs(r[0], r[1]), point)) .{ r[0], r[1] } else null;
}

/// 三维曲面和曲线的交点参数 ((u, v), t)
pub fn searchIntersectionParameter(surface: anytype, hint0: [2]f64, curve: anytype, hint1: f64, trials: usize) ?struct { [2]f64, f64 } {
    const V3 = @Vector(3, f64);
    const Ctx = struct {
        s: @TypeOf(surface),
        c: @TypeOf(curve),
        pub fn eval(x: @This(), p: V3) base.NewtonStep(V3) {
            return .{ .value = x.s.subs(p[0], p[1]) - x.c.subs(p[2]), .jacobian = .{ x.s.uder(p[0], p[1]), x.s.vder(p[0], p[1]), -x.c.der(p[2]) } };
        }
    };
    const r = base.newton(V3, Ctx{ .s = surface, .c = curve }, .{ hint0[0], hint0[1], hint1 }, trials) catch return null;
    if (!base.near(surface.subs(r[0], r[1]), curve.subs(r[2]))) return null;
    return .{ .{ r[0], r[1] }, r[2] };
}

/// 两条曲线的交点参数 (t0, t1)：把 c0(u) - c1(v) 当成曲面找它的零点（truck 的 `search_intersection_parameter`）
pub fn searchCurveIntersection(curve0: anytype, curve1: anytype, hint: [2]f64, trials: usize) ?[2]f64 {
    const Diff = struct {
        c0: @TypeOf(curve0),
        c1: @TypeOf(curve1),
        pub fn subs(d: @This(), u: f64, v: f64) @TypeOf(curve0.subs(0)) {
            return d.c0.subs(u) - d.c1.subs(v);
        }
        pub fn uder(d: @This(), u: f64, v: f64) @TypeOf(curve0.subs(0)) {
            _ = v;
            return d.c0.der(u);
        }
        pub fn vder(d: @This(), u: f64, v: f64) @TypeOf(curve0.subs(0)) {
            _ = u;
            return -d.c1.der(v);
        }
    };
    return searchParameter2(Diff{ .c0 = curve0, .c1 = curve1 }, base.zero(@TypeOf(curve0.subs(0))), hint, trials);
}

/// 判断曲线是否在曲面上时牛顿法的次数（truck 的 INCLUDE_CURVE_TRIALS）
pub const include_curve_trials = 100;

/// 样条曲线是否整条落在有界曲面上：每个节点区间取 6 × 次数个点，逐点接力搜参数，点要在曲面上且参数不出范围。
/// curve 要有 `knotVec()`、`degree()`、`subs(t)`（B 样条和 NURBS 曲线都有）
pub fn surfaceIncludesCurve(gpa: Allocator, surface: anytype, curve: anytype) Allocator.Error!bool {
    const kvec = curve.knotVec();
    const r = base.surfaceRange(surface);
    const p0 = curve.subs(kvec.first());
    var hint = presearch2(surface, p0, r, presearch_division);
    hint = searchParameter2(surface, p0, hint, include_curve_trials) orelse return false;
    const deg = curve.degree() * 6;
    const sm = try kvec.toSingleMulti(gpa);
    defer gpa.free(sm.knots);
    defer gpa.free(sm.mults);
    const ks = sm.knots;
    const tol = base.tolerance;
    for (1..ks.len) |i| for (1..deg + 1) |j| {
        const p = @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(deg));
        const t = ks[i - 1] * (1 - p) + ks[i] * p;
        const q = curve.subs(t);
        hint = searchParameter2(surface, q, hint, include_curve_trials) orelse return false;
        if (!base.near(surface.subs(hint[0], hint[1]), q) or
            hint[0] < r[0][0] - tol or hint[0] > r[0][1] + tol or
            hint[1] < r[1][0] - tol or hint[1] > r[1][1] + tol) return false;
    };
    return true;
}

/// 曲面参数域的细分线（u 方向和 v 方向各一组，调用方 deinit）
pub const Division2 = struct {
    u: std.ArrayList(f64) = .empty,
    v: std.ArrayList(f64) = .empty,

    pub fn deinit(d: *Division2, gpa: Allocator) void {
        d.u.deinit(gpa);
        d.v.deinit(gpa);
    }
};

/// 曲面细分每个方向最多的分点数
const max_division = 4096;

/// 把参数域细分到每个格子里曲面离双线性插值不超过 tol；只在弯得厉害的方向加细（tol ≥ tolerance）
pub fn parameterDivision2(gpa: Allocator, surface: anytype, r: [2][2]f64, tol: f64) Allocator.Error!Division2 {
    std.debug.assert(tol >= base.tolerance);
    var d: Division2 = .{};
    errdefer d.deinit(gpa);
    try d.u.appendSlice(gpa, &r[0]);
    try d.v.appendSlice(gpa, &r[1]);
    var trials: usize = 100;
    var fu: std.ArrayList(bool) = .empty;
    defer fu.deinit(gpa);
    var fv: std.ArrayList(bool) = .empty;
    defer fv.deinit(gpa);
    var next: std.ArrayList(f64) = .empty;
    defer next.deinit(gpa);
    while (trials > 0) : (trials -= 1) {
        try fu.resize(gpa, d.u.items.len - 1);
        try fv.resize(gpa, d.v.items.len - 1);
        @memset(fu.items, false);
        @memset(fv.items, false);
        const U = d.u.items;
        const V = d.v.items;
        for (0..U.len - 1) |i| for (0..V.len - 1) |j| {
            if (fu.items[i] and fv.items[j]) continue;
            const u = [2]f64{ U[i], U[i + 1] };
            const v = [2]f64{ V[j], V[j + 1] };
            const h = base.hash2(surface.subs((u[0] + u[1]) / 2, (v[0] + v[1]) / 2));
            const p = 0.5 + (0.2 * h[0] - 0.1);
            const q = 0.5 + (0.2 * h[1] - 0.1);
            const p0 = surface.subs(u[0] * (1 - p) + u[1] * p, v[0] * (1 - q) + v[1] * q);
            const p00 = surface.subs(u[0], v[0]);
            const p01 = surface.subs(u[0], v[1]);
            const p10 = surface.subs(u[1], v[0]);
            const p11 = surface.subs(u[1], v[1]);
            const pt = base.mulS(p00, (1 - p) * (1 - q)) + base.mulS(p01, (1 - p) * q) + base.mulS(p10, p * (1 - q)) + base.mulS(p11, p * q);
            // NaN（求值失败）也当作够了，不然每轮都加倍
            if (!(base.dist2(p0, pt) > tol * tol)) continue;
            const delu = @sqrt(base.dist2(base.mulS(p00 + p01, 0.5), p0)) + @sqrt(base.dist2(base.mulS(p10 + p11, 0.5), p0));
            const delv = @sqrt(base.dist2(base.mulS(p00 + p10, 0.5), p0)) + @sqrt(base.dist2(base.mulS(p01 + p11, 0.5), p0));
            if (delu > delv * 2) {
                fu.items[i] = true;
            } else if (delv > delu * 2) {
                fv.items[j] = true;
            } else {
                fu.items[i] = true;
                fv.items[j] = true;
            }
        };
        const changed_u = try refine(gpa, &d.u, fu.items, &next);
        const changed_v = try refine(gpa, &d.v, fv.items, &next);
        if (!changed_u and !changed_v) break;
        // 分点太多（弦高对曲面尺寸太小）：停，免得网格爆掉
        if (d.u.items.len > max_division or d.v.items.len > max_division) break;
    }
    return d;
}

/// 按标记在区间中点插入分点；有插入返回 true
fn refine(gpa: Allocator, div: *std.ArrayList(f64), flags: []const bool, tmp: *std.ArrayList(f64)) Allocator.Error!bool {
    tmp.clearRetainingCapacity();
    try tmp.append(gpa, div.items[0]);
    var changed = false;
    for (flags, 0..) |f, i| {
        if (f) {
            try tmp.append(gpa, (div.items[i] + div.items[i + 1]) / 2);
            changed = true;
        }
        try tmp.append(gpa, div.items[i + 1]);
    }
    if (changed) std.mem.swap(std.ArrayList(f64), div, tmp);
    return changed;
}

fn Deref(comptime T: type) type {
    return if (@typeInfo(T) == .pointer) @typeInfo(T).pointer.child else T;
}

/// 曲线自己有 `parameterDivision`（闭式的、更好的）就用它的，没有就用通用的自适应细分
pub fn curveDivision(gpa: Allocator, curve: anytype, r: [2]f64, tol: f64) Allocator.Error!Division(@TypeOf(curve.subs(0))) {
    if (@hasDecl(Deref(@TypeOf(curve)), "parameterDivision")) return curve.parameterDivision(gpa, r, tol);
    return parameterDivision(gpa, curve, r, tol);
}

/// 同上，曲面
pub fn surfaceDivision(gpa: Allocator, surface: anytype, r: [2][2]f64, tol: f64) Allocator.Error!Division2 {
    if (@hasDecl(Deref(@TypeOf(surface)), "parameterDivision")) return surface.parameterDivision(gpa, r, tol);
    return parameterDivision2(gpa, surface, r, tol);
}

/// 曲线自己有 `searchParameter` 就用它的（闭式的更准），没有就预搜索 + 牛顿
pub fn curveSearchParameter(curve: anytype, point: anytype, hint: Hint1, trials: usize) ?f64 {
    if (@hasDecl(Deref(@TypeOf(curve)), "searchParameter")) return curve.searchParameter(point, hint, trials);
    return searchParameter(curve, point, hintParameter(curve, point, hint), trials);
}

pub fn curveSearchNearestParameter(curve: anytype, point: anytype, hint: Hint1, trials: usize) ?f64 {
    if (@hasDecl(Deref(@TypeOf(curve)), "searchNearestParameter")) return curve.searchNearestParameter(point, hint, trials);
    return searchNearestParameter(curve, point, hintParameter(curve, point, hint), trials);
}

pub fn surfaceSearchParameter(surface: anytype, point: anytype, hint: Hint2, trials: usize) ?[2]f64 {
    if (@hasDecl(Deref(@TypeOf(surface)), "searchParameter")) return surface.searchParameter(point, hint, trials);
    return searchParameter2(surface, point, hintParameter2(surface, point, hint), trials);
}

pub fn surfaceSearchNearestParameter(surface: anytype, point: anytype, hint: Hint2, trials: usize) ?[2]f64 {
    if (@hasDecl(Deref(@TypeOf(surface)), "searchNearestParameter")) return surface.searchNearestParameter(point, hint, trials);
    return searchNearestParameter2(surface, point, hintParameter2(surface, point, hint), trials);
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
    // 求值失败（NaN，如交线投不上）也停：否则比较永远不成立、一直对半分到深度上限（2^100 次）。
    // 区间小到参数分不开时也停
    if (!(base.dist2(curve.subs(t), mid) >= tol * tol) or trials == 0 or !(r[1] - r[0] > 1e-12 * @max(1, @abs(r[0])))) {
        try d.params.append(gpa, r[1]);
        try d.points.append(gpa, ends[1]);
        return;
    }
    const mp = (r[0] + r[1]) / 2;
    const mv = curve.subs(mp);
    try subDivision(gpa, curve, .{ r[0], mp }, .{ ends[0], mv }, tol, trials - 1, d);
    try subDivision(gpa, curve, .{ mp, r[1] }, .{ mv, ends[1] }, tol, trials - 1, d);
}
