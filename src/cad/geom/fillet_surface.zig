//! 滚球倒圆角的面：
//! - `ContactCircle`：半径 r 的球沿棱滚过两个曲面时，垂直于棱的截面里和两个曲面相切的圆弧（圆心、轴、张角、两个切点）；
//! - `RollingBall`：棱 + 两个曲面 + 半径，求某个棱参数处的接触圆、接触线和相邻边的交点（倒圆角从哪里切相邻的边）；
//! - `ApproxFillet`：近似倒圆角面。v 方向按棱走，u ∈ [0, 1] 是截面里的有理三次贝塞尔：两端点就在两个曲面上
//!   （按参数域的 B 样条 uv(v) 取 S(uv(v))，所以面的边界精确落在相邻面上），端点切向按插值出的切向量，权重按接触圆。
//!   接触圆逐步加密到和精确的滚球面差不到 tol。
//! 半径是常数（truck 允许半径随棱参数变；用到再加）。滚球面本身当曲面求值要的高阶导数（truck 的 rbf_surface/algo.rs 大半）
//! 近似面用不到，没有移植。
//!
//! 移植自 truck 94a2088 truck-geometry/src/decorators/{rbf_surface/{mod,contact_circle,algo}.rs,af_surface.rs}（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const base = @import("base.zig");
const algo = @import("algo.zig");
const knot = @import("knot.zig");
const KnotVec = knot.KnotVec;
const nurbs = @import("nurbs.zig");
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const Vec4 = @Vector(4, f64);
const Ders = base.Ders;
const SurfaceDers = base.SurfaceDers;
const mulS = base.mulS;

fn dot(a: Vec3, b: Vec3) f64 {
    return @reduce(.Add, a * b);
}

fn unit(v: Vec3) Vec3 {
    return base.divS(v, @sqrt(dot(v, v)));
}

/// 两个向量的夹角（atan2，比 acos 在 0 和 π 附近准）
fn angleBetween(a: Vec3, b: Vec3) f64 {
    return std.math.atan2(math.length(math.cross(a, b)), dot(a, b));
}

/// 绕单位轴转 angle（Rodrigues）
fn rotate(axis: Vec3, angle: f64, v: Vec3) Vec3 {
    const c = @cos(angle);
    const s = @sin(angle);
    return mulS(v, c) + mulS(math.cross(axis, v), s) + mulS(axis, dot(axis, v) * (1 - c));
}

/// 解 [c0 c1 c2] x = b（列向量，Cramer）；奇异时 null
fn solve3(c0: Vec3, c1: Vec3, c2: Vec3, b: Vec3) ?Vec3 {
    const det = dot(c0, math.cross(c1, c2));
    if (@abs(det) < 1e-300) return null;
    return .{ dot(b, math.cross(c1, c2)) / det, dot(c0, math.cross(b, c2)) / det, dot(c0, math.cross(c1, b)) / det };
}

/// 解 Mᵀ x = b，M 的列是 c0 c1 c2（即行是它们）：x 满足 c0·x = b0、c1·x = b1、c2·x = b2
fn solveRows(r0: Vec3, r1: Vec3, r2: Vec3, b: Vec3) ?Vec3 {
    const det = dot(r0, math.cross(r1, r2));
    if (@abs(det) < 1e-300) return null;
    return base.divS(mulS(math.cross(r1, r2), b[0]) + mulS(math.cross(r2, r0), b[1]) + mulS(math.cross(r0, r1), b[2]), det);
}

pub const ContactPoint = struct { point: Vec3, uv: Vec2 };

