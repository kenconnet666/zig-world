//! Detour 的几何小工具（上游 DetourCommon）。向量是 `math.Vec3d`，点积、叉积、长度、距离、插值这些通用的运算都用 core.math
//!（用户 2026-12-05 定：类型和向量运算函数统一），这里只留导航自己的：xz 平面上的距离 / 点积 / 面积、多边形测试等。
//! 顶点数组是 `[]f64`（每 3 个一组），用 `vert` 取。运算的顺序和上游一样（不合并乘加）。
//! 移植自 recastnavigation 9f4ce64 Detour/Include/DetourCommon.h、Detour/Source/DetourCommon.cpp（zlib）。
const std = @import("std");
const math = @import("core").math;

const Vec3d = math.Vec3d;
pub const flt_max = std.math.floatMax(f64);

/// 第 i 个分量（i 是运行时的值时用；向量只能用编译期的下标）
pub fn comp(v: Vec3d, i: usize) f64 {
    const a: [3]f64 = v;
    return a[i];
}

/// 顶点数组里第 i 个顶点
pub fn vert(verts: []const f64, i: usize) Vec3d {
    return verts[i * 3 ..][0..3].*;
}

pub fn vdist2D(v1: Vec3d, v2: Vec3d) f64 {
    return @sqrt(vdist2DSqr(v1, v2));
}
pub fn vdist2DSqr(v1: Vec3d, v2: Vec3d) f64 {
    const dx = v2[0] - v1[0];
    const dz = v2[2] - v1[2];
    return dx * dx + dz * dz;
}
/// 两点近似重合（距离 < 1/16384）
pub fn vequal(p0: Vec3d, p1: Vec3d) bool {
    const thr = (1.0 / 16384.0) * (1.0 / 16384.0);
    return math.distanceSq(p0, p1) < thr;
}
pub fn visfinite2D(v: Vec3d) bool {
    return std.math.isFinite(v[0]) and std.math.isFinite(v[2]);
}
pub fn vdot2D(u: Vec3d, v: Vec3d) f64 {
    return u[0] * v[0] + u[2] * v[2];
}
/// xz 平面上的垂直积（uz·vx − ux·vz）
pub fn vperp2D(u: Vec3d, v: Vec3d) f64 {
    return u[2] * v[0] - u[0] * v[2];
}

/// 三角形 ABC 在 xz 平面上的有向面积的两倍（正：C 在 AB 左边、按 Detour 的绕向）
pub fn triArea2D(a: Vec3d, b: Vec3d, c: Vec3d) f64 {
    const abx = b[0] - a[0];
    const abz = b[2] - a[2];
    const acx = c[0] - a[0];
    const acz = c[2] - a[2];
    return acx * abz - abx * acz;
}

pub fn overlapQuantBounds(amin: [3]u16, amax: [3]u16, bmin: [3]u16, bmax: [3]u16) bool {
    inline for (0..3) |k| {
        if (amin[k] > bmax[k] or amax[k] < bmin[k]) return false;
    }
    return true;
}

pub fn overlapBounds(amin: Vec3d, amax: Vec3d, bmin: Vec3d, bmax: Vec3d) bool {
    inline for (0..3) |k| {
        if (amin[k] > bmax[k] or amax[k] < bmin[k]) return false;
    }
    return true;
}

