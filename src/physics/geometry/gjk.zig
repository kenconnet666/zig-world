//! GJK：凸体对凸体的相交测试、最近点、射线和形状扫掠。凸体是有 `support(dir)` 的值（见 convex_support.zig）。
//! 基于 Gino van den Bergen《A Fast and Robust GJK Implementation for Collision Detection of Convex Objects》和
//!《Ray Casting against General Convex Objects with Application to Continuous Collision Detection》。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/GJKClosestPoint.h（MIT）。
const std = @import("std");
const math = @import("core").math;
const cp = @import("closest_point.zig");
const cs = @import("convex_support.zig");
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;

const flt_eps = std.math.floatEps(f32);
const big = std.math.floatMax(f32);
const zero: Vec3 = @splat(0);

pub const Gjk = struct {
    /// A - B 上的支撑点
    y: [4]Vec3 = undefined,
    /// A 上的支撑点
    p: [4]Vec3 = undefined,
    /// B 上的支撑点
    q: [4]Vec3 = undefined,
    n: usize = 0,

    /// 单纯形上离原点最近的点；比 prev_len_sq 更近才算成功（NaN 时比较为假，也算失败）。
    /// `last_in_feature`：最后加入的点一定属于最近特征，可以少算。
    fn closest(g: *const Gjk, comptime last_in_feature: bool, prev_len_sq: f32) ?struct { v: Vec3, len_sq: f32, set: u32 } {
        const r: cp.Closest = switch (g.n) {
            1 => .{ .point = g.y[0], .set = 0b0001 },
            2 => cp.onLine(g.y[0], g.y[1]),
            3 => cp.onTriangle(g.y[0], g.y[1], g.y[2], last_in_feature),
            4 => cp.onTetrahedron(g.y[0], g.y[1], g.y[2], g.y[3], last_in_feature),
            else => unreachable,
        };
        const len_sq = math.lengthSq(r.point);
        if (len_sq < prev_len_sq) return .{ .v = r.point, .len_sq = len_sq, .set = r.set };
        return null;
    }

    fn maxYLengthSq(g: *const Gjk) f32 {
        var m = math.lengthSq(g.y[0]);
        for (g.y[1..g.n]) |y| m = @max(m, math.lengthSq(y));
        return m;
    }

    /// 只留下 set 里的点（y、p、q 哪几列要动由调用方指定）。
    fn keep(g: *Gjk, set: u32, comptime y: bool, comptime p: bool, comptime q: bool) void {
        var k: usize = 0;
        for (0..g.n) |i| if (set & (@as(u32, 1) << @intCast(i)) != 0) {
            if (y) g.y[k] = g.y[i];
            if (p) g.p[k] = g.p[i];
            if (q) g.q[k] = g.q[i];
            k += 1;
        };
        g.n = k;
    }

    /// A、B 上的最近点（由当前单纯形的重心坐标合成；四面体时无意义）。
    fn pointsAB(g: *const Gjk) struct { a: Vec3, b: Vec3 } {
        switch (g.n) {
            1 => return .{ .a = g.p[0], .b = g.q[0] },
            2 => {
                const c = cp.lineCoords(g.y[0], g.y[1]);
                return .{ .a = math.scale(g.p[0], c.u) + math.scale(g.p[1], c.v), .b = math.scale(g.q[0], c.u) + math.scale(g.q[1], c.v) };
            },
            3 => {
                const c = cp.triangleCoords(g.y[0], g.y[1], g.y[2]);
                return .{
                    .a = math.scale(g.p[0], c.u) + math.scale(g.p[1], c.v) + math.scale(g.p[2], c.w),
                    .b = math.scale(g.q[0], c.u) + math.scale(g.q[1], c.v) + math.scale(g.q[2], c.w),
                };
            },
            else => return .{ .a = zero, .b = zero },
        }
    }

    /// A 和 B 相交吗。`v` 是初始的分离轴（不知道就给零向量）；相交时变成零向量，
    /// 不相交时是从 A 指向 B 的分离轴（长度无意义）。`tolerance`：距离小于它就算相交。
    pub fn intersects(g: *Gjk, a: anytype, b: anytype, tolerance: f32, v: *Vec3) bool {
        const tol_sq = tolerance * tolerance;
        g.n = 0;
        var prev_len_sq = big;
        while (true) {
            const p = a.support(v.*);
            const q = b.support(-v.*);
            const w = p - q;
            // 支撑点和 v 反向：找到了分离轴
            if (math.dot(v.*, w) < 0) return false;
            g.y[g.n] = w;
            g.n += 1;
            const c = g.closest(true, prev_len_sq) orelse return false;
            v.* = c.v;
            // 4 个点：原点在四面体里
            if (c.set == 0xf or c.len_sq <= tol_sq or c.len_sq <= flt_eps * g.maxYLengthSq()) {
                v.* = zero;
                return true;
            }
            // 下一个分离轴是 -v（先取反再判断收敛：收敛时返回的分离轴就是 -v）
            v.* = -v.*;
            std.debug.assert(prev_len_sq >= c.len_sq);
            if (prev_len_sq - c.len_sq <= flt_eps * prev_len_sq) return false;
            prev_len_sq = c.len_sq;
            g.keep(c.set, true, false, false);
        }
    }

    pub const ClosestPoints = struct {
        /// 距离平方；0 表示相交（点无效），FLT_MAX 表示比 max_dist_sq 远（点无效）
        dist_sq: f32,
        a: Vec3,
        b: Vec3,
    };

    /// A、B 之间的最近点。`v` 是初始分离轴（不知道就给任意非零向量），返回时：相交为零；
    /// 0 < 距离 < FLT_MAX 时是从 A 指向 B 的分离轴、长度平方就是距离平方；FLT_MAX 时长度无意义。
    pub fn closestPoints(g: *Gjk, a: anytype, b: anytype, tolerance: f32, max_dist_sq: f32, v: *Vec3) ClosestPoints {
        const tol_sq = tolerance * tolerance;
        g.n = 0;
        var len_sq = math.lengthSq(v.*);
        var prev_len_sq = big;
        while (true) {
            const p = a.support(v.*);
            const q = b.support(-v.*);
            const w = p - q;
            const d = math.dot(v.*, w);
            // 分开得比 max_dist_sq 还远：提前结束
            if (d < 0 and d * d > len_sq * max_dist_sq) return .{ .dist_sq = big, .a = undefined, .b = undefined };
            g.y[g.n] = w;
            g.p[g.n] = p;
            g.q[g.n] = q;
            g.n += 1;
            const c = g.closest(true, prev_len_sq) orelse {
                g.n -= 1; // 撤掉刚加的点
                break;
            };
            v.* = c.v;
            len_sq = c.len_sq;
            if (c.set == 0xf) {
                v.* = zero;
                len_sq = 0;
                break;
            }
            g.keep(c.set, true, true, true);
            if (len_sq <= tol_sq or len_sq <= flt_eps * g.maxYLengthSq()) {
                v.* = zero;
                len_sq = 0;
                break;
            }
            v.* = -v.*;
            std.debug.assert(prev_len_sq >= len_sq);
            if (prev_len_sq - len_sq <= flt_eps * prev_len_sq) break; // 收敛：v 是分离轴
            prev_len_sq = len_sq;
        }
        const pts = g.pointsAB();
        return .{ .dist_sq = len_sq, .a = pts.a, .b = pts.b };
    }

    /// `closestPoints` 结束时的单纯形（距离为 0 时原点在它里面），EPA 从这里接着算。
    pub fn simplex(g: *const Gjk) struct { y: []const Vec3, p: []const Vec3, q: []const Vec3 } {
        return .{ .y = g.y[0..g.n], .p = g.p[0..g.n], .q = g.q[0..g.n] };
    }

    /// 射线 origin + λ·dir（λ ∈ [0, lambda)）和凸体 A 相交吗；命中时 lambda 更新成命中的 λ。
    pub fn castRay(g: *Gjk, origin: Vec3, dir: Vec3, tolerance: f32, a: anytype, lambda: *f32) bool {
        const tol_sq = tolerance * tolerance;
        g.n = 0;
        var l: f32 = 0;
        var x = origin;
        var v = x - a.support(zero);
        var len_sq = big;
        var allow_restart = false;
        while (true) {
            const p = a.support(v);
            const w = x - p;
            const v_dot_w = math.dot(v, w);
            if (v_dot_w > 0) {
                // 射线和法线同向：已经越过 A，没有碰撞（用 -1e-18 而不是 0，免得下面的除法溢出成无穷）
                const v_dot_r = math.dot(v, dir);
                if (v_dot_r >= -1.0e-18) return false;
                const old = l;
                l -= v_dot_w / v_dot_r;
                if (old == l) break; // λ 不再变：收敛不了了，当作命中
                if (l >= lambda.*) return false;
                x = origin + math.scale(dir, l);
                len_sq = big; // x 动了，不能拿旧的长度当提前结束的上限
                // x 动了之后允许重建一次单纯形：它是按旧的 x 建的，继续加点会积累舍入误差
                allow_restart = true;
            }
            g.p[g.n] = p;
            g.n += 1;
            for (0..g.n) |i| g.y[i] = x - g.p[i];
            const c = g.closest(false, len_sq) orelse {
                if (!allow_restart) break; // 已经重建过还不行：足够近了，当作命中
                allow_restart = false;
                g.p[0] = p;
                g.n = 1;
                v = x - p;
                len_sq = big;
                continue;
            };
            v = c.v;
            len_sq = c.len_sq;
            if (c.set == 0xf) break; // 在四面体里：命中
            g.keep(c.set, false, true, false); // y 随 x 变，每轮重算，不用保留
            if (len_sq <= tol_sq) break;
        }
        lambda.* = l;
        return true;
    }

    /// 凸体 A 从 start 位姿沿 dir 扫过去（λ ∈ [0, lambda)）和 B 相交吗。
    pub fn castShape(g: *Gjk, start: Mat4, dir: Vec3, tolerance: f32, a: anytype, b: anytype, lambda: *f32) bool {
        // 取参数本身的地址（在这个函数里有效）；不能包一层辅助函数取，那取到的是辅助函数参数的地址，返回就悬空
        const pa = if (@typeInfo(@TypeOf(a)) == .pointer) a else &a;
        const pb = if (@typeInfo(@TypeOf(b)) == .pointer) b else &b;
        const ta = cs.transformed(start, pa);
        // A 在动，所以是 B - A：B 的背面加上 A 的前面
        return g.castRay(zero, dir, tolerance, cs.minkowskiDifference(pb, &ta), lambda);
    }

    pub const ShapeCastHit = struct {
        /// A 上的接触点（分离轴接近零时不一定是最深的点）
        point_a: Vec3,
        point_b: Vec3,
        /// 从 A 指向 B 的分离轴；长度是不含凸半径时的分离（接近零时方向可能不准）
        separating_axis: Vec3,
    };

    /// 带凸半径的扫掠：A、B 各自在外面包一层半径，返回接触点和分离轴。命中时 lambda 更新。
    pub fn castShapeWithRadius(g: *Gjk, start: Mat4, dir: Vec3, tolerance: f32, a: anytype, b: anytype, radius_a: f32, radius_b: f32, lambda: *f32) ?ShapeCastHit {
        var tol_sq = tolerance * tolerance;
        // A、B（不含凸半径）靠到多近算碰撞
        const sum_radius = radius_a + radius_b;
        const pa = if (@typeInfo(@TypeOf(a)) == .pointer) a else &a;
        const ta = cs.transformed(start, pa);
        g.n = 0;
        var l: f32 = 0;
        var x = zero; // A 已经变换过，从零开始扫
        var v = -b.support(zero) + ta.support(zero); // 见 castRay：v = x - (B - A).support(0)
        var len_sq = big;
        var allow_restart = false;
        var prev_v = zero; // 上一轮的分离轴（第一个 v 不一定是分离轴，所以从零开始）
        while (true) {
            // B - A 的支撑点，把 A、B 上的点分开记，最后才能算接触点
            const p = ta.support(-v);
            const q = b.support(v);
            const w = x - (q - p);
            // p、q 没含凸半径（为了最后算出好的分离轴），前进时要把它算上：v·w 减去 (rA + rB)·|v|
            const v_dot_w = math.dot(v, w) - sum_radius * math.length(v);
            if (v_dot_w > 0) {
                const v_dot_r = math.dot(v, dir);
                if (v_dot_r >= -1.0e-18) return null;
                const old = l;
                l -= v_dot_w / v_dot_r;
                if (old == l) break;
                if (l >= lambda.*) return null;
                x = math.scale(dir, l);
                len_sq = big;
                // 动了之后知道 λ = 0 时不相交，容差放宽到两个凸半径之和：靠到这么近就停
                tol_sq = (tolerance + sum_radius) * (tolerance + sum_radius);
                allow_restart = true;
            }
            g.p[g.n] = p;
            g.q[g.n] = q;
            g.n += 1;
            for (0..g.n) |i| g.y[i] = x - (g.q[i] - g.p[i]);
            const c = g.closest(false, len_sq) orelse {
                if (!allow_restart) {
                    g.n -= 1; // 最后这个点没让单纯形更近，去掉，接触点用上一个有效的单纯形算
                    break;
                }
                allow_restart = false;
                g.p[0] = p;
                g.q[0] = q;
                g.n = 1;
                v = x - q;
                len_sq = big;
                continue;
            };
            v = c.v;
            len_sq = c.len_sq;
            if (c.set == 0xf) break;
            g.keep(c.set, false, true, true);
            if (len_sq <= tol_sq) break;
            prev_v = v;
        }
        for (0..g.n) |i| g.y[i] = x - (g.q[i] - g.p[i]);
        // 用凸半径修正接触点
        const nv = math.normalizeOr(v, zero);
        const ra = math.scale(nv, radius_a);
        const rb = math.scale(nv, radius_b);
        // λ > 0 时 A、B 重合，只算 B（项少、更准）
        var hit: ShapeCastHit = undefined;
        switch (g.n) {
            1 => {
                hit.point_b = g.q[0] + rb;
                hit.point_a = if (l > 0) hit.point_b else g.p[0] - ra;
            },
            2 => {
                const co = cp.lineCoords(g.y[0], g.y[1]);
                hit.point_b = math.scale(g.q[0], co.u) + math.scale(g.q[1], co.v) + rb;
                hit.point_a = if (l > 0) hit.point_b else math.scale(g.p[0], co.u) + math.scale(g.p[1], co.v) - ra;
            },
            else => { // 3 或 4：满单纯形算不出接触点，用前三个点（上一轮的最近特征）
                const co = cp.triangleCoords(g.y[0], g.y[1], g.y[2]);
                hit.point_b = math.scale(g.q[0], co.u) + math.scale(g.q[1], co.v) + math.scale(g.q[2], co.w) + rb;
                hit.point_a = if (l > 0) hit.point_b else math.scale(g.p[0], co.u) + math.scale(g.p[1], co.v) + math.scale(g.p[2], co.w) - ra;
            },
        }
        // 有凸半径时 v 就是分离轴，否则 v 很小，用上一轮的 v 近似
        hit.separating_axis = if (sum_radius > 0) -v else -prev_v;
        lambda.* = l;
        return hit;
    }
};