pub const ContactCircle = struct {
    center: Vec3,
    axis: Vec3,
    angle: f64,
    /// 棱的参数
    t: f64,
    contact0: ContactPoint,
    contact1: ContactPoint,

    /// 棱上的点 p（切向 der）处的接触圆：两个曲面上的切点从 p 出发，交替「按切平面算球心、切点沿曲面挪过去」迭代
    pub fn tryNew(p: Vec3, der: Vec3, t: f64, surface0: anytype, surface1: anytype, radius: f64) ?ContactCircle {
        var p0 = p;
        var p1 = p;
        var uv0 = algo.surfaceSearchParameter(surface0, p0, .none, 100) orelse return null;
        var uv1 = algo.surfaceSearchParameter(surface1, p1, .none, 100) orelse return null;
        const n00 = base.normal(surface0, uv0[0], uv0[1]);
        const n10 = base.normal(surface1, uv1[0], uv1[1]);
        const signed = -std.math.sign(dot(math.cross(n00, n10), der)) * radius;
        const center = for (0..100) |_| {
            const n0 = base.normal(surface0, uv0[0], uv0[1]);
            const n1 = base.normal(surface1, uv1[0], uv1[1]);
            const cp = contactPoints(p, der, p0, n0, p1, n1, signed) orelse return null;
            if (base.near(p0, cp.q0) and base.near(p1, cp.q1)) break cp.center;
            const a0 = nextPoint(surface0, uv0, p0, cp.q0, signed) orelse return null;
            const a1 = nextPoint(surface1, uv1, p1, cp.q1, signed) orelse return null;
            p0 = a0.p;
            uv0 = a0.uv;
            p1 = a1.p;
            uv1 = a1.uv;
        } else return null;
        const v0 = p0 - center;
        const v1 = p1 - center;
        return .{
            .center = center,
            .axis = unit(math.cross(v0, v1)),
            .angle = angleBetween(v0, v1),
            .t = t,
            .contact0 = .{ .point = p0, .uv = .{ uv0[0], uv0[1] } },
            .contact1 = .{ .point = p1, .uv = .{ uv1[0], uv1[1] } },
        };
    }

    /// 圆弧 u ∈ [0, 1] 的 n 阶导数（从切点 0 转到切点 1）
    pub fn derN(c: ContactCircle, n: usize, u: f64) Vec3 {
        const r = c.contact0.point - c.center;
        const a = std.math.pi / 2.0 * @as(f64, @floatFromInt(n)) + c.angle * u;
        const base_point: Vec3 = if (n == 0) c.center else @splat(0);
        return base_point + mulS(rotate(c.axis, a, r), std.math.pow(f64, c.angle, @floatFromInt(n)));
    }

    pub fn subs(c: ContactCircle, u: f64) Vec3 {
        return c.derN(0, u);
    }

    /// 精确的有理二次贝塞尔（三个齐次控制点）
    pub fn controlPoints(c: ContactCircle) [3]Vec4 {
        const x = c.contact0.point - c.center;
        const y = math.cross(c.axis, x);
        const h = struct {
            fn of(cc: ContactCircle, xa: Vec3, ya: Vec3, a: f64, b: f64, w: f64) Vec4 {
                const q = mulS(xa, a) + mulS(ya, b) + mulS(cc.center, w);
                return .{ q[0], q[1], q[2], w };
            }
        }.of;
        const s2 = @sin(c.angle / 2);
        const c2 = @cos(c.angle / 2);
        return .{ h(c, x, y, 1, 0, 1), h(c, x, y, c2, s2, c2), h(c, x, y, @cos(c.angle), @sin(c.angle), 1) };
    }
};

/// 球心在过 p、法向 der 的平面上，离两个切平面（过 p0 法向 n0、过 p1 法向 n1）都是 signed：球心和两个切点
fn contactPoints(p: Vec3, der: Vec3, p0: Vec3, n0: Vec3, p1: Vec3, n1: Vec3, signed: f64) ?struct { center: Vec3, q0: Vec3, q1: Vec3 } {
    const center = solveRows(der, n0, n1, .{ dot(der, p), dot(n0, p0) + signed, dot(n1, p1) + signed }) orelse return null;
    return .{ .center = center, .q0 = center - mulS(n0, signed), .q1 = center - mulS(n1, signed) };
}

/// 切点从 p 往 q 挪：曲面上走一步（按偏移曲面 S + r N 的雅可比）
fn nextPoint(surface: anytype, uv: [2]f64, p: Vec3, q: Vec3, signed: f64) ?struct { p: Vec3, uv: [2]f64 } {
    const d = base.surfaceDers(surface, 1, uv[0], uv[1]);
    const uder = d.array[1][0];
    const vder = d.array[0][1];
    const nu = mulS(base.normalUder(surface, uv[0], uv[1]), signed);
    const nv = mulS(base.normalVder(surface, uv[0], uv[1]), signed);
    const del = solve3(uder + nu, vder + nv, math.cross(uder, vder), q - p) orelse return null;
    const next: [2]f64 = .{ uv[0] + del[0], uv[1] + del[1] };
    return .{ .p = surface.subs(next[0], next[1]), .uv = next };
}

