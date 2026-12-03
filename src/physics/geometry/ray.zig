//! 射线求交。射线是 origin + t·direction，返回命中的 t（direction 不用单位化），没有命中返回 `no_hit`（FLT_MAX）。
//! 一次测 4 个盒子 / 4 个三角形的版本给宽相的四叉树和网格用（列存，一个 Vec4 是 4 个对象的同一个分量）。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/RayAABox.h、RaySphere.h、RayTriangle.h、RayCylinder.h、RayCapsule.h、
//! Jolt/Math/FindRoot.h（MIT）。
const std = @import("std");
const math = @import("core").math;
const Vec3 = math.Vec3;
const Vec4 = math.Vec4;

pub const no_hit = std.math.floatMax(f32);
const big = std.math.floatMax(f32);

/// a·x² + b·x + c = 0 的实根个数和根（1 个根时两个值相等）。取自《Numerical Recipes in C》5.6。
pub fn findRoot(a: f32, b: f32, c: f32) struct { n: u2, x1: f32, x2: f32 } {
    if (a == 0) {
        if (b == 0) return if (c == 0) .{ .n = 1, .x1 = 0, .x2 = 0 } else .{ .n = 0, .x1 = 0, .x2 = 0 }; // c == 0 其实有无穷多个解
        const x = -c / b;
        return .{ .n = 1, .x1 = x, .x2 = x };
    }
    const det = math.differenceOfProducts(b, b, 4 * a, c);
    if (det < 0) return .{ .n = 0, .x1 = 0, .x2 = 0 };
    const q = (b + (if (b < 0) @as(f32, -1) else 1) * @sqrt(det)) / -2;
    const x1 = q / a;
    if (q == 0) return .{ .n = 1, .x1 = x1, .x2 = x1 };
    return .{ .n = 2, .x1 = x1, .x2 = c / q };
}

/// 射线方向的倒数（射线对盒子测试用，一条射线算一次）。
pub const InvDirection = struct {
    inv: Vec3,
    /// 每个分量是否和坐标轴平行（|分量| ≤ 1e-20）
    parallel: @Vector(3, bool),

    pub fn init(dir: Vec3) InvDirection {
        const parallel = @abs(dir) <= @as(Vec3, @splat(1.0e-20));
        return .{ .inv = @as(Vec3, @splat(1)) / @select(f32, parallel, @as(Vec3, @splat(1)), dir), .parallel = parallel };
    }
};

fn slabs(origin: Vec3, inv: InvDirection, min: Vec3, max: Vec3) struct { t_min: f32, t_max: f32, miss: bool } {
    const t1 = (min - origin) * inv.inv;
    const t2 = (max - origin) * inv.inv;
    const t_min = @reduce(.Max, @select(f32, inv.parallel, @as(Vec3, @splat(-big)), @min(t1, t2)));
    const t_max = @reduce(.Min, @select(f32, inv.parallel, @as(Vec3, @splat(big)), @max(t1, t2)));
    const outside = (origin < min) | (origin > max);
    const miss = t_min > t_max or t_max < 0 or @reduce(.Or, inv.parallel & outside);
    return .{ .t_min = t_min, .t_max = t_max, .miss = miss };
}

/// 射线和轴对齐盒子：进入点的 t；起点在盒子里时是负数。
pub fn rayAabb(origin: Vec3, inv: InvDirection, min: Vec3, max: Vec3) f32 {
    const s = slabs(origin, inv, min, max);
    return if (s.miss) no_hit else s.t_min;
}

/// 射线和轴对齐盒子：进入和离开的 t（没命中时 min = FLT_MAX、max = -FLT_MAX）。
pub fn rayAabbRange(origin: Vec3, inv: InvDirection, min: Vec3, max: Vec3) struct { min: f32, max: f32 } {
    const s = slabs(origin, inv, min, max);
    return if (s.miss) .{ .min = big, .max = -big } else .{ .min = s.t_min, .max = s.t_max };
}

/// 有没有比 closest 更近的命中。
pub fn rayAabbHits(origin: Vec3, inv: InvDirection, min: Vec3, max: Vec3, closest: f32) bool {
    const s = slabs(origin, inv, min, max);
    return !(s.miss or s.t_min > closest);
}

