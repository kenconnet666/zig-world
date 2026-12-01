//! Detour 的向量和几何小工具（上游 DetourCommon）。向量是引擎的 `math.Vec3`（`@Vector(3, Real)`，用户 2026-12-01 定；点积这类按分量写明顺序、不用 @reduce，结果和以前逐位一样）；顶点数组是 `[]Real`（每 3 个一组），用 `vert` 取。
//! 运算的顺序和上游一样（不合并乘加），和 C++ 版对照时 Real 结果能逐位比。
//! 移植自 recastnavigation 9f4ce64 Detour/Include/DetourCommon.h、Detour/Source/DetourCommon.cpp（zlib）。
const std = @import("std");

pub const Real = @import("../real.zig").Real;
pub const V3 = @import("../real.zig").V3;
pub const flt_max = std.math.floatMax(Real);

/// 第 i 个分量（i 是运行时的值时用；向量只能用编译期的下标）
pub fn comp(v: V3, i: usize) Real {
    const a: [3]Real = v;
    return a[i];
}

/// 顶点数组里第 i 个顶点
pub fn vert(verts: []const Real, i: usize) V3 {
    return verts[i * 3 ..][0..3].*;
}

pub fn vcross(v1: V3, v2: V3) V3 {
    return .{ v1[1] * v2[2] - v1[2] * v2[1], v1[2] * v2[0] - v1[0] * v2[2], v1[0] * v2[1] - v1[1] * v2[0] };
}
pub fn vdot(v1: V3, v2: V3) Real {
    return v1[0] * v2[0] + v1[1] * v2[1] + v1[2] * v2[2];
}
/// v1 + v2 * s
pub fn vmad(v1: V3, v2: V3, s: Real) V3 {
    return .{ v1[0] + v2[0] * s, v1[1] + v2[1] * s, v1[2] + v2[2] * s };
}
pub fn vlerp(v1: V3, v2: V3, t: Real) V3 {
    return .{ v1[0] + (v2[0] - v1[0]) * t, v1[1] + (v2[1] - v1[1]) * t, v1[2] + (v2[2] - v1[2]) * t };
}
pub fn vadd(v1: V3, v2: V3) V3 {
    return .{ v1[0] + v2[0], v1[1] + v2[1], v1[2] + v2[2] };
}
pub fn vsub(v1: V3, v2: V3) V3 {
    return .{ v1[0] - v2[0], v1[1] - v2[1], v1[2] - v2[2] };
}
pub fn vscale(v: V3, t: Real) V3 {
    return .{ v[0] * t, v[1] * t, v[2] * t };
}
pub fn vmin(a: V3, b: V3) V3 {
    return .{ @min(a[0], b[0]), @min(a[1], b[1]), @min(a[2], b[2]) };
}
pub fn vmax(a: V3, b: V3) V3 {
    return .{ @max(a[0], b[0]), @max(a[1], b[1]), @max(a[2], b[2]) };
}
pub fn vlen(v: V3) Real {
    return @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
}
pub fn vlenSqr(v: V3) Real {
    return v[0] * v[0] + v[1] * v[1] + v[2] * v[2];
}
pub fn vdist(v1: V3, v2: V3) Real {
    return @sqrt(vdistSqr(v1, v2));
}
pub fn vdistSqr(v1: V3, v2: V3) Real {
    const dx = v2[0] - v1[0];
    const dy = v2[1] - v1[1];
    const dz = v2[2] - v1[2];
    return dx * dx + dy * dy + dz * dz;
}
pub fn vdist2D(v1: V3, v2: V3) Real {
    return @sqrt(vdist2DSqr(v1, v2));
}
pub fn vdist2DSqr(v1: V3, v2: V3) Real {
    const dx = v2[0] - v1[0];
    const dz = v2[2] - v1[2];
    return dx * dx + dz * dz;
}
pub fn vnormalize(v: V3) V3 {
    const d = 1.0 / @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    return .{ v[0] * d, v[1] * d, v[2] * d };
}
/// 两点近似重合（距离 < 1/16384）
pub fn vequal(p0: V3, p1: V3) bool {
    const thr = (1.0 / 16384.0) * (1.0 / 16384.0);
    return vdistSqr(p0, p1) < thr;
}
pub fn visfinite(v: V3) bool {
    return std.math.isFinite(v[0]) and std.math.isFinite(v[1]) and std.math.isFinite(v[2]);
}
pub fn visfinite2D(v: V3) bool {
    return std.math.isFinite(v[0]) and std.math.isFinite(v[2]);
}
pub fn vdot2D(u: V3, v: V3) Real {
    return u[0] * v[0] + u[2] * v[2];
}
/// xz 平面上的垂直积（uz·vx − ux·vz）
pub fn vperp2D(u: V3, v: V3) Real {
    return u[2] * v[0] - u[0] * v[2];
}