// ─── 测试（移植自 UnitTests/Geometry/GJKTests.cpp；胶囊、圆柱的形状测试在 P2 形状里） ───

const testing = std.testing;
const ray = @import("ray.zig");
const expectClose = @import("../testutil.zig").expectClose;

const Sphere = struct {
    center: Vec3,
    radius: f32,

    pub fn support(s: Sphere, dir: Vec3) Vec3 {
        return (cs.SphereSupport{ .center = s.center, .radius = s.radius }).support(dir);
    }
    fn overlaps(s: Sphere, o: Sphere) bool {
        return math.lengthSq(s.center - o.center) <= (s.radius + o.radius) * (s.radius + o.radius);
    }
    fn overlapsBox(s: Sphere, b: math.Aabb) bool {
        return b.sqDistanceTo(s.center) <= s.radius * s.radius;
    }
};

test "GJK：球对球的相交和最近点" {
    var gjk: Gjk = .{};
    const s1: Sphere = .{ .center = zero, .radius = 1 };
    const c2: Vec3 = .{ 10, 10, 10 };
    const s2: Sphere = .{ .center = c2, .radius = 1 };
    const l = 2.0 / @sqrt(3.0);
    const s3: Sphere = .{ .center = .{ l, l, l }, .radius = 1 }; // 和 s1 刚好相切

    var v = zero;
    try testing.expect(!gjk.intersects(s1, s2, 1.0e-4, &v));
    v = zero;
    try testing.expect(gjk.intersects(s1, s3, 1.0e-4, &v));

    v = zero;
    const r12 = gjk.closestPoints(s1, s2, 1.0e-4, 1.0e10, &v);
    try testing.expectApproxEqAbs(math.length(c2) - 2, @sqrt(r12.dist_sq), 1.0e-4);
    try expectClose(math.normalize(c2), r12.a, 1.0e-4);
    try expectClose(c2 - math.normalize(c2), r12.b, 1.0e-4);

    v = zero;
    const r13 = gjk.closestPoints(s1, s3, 1.0e-4, 1.0e10, &v);
    try testing.expectApproxEqAbs(0, @sqrt(r13.dist_sq), 1.0e-4);
}