/// 不求 t，只判断线段 origin → origin + direction 是否和盒子相交（分离轴测试，http://www.codercorner.com/RayAABB.cpp）。
pub fn segmentAabbHits(origin: Vec3, dir: Vec3, min: Vec3, max: Vec3) bool {
    const S = struct {
        fn sw(v: Vec3, comptime m: [3]i32) Vec3 {
            return @shuffle(f32, v, undefined, m);
        }
    };
    const extents = max - min;
    const diff = math.scale(origin, 2) - min - max;
    var miss = (@abs(diff) > extents) & (diff * dir >= @as(Vec3, @splat(0)));
    const abs_dir = @abs(dir);
    const lhs = @abs(dir * S.sw(diff, .{ 1, 2, 0 }) - S.sw(dir, .{ 1, 2, 0 }) * diff);
    const rhs = S.sw(extents, .{ 0, 1, 0 }) * S.sw(abs_dir, .{ 1, 2, 2 }) + S.sw(extents, .{ 1, 2, 2 }) * S.sw(abs_dir, .{ 0, 1, 0 });
    miss |= lhs > rhs;
    return !@reduce(.Or, miss);
}

/// 一条射线对 4 个盒子（列存）：每个盒子进入点的 t，没命中或盒子无效（min > max）时是 FLT_MAX。
pub fn rayAabb4(origin: Vec3, inv: InvDirection, min_x: Vec4, min_y: Vec4, min_z: Vec4, max_x: Vec4, max_y: Vec4, max_z: Vec4) Vec4 {
    const lo: Vec4 = @splat(-big);
    const hi: Vec4 = @splat(big);
    const ox: Vec4 = @splat(origin[0]);
    const oy: Vec4 = @splat(origin[1]);
    const oz: Vec4 = @splat(origin[2]);
    const px: @Vector(4, bool) = @splat(inv.parallel[0]);
    const py: @Vector(4, bool) = @splat(inv.parallel[1]);
    const pz: @Vector(4, bool) = @splat(inv.parallel[2]);
    const ix: Vec4 = @splat(inv.inv[0]);
    const iy: Vec4 = @splat(inv.inv[1]);
    const iz: Vec4 = @splat(inv.inv[2]);
    const t1x = (min_x - ox) * ix;
    const t1y = (min_y - oy) * iy;
    const t1z = (min_z - oz) * iz;
    const t2x = (max_x - ox) * ix;
    const t2y = (max_y - oy) * iy;
    const t2z = (max_z - oz) * iz;
    const t_min = @max(@max(@select(f32, px, lo, @min(t1x, t2x)), @select(f32, py, lo, @min(t1y, t2y))), @select(f32, pz, lo, @min(t1z, t2z)));
    const t_max = @min(@min(@select(f32, px, hi, @max(t1x, t2x)), @select(f32, py, hi, @max(t1y, t2y))), @select(f32, pz, hi, @max(t1z, t2z)));
    var miss = (t_min > t_max) | (t_max < @as(Vec4, @splat(0)));
    miss |= (min_x > max_x) | (min_y > max_y) | (min_z > max_z);
    miss |= px & ((ox < min_x) | (ox > max_x));
    miss |= py & ((oy < min_y) | (oy > max_y));
    miss |= pz & ((oz < min_z) | (oz > max_z));
    return @select(f32, miss, hi, t_min);
}

/// 射线和球：进入点的 t；起点在球里时是 0。
pub fn raySphere(origin: Vec3, dir: Vec3, center: Vec3, radius: f32) f32 {
    const co = origin - center;
    const c = math.lengthSq(co) - radius * radius;
    const r = findRoot(math.lengthSq(dir), 2 * math.dot(dir, co), c);
    if (r.n == 0) return if (c <= 0) 0 else no_hit;
    const lo = @min(r.x1, r.x2);
    const hi = @max(r.x1, r.x2);
    if (lo >= 0) return lo; // 球在起点前方
    if (hi >= 0) return 0; // 起点在球里
    return no_hit;
}

