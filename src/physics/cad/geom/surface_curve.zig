//! 曲面上的曲线：
//! - `PCurve`：参数域里的二维曲线 c(t) 复合曲面 S，得到 S(c(t))（裁剪曲面的边界、倒圆角的接触线）；
//! - `IntersectionCurve`：两个曲面的交线。用一条「引导曲线」（近似的折线或样条）定参数：
//!   t 处的点 = 过引导曲线上的点、法向是引导曲线切向的平面，和两个曲面的公共点（双投影，四元牛顿法）。
//!   布尔运算的交线就是它。
//!
//! 移植自 truck 94a2088 truck-geometry/src/decorators/{pcurve,intersection_curve}.rs（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const base = @import("base.zig");
const algo = @import("algo.zig");
const mulS = base.mulS;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const Vec4 = @Vector(4, f64);

fn dot(a: anytype, b: @TypeOf(a)) f64 {
    return @reduce(.Add, a * b);
}

fn deinitEntity(e: anytype, gpa: Allocator) void {
    if (@hasDecl(@TypeOf(e.*), "deinit")) e.deinit(gpa);
}

fn cloneEntity(e: anytype, gpa: Allocator) Allocator.Error!@TypeOf(e.*) {
    return if (@hasDecl(@TypeOf(e.*), "clone")) e.clone(gpa) else e.*;
}

fn cutEntity(e: anytype, gpa: Allocator, t: f64) !@TypeOf(e.*) {
    const T = @TypeOf(e.*);
    return if (@typeInfo(@TypeOf(T.cut)).@"fn".param_types.len == 3) e.cut(gpa, t) else e.cut(t);
}

/// 参数域曲线复合曲面：S(c(t))
pub fn PCurve(comptime C: type, comptime S: type) type {
    return struct {
        const Self = @This();
        curve: C,
        surface: S,

        pub fn init(curve: C, surface: S) Self {
            return .{ .curve = curve, .surface = surface };
        }
        pub fn deinit(p: *Self, gpa: Allocator) void {
            deinitEntity(&p.curve, gpa);
            deinitEntity(&p.surface, gpa);
        }
        pub fn clone(p: *const Self, gpa: Allocator) Allocator.Error!Self {
            var c = try cloneEntity(&p.curve, gpa);
            errdefer deinitEntity(&c, gpa);
            return .{ .curve = c, .surface = try cloneEntity(&p.surface, gpa) };
        }

        pub fn subs(p: *const Self, t: f64) Vec3 {
            const q = p.curve.subs(t);
            return p.surface.subs(q[0], q[1]);
        }
        pub fn der(p: *const Self, t: f64) Vec3 {
            const q = p.curve.subs(t);
            const d = p.curve.der(t);
            return mulS(p.surface.uder(q[0], q[1]), d[0]) + mulS(p.surface.vder(q[0], q[1]), d[1]);
        }
        pub fn der2(p: *const Self, t: f64) Vec3 {
            const q = p.curve.subs(t);
            const d = p.curve.der(t);
            const d2 = p.curve.der2(t);
            const s = &p.surface;
            return mulS(s.uuder(q[0], q[1]), d[0] * d[0]) + mulS(s.uvder(q[0], q[1]), 2 * d[0] * d[1]) +
                mulS(s.vvder(q[0], q[1]), d[1] * d[1]) + mulS(s.uder(q[0], q[1]), d2[0]) + mulS(s.vder(q[0], q[1]), d2[1]);
        }
        pub fn ders(p: *const Self, n: usize, t: f64) base.Ders(Vec3) {
            const cd = base.ders(&p.curve, n, t);
            const q = cd.array[0];
            return base.compositeDers(Vec3, base.surfaceDers(&p.surface, n, q[0], q[1]), cd);
        }
        pub fn derN(p: *const Self, n: usize, t: f64) Vec3 {
            return switch (n) {
                0 => p.subs(t),
                1 => p.der(t),
                2 => p.der2(t),
                else => p.ders(n, t).array[n],
            };
        }
        pub fn range(p: *const Self) base.Range {
            return base.range(&p.curve);
        }
        pub fn period(p: *const Self) ?f64 {
            return base.period(&p.curve);
        }
        pub fn invert(p: *Self) void {
            p.curve.invert();
        }
        pub fn cut(p: *Self, gpa: Allocator, t: f64) !Self {
            var later = try cutEntity(&p.curve, gpa, t);
            errdefer deinitEntity(&later, gpa);
            return .{ .curve = later, .surface = try cloneEntity(&p.surface, gpa) };
        }

        /// 先在曲面上找点的 (u, v)（提示换成参数域里的），再在参数曲线上找 (u, v)
        pub fn searchParameter(p: *const Self, point: Vec3, hint: algo.Hint1, trials: usize) ?f64 {
            const sh: algo.Hint2 = switch (hint) {
                .parameter => |t| .{ .parameter = p.curve.subs(t) },
                .range => |r| blk: {
                    var lo = p.curve.subs(r[1]);
                    var hi = lo;
                    for (0..algo.presearch_division) |i| {
                        const q = p.curve.subs(r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(i)) / algo.presearch_division);
                        lo = @min(lo, q);
                        hi = @max(hi, q);
                    }
                    break :blk .{ .range = .{ .{ lo[0], hi[0] }, .{ lo[1], hi[1] } } };
                },
                .none => .none,
            };
            const uv = algo.surfaceSearchParameter(&p.surface, point, sh, trials) orelse return null;
            return algo.curveSearchParameter(&p.curve, Vec2{ uv[0], uv[1] }, hint, trials);
        }

        pub fn searchNearestParameter(p: *const Self, point: Vec3, hint: algo.Hint1, trials: usize) ?f64 {
            return algo.searchNearestParameter(p, point, algo.hintParameter(p, point, hint), trials);
        }
    };
}