/// 三角形上离 p 最近的点（Ericson 的分区法）
pub fn closestPtPointTriangle(p: Vec3d, a: Vec3d, b: Vec3d, c: Vec3d) Vec3d {
    const ab = (b - a);
    const ac = (c - a);
    const ap = (p - a);
    const d1 = math.dot(ab, ap);
    const d2 = math.dot(ac, ap);
    if (d1 <= 0.0 and d2 <= 0.0) return a;
    const bp = (p - b);
    const d3 = math.dot(ab, bp);
    const d4 = math.dot(ac, bp);
    if (d3 >= 0.0 and d4 <= d3) return b;
    const vc = d1 * d4 - d3 * d2;
    if (vc <= 0.0 and d1 >= 0.0 and d3 <= 0.0) {
        const v = d1 / (d1 - d3);
        return .{ a[0] + v * ab[0], a[1] + v * ab[1], a[2] + v * ab[2] };
    }
    const cp = (p - c);
    const d5 = math.dot(ab, cp);
    const d6 = math.dot(ac, cp);
    if (d6 >= 0.0 and d5 <= d6) return c;
    const vb = d5 * d2 - d1 * d6;
    if (vb <= 0.0 and d2 >= 0.0 and d6 <= 0.0) {
        const w = d2 / (d2 - d6);
        return .{ a[0] + w * ac[0], a[1] + w * ac[1], a[2] + w * ac[2] };
    }
    const va = d3 * d6 - d5 * d4;
    if (va <= 0.0 and (d4 - d3) >= 0.0 and (d5 - d6) >= 0.0) {
        const w = (d4 - d3) / ((d4 - d3) + (d5 - d6));
        return .{ b[0] + w * (c[0] - b[0]), b[1] + w * (c[1] - b[1]), b[2] + w * (c[2] - b[2]) };
    }
    // 在面内：重心坐标
    const denom = 1.0 / (va + vb + vc);
    const v = vb * denom;
    const w = vc * denom;
    return .{ a[0] + ab[0] * v + ac[0] * w, a[1] + ab[1] * v + ac[1] * w, a[2] + ab[2] * v + ac[2] * w };
}

/// p 在三角形的 xz 投影里时，三角形在那里的高度
pub fn closestHeightPointTriangle(p: Vec3d, a: Vec3d, b: Vec3d, c: Vec3d) ?f64 {
    const eps = 1e-6;
    const v0 = (c - a);
    const v1 = (b - a);
    const v2 = (p - a);
    // 放大了的重心坐标
    var denom = v0[0] * v1[2] - v0[2] * v1[0];
    if (@abs(denom) < eps) return null;
    var u = v1[2] * v2[0] - v1[0] * v2[2];
    var v = v0[0] * v2[2] - v0[2] * v2[0];
    if (denom < 0) {
        denom = -denom;
        u = -u;
        v = -v;
    }
    if (u >= 0.0 and v >= 0.0 and (u + v) <= denom) return a[1] + (v0[1] * u + v1[1] * v) / denom;
    return null;
}

pub const SegPolyHit = struct { tmin: f64, tmax: f64, seg_min: i32, seg_max: i32 };

/// 线段 p0-p1 和凸多边形在 xz 平面上的相交区间（Cyrus-Beck）；不相交时 null
pub fn intersectSegmentPoly2D(p0: Vec3d, p1: Vec3d, verts: []const f64, nverts: usize) ?SegPolyHit {
    const eps = 0.000001;
    var r: SegPolyHit = .{ .tmin = 0, .tmax = 1, .seg_min = -1, .seg_max = -1 };
    const dir = (p1 - p0);
    var j = nverts - 1;
    for (0..nverts) |i| {
        defer j = i;
        const edge = vert(verts, i) - vert(verts, j);
        const diff = p0 - vert(verts, j);
        const n = vperp2D(edge, diff);
        const d = vperp2D(dir, edge);
        if (@abs(d) < eps) {
            // 和这条边几乎平行
            if (n < 0) return null;
            continue;
        }
        const t = n / d;
        if (d < 0) {
            // 从这条边进来
            if (t > r.tmin) {
                r.tmin = t;
                r.seg_min = @intCast(j);
                if (r.tmin > r.tmax) return null;
            }
        } else {
            // 从这条边出去
            if (t < r.tmax) {
                r.tmax = t;
                r.seg_max = @intCast(j);
                if (r.tmax < r.tmin) return null;
            }
        }
    }
    return r;
}