/// 射线和球的交点个数和进入 / 离开的 t（可能是负的；起点在球里且没有实根时两个都是 0）。
pub fn raySphereRange(origin: Vec3, dir: Vec3, center: Vec3, radius: f32) struct { n: u2, min: f32, max: f32 } {
    const co = origin - center;
    const c = math.lengthSq(co) - radius * radius;
    const r = findRoot(math.lengthSq(dir), 2 * math.dot(dir, co), c);
    return switch (r.n) {
        0 => if (c <= 0) .{ .n = 1, .min = 0, .max = 0 } else .{ .n = 0, .min = 0, .max = 0 },
        1 => .{ .n = 1, .min = r.x1, .max = r.x1 },
        else => .{ .n = 2, .min = @min(r.x1, r.x2), .max = @max(r.x1, r.x2) },
    };
}

/// 射线和三角形（Möller–Trumbore，双面）。
pub fn rayTriangle(origin: Vec3, dir: Vec3, v0: Vec3, v1: Vec3, v2: Vec3) f32 {
    const e1 = v1 - v0;
    const e2 = v2 - v0;
    const p = math.crossPrecise(dir, e2);
    var det = math.dot(e1, p);
    const near_zero = @abs(det) < 1.0e-12;
    if (near_zero) det = 1; // 射线在三角形平面里：避免除零，最后当作没命中
    const s = origin - v0;
    const u = math.dot(s, p) / det;
    const q = math.crossPrecise(s, e1);
    const v = math.dot(dir, q) / det;
    const t = math.dot(e2, q) / det;
    if (near_zero or u < 0 or v < 0 or u + v > 1 or t < 0) return no_hit;
    return t;
}

/// 一条射线对 4 个三角形（列存），用行列式的符号位技巧少做除法。
pub fn rayTriangle4(origin: Vec3, dir: Vec3, v0x: Vec4, v0y: Vec4, v0z: Vec4, v1x: Vec4, v1y: Vec4, v1z: Vec4, v2x: Vec4, v2y: Vec4, v2z: Vec4) Vec4 {
    const U = @Vector(4, u32);
    const e1x = v1x - v0x;
    const e1y = v1y - v0y;
    const e1z = v1z - v0z;
    const e2x = v2x - v0x;
    const e2y = v2y - v0y;
    const e2z = v2z - v0z;
    const dx: Vec4 = @splat(dir[0]);
    const dy: Vec4 = @splat(dir[1]);
    const dz: Vec4 = @splat(dir[2]);
    const px = math.differenceOfProducts(dy, e2z, dz, e2y);
    const py = math.differenceOfProducts(dz, e2x, dx, e2z);
    const pz = math.differenceOfProducts(dx, e2y, dy, e2x);
    var det = e1x * px + e1y * py + e1z * pz;
    // 取出行列式的符号位并取绝对值；u、v、t 乘上同一个符号，就能和正的 det 比较而不先做除法
    const det_sign = @as(U, @bitCast(det)) & @as(U, @splat(0x8000_0000));
    det = @bitCast(@as(U, @bitCast(det)) ^ det_sign);
    const near_zero = det < @as(Vec4, @splat(1.0e-12));
    det = @select(f32, near_zero, @as(Vec4, @splat(1)), det);
    const sx = @as(Vec4, @splat(origin[0])) - v0x;
    const sy = @as(Vec4, @splat(origin[1])) - v0y;
    const sz = @as(Vec4, @splat(origin[2])) - v0z;
    const u: Vec4 = @bitCast(@as(U, @bitCast(sx * px + sy * py + sz * pz)) ^ det_sign);
    const qx = math.differenceOfProducts(sy, e1z, sz, e1y);
    const qy = math.differenceOfProducts(sz, e1x, sx, e1z);
    const qz = math.differenceOfProducts(sx, e1y, sy, e1x);
    const v: Vec4 = @bitCast(@as(U, @bitCast(dx * qx + dy * qy + dz * qz)) ^ det_sign);
    const t: Vec4 = @bitCast(@as(U, @bitCast(e2x * qx + e2y * qy + e2z * qz)) ^ det_sign);
    const zero: Vec4 = @splat(0);
    const miss = near_zero | (u < zero) | (v < zero) | (u + v > det) | (t < zero);
    return @select(f32, miss, @as(Vec4, @splat(big)), t / det);
}