fn randomIn(r: std.Random, lo: f32, hi: f32) f32 {
    return lo + r.float(f32) * (hi - lo);
}

fn randomSphere(r: std.Random) Sphere {
    return .{ .center = .{ randomIn(r, -2, 2), randomIn(r, -2, 2), randomIn(r, -2, 2) }, .radius = randomIn(r, 0.5, 2) };
}

test "GJK：随机的球对球、球对盒子和解析解一致" {
    var prng: std.Random.DefaultPrng = .init(12345);
    const r = prng.random();
    var gjk: Gjk = .{};
    const tol = 1.0e-4;
    var hits_ss: u32 = 0;
    var hits_sb: u32 = 0;
    const count = 10000;
    for (0..count) |_| {
        const a = randomSphere(r);
        const b = randomSphere(r);
        var v = zero;
        const hit = gjk.intersects(a, b, tol, &v);
        // 和解析解比，放宽一点容差容纳浮点误差
        try testing.expect(a.overlaps(b) == hit or (Sphere{ .center = a.center, .radius = a.radius + 2 * tol }).overlaps(b) == hit);
        if (hit) hits_ss += 1;

        const s = randomSphere(r);
        const box: cs.BoxSupport = .{ .box = .fromTwoPoints(.{ randomIn(r, -2, 2), randomIn(r, -2, 2), randomIn(r, -2, 2) }, .{ randomIn(r, -2, 2), randomIn(r, -2, 2), randomIn(r, -2, 2) }) };
        v = zero;
        const hit_b = gjk.intersects(s, box, tol, &v);
        try testing.expect(s.overlapsBox(box.box) == hit_b or (Sphere{ .center = s.center, .radius = s.radius + 2 * tol }).overlapsBox(box.box) == hit_b);
        if (hit_b) hits_sb += 1;
    }
    // 命中率在 30%～70%，测试才有代表性
    for ([_]u32{ hits_ss, hits_sb }) |h| {
        const rate = 100.0 * @as(f32, @floatFromInt(h)) / count;
        try testing.expect(rate > 30 and rate < 70);
    }
}