/// 三角形 ABC 在 xz 平面上的有向面积的两倍（正：C 在 AB 左边、按 Detour 的绕向）
pub fn triArea2D(a: V3, b: V3, c: V3) Real {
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

pub fn overlapBounds(amin: V3, amax: V3, bmin: V3, bmax: V3) bool {
    inline for (0..3) |k| {
        if (amin[k] > bmax[k] or amax[k] < bmin[k]) return false;
    }
    return true;
}

/// 三角形上离 p 最近的点（Ericson 的分区法）
pub fn closestPtPointTriangle(p: V3, a: V3, b: V3, c: V3) V3 {
    const ab = vsub(b, a);
    const ac = vsub(c, a);
    const ap = vsub(p, a);
    const d1 = vdot(ab, ap);
    const d2 = vdot(ac, ap);
    if (d1 <= 0.0 and d2 <= 0.0) return a;
    const bp = vsub(p, b);
    const d3 = vdot(ab, bp);
    const d4 = vdot(ac, bp);
    if (d3 >= 0.0 and d4 <= d3) return b;
    const vc = d1 * d4 - d3 * d2;
    if (vc <= 0.0 and d1 >= 0.0 and d3 <= 0.0) {
        const v = d1 / (d1 - d3);
        return .{ a[0] + v * ab[0], a[1] + v * ab[1], a[2] + v * ab[2] };
    }
    const cp = vsub(p, c);
    const d5 = vdot(ab, cp);
    const d6 = vdot(ac, cp);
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
pub fn closestHeightPointTriangle(p: V3, a: V3, b: V3, c: V3) ?Real {
    const eps = 1e-6;
    const v0 = vsub(c, a);
    const v1 = vsub(b, a);
    const v2 = vsub(p, a);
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

pub const SegPolyHit = struct { tmin: Real, tmax: Real, seg_min: i32, seg_max: i32 };

/// 线段 p0-p1 和凸多边形在 xz 平面上的相交区间（Cyrus-Beck）；不相交时 null
pub fn intersectSegmentPoly2D(p0: V3, p1: V3, verts: []const Real, nverts: usize) ?SegPolyHit {
    const eps = 0.000001;
    var r: SegPolyHit = .{ .tmin = 0, .tmax = 1, .seg_min = -1, .seg_max = -1 };
    const dir = vsub(p1, p0);
    var j = nverts - 1;
    for (0..nverts) |i| {
        defer j = i;
        const edge = vsub(vert(verts, i), vert(verts, j));
        const diff = vsub(p0, vert(verts, j));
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

fn vperpXZ(a: V3, b: V3) Real {
    return a[0] * b[2] - a[2] * b[0];
}

/// 两条线段（直线）在 xz 平面上的交点参数；平行时 null
pub fn intersectSegSeg2D(ap: V3, aq: V3, bp: V3, bq: V3) ?struct { s: Real, t: Real } {
    const u = vsub(aq, ap);
    const v = vsub(bq, bp);
    const w = vsub(ap, bp);
    const d = vperpXZ(u, v);
    if (@abs(d) < 1e-6) return null;
    return .{ .s = vperpXZ(v, w) / d, .t = vperpXZ(u, w) / d };
}

/// 点在凸多边形里（xz 平面）
pub fn pointInPolygon(pt: V3, verts: []const Real, nverts: usize) bool {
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
pub fn distancePtPolyEdgesSqr(pt: V3, verts: []const Real, nverts: usize, ed: []Real, et: []Real) bool {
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
pub fn distancePtSegSqr2D(pt: V3, p: V3, q: V3, t: *Real) Real {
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
pub fn calcPolyCenter(idx: []const u16, verts: []const Real) V3 {
    var tc: V3 = .{ 0, 0, 0 };
    for (idx) |i| tc = vadd(tc, vert(verts, i));
    const s = 1.0 / @as(Real, @floatFromInt(idx.len));
    return vscale(tc, s);
}

fn projectPoly(axis: V3, poly: []const Real, npoly: usize) [2]Real {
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
pub fn overlapPolyPoly2D(polya: []const Real, npolya: usize, polyb: []const Real, npolyb: usize) bool {
    const eps = 1e-4;
    for ([2][]const Real{ polya, polyb }, [2]usize{ npolya, npolyb }) |poly, npoly| {
        var j = npoly - 1;
        for (0..npoly) |i| {
            defer j = i;
            const va = vert(poly, j);
            const vb = vert(poly, i);
            const n: V3 = .{ vb[2] - va[2], 0, -(vb[0] - va[0]) };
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
pub fn randomPointInConvexPoly(pts: []const Real, npts: usize, areas: []Real, s: Real, t: Real) V3 {
    // 各个扇形三角形的面积
    var areasum: Real = 0.0;
    for (2..npts) |i| {
        areas[i] = triArea2D(vert(pts, 0), vert(pts, i - 1), vert(pts, i));
        areasum += @max(0.001, areas[i]);
    }
    // 按面积选三角形
    const thr = s * areasum;
    var acc: Real = 0.0;
    var u: Real = 1.0;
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
    try std.testing.expectEqual(V3{ 0.25, 0, 0.25 }, c);
    try std.testing.expectEqual(@as(?Real, 2), closestHeightPointTriangle(.{ 0.2, 0, 0.2 }, .{ 0, 2, 0 }, .{ 0, 2, 1 }, .{ 1, 2, 0 }));
}