/// 射线和沿 y 轴的无限长圆柱；起点在圆柱里时是 0。
pub fn rayInfiniteCylinder(origin: Vec3, dir: Vec3, radius: f32) f32 {
    const o: Vec3 = .{ origin[0], 0, origin[2] };
    const o_len_sq = math.lengthSq(o);
    const r_sq = radius * radius;
    if (o_len_sq <= r_sq) return 0;
    const d: Vec3 = .{ dir[0], 0, dir[2] };
    const r = findRoot(math.lengthSq(d), 2 * math.dot(o, d), o_len_sq - r_sq);
    if (r.n == 0) return no_hit;
    const t = @min(r.x1, r.x2);
    return if (t >= 0) t else no_hit;
}

/// 射线和以原点为中心、沿 y 轴、半高 half_height 的圆柱；起点在里面时是 0。
pub fn rayCylinder(origin: Vec3, dir: Vec3, half_height: f32, radius: f32) f32 {
    const t = rayInfiniteCylinder(origin, dir, radius);
    if (t == no_hit) return no_hit;
    if (@abs(origin[1] + t * dir[1]) <= half_height) return t;
    // 可能打在顶面或底面上
    const dy = dir[1];
    if (dy != 0) {
        const oy = origin[1];
        const tp = if (dy < 0) (half_height - oy) / dy else -(half_height + oy) / dy;
        if (tp >= 0) {
            const p = origin + math.scale(dir, tp);
            if (p[0] * p[0] + p[2] * p[2] <= radius * radius) return tp;
        }
    }
    return no_hit;
}

/// 射线和以原点为中心、沿 y 轴的胶囊（half_height 是到球心的距离）；起点在里面时是 0。
pub fn rayCapsule(origin: Vec3, dir: Vec3, half_height: f32, radius: f32) f32 {
    const t = rayInfiniteCylinder(origin, dir, radius);
    if (t == no_hit) return no_hit;
    if (@abs(origin[1] + t * dir[1]) <= half_height) return t;
    const c: Vec3 = .{ 0, half_height, 0 };
    return @min(raySphere(origin, dir, c, radius), raySphere(origin, dir, -c, radius));
}

// ─── 测试 ───

const testing = std.testing;

test "射线对盒子：从里面、从外面、背向、斜入（移植自 RayAABoxTests）" {
    const lo: Vec3 = @splat(-1);
    const hi: Vec3 = @splat(1);
    for (0..3) |axis| {
        var d: [3]f32 = .{ 0, 0, 0 };
        var o: [3]f32 = .{ 0, 0, 0 };
        d[axis] = 1;
        try testing.expectApproxEqAbs(-1, rayAabb(@splat(0), .init(d), lo, hi), 1e-6); // 中心朝上
        d[axis] = -1;
        try testing.expectApproxEqAbs(-1, rayAabb(@splat(0), .init(d), lo, hi), 1e-6); // 中心朝下
        o[axis] = 1.1;
        try testing.expectApproxEqAbs(0.1, rayAabb(o, .init(d), lo, hi), 1e-6); // 上方朝下
        d[axis] = 1;
        try testing.expectEqual(no_hit, rayAabb(o, .init(d), lo, hi)); // 上方朝上
        o[axis] = -1.1;
        try testing.expectApproxEqAbs(0.1, rayAabb(o, .init(d), lo, hi), 1e-6); // 下方朝上
        d[axis] = -1;
        try testing.expectEqual(no_hit, rayAabb(o, .init(d), lo, hi)); // 下方朝下
    }
    const dir: Vec3 = .{ 4, -4, 0 };
    const origin = Vec3{ 0, 1, 0 } - math.scale(dir, 0.123);
    try testing.expectApproxEqAbs(0.123, rayAabb(origin, .init(dir), lo, hi), 1e-6);
    try testing.expect(segmentAabbHits(origin, dir, lo, hi));
    try testing.expect(!segmentAabbHits(.{ 0, 3, 0 }, .{ 1, 0, 0 }, lo, hi));
}