/// 随机射线：GJK 的射线结果和解析解的 λ 差在 0.01 以内（解析解算的是无限长射线，λ > 1 当作没命中）。
fn checkRays(object: anytype, reference: anytype) !void {
    var prng: std.Random.DefaultPrng = .init(12345);
    const r = prng.random();
    for (0..1000) |_| {
        const from: Vec3 = .{ randomIn(r, -2, 2), randomIn(r, -2, 2), randomIn(r, -2, 2) };
        const to: Vec3 = .{ randomIn(r, -2, 2), randomIn(r, -2, 2), randomIn(r, -2, 2) };
        const dir = to - from;
        var f1: f32 = 1 + flt_eps;
        var gjk: Gjk = .{};
        if (!gjk.castRay(from, dir, 1.0e-4, object, &f1)) f1 = big;
        var f2 = reference.cast(from, dir);
        if (f2 > 1) f2 = big;
        var ok = if (f1 == big or f2 == big) f1 == f2 else @abs(f1 - f2) <= 0.01;
        if (!ok and f1 != big and f2 == big) {
            // 擦边：GJK 有 1e-4 的容差算命中，精确解算没命中。命中点要贴着形状（1e-3 以内）
            var v: Vec3 = .{ 1, 0, 0 };
            const at: cs.PointSupport = .{ .point = from + math.scale(dir, f1) };
            ok = gjk.closestPoints(at, object, 1.0e-5, big, &v).dist_sq <= 1.0e-6;
        }
        if (!ok) {
            std.debug.print("{s}: from {any} dir {any}: gjk {d} reference {d}\n", .{ @typeName(@TypeOf(object)), from, dir, f1, f2 });
            return error.TestUnexpectedResult;
        }
    }
}

