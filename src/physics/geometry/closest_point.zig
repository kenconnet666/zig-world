//! 到原点最近的点：线段、三角形、四面体（GJK 用）。不在原点的查询先把图形平移到以查询点为原点。
//! 返回的 `set` 是最近的特征：第 i 位表示第 i 个顶点参与（1 = a、2 = b、4 = c、8 = d），边两位、面三位、内部四位。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/ClosestPoint.h（MIT）。
const std = @import("std");
const math = @import("math");
const Vec3 = math.Vec3;

const flt_eps = std.math.floatEps(f32);

pub const LineCoords = struct { u: f32, v: f32, ok: bool };

/// 无限直线 (a, b) 上离原点最近的点的重心坐标：点 = a·u + b·v。a、b 重合时 ok = false，退回离原点近的那个点。
pub fn lineCoords(a: Vec3, b: Vec3) LineCoords {
    const ab = b - a;
    const denom = math.lengthSq(ab);
    if (denom < flt_eps * flt_eps) {
        return if (math.lengthSq(a) < math.lengthSq(b)) .{ .u = 1, .v = 0, .ok = false } else .{ .u = 0, .v = 1, .ok = false };
    }
    const v = -math.dot(a, ab) / denom;
    return .{ .u = 1 - v, .v = v, .ok = true };
}

pub const TriangleCoords = struct { u: f32, v: f32, w: f32, ok: bool };

/// 三角形所在平面上离原点最近的点的重心坐标：点 = a·u + b·v + c·w。退化（共线、重合）时 ok = false，退回最长的边。
/// 取自 Ericson《Real-Time Collision Detection》，Jolt 改成总包含最短边以提高精度。
pub fn triangleCoords(a: Vec3, b: Vec3, c: Vec3) TriangleCoords {
    const v0 = b - a;
    const v1 = c - a;
    const v2 = c - b;
    const d00 = math.lengthSq(v0);
    const d11 = math.lengthSq(v1);
    const d22 = math.lengthSq(v2);
    if (d00 <= d22) {
        // 用 v0、v1
        const d01 = math.dot(v0, v1);
        // |v0|²|v1|² - (v0·v1)² = |v0|²|v1|²(1 - cos²)；(1 - cos²) ≤ 1e-6（约 0.06°）算退化
        const denom = math.differenceOfProducts(d00, d11, d01, d01);
        if (denom <= 1.0e-6 * d00 * d11) {
            if (d00 > d11) {
                const l = lineCoords(a, b);
                return .{ .u = l.u, .v = l.v, .w = 0, .ok = false };
            }
            const l = lineCoords(a, c);
            return .{ .u = l.u, .v = 0, .w = l.v, .ok = false };
        }
        const a0 = math.dot(a, v0);
        const a1 = math.dot(a, v1);
        const v = math.differenceOfProducts(d01, a1, d11, a0) / denom;
        const w = math.differenceOfProducts(d01, a0, d00, a1) / denom;
        return .{ .u = 1 - v - w, .v = v, .w = w, .ok = true };
    }
    // 用 v1、v2
    const d12 = math.dot(v1, v2);
    const denom = math.differenceOfProducts(d11, d22, d12, d12);
    if (denom <= 1.0e-6 * d11 * d22) {
        if (d11 > d22) {
            const l = lineCoords(a, c);
            return .{ .u = l.u, .v = 0, .w = l.v, .ok = false };
        }
        const l = lineCoords(b, c);
        return .{ .u = 0, .v = l.u, .w = l.v, .ok = false };
    }
    const c1 = math.dot(c, v1);
    const c2 = math.dot(c, v2);
    const u = math.differenceOfProducts(d22, c1, d12, c2) / denom;
    const v = math.differenceOfProducts(d11, c2, d12, c1) / denom;
    return .{ .u = u, .v = v, .w = 1 - u - v, .ok = true };
}

pub const Closest = struct {
    point: Vec3,
    /// 最近的特征（见文件头）
    set: u32,
};

/// 线段 (a, b) 上离原点最近的点。
pub fn onLine(a: Vec3, b: Vec3) Closest {
    const l = lineCoords(a, b);
    if (l.v <= 0) return .{ .point = a, .set = 0b0001 };
    if (l.u <= 0) return .{ .point = b, .set = 0b0010 };
    return .{ .point = math.scale(a, l.u) + math.scale(b, l.v), .set = 0b0011 };
}