/// 双投影：在「过 plane_point、法向 plane_normal」的平面上找两个曲面的公共点。返回 (点, 曲面0 的 uv, 曲面1 的 uv)
pub fn doubleProjection(surface0: anytype, hint0: ?[2]f64, surface1: anytype, hint1: ?[2]f64, plane_point: Vec3, plane_normal: Vec3, trials: usize) ?struct { Vec3, Vec2, Vec2 } {
    const Ctx = struct {
        s0: @TypeOf(surface0),
        s1: @TypeOf(surface1),
        p: Vec3,
        n: Vec3,
        pub fn eval(c: @This(), x: Vec4) base.NewtonStep(Vec4) {
            const p0 = c.s0.subs(x[0], x[1]);
            const du0 = c.s0.uder(x[0], x[1]);
            const dv0 = c.s0.vder(x[0], x[1]);
            const p1 = c.s1.subs(x[2], x[3]);
            const du1 = c.s1.uder(x[2], x[3]);
            const dv1 = c.s1.vder(x[2], x[3]);
            const d = p0 - p1;
            return .{ .value = .{ d[0], d[1], d[2], dot(c.n, mulS(p0 + p1, 0.5) - c.p) }, .jacobian = .{
                ext(du0, dot(c.n, du0) / 2),
                ext(dv0, dot(c.n, dv0) / 2),
                ext(-du1, dot(c.n, du1) / 2),
                ext(-dv1, dot(c.n, dv1) / 2),
            } };
        }
    };
    const a = hint0 orelse (algo.surfaceSearchNearestParameter(surface0, plane_point, .none, trials) orelse return null);
    const b = hint1 orelse (algo.surfaceSearchNearestParameter(surface1, plane_point, .none, trials) orelse return null);
    const x = base.newton(Vec4, Ctx{ .s0 = surface0, .s1 = surface1, .p = plane_point, .n = plane_normal }, .{ a[0], a[1], b[0], b[1] }, trials) catch return null;
    const pt = mulS(surface0.subs(x[0], x[1]) + surface1.subs(x[2], x[3]), 0.5);
    return .{ pt, .{ x[0], x[1] }, .{ x[2], x[3] } };
}