/// 滚球：棱 edge（参数就是 v）、两边的曲面、半径
pub fn RollingBall(comptime C: type, comptime S: type) type {
    return struct {
        const Self = @This();
        edge: *const C,
        surface0: *const S,
        surface1: *const S,
        radius: f64,

        pub fn contactCircle(r: Self, t: f64) ?ContactCircle {
            return ContactCircle.tryNew(r.edge.subs(t), r.edge.der(t), t, r.surface0, r.surface1, r.radius);
        }

        pub const Cross = struct { contact0: ContactPoint, contact1: ContactPoint, t: f64, s: f64 };

        /// 接触线（which = 0：曲面 0 上的，1：曲面 1 上的）和相邻边 adjacent 的交点：棱参数 t、相邻边参数 s 和偏离量 w 一起做牛顿
        pub fn crossWithAdjacent(r: Self, comptime which: u1, edge_hint: f64, adjacent: anytype, adjacent_hint: f64, trials: usize) ?Cross {
            var t = edge_hint;
            var s = adjacent_hint;
            var w: f64 = 0;
            var c = r.edge.subs(t);
            var uv0 = algo.surfaceSearchParameter(r.surface0, c, .none, trials) orelse return null;
            var uv1 = algo.surfaceSearchParameter(r.surface1, c, .none, trials) orelse return null;
            const sign = -std.math.sign(dot(math.cross(base.normal(r.surface0, uv0[0], uv0[1]), base.normal(r.surface1, uv1[0], uv1[1])), r.edge.der(t)));
            for (0..trials + 1) |_| {
                const p = r.edge.subs(t);
                const der = r.edge.der(t);
                const der2 = r.edge.der2(t);
                const rad = r.radius * sign;
                const r_der: f64 = 0;
                const d0 = base.surfaceDers(r.surface0, 1, uv0[0], uv0[1]);
                const p0 = d0.array[0][0];
                const n0 = unit(math.cross(d0.array[1][0], d0.array[0][1]));
                const d1 = base.surfaceDers(r.surface1, 1, uv1[0], uv1[1]);
                const p1 = d1.array[0][0];
                const n1 = unit(math.cross(d1.array[1][0], d1.array[0][1]));
                const e = adjacent.subs(s);
                const eder = adjacent.der(s);
                const pc = c - p;
                // 球心和它对 t 的导数（一阶近似：c(t + dt) ≈ c0 + c1 dt）
                const c0 = solveRows(der, n0, n1, .{ dot(der, p), dot(n0, p0) + rad, dot(n1, p1) + rad }) orelse return null;
                const c1 = solveRows(der, n0, n1, .{ dot(der, der) - dot(der2, pc), r_der, r_der }) orelse return null;
                const duv0 = offsetStep(r.surface0, uv0, d0, n0, rad, c0 - (p0 + mulS(n0, rad)), c1 - mulS(n0, r_der)) orelse return null;
                const duv1 = offsetStep(r.surface1, uv1, d1, n1, rad, c0 - (p1 + mulS(n1, rad)), c1 - mulS(n1, r_der)) orelse return null;
                // 接触点和它对 t 的导数
                const sd = if (which == 0) d0 else d1;
                const pk = if (which == 0) p0 else p1;
                const nk = if (which == 0) n0 else n1;
                const duv = if (which == 0) duv0 else duv1;
                const dp0 = mulS(sd.array[1][0], duv[0][0]) + mulS(sd.array[0][1], duv[0][1]) + mulS(nk, duv[0][2]);
                const dp1 = mulS(sd.array[1][0], duv[1][0]) + mulS(sd.array[0][1], duv[1][1]) + mulS(nk, duv[1][2]);
                const x = solve3(dp1, nk, -eder, (e - pk) - mulS(nk, w) - dp0) orelse return null;
                const dt = x[0];
                const dw = x[1];
                const ds = x[2];
                if (base.near(pk, e) and base.soSmall2(dt) and base.soSmall2(ds) and base.soSmall2(dw)) {
                    return .{ .contact0 = .{ .point = p0, .uv = .{ uv0[0], uv0[1] } }, .contact1 = .{ .point = p1, .uv = .{ uv1[0], uv1[1] } }, .t = t, .s = s };
                }
                t += dt;
                s += ds;
                w += dw;
                c = c0 + mulS(c1, dt);
                const a0 = duv0[0] + mulS(duv0[1], dt);
                const a1 = duv1[0] + mulS(duv1[1], dt);
                uv0 = .{ uv0[0] + a0[0], uv0[1] + a0[1] };
                uv1 = .{ uv1[0] + a1[0], uv1[1] + a1[1] };
            }
            return null;
        }
    };
}

/// 偏移曲面 S + r N 上走向球心的一步（常数项和对 t 的一次项各解一次）：返回 (du, dv, dn) 两组
fn offsetStep(surface: anytype, uv: [2]f64, d: anytype, n: Vec3, rad: f64, b0: Vec3, b1: Vec3) ?[2]Vec3 {
    const cu = d.array[1][0] + mulS(base.normalUder(surface, uv[0], uv[1]), rad);
    const cv = d.array[0][1] + mulS(base.normalVder(surface, uv[0], uv[1]), rad);
    return .{ solve3(cu, cv, n, b0) orelse return null, solve3(cu, cv, n, b1) orelse return null };
}

// ─── 近似倒圆角面 ───

/// 节点向量上 order 阶导数的全部基函数（长度 = 控制点数）
fn basisFull(kv: *const KnotVec, degree: usize, order: usize, v: f64, out: []f64) void {
    @memset(out, 0);
    const w = kv.basisFunctions(degree, order, v) catch return;
    w.toFull(out);
}