/// 三角形 (a, b, c) 上离原点最近的点。`must_include_c`：调用方知道 c 一定属于最近的特征时少算一些
///（假设不成立时返回的是其他特征里最近的）。
pub fn onTriangle(a_in: Vec3, b: Vec3, c_in: Vec3, comptime must_include_c: bool) Closest {
    // 用最短的两条边算法线最准（https://box2d.org/posts/2014/01/troublesome-triangle/）：保证 ab 比 bc 短，否则交换 a、c
    const swap_ac = blk: {
        const ba = a_in - b;
        const bc = c_in - b;
        break :blk math.dot(bc, bc) < math.dot(ba, ba);
    };
    const a = if (swap_ac) c_in else a_in;
    const c = if (swap_ac) a_in else c_in;

    var ab = b - a;
    const ac = c - a;
    const n = math.crossPrecise(ab, ac);
    const n_len_sq = math.lengthSq(n);

    if (n_len_sq < 1.0e-10) { // FLT_EPSILON² 太小，数值上出过问题（Jolt 的 TestCollideParallelTriangleVsCapsule）
        // 退化：逐个试顶点和边，先试顶点（位数少的特征优先）
        var best: Closest = .{ .point = c_in, .set = 0b0100 };
        var best_d = math.lengthSq(c_in);
        if (!must_include_c) {
            const da = math.lengthSq(a_in);
            if (da < best_d) {
                best = .{ .point = a_in, .set = 0b0001 };
                best_d = da;
            }
            const db = math.lengthSq(b);
            if (db < best_d) {
                best = .{ .point = b, .set = 0b0010 };
                best_d = db;
            }
        }
        // 边 ac（注意 a、c 可能交换过，对应原来的边也是 a-c）
        const ac_len_sq = math.lengthSq(ac);
        if (ac_len_sq > flt_eps * flt_eps) {
            const t = std.math.clamp(-math.dot(a, ac) / ac_len_sq, 0, 1);
            const q = a + math.scale(ac, t);
            const d = math.lengthSq(q);
            if (d < best_d) {
                best = .{ .point = q, .set = 0b0101 };
                best_d = d;
            }
        }
        // 边 bc
        const bc = c_in - b;
        const bc_len_sq = math.lengthSq(bc);
        if (bc_len_sq > flt_eps * flt_eps) {
            const t = std.math.clamp(-math.dot(b, bc) / bc_len_sq, 0, 1);
            const q = b + math.scale(bc, t);
            const d = math.lengthSq(q);
            if (d < best_d) {
                best = .{ .point = q, .set = 0b0110 };
                best_d = d;
            }
        }
        // 边 ab（必须包含 c 时不可能是它）
        if (!must_include_c) {
            ab = b - a_in;
            const ab_len_sq = math.lengthSq(ab);
            if (ab_len_sq > flt_eps * flt_eps) {
                const t = std.math.clamp(-math.dot(a_in, ab) / ab_len_sq, 0, 1);
                const q = a_in + math.scale(ab, t);
                const d = math.lengthSq(q);
                if (d < best_d) {
                    best = .{ .point = q, .set = 0b0011 };
                    best_d = d;
                }
            }
        }
        return best;
    }

    // a 的顶点区域
    const ap = -a;
    const d1 = math.dot(ab, ap);
    const d2 = math.dot(ac, ap);
    if (d1 <= 0 and d2 <= 0) return .{ .point = a, .set = if (swap_ac) 0b0100 else 0b0001 };

    // b 的顶点区域
    const bp = -b;
    const d3 = math.dot(ab, bp);
    const d4 = math.dot(ac, bp);
    if (d3 >= 0 and d4 <= d3) return .{ .point = b, .set = 0b0010 };

    // ab 边区域
    if (d1 * d4 <= d3 * d2 and d1 >= 0 and d3 <= 0) {
        const v = d1 / (d1 - d3);
        return .{ .point = a + math.scale(ab, v), .set = if (swap_ac) 0b0110 else 0b0011 };
    }

    // c 的顶点区域
    const cp = -c;
    const d5 = math.dot(ab, cp);
    const d6 = math.dot(ac, cp);
    if (d6 >= 0 and d5 <= d6) return .{ .point = c, .set = if (swap_ac) 0b0001 else 0b0100 };

    // ac 边区域
    if (d5 * d2 <= d1 * d6 and d2 >= 0 and d6 <= 0) {
        const w = d2 / (d2 - d6);
        return .{ .point = a + math.scale(ac, w), .set = 0b0101 };
    }

    // bc 边区域
    const d4_d3 = d4 - d3;
    const d5_d6 = d5 - d6;
    if (d3 * d6 <= d5 * d4 and d4_d3 >= 0 and d5_d6 >= 0) {
        const w = d4_d3 / (d4_d3 + d5_d6);
        return .{ .point = b + math.scale(c - b, w), .set = if (swap_ac) 0b0011 else 0b0110 };
    }

    // 面内：用"重心到原点沿法线的距离"算，比先算重心坐标再合成准得多（Jolt 对 Ericson 的改动）
    return .{ .point = math.scale(n, math.dot(a + b + c, n) / (3 * n_len_sq)), .set = 0b0111 };
}