test "射线对 4 个盒子 / 4 个三角形和逐个测一致" {
    var prng: std.Random.DefaultPrng = .init(7);
    const rnd = prng.random();
    const f = struct {
        fn r(x: std.Random) f32 {
            return x.float(f32) * 4 - 2;
        }
    }.r;
    for (0..200) |_| {
        const o: Vec3 = .{ f(rnd), f(rnd), f(rnd) };
        const d: Vec3 = .{ f(rnd), f(rnd), f(rnd) };
        const inv: InvDirection = .init(d);
        var mins: [4]Vec3 = undefined;
        var maxs: [4]Vec3 = undefined;
        var tri: [4][3]Vec3 = undefined;
        for (0..4) |i| {
            const a: Vec3 = .{ f(rnd), f(rnd), f(rnd) };
            const b: Vec3 = .{ f(rnd), f(rnd), f(rnd) };
            mins[i] = @min(a, b);
            maxs[i] = @max(a, b);
            for (&tri[i]) |*v| v.* = .{ f(rnd), f(rnd), f(rnd) };
        }
        const col = struct {
            fn c(vs: [4]Vec3, comptime k: usize) Vec4 {
                return .{ vs[0][k], vs[1][k], vs[2][k], vs[3][k] };
            }
            fn t(ts: [4][3]Vec3, comptime j: usize, comptime k: usize) Vec4 {
                return .{ ts[0][j][k], ts[1][j][k], ts[2][j][k], ts[3][j][k] };
            }
        };
        const r4 = rayAabb4(o, inv, col.c(mins, 0), col.c(mins, 1), col.c(mins, 2), col.c(maxs, 0), col.c(maxs, 1), col.c(maxs, 2));
        const t4 = rayTriangle4(o, d, col.t(tri, 0, 0), col.t(tri, 0, 1), col.t(tri, 0, 2), col.t(tri, 1, 0), col.t(tri, 1, 1), col.t(tri, 1, 2), col.t(tri, 2, 0), col.t(tri, 2, 1), col.t(tri, 2, 2));
        for (0..4) |i| {
            const r1 = rayAabb(o, inv, mins[i], maxs[i]);
            const a4: [4]f32 = r4;
            try testing.expectApproxEqRel(r1, a4[i], 1e-5);
            const t1 = rayTriangle(o, d, tri[i][0], tri[i][1], tri[i][2]);
            const b4: [4]f32 = t4;
            if (t1 == no_hit) try testing.expectEqual(no_hit, b4[i]) else try testing.expectApproxEqAbs(t1, b4[i], 1e-4);
        }
    }
}

test "射线对球、圆柱、胶囊" {
    try testing.expectApproxEqAbs(1, raySphere(.{ -3, 0, 0 }, .{ 2, 0, 0 }, @splat(0), 1), 1e-6);
    try testing.expectEqual(0, raySphere(.{ 0.5, 0, 0 }, .{ 1, 0, 0 }, @splat(0), 1)); // 起点在里面
    try testing.expectEqual(no_hit, raySphere(.{ -3, 2, 0 }, .{ 1, 0, 0 }, @splat(0), 1));
    try testing.expectEqual(no_hit, raySphere(.{ 3, 0, 0 }, .{ 1, 0, 0 }, @splat(0), 1)); // 球在身后
    const range = raySphereRange(.{ -3, 0, 0 }, .{ 1, 0, 0 }, @splat(0), 1);
    try testing.expectEqual(2, range.n);
    try testing.expectApproxEqAbs(4, range.max, 1e-6);
    try testing.expectApproxEqAbs(1, rayCylinder(.{ -3, 0.5, 0 }, .{ 2, 0, 0 }, 1, 1), 1e-6); // 侧面
    try testing.expectApproxEqAbs(0.5, rayCylinder(.{ 0.2, 3, 0 }, .{ 0, -4, 0 }, 1, 1), 1e-6); // 顶面
    try testing.expectEqual(no_hit, rayCylinder(.{ -3, 1.5, 0 }, .{ 1, 0, 0 }, 1, 1));
    try testing.expectApproxEqAbs(1, rayCapsule(.{ 0, 4, 0 }, .{ 0, -1, 0 }, 2, 1), 1e-6); // 上面的球
    try testing.expectApproxEqAbs(2, rayCapsule(.{ -3, 1, 0 }, .{ 1, 0, 0 }, 2, 1), 1e-6); // 侧面
}