fn ext(v: Vec3, w: f64) Vec4 {
    return .{ v[0], v[1], v[2], w };
}

/// 两个曲面的交线，参数由引导曲线 leader 定
pub fn IntersectionCurve(comptime C: type, comptime S0: type, comptime S1: type) type {
    return struct {
        const Self = @This();
        surface0: S0,
        surface1: S1,
        leader: C,
        /// 初值表：交线上的一些点和它们在两个曲面上的 uv（建交线时记下，可以是空的）。求值时从离引导曲线上那点
        /// 最近的一条起步做牛顿：不用每次在曲面上粗搜（快），也不会在曲面片的接缝附近从远处起步而不收敛。
        /// 按点查而不按参数查，切开、反向、引导曲线重新参数化都不受影响
        hints: std.ArrayList(Hint) = .empty,

        pub const Hint = struct { p: Vec3, uv0: Vec2, uv1: Vec2 };

        pub fn init(surface0: S0, surface1: S1, leader: C) Self {
            return .{ .surface0 = surface0, .surface1 = surface1, .leader = leader };
        }
        pub fn deinit(c: *Self, gpa: Allocator) void {
            deinitEntity(&c.surface0, gpa);
            deinitEntity(&c.surface1, gpa);
            deinitEntity(&c.leader, gpa);
            c.hints.deinit(gpa);
        }
        pub fn clone(c: *const Self, gpa: Allocator) Allocator.Error!Self {
            var s0 = try cloneEntity(&c.surface0, gpa);
            errdefer deinitEntity(&s0, gpa);
            var s1 = try cloneEntity(&c.surface1, gpa);
            errdefer deinitEntity(&s1, gpa);
            var hints = try c.hints.clone(gpa);
            errdefer hints.deinit(gpa);
            return .{ .surface0 = s0, .surface1 = s1, .leader = try cloneEntity(&c.leader, gpa), .hints = hints };
        }

        /// 离 p 最近的初值
        fn nearestHint(c: *const Self, p: Vec3) ?Hint {
            var best: ?Hint = null;
            var best_d = std.math.inf(f64);
            for (c.hints.items) |h| {
                const d = base.dist2(h.p, p);
                if (d < best_d) {
                    best_d = d;
                    best = h;
                }
            }
            return best;
        }

        /// 仿射变换之后：初值表里的点跟着变（uv 不变）
        pub fn transformHints(c: *Self, m: math.Mat3x4d) void {
            for (c.hints.items) |*h| h.p = m.mulPoint(h.p);
        }

        /// t 处的「三元组」：空间点、在曲面0 上的 uv、在曲面1 上的 uv
        pub fn searchTriple(c: *const Self, t: f64, trials: usize) ?struct { Vec3, Vec2, Vec2 } {
            const p = c.leader.subs(t);
            // 法向归一化：引导曲线的导数随参数化和尺寸变（缩小 100 倍时只有千分之一），不归一化时
            // 「点在法平面上」这个方程的量级跟着变，牛顿的雅可比病态
            const d = c.leader.der(t);
            const len = @sqrt(dot(d, d));
            const n = if (len > 0) mulS(d, 1 / len) else d;
            const near = c.nearestHint(p);
            if (near) |h| {
                if (doubleProjection(&c.surface0, h.uv0, &c.surface1, h.uv1, p, n, trials)) |r| return r;
            }
            if (doubleProjection(&c.surface0, null, &c.surface1, null, p, n, trials)) |r| return r;
            // 法平面和交线不相交（引导曲线在这里切向不对）：退回取交线上离引导点最近的点
            return c.searchNearestPoint(p, if (near) |h| h.uv0 else null, if (near) |h| h.uv1 else null, trials);
        }

        /// 离 point 最近的交线上的点（四元牛顿法：两曲面上的点重合、且和 point 的连线垂直于交线切向）
        pub fn searchNearestPoint(c: *const Self, point: Vec3, hint0: ?[2]f64, hint1: ?[2]f64, trials: usize) ?struct { Vec3, Vec2, Vec2 } {
            const Ctx = struct {
                s0: *const S0,
                s1: *const S1,
                p: Vec3,
                pub fn eval(x: @This(), v: Vec4) base.NewtonStep(Vec4) {
                    const d0 = base.surfaceDers(x.s0, 2, v[0], v[1]);
                    const d1 = base.surfaceDers(x.s1, 2, v[2], v[3]);
                    const p0 = d0.array[0][0];
                    const p1 = d1.array[0][0];
                    const ux = d0.array[1][0];
                    const vx = d0.array[0][1];
                    const uy = d1.array[1][0];
                    const vy = d1.array[0][1];
                    const diff = mulS(p0 + p1, 0.5) - x.p;
                    const n0 = math.cross(ux, vx);
                    const n1 = math.cross(uy, vy);
                    const n = math.cross(n0, n1);
                    const nx = math.cross(math.cross(d0.array[2][0], vx) + math.cross(ux, d0.array[1][1]), n1);
                    const ny = math.cross(math.cross(d0.array[1][1], vx) + math.cross(ux, d0.array[0][2]), n1);
                    const nz = math.cross(n0, math.cross(d1.array[2][0], vy) + math.cross(uy, d1.array[1][1]));
                    const nw = math.cross(n0, math.cross(d1.array[1][1], vy) + math.cross(uy, d1.array[0][2]));
                    const pd = p0 - p1;
                    return .{ .value = .{ pd[0], pd[1], pd[2], dot(n, diff) }, .jacobian = .{
                        ext(ux, dot(nx, diff) + dot(n, ux) / 2),
                        ext(vx, dot(ny, diff) + dot(n, vx) / 2),
                        ext(-uy, dot(nz, diff) + dot(n, uy) / 2),
                        ext(-vy, dot(nw, diff) + dot(n, vy) / 2),
                    } };
                }
            };
            const near = c.nearestHint(point);
            const a = hint0 orelse if (near) |h| h.uv0 else (algo.surfaceSearchNearestParameter(&c.surface0, point, .none, trials) orelse return null);
            const b = hint1 orelse if (near) |h| h.uv1 else (algo.surfaceSearchNearestParameter(&c.surface1, point, .none, trials) orelse return null);
            const x = base.newton(Vec4, Ctx{ .s0 = &c.surface0, .s1 = &c.surface1, .p = point }, .{ a[0], a[1], b[0], b[1] }, trials) catch return null;
            const pt = mulS(c.surface0.subs(x[0], x[1]) + c.surface1.subs(x[2], x[3]), 0.5);
            return .{ pt, .{ x[0], x[1] }, .{ x[2], x[3] } };
        }

        pub fn subs(c: *const Self, t: f64) Vec3 {
            return (c.searchTriple(t, 100) orelse return mulS(@as(Vec3, @splat(1)), std.math.nan(f64)))[0];
        }

        /// 切向 = 两法线的叉积 × k，k 由「点始终在引导曲线的法平面上」对 t 求导得到
        pub fn der(c: *const Self, t: f64) Vec3 {
            const ld = base.ders(&c.leader, 2, t);
            const tr = c.searchTriple(t, 100) orelse return @splat(std.math.nan(f64));
            const n = math.cross(base.normal(&c.surface0, tr[1][0], tr[1][1]), base.normal(&c.surface1, tr[2][0], tr[2][1]));
            const k = (dot(ld.array[1], ld.array[1]) - dot(tr[0] - ld.array[0], ld.array[2])) / dot(n, ld.array[1]);
            return mulS(n, k);
        }

        pub fn der2(c: *const Self, t: f64) Vec3 {
            return c.derN(2, t);
        }

        pub fn derN(c: *const Self, n: usize, t: f64) Vec3 {
            return switch (n) {
                0 => c.subs(t),
                1 => c.der(t),
                else => c.ders(n, t).array[n],
            };
        }

        /// 高阶导数：逐阶解「点在两曲面上（法向分量为 0）+ 在引导曲线法平面上」的 n 阶导数方程，同时得到两组 uv 的导数
        pub fn ders(c: *const Self, n: usize, t: f64) base.Ders(Vec3) {
            var cd: base.Ders(Vec3) = .init(n);
            const tr = c.searchTriple(t, 100) orelse {
                for (&cd.array) |*v| v.* = @splat(std.math.nan(f64));
                return cd;
            };
            var uv0: base.Ders(Vec2) = .init(n);
            var uv1: base.Ders(Vec2) = .init(n);
            uv0.array[0] = tr[1];
            uv1.array[0] = tr[2];
            cd.array[0] = tr[0];
            const s0d = base.surfaceDers(&c.surface0, n, tr[1][0], tr[1][1]);
            const s1d = base.surfaceDers(&c.surface1, n, tr[2][0], tr[2][1]);
            const n0 = base.normal(&c.surface0, tr[1][0], tr[1][1]);
            const n1 = base.normal(&c.surface1, tr[2][0], tr[2][1]);
            const ld = base.ders(&c.leader, n + 1, t);
            for (1..n + 1) |i| {
                // 不含未知的 i 阶项：复合导数里 uv 的 i 阶导数还是 0
                uv0.max_order = i;
                uv1.max_order = i;
                cd.max_order = i;
                const sum0 = partialComposite(s0d, uv0, i);
                const sum1 = partialComposite(s1d, uv1, i);
                // 引导方程 l'·(l - c) = 0 的 i 阶导数：含 c^(i) 的只有 -l'·c^(i)，把 c^(i) 当 0 算出的和就是 l'·c^(i)
                var sub: base.Ders(Vec3) = .init(i);
                for (0..i) |j| sub.array[j] = ld.array[j] - cd.array[j];
                sub.array[i] = ld.array[i];
                var lder: base.Ders(Vec3) = .init(i);
                for (0..i + 1) |j| lder.array[j] = ld.array[j + 1];
                const suml = lder.combinatorialDer(sub, dot3, i);
                // 三个方程：n0·c^(i) = n0·sum0、n1·c^(i) = n1·sum1、l'·c^(i) = suml（矩阵按列给）
                const m: [3]Vec3 = .{ .{ n0[0], n1[0], ld.array[1][0] }, .{ n0[1], n1[1], ld.array[1][1] }, .{ n0[2], n1[2], ld.array[1][2] } };
                cd.array[i] = base.solveLinear(Vec3, m, .{ dot(n0, sum0), dot(n1, sum1), suml }) orelse @splat(std.math.nan(f64));
                uv0.array[i] = uvDer(s0d.array[1][0], s0d.array[0][1], sum0, n0, cd.array[i]);
                uv1.array[i] = uvDer(s1d.array[1][0], s1d.array[0][1], sum1, n1, cd.array[i]);
            }
            cd.max_order = n;
            return cd;
        }

        fn dot3(a: Vec3, b: Vec3) f64 {
            return dot(a, b);
        }

        /// S(uv(t)) 的 i 阶导数里不含 uv^(i) 的部分（uv 的 i 阶项当 0）
        fn partialComposite(sd: base.SurfaceDers(Vec3), uv: base.Ders(Vec2), i: usize) Vec3 {
            var u = uv;
            u.array[i] = .{ 0, 0 };
            var s = sd;
            s.max_order = i;
            return base.compositeDers(Vec3, s, u).array[i];
        }

        /// 由 c^(i) = Sᵤ u^(i) + Sᵥ v^(i) + sum 解出 uv 的 i 阶导数
        fn uvDer(ud: Vec3, vd: Vec3, sum: Vec3, n: Vec3, cdi: Vec3) Vec2 {
            const x = base.solveLinear(Vec3, .{ ud, vd, n }, cdi - sum) orelse return @splat(std.math.nan(f64));
            return .{ x[0], x[1] };
        }

        pub fn range(c: *const Self) base.Range {
            return base.range(&c.leader);
        }

        pub fn invert(c: *Self) void {
            c.leader.invert();
        }

        pub fn cut(c: *Self, gpa: Allocator, t: f64) !Self {
            var later = try cutEntity(&c.leader, gpa, t);
            errdefer deinitEntity(&later, gpa);
            var s0 = try cloneEntity(&c.surface0, gpa);
            errdefer deinitEntity(&s0, gpa);
            var hints = try c.hints.clone(gpa);
            errdefer hints.deinit(gpa);
            return .{ .surface0 = s0, .surface1 = try cloneEntity(&c.surface1, gpa), .leader = later, .hints = hints };
        }

        pub fn searchParameter(c: *const Self, point: Vec3, hint: algo.Hint1, trials: usize) ?f64 {
            const t = algo.curveSearchNearestParameter(&c.leader, point, hint, trials) orelse return null;
            return if (base.near(c.subs(t), point)) t else null;
        }

        pub fn searchNearestParameter(c: *const Self, point: Vec3, hint: algo.Hint1, trials: usize) ?f64 {
            const near_pt = c.searchNearestPoint(point, null, null, trials) orelse return null;
            return algo.curveSearchNearestParameter(&c.leader, near_pt[0], hint, trials);
        }
    };
}