fn combine(comptime P: type, basis: []const f64, pts: []const P) P {
    var sum = base.zero(P);
    for (basis, pts) |b, p| sum += mulS(p, b);
    return sum;
}

/// 两个导数数组逐阶套 f
fn zipDers(a: anytype, b: anytype, comptime f: anytype) Ders(@TypeOf(f(a.array[0], b.array[0]))) {
    var r: Ders(@TypeOf(f(a.array[0], b.array[0]))) = .{ .max_order = @min(a.max_order, b.max_order) };
    for (0..r.max_order + 1) |i| r.array[i] = f(a.array[i], b.array[i]);
    return r;
}

fn extend(v: Vec3, w: f64) Vec4 {
    return .{ v[0], v[1], v[2], w };
}
fn crossV(a: Vec3, b: Vec3) Vec3 {
    return math.cross(a, b);
}
fn addV(a: Vec3, b: Vec3) Vec3 {
    return a + b;
}

/// 偏导数数组对 u（或 v）求一次导：m（或 n）前移一位
fn shiftU(d: SurfaceDers(Vec3)) SurfaceDers(Vec3) {
    var r: SurfaceDers(Vec3) = .{ .max_order = d.max_order - 1 };
    for (0..r.max_order + 1) |m| for (0..r.max_order + 1 - m) |n| {
        r.array[m][n] = d.array[m + 1][n];
    };
    return r;
}
fn shiftV(d: SurfaceDers(Vec3)) SurfaceDers(Vec3) {
    var r: SurfaceDers(Vec3) = .{ .max_order = d.max_order - 1 };
    for (0..r.max_order + 1) |m| for (0..r.max_order + 1 - m) |n| {
        r.array[m][n] = d.array[m][n + 1];
    };
    return r;
}

/// 三次贝塞尔基函数的 n 阶导数
fn bezier3(n: usize, u: f64) [4]f64 {
    const s = 1 - u;
    return switch (n) {
        0 => .{ s * s * s, 3 * s * s * u, 3 * s * u * u, u * u * u },
        1 => .{ -3 * s * s, 3 * s * (1 - 3 * u), 3 * u * (2 - 3 * u), 3 * u * u },
        2 => .{ 6 * s, -6 * (2 - 3 * u), 6 * (1 - 3 * u), 6 * u },
        3 => .{ -6, 18, -18, 6 },
        else => .{ 0, 0, 0, 0 },
    };
}