/// 原点是否在三角形 (a, b, c) 所在平面的外侧（d 所在的一侧是内侧）。
pub fn originOutsideOfPlane(a: Vec3, b: Vec3, c: Vec3, d: Vec3) bool {
    const n = math.crossPrecise(b - a, c - a);
    const signp = math.dot(a, n);
    const signd = math.dot(d - a, n);
    // 省掉了 signp 的负号，所以是 > 而不是 <；留一点负的余量
    return signp * signd > -flt_eps;
}

/// 原点在四面体每个面的外侧吗：[abc, acd, adb, bdc]。四面体退化时全是 true。
pub fn originOutsideOfTetrahedronPlanes(a: Vec3, b: Vec3, c: Vec3, d: Vec3) [4]bool {
    const ab = b - a;
    const ac = c - a;
    const ad = d - a;
    const bd = d - b;
    const bc = c - b;
    const ab_x_ac = math.crossPrecise(ab, ac);
    const ac_x_ad = math.crossPrecise(ac, ad);
    const ad_x_ab = math.crossPrecise(ad, ab);
    const bd_x_bc = math.crossPrecise(bd, bc);
    // 原点在每个面的哪一侧
    const signp = [4]f32{ math.dot(a, ab_x_ac), math.dot(a, ac_x_ad), math.dot(a, ad_x_ab), math.dot(b, bd_x_bc) };
    // 每个面哪一侧是外侧（由第四个点决定）；绕序选得使四个值同号，不同号说明四面体退化
    const signd = [4]f32{ math.dot(ad, ab_x_ac), math.dot(ab, ac_x_ad), math.dot(ac, ad_x_ab), -math.dot(ab, bd_x_bc) };
    var sign_bits: u4 = 0;
    for (signd, 0..) |s, i| if (std.math.signbit(s)) {
        sign_bits |= @as(u4, 1) << @intCast(i);
    };
    var out: [4]bool = undefined;
    switch (sign_bits) {
        0 => for (&out, signp) |*o, p| {
            o.* = p >= -flt_eps;
        },
        0xf => for (&out, signp) |*o, p| {
            o.* = p <= flt_eps;
        },
        else => out = @splat(true),
    }
    return out;
}

/// 四面体 (a, b, c, d) 上离原点最近的点。`must_include_d`：调用方知道 d 一定属于最近的特征（GJK 新加的点）。
pub fn onTetrahedron(a: Vec3, b: Vec3, c: Vec3, d: Vec3, comptime must_include_d: bool) Closest {
    // 先假设原点在里面
    var best: Closest = .{ .point = @splat(0), .set = 0b1111 };
    var best_d = std.math.floatMax(f32);
    const outside = originOutsideOfTetrahedronPlanes(a, b, c, d);

    if (outside[0]) { // abc
        if (must_include_d) {
            // 必须包含 d 时 abc 不可能最近，但最近点也不可能在内部：先返回 a
            best = .{ .point = a, .set = 0b0001 };
        } else {
            best = onTriangle(a, b, c, false);
        }
        best_d = math.lengthSq(best.point);
    }
    if (outside[1]) { // acd
        const q = onTriangle(a, c, d, must_include_d);
        const dist = math.lengthSq(q.point);
        if (dist < best_d) {
            best_d = dist;
            best = .{ .point = q.point, .set = (q.set & 0b0001) + ((q.set & 0b0110) << 1) };
        }
    }
    if (outside[2]) { // adb：保持原来的顶点顺序（abd），GJK 总是新加 d、把上一轮最近的特征留在 abc，这样更一致
        const q = onTriangle(a, b, d, must_include_d);
        const dist = math.lengthSq(q.point);
        if (dist < best_d) {
            best_d = dist;
            best = .{ .point = q.point, .set = (q.set & 0b0011) + ((q.set & 0b0100) << 1) };
        }
    }
    if (outside[3]) { // bdc：同上，按 bcd
        const q = onTriangle(b, c, d, must_include_d);
        const dist = math.lengthSq(q.point);
        if (dist < best_d) best = .{ .point = q.point, .set = q.set << 1 };
    }
    return best;
}

// ─── 测试（移植自 UnitTests/Geometry/ClosestPointTests.cpp） ───

const testing = std.testing;
const expectClose = @import("../testutil.zig").expectClose;