// ─── 测试 ───

const testing = std.testing;
const BSplineCurve = @import("bspline_curve.zig").BSplineCurve;
const BSplineSurface = @import("bspline_surface.zig").BSplineSurface;
const specified = @import("specified.zig");

test "曲面上的曲线：参数曲线复合曲面（值、一二阶导、高阶导、搜参数）" {
    const gpa = testing.allocator;
    const c = try BSplineCurve(Vec2).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } });
    const s = try BSplineSurface(Vec3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ 0, 0, 1, 1 }, &.{
        &.{ .{ 0, 0, 0 }, .{ 0, 1, 0 } }, &.{ .{ 0, 0, 1 }, .{ 0, 1, 1 } }, &.{ .{ 1, 0, 1 }, .{ 1, 1, 1 } },
    });
    var p = PCurve(BSplineCurve(Vec2), BSplineSurface(Vec3)).init(c, s);
    defer p.deinit(gpa);
    try testing.expectEqual(base.Range{ 0, 1 }, p.range());
    for (0..101) |i| {
        const t = @as(f64, @floatFromInt(i)) / 100;
        try testing.expect(base.near(p.subs(t), Vec3{ (1 - t * t) * (1 - t * t), (1 - t) * (1 - t), 1 - t * t * t * t }));
        try testing.expect(base.near(p.der(t), Vec3{ 4 * t * (t * t - 1), 2 * (t - 1), -4 * t * t * t }));
        try testing.expect(base.near(p.der2(t), Vec3{ 4 * (3 * t * t - 1), 2, -12 * t * t }));
        try testing.expect(base.near(p.derN(3, t), Vec3{ 24 * t, 0, -24 * t }));
        try testing.expect(base.near(p.derN(4, t), Vec3{ 24, 0, -24 }));
    }
    const t = 0.675;
    const pt = p.subs(t);
    try testing.expect(base.near(p.searchParameter(pt, .none, 100).?, t));
    const off = pt + Vec3{ 0.01, 0.06, -0.03 };
    try testing.expectEqual(null, p.searchParameter(off, .none, 100));
    const tn = p.searchNearestParameter(off, .none, 100).?;
    try testing.expect(base.soSmall(dot(p.der(tn), p.subs(tn) - off)));
}