fn vperpXZ(a: Vec3d, b: Vec3d) f64 {
    return a[0] * b[2] - a[2] * b[0];
}

/// 两条线段（直线）在 xz 平面上的交点参数；平行时 null
pub fn intersectSegSeg2D(ap: Vec3d, aq: Vec3d, bp: Vec3d, bq: Vec3d) ?struct { s: f64, t: f64 } {
    const u = (aq - ap);
    const v = (bq - bp);
    const w = (ap - bp);
    const d = vperpXZ(u, v);
    if (@abs(d) < 1e-6) return null;
    return .{ .s = vperpXZ(v, w) / d, .t = vperpXZ(u, w) / d };
}

/// 点在凸多边形里（xz 平面）
pub fn pointInPolygon(pt: Vec3d, verts: []const f64, nverts: usize) bool {
    var c = false;
    var j = nverts - 1;
    for (0..nverts) |i| {
        defer j = i;
        const vi = vert(verts, i);
        const vj = vert(verts, j);
        if (((vi[2] > pt[2]) != (vj[2] > pt[2])) and (pt[0] < (vj[0] - vi[0]) * (pt[2] - vi[2]) / (vj[2] - vi[2]) + vi[0])) c = !c;
    }
    return c;
}

/// 点在多边形里吗，顺便算到每条边（j 是边 j→j+1）的距离平方和参数
pub fn distancePtPolyEdgesSqr(pt: Vec3d, verts: []const f64, nverts: usize, ed: []f64, et: []f64) bool {
    var c = false;
    var j = nverts - 1;
    for (0..nverts) |i| {
        defer j = i;
        const vi = vert(verts, i);
        const vj = vert(verts, j);
        if (((vi[2] > pt[2]) != (vj[2] > pt[2])) and (pt[0] < (vj[0] - vi[0]) * (pt[2] - vi[2]) / (vj[2] - vi[2]) + vi[0])) c = !c;
        ed[j] = distancePtSegSqr2D(pt, vj, vi, &et[j]);
    }
    return c;
}

/// 点到线段的 xz 距离平方，t 是最近点在线段上的参数
pub fn distancePtSegSqr2D(pt: Vec3d, p: Vec3d, q: Vec3d, t: *f64) f64 {
    const pqx = q[0] - p[0];
    const pqz = q[2] - p[2];
    var dx = pt[0] - p[0];
    var dz = pt[2] - p[2];
    const d = pqx * pqx + pqz * pqz;
    t.* = pqx * dx + pqz * dz;
    if (d > 0) t.* /= d;
    if (t.* < 0) t.* = 0 else if (t.* > 1) t.* = 1;
    dx = p[0] + t.* * pqx - pt[0];
    dz = p[2] + t.* * pqz - pt[2];
    return dx * dx + dz * dz;
}

/// 多边形顶点的平均值
pub fn calcPolyCenter(idx: []const u16, verts: []const f64) Vec3d {
    var tc: Vec3d = .{ 0, 0, 0 };
    for (idx) |i| tc += vert(verts, i);
    const s = 1.0 / @as(f64, @floatFromInt(idx.len));
    return math.scale(tc, s);
}

fn projectPoly(axis: Vec3d, poly: []const f64, npoly: usize) [2]f64 {
    var rmin = vdot2D(axis, vert(poly, 0));
    var rmax = rmin;
    for (1..npoly) |i| {
        const d = vdot2D(axis, vert(poly, i));
        rmin = @min(rmin, d);
        rmax = @max(rmax, d);
    }
    return .{ rmin, rmax };
}