/// 查询点 p 到三角形的最近点，六种顶点排列都试，set 的位跟着重排。
fn checkTriangle(a_w: Vec3, b_w: Vec3, c_w: Vec3, p: Vec3, expected: Vec3, set: u32) !void {
    const a = a_w - p;
    const b = b_w - p;
    const c = c_w - p;
    const ea = set & 1;
    const eb = (set >> 1) & 1;
    const ec = (set >> 2) & 1;
    const cases = [_]struct { Vec3, Vec3, Vec3, u32 }{
        .{ a, b, c, set },
        .{ a, c, b, (eb << 2) | (ec << 1) | ea },
        .{ b, a, c, (ec << 2) | (ea << 1) | eb },
        .{ b, c, a, (ea << 2) | (ec << 1) | eb },
        .{ c, a, b, (eb << 2) | (ea << 1) | ec },
        .{ c, b, a, (ea << 2) | (eb << 1) | ec },
    };
    for (cases) |cs| {
        const r = onTriangle(cs[0], cs[1], cs[2], false);
        try testing.expectEqual(cs[3], r.set);
        try expectClose(expected, p + r.point, 2.0e-5);
    }
}

test "最近点：细长三角形的内部、边、顶点" {
    const a: Vec3 = .{ 100, 1, 0 };
    const b: Vec3 = .{ 100, 1, 1 };
    const c: Vec3 = .{ -100, 1, 0 };
    try checkTriangle(a, b, c, .{ 0, 0, 0.1 }, .{ 0, 1, 0.1 }, 0b0111);
    try checkTriangle(a, b, c, .{ 101, 0, 0.5 }, .{ 100, 1, 0.5 }, 0b0011);
    try checkTriangle(a, b, c, .{ 0, 0, -0.1 }, .{ 0, 1, 0 }, 0b0101);
    const p_bc: Vec3 = .{ 0, 0, 1 };
    const bc = c - b;
    try checkTriangle(a, b, c, p_bc, b + math.scale(bc, math.dot(p_bc - b, bc) / math.lengthSq(bc)), 0b0110);
    try checkTriangle(a, b, c, .{ 101, 0, -1 }, a, 0b0001);
    try checkTriangle(a, b, c, .{ 101, 0, 2 }, b, 0b0010);
    try checkTriangle(a, b, c, .{ -101, 0, 0 }, c, 0b0100);
}

test "最近点：几乎共线的长三角形" {
    const a: Vec3 = .{ 99.9999847, 0.946687222, 99.9999847 };
    const b: Vec3 = .{ -100.010002, 0.977360725, -100.010002 };
    const c: Vec3 = .{ -100.000137, 0.977310658, -100.000137 };
    const ac = c - a;
    try checkTriangle(a, b, c, @splat(0), a + math.scale(ac, -math.dot(a, ac) / math.lengthSq(ac)), 0b0101);
}

test "最近点：平面几乎过原点的小三角形" {
    const a: Vec3 = .{ -0.132395342, -0.294095188, -0.164812326 };
    const b: Vec3 = .{ -0.126054004, -0.283950001, -0.159065604 };
    const c: Vec3 = .{ -0.154956535, -0.284792334, -0.160523415 };
    const t = triangleCoords(a, b, c);
    try expectClose(.{ 0, 0, 0 }, math.scale(a, t.u) + math.scale(b, t.v) + math.scale(c, t.w), 1.0e-6);
    try testing.expect(t.u < 0 or t.v > 0 or t.w < 0); // 在三角形外
}

test "最近点：四面体内部、面、顶点" {
    const a: Vec3 = .{ 1, 0, 0 };
    const b: Vec3 = .{ 0, 1, 0 };
    const c: Vec3 = .{ 0, 0, 1 };
    const d: Vec3 = .{ -1, -1, -1 };
    try testing.expectEqual(0b1111, onTetrahedron(a, b, c, d, false).set); // 原点在里面
    // 整体往 +(2,2,2) 移：d 变成 (1,1,1)，离原点最近的是顶点 d
    const up: Vec3 = @splat(2);
    const rv = onTetrahedron(a + up, b + up, c + up, d + up, false);
    try testing.expectEqual(0b1000, rv.set);
    try expectClose(.{ 1, 1, 1 }, rv.point, 1.0e-6);
    // 整体往 -(2,2,2) 移：面 abc 在 x+y+z = -5 上，原点的投影在三角形里
    const rf = onTetrahedron(a - up, b - up, c - up, d - up, false);
    try testing.expectEqual(0b0111, rf.set);
    try expectClose(.{ -5.0 / 3.0, -5.0 / 3.0, -5.0 / 3.0 }, rf.point, 1.0e-5);
}