pub fn ApproxFillet(comptime S: type) type {
    return struct {
        const Self = @This();
        knot_vec: KnotVec,
        surface0: S,
        surface1: S,
        /// 两边接触线在各自曲面参数域里的 B 样条控制点
        side0: []Vec2,
        side1: []Vec2,
        /// 截面贝塞尔端点的切向量（局部系：接触线的法向 × 曲面法向、接触线的切向）
        tangent0: []Vec2,
        tangent1: []Vec2,
        /// 截面贝塞尔中间两个控制点的权重
        weights: []f64,

        fn deinitS(s: *S, gpa: Allocator) void {
            if (@hasDecl(S, "deinit")) s.deinit(gpa);
        }
        fn cloneS(s: *const S, gpa: Allocator) Allocator.Error!S {
            return if (@hasDecl(S, "clone")) s.clone(gpa) else s.*;
        }

        pub fn deinit(f: *Self, gpa: Allocator) void {
            f.knot_vec.deinit(gpa);
            deinitS(&f.surface0, gpa);
            deinitS(&f.surface1, gpa);
            for ([_][]Vec2{ f.side0, f.side1, f.tangent0, f.tangent1 }) |x| gpa.free(x);
            gpa.free(f.weights);
        }

        pub fn clone(f: *const Self, gpa: Allocator) Allocator.Error!Self {
            var kv = try f.knot_vec.clone(gpa);
            errdefer kv.deinit(gpa);
            var s0 = try cloneS(&f.surface0, gpa);
            errdefer deinitS(&s0, gpa);
            var s1 = try cloneS(&f.surface1, gpa);
            errdefer deinitS(&s1, gpa);
            const side0 = try gpa.dupe(Vec2, f.side0);
            errdefer gpa.free(side0);
            const side1 = try gpa.dupe(Vec2, f.side1);
            errdefer gpa.free(side1);
            const t0 = try gpa.dupe(Vec2, f.tangent0);
            errdefer gpa.free(t0);
            const t1 = try gpa.dupe(Vec2, f.tangent1);
            errdefer gpa.free(t1);
            return .{ .knot_vec = kv, .surface0 = s0, .surface1 = s1, .side0 = side0, .side1 = side1, .tangent0 = t0, .tangent1 = t1, .weights = try gpa.dupe(f64, f.weights) };
        }

        fn vdegree(f: *const Self) usize {
            return f.knot_vec.len() - f.weights.len - 1;
        }

        pub fn range(f: *const Self) [2]base.Range {
            return .{ .{ 0, 1 }, .{ f.knot_vec.first(), f.knot_vec.last() } };
        }

        /// 反向：两边对调（u → 1 - u，法向翻转）
        pub fn invert(f: *Self) void {
            std.mem.swap(S, &f.surface0, &f.surface1);
            std.mem.swap([]Vec2, &f.side0, &f.side1);
            std.mem.swap([]Vec2, &f.tangent0, &f.tangent1);
        }

        /// 刚体变换（切向量在局部系里，不受转动影响）
        pub fn transformBy(f: *Self, m: math.Mat3x4d) void {
            f.surface0.transformBy(m);
            f.surface1.transformBy(m);
        }

        /// 一侧截面贝塞尔的两个齐次控制点：端点 S(uv(v)) 和沿切向量偏出的点
        fn sidePoints(surface: *const S, side: []const Vec2, tangent: []const Vec2, basis: []const f64, dbasis: []const f64, w: f64) [2]Vec4 {
            const uv = combine(Vec2, basis, side);
            const sd = base.surfaceDers(surface, 1, uv[0], uv[1]);
            const p = sd.array[0][0];
            const duv = combine(Vec2, dbasis, side);
            const cder = unit(mulS(sd.array[1][0], duv[0]) + mulS(sd.array[0][1], duv[1]));
            const axis = math.cross(cder, unit(math.cross(sd.array[1][0], sd.array[0][1])));
            const tuv = combine(Vec2, basis, tangent);
            const wq = mulS(p, w) + base.divS(mulS(axis, tuv[0]) + mulS(cder, tuv[1]), 3);
            return .{ extend(p, 1), extend(wq, w) };
        }

        pub fn subs(f: *const Self, u: f64, v: f64) Vec3 {
            var basis: [64]f64 = undefined;
            var dbasis: [64]f64 = undefined;
            const n = f.weights.len;
            basisFull(&f.knot_vec, f.vdegree(), 0, v, basis[0..n]);
            basisFull(&f.knot_vec, f.vdegree(), 1, v, dbasis[0..n]);
            const w = combine(f64, basis[0..n], f.weights);
            const a = sidePoints(&f.surface0, f.side0, f.tangent0, basis[0..n], dbasis[0..n], w);
            const b = sidePoints(&f.surface1, f.side1, f.tangent1, basis[0..n], dbasis[0..n], w);
            const bz = bezier3(0, u);
            return base.toPoint(mulS(a[0], bz[0]) + mulS(a[1], bz[1]) + mulS(b[1], bz[2]) + mulS(b[0], bz[3]));
        }

        /// 一侧端点 / 偏出点（齐次）对 v 的导数
        fn sideDers(surface: *const S, sd_order: usize, uv_ders: Ders(Vec2), b_ders: Ders(Vec2), w_ders: Ders(f64)) [2]Ders(Vec4) {
            const uv = uv_ders.array[0];
            const sd = base.surfaceDers(surface, sd_order, uv[0], uv[1]);
            const p_ders = base.compositeDers(Vec3, sd, uv_ders);
            // 接触线的单位切向
            const pd = p_ders.der();
            const v_axis = zipDers(pd, pd.absDers(), extend).ratDers();
            // 单位法向
            const uders = base.compositeDers(Vec3, shiftU(sd), uv_ders);
            const vders = base.compositeDers(Vec3, shiftV(sd), uv_ders);
            const ln = uders.combinatorialDers(vders, crossV);
            const n_ders = zipDers(ln, ln.absDers(), extend).ratDers();
            const u_axis = v_axis.combinatorialDers(n_ders, crossV);
            const wp = w_ders.combinatorialDers(p_ders, struct {
                fn f(w: f64, p: Vec3) Vec3 {
                    return mulS(p, w);
                }
            }.f);
            const ad = b_ders.combinatorialDers(u_axis, struct {
                fn f(b: Vec2, p: Vec3) Vec3 {
                    return mulS(p, b[0] / 3);
                }
            }.f);
            const bd = b_ders.combinatorialDers(v_axis, struct {
                fn f(b: Vec2, p: Vec3) Vec3 {
                    return mulS(p, b[1] / 3);
                }
            }.f);
            const wq = zipDers(zipDers(wp, ad, addV), bd, addV);
            var one: Ders(f64) = .{ .max_order = p_ders.max_order };
            one.array[0] = 1;
            return .{ zipDers(p_ders, one, extend), zipDers(wq, w_ders, extend) };
        }

        pub fn ders(f: *const Self, max_order: usize, u: f64, v: f64) SurfaceDers(Vec3) {
            const n = f.weights.len;
            const deg = f.vdegree();
            var uv0: Ders(Vec2) = .{ .max_order = max_order + 1 };
            var uv1: Ders(Vec2) = .{ .max_order = max_order + 1 };
            var b0: Ders(Vec2) = .{ .max_order = max_order + 1 };
            var b1: Ders(Vec2) = .{ .max_order = max_order + 1 };
            var w: Ders(f64) = .{ .max_order = max_order + 1 };
            var basis: [64]f64 = undefined;
            for (0..max_order + 2) |order| {
                basisFull(&f.knot_vec, deg, order, v, basis[0..n]);
                uv0.array[order] = combine(Vec2, basis[0..n], f.side0);
                uv1.array[order] = combine(Vec2, basis[0..n], f.side1);
                b0.array[order] = combine(Vec2, basis[0..n], f.tangent0);
                b1.array[order] = combine(Vec2, basis[0..n], f.tangent1);
                w.array[order] = combine(f64, basis[0..n], f.weights);
            }
            const s0 = sideDers(&f.surface0, max_order + 1, uv0, b0, w);
            const s1 = sideDers(&f.surface1, max_order + 1, uv1, b1, w);
            var h: SurfaceDers(Vec4) = .{ .max_order = max_order };
            for (0..max_order + 1) |m| {
                const bz = bezier3(m, u);
                for (0..max_order + 1 - m) |k| {
                    h.array[m][k] = mulS(s0[0].array[k], bz[0]) + mulS(s0[1].array[k], bz[1]) + mulS(s1[1].array[k], bz[2]) + mulS(s1[0].array[k], bz[3]);
                }
            }
            return h.ratDers();
        }

        pub fn derMn(f: *const Self, m: usize, n: usize, u: f64, v: f64) Vec3 {
            return f.ders(m + n, u, v).array[m][n];
        }
        pub fn uder(f: *const Self, u: f64, v: f64) Vec3 {
            return f.derMn(1, 0, u, v);
        }
        pub fn vder(f: *const Self, u: f64, v: f64) Vec3 {
            return f.derMn(0, 1, u, v);
        }
        pub fn uuder(f: *const Self, u: f64, v: f64) Vec3 {
            return f.derMn(2, 0, u, v);
        }
        pub fn uvder(f: *const Self, u: f64, v: f64) Vec3 {
            return f.derMn(1, 1, u, v);
        }
        pub fn vvder(f: *const Self, u: f64, v: f64) Vec3 {
            return f.derMn(0, 2, u, v);
        }
        pub fn normal(f: *const Self, u: f64, v: f64) Vec3 {
            const d = f.ders(1, u, v);
            return unit(math.cross(d.array[1][0], d.array[0][1]));
        }

        /// 一侧接触线的参数域 B 样条（节点和控制点拷一份）
        pub fn sideCurve(f: *const Self, gpa: Allocator, which: u1) !@import("bspline_curve.zig").BSplineCurve(Vec2) {
            return .fromSlices(gpa, f.knot_vec.items(), if (which == 0) f.side0 else f.side1);
        }

        /// 用近似面逼近滚球面（棱参数 [v0, v1]）：先取两头和中间三个接触圆，节点向量取相邻接触圆参数的中点（二次 B 样条），
        /// 插值出接触线、切向量和权重；每段中点处和精确的接触圆比，差超过 tol 就在那里加一个接触圆，最多 16 轮。
        /// 结果里的两个曲面是 ball 的曲面的副本
        pub fn approximate(gpa: Allocator, ball: anytype, v0: f64, v1: f64, tol: f64) !?Self {
            const Item = struct { v: f64, cc: ContactCircle };
            var ccs: std.ArrayList(Item) = .empty;
            defer ccs.deinit(gpa);
            for ([_]f64{ v0, (v0 + v1) / 2, v1 }) |v| try ccs.append(gpa, .{ .v = v, .cc = ball.contactCircle(v) orelse return null });
            for (0..16) |_| {
                const n = ccs.items.len;
                var kv_items: std.ArrayList(f64) = .empty;
                defer kv_items.deinit(gpa);
                try kv_items.appendSlice(gpa, &.{ v0, v0, v0 });
                for (1..n - 2) |i| try kv_items.append(gpa, (ccs.items[i].v + ccs.items[i + 1].v) / 2);
                try kv_items.appendSlice(gpa, &.{ v1, v1, v1 });
                var kv = try KnotVec.fromSlice(gpa, kv_items.items);
                const deg = kv.len() - n - 1;
                // 这一轮的结果：通过了交给返回值（keep），否则（加密、出错、算不出接触圆）都在这里释放
                const side0 = try gpa.alloc(Vec2, n);
                const side1 = try gpa.alloc(Vec2, n);
                const t0 = try gpa.alloc(Vec2, n);
                const t1 = try gpa.alloc(Vec2, n);
                const weights = try gpa.alloc(f64, n);
                var keep = false;
                defer if (!keep) {
                    kv.deinit(gpa);
                    for ([_][]Vec2{ side0, side1, t0, t1 }) |x| gpa.free(x);
                    gpa.free(weights);
                };
                // 插值矩阵（参数是各接触圆的 v）
                const a = try gpa.alloc(f64, n * n);
                defer gpa.free(a);
                const params = try gpa.alloc(f64, n);
                defer gpa.free(params);
                for (ccs.items, params) |it, *p| p.* = it.v;
                const solve = struct {
                    fn of(comptime P: type, k: *const KnotVec, dg: usize, ps: []const f64, mat: []f64, pts: []P) !void {
                        for (ps, 0..) |t, r| basisFull(k, dg, 0, t, mat[r * ps.len ..][0..ps.len]);
                        if (!base.gaussSolve(P, ps.len, mat, pts)) return error.GaussianEliminationFailure;
                    }
                }.of;
                for (ccs.items, side0, side1) |it, *x, *y| {
                    x.* = it.cc.contact0.uv;
                    y.* = it.cc.contact1.uv;
                }
                try solve(Vec2, &kv, deg, params, a, side0);
                try solve(Vec2, &kv, deg, params, a, side1);
                // 各接触圆处的切向量和权重（圆升到三次：中间两个控制点的权重相同）
                var basis: [64]f64 = undefined;
                var dbasis: [64]f64 = undefined;
                for (ccs.items, t0, t1, weights) |it, *x, *y, *wt| {
                    const cp = it.cc.controlPoints();
                    // 有理二次升到三次：P0, (P0 + 2 P1) / 3, (2 P1 + P2) / 3, P2（齐次）
                    const q1 = base.divS(cp[0] + mulS(cp[1], 2), 3);
                    const q2 = base.divS(mulS(cp[1], 2) + cp[2], 3);
                    wt.* = q1[3];
                    // 三次有理贝塞尔在两端的导数：3 (w1 / w0) (P1 - P0)
                    const der0 = mulS(base.toPoint(q1) - base.toPoint(cp[0]), 3 * q1[3] / cp[0][3]);
                    const der1 = mulS(base.toPoint(cp[2]) - base.toPoint(q2), 3 * q2[3] / cp[2][3]);
                    basisFull(&kv, deg, 0, it.v, basis[0..n]);
                    basisFull(&kv, deg, 1, it.v, dbasis[0..n]);
                    x.* = try localTangent(ball.surface0, it.cc.contact0.uv, combine(Vec2, dbasis[0..n], side0), der0);
                    y.* = try localTangent(ball.surface1, it.cc.contact1.uv, combine(Vec2, dbasis[0..n], side1), -der1);
                }
                try solve(Vec2, &kv, deg, params, a, t0);
                try solve(Vec2, &kv, deg, params, a, t1);
                try solve(f64, &kv, deg, params, a, weights);
                // 曲面先借用 ball 的（检查用），通过了再拷
                var approx: Self = .{ .knot_vec = kv, .surface0 = ball.surface0.*, .surface1 = ball.surface1.*, .side0 = side0, .side1 = side1, .tangent0 = t0, .tangent1 = t1, .weights = weights };
                var added: std.ArrayList(Item) = .empty;
                defer added.deinit(gpa);
                for (0..n - 1) |i| {
                    const v = (ccs.items[i].v + ccs.items[i + 1].v) / 2;
                    const cc = ball.contactCircle(v) orelse return null;
                    const close = for ([_]f64{ 0, 0.5, 1 }) |u| {
                        if (base.dist2(approx.subs(u, v), cc.subs(u)) >= tol * tol) break false;
                    } else true;
                    if (!close) try added.append(gpa, .{ .v = v, .cc = cc });
                }
                if (added.items.len == 0) {
                    approx.surface0 = try cloneS(ball.surface0, gpa);
                    errdefer deinitS(&approx.surface0, gpa);
                    approx.surface1 = try cloneS(ball.surface1, gpa);
                    keep = true;
                    return approx;
                }
                try ccs.appendSlice(gpa, added.items);
                std.mem.sort(Item, ccs.items, {}, struct {
                    fn less(_: void, x: Item, y: Item) bool {
                        return x.v < y.v;
                    }
                }.less);
                if (ccs.items.len > 60) return null;
            }
            return null;
        }
    };
}