test "曲面上的曲线：两个球的交线是单位圆（半圆长度 = π、导数和差分一致）" {
    const gpa = testing.allocator;
    const s0 = specified.Sphere{ .center = .{ 0, 0, 1 }, .radius = @sqrt(2.0) };
    const s1 = specified.Sphere{ .center = .{ 0, 0, -1 }, .radius = @sqrt(2.0) };
    // 用抛物线近似上半圆当引导曲线
    const lead = try BSplineCurve(Vec3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 1, 0, 0 }, .{ 0, 2, 0 }, .{ -1, 0, 0 } });
    var ic = IntersectionCurve(BSplineCurve(Vec3), specified.Sphere, specified.Sphere).init(s0, s1, lead);
    defer ic.deinit(gpa);
    for (0..101) |i| {
        const p = ic.subs(@as(f64, @floatFromInt(i)) / 100);
        try testing.expect(base.near(dot(p, p), 1.0));
    }
    // Simpson 公式算长度
    var sum: f64 = 0;
    for (0..101) |i| {
        const w: f64 = if (i == 0 or i == 100) 1 else 2;
        sum += math.length(ic.der(@as(f64, @floatFromInt(i)) / 100)) * w;
    }
    try testing.expect(@abs(sum / 100 / 2 - std.math.pi) < 1e-4 * std.math.pi);
    const h = 1e-5;
    for ([_]f64{ 0.2, 0.5, 0.8 }) |t| {
        const fd = base.divS(ic.subs(t + h) - ic.subs(t - h), 2 * h);
        try testing.expect(base.nearTol(ic.der(t), fd, 1e-5));
        const d = ic.ders(2, t);
        try testing.expect(base.near(d.array[1], ic.der(t)));
        const fd2 = base.divS(ic.der(t + h) - ic.der(t - h), 2 * h);
        try testing.expect(base.nearTol(d.array[2], fd2, 1e-4));
    }
    // 搜参数、最近点
    const p = ic.subs(0.3);
    try testing.expect(base.near(ic.subs(ic.searchParameter(p, .none, 100).?), p));
    const np = ic.searchNearestPoint(mulS(p, 1.3), null, null, 100).?;
    try testing.expect(base.near(np[0], p));
}