test "GJK：射线对球、盒子、三角形和解析解一致" {
    const sphere: Sphere = .{ .center = .{ 0.1, 0.2, 0.3 }, .radius = 1.1 };
    try checkRays(sphere, struct {
        s: Sphere,
        fn cast(self: @This(), o: Vec3, d: Vec3) f32 {
            return ray.raySphere(o, d, self.s.center, self.s.radius);
        }
    }{ .s = sphere });

    const box: cs.BoxSupport = .{ .box = .{ .min = .{ -0.9, -1.0, -1.1 }, .max = .{ 0.8, 0.9, 1.0 } } };
    try checkRays(box, struct {
        b: math.Aabb,
        fn cast(self: @This(), o: Vec3, d: Vec3) f32 {
            return @max(ray.rayAabb(o, .init(d), self.b.min, self.b.max), 0);
        }
    }{ .b = box.box });

    const tri: cs.TriangleSupport = .{ .v1 = .{ 0.1, 0.9, 0.3 }, .v2 = .{ -0.9, -0.5, 0.2 }, .v3 = .{ 0.7, -0.3, -0.1 } };
    try checkRays(tri, struct {
        t: cs.TriangleSupport,
        fn cast(self: @This(), o: Vec3, d: Vec3) f32 {
            return ray.rayTriangle(o, d, self.t.v1, self.t.v2, self.t.v3);
        }
    }{ .t = tri });
}