/// 截面端点的导数 der 换到局部系 [接触线法向 × 曲面法向, 接触线切向, 曲面法向]，取前两个分量
fn localTangent(surface: anytype, uv: Vec2, duv: Vec2, der: Vec3) !Vec2 {
    const sd = base.surfaceDers(surface, 1, uv[0], uv[1]);
    const cder = unit(mulS(sd.array[1][0], duv[0]) + mulS(sd.array[0][1], duv[1]));
    const n = base.normal(surface, uv[0], uv[1]);
    const x = solve3(math.cross(cder, n), cder, n, der) orelse return error.SingularFrame;
    return .{ x[0], x[1] };
}

// ─── 测试 ───

const testing = std.testing;
const specified = @import("specified.zig");

test "滚球：两个垂直平面之间的接触圆（圆心、轴、张角、切点），和相邻边的交点" {
    const line = specified.Line(Vec3){ .p0 = .{ 0, 0, 0 }, .p1 = .{ 1, 0, 0 } };
    const p0 = specified.Plane.xy;
    const p1 = specified.Plane.zx;
    const r = 0.5;
    const ball: RollingBall(specified.Line(Vec3), specified.Plane) = .{ .edge = &line, .surface0 = &p0, .surface1 = &p1, .radius = r };
    const cc = ball.contactCircle(0.75).?;
    try testing.expect(base.near(cc.center, Vec3{ 0.75, r, r }));
    try testing.expect(base.near(cc.axis, Vec3{ -1, 0, 0 }));
    try testing.expect(base.near(cc.contact0.point, Vec3{ 0.75, r, 0 }));
    try testing.expect(base.near(cc.contact1.point, Vec3{ 0.75, 0, r }));
    try testing.expectApproxEqAbs(std.math.pi / 2.0, cc.angle, 1e-9);
    try testing.expect(base.near(cc.subs(1), cc.contact1.point));
    // 有理二次贝塞尔的中点就在圆上
    const cp = cc.controlPoints();
    const mid = base.toPoint(mulS(cp[0], 0.25) + mulS(cp[1], 0.5) + mulS(cp[2], 0.25));
    try testing.expectApproxEqAbs(r, math.length(mid - cc.center), 1e-12);
    // 接触线 0（在 xy 平面上，y = r）和相邻边 x = 0.2 的交点
    const adj = specified.Line(Vec3){ .p0 = .{ 0.2, 0, 0 }, .p1 = .{ 0.2, 1, 0 } };
    const x = ball.crossWithAdjacent(0, 0.5, adj, 0.5, 100).?;
    try testing.expect(base.near(x.contact0.point, Vec3{ 0.2, r, 0 }));
    try testing.expectApproxEqAbs(@as(f64, 0.2), x.t, 1e-9);
    try testing.expectApproxEqAbs(r, x.s, 1e-9);
}