/// 两个凸多边形在 xz 平面上重叠吗（分离轴）
pub fn overlapPolyPoly2D(polya: []const f64, npolya: usize, polyb: []const f64, npolyb: usize) bool {
    const eps = 1e-4;
    for ([2][]const f64{ polya, polyb }, [2]usize{ npolya, npolyb }) |poly, npoly| {
        var j = npoly - 1;
        for (0..npoly) |i| {
            defer j = i;
            const va = vert(poly, j);
            const vb = vert(poly, i);
            const n: Vec3d = .{ vb[2] - va[2], 0, -(vb[0] - va[0]) };
            const a = projectPoly(n, polya, npolya);
            const b = projectPoly(n, polyb, npolyb);
            // 找到分离轴
            if ((a[0] + eps) > b[1] or (a[1] - eps) < b[0]) return false;
        }
    }
    return true;
}

pub fn nextPow2(v_in: u32) u32 {
    var v = v_in -% 1;
    v |= v >> 1;
    v |= v >> 2;
    v |= v >> 4;
    v |= v >> 8;
    v |= v >> 16;
    return v +% 1;
}

pub fn ilog2(v_in: u32) u32 {
    var v = v_in;
    var r: u32 = @as(u32, @intFromBool(v > 0xffff)) << 4;
    v >>= @intCast(r);
    var shift: u32 = @as(u32, @intFromBool(v > 0xff)) << 3;
    v >>= @intCast(shift);
    r |= shift;
    shift = @as(u32, @intFromBool(v > 0xf)) << 2;
    v >>= @intCast(shift);
    r |= shift;
    shift = @as(u32, @intFromBool(v > 0x3)) << 1;
    v >>= @intCast(shift);
    r |= shift;
    r |= (v >> 1);
    return r;
}

/// 向上取到 8 的倍数（瓦片数据各段的对齐；坐标是 f64）
pub fn align8(x: usize) usize {
    return (x + 7) & ~@as(usize, 7);
}

/// 相对的那一边（8 个方向）
pub fn oppositeTile(side: u32) u32 {
    return (side + 4) & 0x7;
}

/// 凸多边形里按面积均匀分布的随机点（s、t 是 [0,1) 的随机数；areas 是临时数组，长度 ≥ npts）
pub fn randomPointInConvexPoly(pts: []const f64, npts: usize, areas: []f64, s: f64, t: f64) Vec3d {
    // 各个扇形三角形的面积
    var areasum: f64 = 0.0;
    for (2..npts) |i| {
        areas[i] = triArea2D(vert(pts, 0), vert(pts, i - 1), vert(pts, i));
        areasum += @max(0.001, areas[i]);
    }
    // 按面积选三角形
    const thr = s * areasum;
    var acc: f64 = 0.0;
    var u: f64 = 1.0;
    var tri = npts - 1;
    for (2..npts) |i| {
        const dacc = areas[i];
        if (thr >= acc and thr < (acc + dacc)) {
            u = (thr - acc) / dacc;
            tri = i;
            break;
        }
        acc += dacc;
    }
    const v = @sqrt(t);
    const a = 1 - v;
    const b = (1 - u) * v;
    const c = u * v;
    const pa = vert(pts, 0);
    const pb = vert(pts, tri - 1);
    const pc = vert(pts, tri);
    return .{ a * pa[0] + b * pb[0] + c * pc[0], a * pa[1] + b * pb[1] + c * pc[1], a * pa[2] + b * pb[2] + c * pc[2] };
}

test "common：ilog2 / nextPow2 / 三角形最近点" {
    try std.testing.expectEqual(@as(u32, 16), nextPow2(9));
    try std.testing.expectEqual(@as(u32, 4), ilog2(16));
    try std.testing.expectEqual(@as(u32, 0), ilog2(1));
    const c = closestPtPointTriangle(.{ 0.25, 5, 0.25 }, .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 1 });
    try std.testing.expectEqual(Vec3d{ 0.25, 0, 0.25 }, c);
    try std.testing.expectEqual(@as(?f64, 2), closestHeightPointTriangle(.{ 0.2, 0, 0.2 }, .{ 0, 2, 0 }, .{ 0, 2, 1 }, .{ 1, 2, 0 }));
}