test "GJK：形状扫掠（球沿 x 扫向盒子，带凸半径返回接触点和分离轴）" {
    var gjk: Gjk = .{};
    const point: cs.PointSupport = .{ .point = zero };
    const box: cs.BoxSupport = .{ .box = .fromCenterHalf(.{ 5, 0, 0 }, .{ 1, 1, 1 }) };
    // 半径 0.5 的球 = 点 + 凸半径 0.5；从原点沿 +x 扫 10 米，在 x = 3.5 碰到盒子（λ = 0.35）
    var lambda: f32 = 1;
    const hit = gjk.castShapeWithRadius(Mat4.identity, .{ 10, 0, 0 }, 1.0e-4, point, box, 0.5, 0, &lambda).?;
    try testing.expectApproxEqAbs(0.35, lambda, 1.0e-4);
    // 点碰面：接触点在 x = 4 的面上（在面上哪一点取决于单纯形，Jolt 也不保证是正投影）
    try testing.expectApproxEqAbs(4, hit.point_b[0], 1.0e-3);
    try testing.expect(@abs(hit.point_b[1]) <= 1 and @abs(hit.point_b[2]) <= 1);
    try testing.expect(math.normalize(hit.separating_axis)[0] > 0.99);
    // 不带半径：点在 x = 4 碰到（λ = 0.4）
    lambda = 1;
    try testing.expect(gjk.castShape(Mat4.identity, .{ 10, 0, 0 }, 1.0e-4, point, box, &lambda));
    try testing.expectApproxEqAbs(0.4, lambda, 1.0e-4);
    // 扫不到
    lambda = 1;
    try testing.expect(!gjk.castShape(Mat4.translation(.{ 0, 3, 0 }), .{ 10, 0, 0 }, 1.0e-4, point, box, &lambda));
}