test "近似倒圆角面：两个垂直平面之间是圆柱面的一段（半径处处对、两边落在平面上、法向和平面连续）" {
    const gpa = testing.allocator;
    const line = specified.Line(Vec3){ .p0 = .{ 0, 0, 0 }, .p1 = .{ 1, 0, 0 } };
    const p0 = specified.Plane.xy;
    const p1 = specified.Plane.zx;
    const r = 0.5;
    const ball: RollingBall(specified.Line(Vec3), specified.Plane) = .{ .edge = &line, .surface0 = &p0, .surface1 = &p1, .radius = r };
    var f = (try ApproxFillet(specified.Plane).approximate(gpa, ball, 0, 1, 1e-4)).?;
    defer f.deinit(gpa);
    for ([_]f64{ 0, 0.3, 0.5, 1 }) |u| for ([_]f64{ 0, 0.25, 0.9 }) |v| {
        const p = f.subs(u, v);
        // 离圆柱轴 (y = r, z = r) 的距离 = r
        try testing.expectApproxEqAbs(r, @sqrt((p[1] - r) * (p[1] - r) + (p[2] - r) * (p[2] - r)), 2e-4);
        // 导数和差分对得上
        const d = f.ders(1, u, v);
        try testing.expect(base.near(d.array[0][0], p));
        const eps = 1e-6;
        const du = base.divS(f.subs(@min(u + eps, 1), v) - f.subs(@max(u - eps, 0), v), @min(u + eps, 1) - @max(u - eps, 0));
        try testing.expect(math.length(du - d.array[1][0]) < 1e-4);
    };
    try testing.expectApproxEqAbs(@as(f64, 0), f.subs(0, 0.4)[2], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0), f.subs(1, 0.4)[1], 1e-9);
    // 两边的法向和平面的法向一致（G1；面的朝向：u 从平面 0 转到平面 1）
    try testing.expect(math.length(math.cross(f.normal(0, 0.5), Vec3{ 0, 0, 1 })) < 1e-6);
    try testing.expect(math.length(math.cross(f.normal(1, 0.5), Vec3{ 0, 1, 0 })) < 1e-6);
}