test "曲面上的曲线：两平面的双投影点在交线上、间距和引导点一致（伪随机）" {
    var prng = std.Random.DefaultPrng.init(42);
    const r = prng.random();
    for (0..20) |_| {
        const pl = struct {
            fn make(rr: std.Random) specified.Plane {
                const c = Vec3{ rr.float(f64) * 2 - 1, rr.float(f64) * 2 - 1, rr.float(f64) * 2 - 1 };
                const n = base.takeOneUnit(Vec2{ rr.float(f64), rr.float(f64) });
                const e: Vec3 = if (@abs(n[0]) < 0.5) .{ 1, 0, 0 } else .{ 0, 1, 0 };
                const x = math.normalize(math.cross(n, e));
                return specified.Plane.init(c, c + x, c + math.cross(n, x));
            }
        }.make;
        const p0 = pl(r);
        const p1 = pl(r);
        const n = math.cross(p0.unitNormal(), p1.unitNormal());
        if (math.length(n) < 0.1) continue;
        const nn = math.normalize(n);
        var o: ?Vec3 = null;
        for (0..10) |i| {
            const t: f64 = @floatFromInt(i);
            const res = doubleProjection(&p0, null, &p1, null, mulS(nn, t), nn, 100).?;
            try testing.expect(base.near(res[0], p0.subs(res[1][0], res[1][1])));
            try testing.expect(base.near(res[0], p1.subs(res[2][0], res[2][1])));
            if (o) |q| try testing.expect(base.near(base.dist2(res[0], q), t * t)) else o = res[0];
        }
    }
}
