//! 细节网格（上游 RecastMeshDetail.cpp）：多边形网格只有格精度的高度，这里给每个多边形在高度场上采样，
//! 边上按 sample_dist 加点、里面按误差逐个加采样点，Delaunay 三角化，得到贴地的细节三角形（寻路时求高度用）。
//! 移植自 recastnavigation 9f4ce64 Recast/Source/RecastMeshDetail.cpp（zlib）。
const std = @import("std");
const hf_mod = @import("heightfield.zig");
const mesh_mod = @import("mesh.zig");
const Allocator = std.mem.Allocator;
const CompactHeightfield = hf_mod.CompactHeightfield;
const PolyMesh = mesh_mod.PolyMesh;
const List = std.ArrayList(i32);
const flt_max = std.math.floatMax(f32);

const unset_height: u16 = 0xffff;

/// 细节网格（世界坐标；上游 rcPolyMeshDetail）
pub const PolyMeshDetail = struct {
    /// 每个多边形 4 个数：顶点起点、顶点数、三角形起点、三角形数
    meshes: []u32 = &.{},
    /// 顶点 [3 × nverts]
    verts: []f32 = &.{},
    /// 三角形 [4 × ntris]：3 个顶点（相对这个多边形的顶点起点）和边标志（每条边 2 位，detail_edge_boundary 是在多边形边上）
    tris: []u8 = &.{},

    pub fn nmeshes(d: PolyMeshDetail) usize {
        return d.meshes.len / 4;
    }
    pub fn nverts(d: PolyMeshDetail) usize {
        return d.verts.len / 3;
    }
    pub fn ntris(d: PolyMeshDetail) usize {
        return d.tris.len / 4;
    }

    pub fn deinit(d: *PolyMeshDetail, gpa: Allocator) void {
        gpa.free(d.meshes);
        gpa.free(d.verts);
        gpa.free(d.tris);
        d.* = undefined;
    }
};

/// 细节三角形的边在原多边形的边上（和 Detour 的 DT_DETAIL_EDGE_BOUNDARY 一致）
pub const detail_edge_boundary = 0x1;

/// 一个多边形范围里的高度（上游 rcHeightPatch）
const HeightPatch = struct {
    data: []u16,
    xmin: i32 = 0,
    ymin: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,

    fn cells(hp: HeightPatch) []u16 {
        return hp.data[0..@intCast(hp.width * hp.height)];
    }
};

fn vdot2(a: []const f32, b: []const f32) f32 {
    return a[0] * b[0] + a[2] * b[2];
}
fn vdistSq2(p: []const f32, q: []const f32) f32 {
    const dx = q[0] - p[0];
    const dy = q[2] - p[2];
    return dx * dx + dy * dy;
}
fn vdist2(p: []const f32, q: []const f32) f32 {
    return @sqrt(vdistSq2(p, q));
}
fn vcross2(p1: []const f32, p2: []const f32, p3: []const f32) f32 {
    const u_1 = p2[0] - p1[0];
    const v_1 = p2[2] - p1[2];
    const u_2 = p3[0] - p1[0];
    const v_2 = p3[2] - p1[2];
    return u_1 * v_2 - v_1 * u_2;
}
fn vsub(a: []const f32, b: []const f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

/// 外接圆（相对 p1 算，精度好些；共线时返回 false）
fn circumCircle(p1: []const f32, p2: []const f32, p3: []const f32, c: *[3]f32, r: *f32) bool {
    const eps = 1e-6;
    const v1 = [3]f32{ 0, 0, 0 };
    const v2 = vsub(p2, p1);
    const v3 = vsub(p3, p1);
    const cp = vcross2(&v1, &v2, &v3);
    if (@abs(cp) > eps) {
        const v1_sq = vdot2(&v1, &v1);
        const v2_sq = vdot2(&v2, &v2);
        const v3_sq = vdot2(&v3, &v3);
        c[0] = (v1_sq * (v2[2] - v3[2]) + v2_sq * (v3[2] - v1[2]) + v3_sq * (v1[2] - v2[2])) / (2 * cp);
        c[1] = 0;
        c[2] = (v1_sq * (v3[0] - v2[0]) + v2_sq * (v1[0] - v3[0]) + v3_sq * (v2[0] - v1[0])) / (2 * cp);
        r.* = vdist2(c, &v1);
        c.* = .{ c[0] + p1[0], c[1] + p1[1], c[2] + p1[2] };
        return true;
    }
    c.* = p1[0..3].*;
    r.* = 0;
    return false;
}

/// 点在三角形的 xz 投影里时，到三角形的竖直距离；不在时 flt_max
fn distPtTri(p: []const f32, a: []const f32, b: []const f32, c: []const f32) f32 {
    const v0 = vsub(c, a);
    const v1 = vsub(b, a);
    const v2 = vsub(p, a);
    const dot00 = vdot2(&v0, &v0);
    const dot01 = vdot2(&v0, &v1);
    const dot02 = vdot2(&v0, &v2);
    const dot11 = vdot2(&v1, &v1);
    const dot12 = vdot2(&v1, &v2);
    // 重心坐标
    const inv_denom = 1.0 / (dot00 * dot11 - dot01 * dot01);
    const u = (dot11 * dot02 - dot01 * dot12) * inv_denom;
    const v = (dot00 * dot12 - dot01 * dot02) * inv_denom;
    const eps = 1e-4;
    if (u >= -eps and v >= -eps and (u + v) <= 1 + eps) {
        const y = a[1] + v0[1] * u + v1[1] * v;
        return @abs(y - p[1]);
    }
    return flt_max;
}

/// 点到线段距离的平方（3D）
fn distancePtSeg(pt: []const f32, p: []const f32, q: []const f32) f32 {
    const pqx = q[0] - p[0];
    const pqy = q[1] - p[1];
    const pqz = q[2] - p[2];
    var dx = pt[0] - p[0];
    var dy = pt[1] - p[1];
    var dz = pt[2] - p[2];
    const d = pqx * pqx + pqy * pqy + pqz * pqz;
    var t = pqx * dx + pqy * dy + pqz * dz;
    if (d > 0) t /= d;
    if (t < 0) t = 0 else if (t > 1) t = 1;
    dx = p[0] + t * pqx - pt[0];
    dy = p[1] + t * pqy - pt[1];
    dz = p[2] + t * pqz - pt[2];
    return dx * dx + dy * dy + dz * dz;
}

/// 点到线段距离的平方（xz）
fn distancePtSeg2d(pt: []const f32, p: []const f32, q: []const f32) f32 {
    const pqx = q[0] - p[0];
    const pqz = q[2] - p[2];
    var dx = pt[0] - p[0];
    var dz = pt[2] - p[2];
    const d = pqx * pqx + pqz * pqz;
    var t = pqx * dx + pqz * dz;
    if (d > 0) t /= d;
    if (t < 0) t = 0 else if (t > 1) t = 1;
    dx = p[0] + t * pqx - pt[0];
    dz = p[2] + t * pqz - pt[2];
    return dx * dx + dz * dz;
}

/// 点到三角网的最近竖直距离；投影不落在任何三角形里时 -1
fn distToTriMesh(p: []const f32, verts: []const f32, tris: []const i32) f32 {
    var dmin: f32 = flt_max;
    var i: usize = 0;
    while (i < tris.len) : (i += 4) {
        const va = verts[@as(usize, @intCast(tris[i])) * 3 ..];
        const vb = verts[@as(usize, @intCast(tris[i + 1])) * 3 ..];
        const vc = verts[@as(usize, @intCast(tris[i + 2])) * 3 ..];
        const d = distPtTri(p, va, vb, vc);
        if (d < dmin) dmin = d;
    }
    if (dmin == flt_max) return -1;
    return dmin;
}

/// 点到多边形边的 xz 距离（平方），在多边形里面时取负
fn distToPoly(nvert: usize, verts: []const f32, p: []const f32) f32 {
    var dmin: f32 = flt_max;
    var c = false;
    var j = nvert - 1;
    for (0..nvert) |i| {
        defer j = i;
        const vi = verts[i * 3 ..];
        const vj = verts[j * 3 ..];
        if (((vi[2] > p[2]) != (vj[2] > p[2])) and (p[0] < (vj[0] - vi[0]) * (p[2] - vi[2]) / (vj[2] - vi[2]) + vi[0])) c = !c;
        dmin = @min(dmin, distancePtSeg2d(p, vj, vi));
    }
    return if (c) -dmin else dmin;
}

fn clampI(v: i32, mn: i32, mx: i32) i32 {
    return if (v < mn) mn else if (v > mx) mx else v;
}

/// 采样点的高度（格单位）。格里没高度时按螺旋找最近一圈里高度最接近的（上游 getHeight）
fn getHeight(fx: f32, fy: f32, fz: f32, ics: f32, ch: f32, radius: i32, hp: HeightPatch) u16 {
    var ix: i32 = @intFromFloat(@floor(fx * ics + 0.01));
    var iz: i32 = @intFromFloat(@floor(fz * ics + 0.01));
    ix = clampI(ix - hp.xmin, 0, hp.width - 1);
    iz = clampI(iz - hp.ymin, 0, hp.height - 1);
    var h = hp.data[@intCast(ix + iz * hp.width)];
    if (h != unset_height) return h;
    // 一圈一圈往外找；某一圈找到了就不再往外
    var x: i32 = 1;
    var z: i32 = 0;
    var dx: i32 = 1;
    var dz: i32 = 0;
    const max_size = radius * 2 + 1;
    const max_iter = max_size * max_size - 1;
    var next_ring_iter_start: i32 = 8;
    var next_ring_iters: i32 = 16;
    var dmin: f32 = flt_max;
    var i: i32 = 0;
    while (i < max_iter) : (i += 1) {
        const nx = ix + x;
        const nz = iz + z;
        if (nx >= 0 and nz >= 0 and nx < hp.width and nz < hp.height) {
            const nh = hp.data[@intCast(nx + nz * hp.width)];
            if (nh != unset_height) {
                const d = @abs(@as(f32, @floatFromInt(nh)) * ch - fy);
                if (d < dmin) {
                    h = nh;
                    dmin = d;
                }
            }
        }
        if (i + 1 == next_ring_iter_start) {
            if (h != unset_height) break;
            next_ring_iter_start += next_ring_iters;
            next_ring_iters += 8;
        }
        if ((x == z) or ((x < 0) and (x == -z)) or ((x > 0) and (x == 1 - z))) {
            const tmp = dx;
            dx = -dz;
            dz = tmp;
        }
        x += dx;
        z += dz;
    }
    return h;
}

const ev_undef: i32 = -1;
const ev_hull: i32 = -2;

fn findEdge(edges: []const i32, nedges: usize, s: i32, t: i32) i32 {
    for (0..nedges) |i| {
        const e = edges[i * 4 ..];
        if ((e[0] == s and e[1] == t) or (e[0] == t and e[1] == s)) return @intCast(i);
    }
    return ev_undef;
}

/// 加一条边（已有或满了时不加；满了上游只记日志）
fn addEdge(edges: []i32, nedges: *usize, s: i32, t: i32, l: i32, r: i32) void {
    if (nedges.* >= edges.len / 4) return;
    if (findEdge(edges, nedges.*, s, t) == ev_undef) {
        edges[nedges.* * 4 ..][0..4].* = .{ s, t, l, r };
        nedges.* += 1;
    }
}

fn updateLeftFace(e: []i32, s: i32, t: i32, f: i32) void {
    if (e[0] == s and e[1] == t and e[2] == ev_undef) {
        e[2] = f;
    } else if (e[1] == s and e[0] == t and e[3] == ev_undef) {
        e[3] = f;
    }
}

fn overlapSegSeg2d(a: []const f32, b: []const f32, c: []const f32, d: []const f32) bool {
    const a1 = vcross2(a, b, d);
    const a2 = vcross2(a, b, c);
    if (a1 * a2 < 0.0) {
        const a3 = vcross2(c, d, a);
        const a4 = a3 + a2 - a1;
        if (a3 * a4 < 0.0) return true;
    }
    return false;
}

fn overlapEdges(pts: []const f32, edges: []const i32, nedges: usize, s1: i32, t1: i32) bool {
    for (0..nedges) |i| {
        const s0 = edges[i * 4];
        const t0 = edges[i * 4 + 1];
        // 相同或相接的边不算重叠
        if (s0 == s1 or s0 == t1 or t0 == s1 or t0 == t1) continue;
        if (overlapSegSeg2d(pt3(pts, s0), pt3(pts, t0), pt3(pts, s1), pt3(pts, t1))) return true;
    }
    return false;
}

fn pt3(pts: []const f32, i: i32) []const f32 {
    return pts[@as(usize, @intCast(i)) * 3 ..];
}

/// 补全边 e 左边的三角形：找左边外接圆最小的点（上游 completeFacet）
fn completeFacet(pts: []const f32, npts: usize, edges: []i32, nedges: *usize, nfaces: *i32, e_in: usize) void {
    const eps = 1e-5;
    const edge = edges[e_in * 4 ..];
    var s: i32 = undefined;
    var t: i32 = undefined;
    if (edge[2] == ev_undef) {
        s = edge[0];
        t = edge[1];
    } else if (edge[3] == ev_undef) {
        s = edge[1];
        t = edge[0];
    } else {
        return; // 已经补全了
    }
    // 边左边最好的点
    var pt: usize = npts;
    var c = [3]f32{ 0, 0, 0 };
    var r: f32 = -1;
    for (0..npts) |u| {
        const ui: i32 = @intCast(u);
        if (ui == s or ui == t) continue;
        if (vcross2(pt3(pts, s), pt3(pts, t), pts[u * 3 ..]) > eps) {
            if (r < 0) {
                // 还没有圆，先算
                pt = u;
                _ = circumCircle(pt3(pts, s), pt3(pts, t), pts[u * 3 ..], &c, &r);
                continue;
            }
            const d = vdist2(&c, pts[u * 3 ..]);
            const tol = 0.001;
            if (d > r * (1 + tol)) {
                continue; // 在圆外
            } else if (d < r * (1 - tol)) {
                // 在圆里，换成这个点
                pt = u;
                _ = circumCircle(pt3(pts, s), pt3(pts, t), pts[u * 3 ..], &c, &r);
            } else {
                // 差不多在圆上：s-u、t-u 不能和已有的边交叉
                if (overlapEdges(pts, edges, nedges.*, s, ui)) continue;
                if (overlapEdges(pts, edges, nedges.*, t, ui)) continue;
                pt = u;
                _ = circumCircle(pt3(pts, s), pt3(pts, t), pts[u * 3 ..], &c, &r);
            }
        }
    }
    if (pt < npts) {
        const pti: i32 = @intCast(pt);
        updateLeftFace(edges[e_in * 4 ..], s, t, nfaces.*);
        var e = findEdge(edges, nedges.*, pti, s);
        if (e == ev_undef) addEdge(edges, nedges, pti, s, nfaces.*, ev_undef) else updateLeftFace(edges[@as(usize, @intCast(e)) * 4 ..], pti, s, nfaces.*);
        e = findEdge(edges, nedges.*, t, pti);
        if (e == ev_undef) addEdge(edges, nedges, t, pti, nfaces.*, ev_undef) else updateLeftFace(edges[@as(usize, @intCast(e)) * 4 ..], t, pti, nfaces.*);
        nfaces.* += 1;
    } else {
        updateLeftFace(edges[e_in * 4 ..], s, t, ev_hull);
    }
}

/// 给定外壳的 Delaunay 三角化（逐条边补全三角形；上游 delaunayHull）
fn delaunayHull(gpa: Allocator, npts: usize, pts: []const f32, hull: []const i32, tris: *List, edges: *List) Allocator.Error!void {
    var nfaces: i32 = 0;
    var nedges: usize = 0;
    const max_edges = npts * 10;
    try edges.resize(gpa, max_edges * 4);
    const e = edges.items;
    var j = hull.len - 1;
    for (0..hull.len) |i| {
        defer j = i;
        addEdge(e, &nedges, hull[j], hull[i], ev_hull, ev_undef);
    }
    var current: usize = 0;
    while (current < nedges) : (current += 1) {
        if (e[current * 4 + 2] == ev_undef) completeFacet(pts, npts, e, &nedges, &nfaces, current);
        if (e[current * 4 + 3] == ev_undef) completeFacet(pts, npts, e, &nedges, &nfaces, current);
    }
    // 由边拼三角形
    try tris.resize(gpa, @as(usize, @intCast(nfaces)) * 4);
    @memset(tris.items, -1);
    for (0..nedges) |i| {
        const ed = e[i * 4 ..];
        if (ed[3] >= 0) {
            // 左边的面
            const t = tris.items[@as(usize, @intCast(ed[3])) * 4 ..];
            if (t[0] == -1) {
                t[0] = ed[0];
                t[1] = ed[1];
            } else if (t[0] == ed[1]) {
                t[2] = ed[0];
            } else if (t[1] == ed[0]) {
                t[2] = ed[1];
            }
        }
        if (ed[2] >= 0) {
            // 右边的面
            const t = tris.items[@as(usize, @intCast(ed[2])) * 4 ..];
            if (t[0] == -1) {
                t[0] = ed[1];
                t[1] = ed[0];
            } else if (t[0] == ed[0]) {
                t[2] = ed[1];
            } else if (t[1] == ed[1]) {
                t[2] = ed[0];
            }
        }
    }
    // 去掉没拼完整的面（最后一个挪过来；上游记警告）
    var i: usize = 0;
    while (i < tris.items.len / 4) {
        const t = tris.items[i * 4 ..][0..4];
        if (t[0] == -1 or t[1] == -1 or t[2] == -1) {
            const n = tris.items.len;
            t.* = tris.items[n - 4 ..][0..4].*;
            tris.shrinkRetainingCapacity(n - 4);
        } else {
            i += 1;
        }
    }
}

/// 多边形的最小宽度（每条边到最远顶点的距离里取最小）
fn polyMinExtent(verts: []const f32, nverts: usize) f32 {
    var min_dist: f32 = flt_max;
    for (0..nverts) |i| {
        const ni = (i + 1) % nverts;
        const p1 = verts[i * 3 ..];
        const p2 = verts[ni * 3 ..];
        var max_edge_dist: f32 = 0;
        for (0..nverts) |j| {
            if (j == i or j == ni) continue;
            max_edge_dist = @max(max_edge_dist, distancePtSeg2d(verts[j * 3 ..], p1, p2));
        }
        min_dist = @min(min_dist, max_edge_dist);
    }
    return @sqrt(min_dist);
}

fn prev(i: usize, n: usize) usize {
    return if (i >= 1) i - 1 else n - 1;
}
fn next(i: usize, n: usize) usize {
    return if (i + 1 < n) i + 1 else 0;
}

/// 没有内部点时外壳的三角化：从周长最短的耳朵开始，左右两头哪边三角形周长短就往哪边推（上游 triangulateHull）
fn triangulateHull(gpa: Allocator, verts: []const f32, hull: []const i32, nin: usize, tris: *List) Allocator.Error!void {
    const nhull = hull.len;
    var start: usize = 0;
    var left: usize = 1;
    var right: usize = nhull - 1;
    var dmin: f32 = flt_max;
    for (0..nhull) |i| {
        // 耳朵的中间顶点要是原多边形的顶点（别的是边上加的点）
        if (hull[i] >= nin) continue;
        const pi = prev(i, nhull);
        const ni = next(i, nhull);
        const pv = pt3(verts, hull[pi]);
        const cv = pt3(verts, hull[i]);
        const nv = pt3(verts, hull[ni]);
        const d = vdist2(pv, cv) + vdist2(cv, nv) + vdist2(nv, pv);
        if (d < dmin) {
            start = i;
            left = ni;
            right = pi;
            dmin = d;
        }
    }
    try tris.appendSlice(gpa, &.{ hull[start], hull[left], hull[right], 0 });
    while (next(left, nhull) != right) {
        const nleft = next(left, nhull);
        const nright = prev(right, nhull);
        const cvleft = pt3(verts, hull[left]);
        const nvleft = pt3(verts, hull[nleft]);
        const cvright = pt3(verts, hull[right]);
        const nvright = pt3(verts, hull[nright]);
        const dleft = vdist2(cvleft, nvleft) + vdist2(nvleft, cvright);
        const dright = vdist2(cvright, nvright) + vdist2(cvleft, nvright);
        if (dleft < dright) {
            try tris.appendSlice(gpa, &.{ hull[left], hull[nleft], hull[right], 0 });
            left = nleft;
        } else {
            try tris.appendSlice(gpa, &.{ hull[left], hull[nright], hull[right], 0 });
            right = nright;
        }
    }
}

/// 采样点的抖动（打破网格对称造成的坏三角形）
fn jitterX(i: usize) f32 {
    const h = (@as(u32, @truncate(i)) *% 0x8da6b343) & 0xffff;
    return (@as(f32, @floatFromInt(h)) / 65535.0 * 2.0) - 1.0;
}
fn jitterY(i: usize) f32 {
    const h = (@as(u32, @truncate(i)) *% 0xd8163841) & 0xffff;
    return (@as(f32, @floatFromInt(h)) / 65535.0 * 2.0) - 1.0;
}

fn onHull(a: i32, b: i32, hull: []const i32) bool {
    // 内部采样点都排在外壳之后
    if (a >= hull.len or b >= hull.len) return false;
    var j = hull.len - 1;
    for (0..hull.len) |i| {
        defer j = i;
        if (a == hull[j] and b == hull[i]) return true;
    }
    return false;
}

/// 标出在外壳上的三角形边
fn setTriFlags(tris: []i32, hull: []const i32) void {
    var i: usize = 0;
    while (i < tris.len) : (i += 4) {
        const a = tris[i];
        const b = tris[i + 1];
        const c = tris[i + 2];
        var flags: i32 = 0;
        if (onHull(a, b, hull)) flags |= detail_edge_boundary << 0;
        if (onHull(b, c, hull)) flags |= detail_edge_boundary << 2;
        if (onHull(c, a, hull)) flags |= detail_edge_boundary << 4;
        tris[i + 3] = flags;
    }
}

const max_verts = 127;
/// Delaunay 三角形最多 2n-2-k 个
const max_tris = 255;
const max_verts_per_edge = 32;

const Scratch = struct {
    tris: List = .empty,
    edges: List = .empty,
    samples: List = .empty,
    queue: List = .empty,

    fn deinit(s: *Scratch, gpa: Allocator) void {
        s.tris.deinit(gpa);
        s.edges.deinit(gpa);
        s.samples.deinit(gpa);
        s.queue.deinit(gpa);
    }
};

/// 一个多边形的细节网格（局部坐标；上游 buildPolyDetail）。返回顶点数，三角形在 scratch.tris
fn buildPolyDetail(gpa: Allocator, in: []const f32, nin: usize, sample_dist: f32, sample_max_error: f32, height_search_radius: i32, chf: *const CompactHeightfield, hp: HeightPatch, verts: *[256 * 3]f32, scratch: *Scratch) Allocator.Error!usize {
    var edge: [(max_verts_per_edge + 1) * 3]f32 = undefined;
    var hull: [max_verts]i32 = undefined;
    var nhull: usize = 0;
    var nverts = nin;
    @memcpy(verts[0 .. nin * 3], in[0 .. nin * 3]);
    const tris = &scratch.tris;
    scratch.edges.clearRetainingCapacity();
    tris.clearRetainingCapacity();
    const cs = chf.cs;
    const ics = 1.0 / cs;
    const min_extent = polyMinExtent(verts, nverts);

    // 边上加点（单独一遍，保证相邻多边形共边上的高度一致）
    if (sample_dist > 0) {
        var j = nin - 1;
        for (0..nin) |i| {
            defer j = i;
            var vj = in[j * 3 ..][0..3];
            var vi = in[i * 3 ..][0..3];
            var swapped = false;
            // 段的方向按字典序固定，否则相邻多边形采出来对不上
            if (@abs(vj[0] - vi[0]) < 1e-6) {
                if (vj[2] > vi[2]) {
                    std.mem.swap(*const [3]f32, &vj, &vi);
                    swapped = true;
                }
            } else if (vj[0] > vi[0]) {
                std.mem.swap(*const [3]f32, &vj, &vi);
                swapped = true;
            }
            // 沿边采样
            const dx = vi[0] - vj[0];
            const dy = vi[1] - vj[1];
            const dz = vi[2] - vj[2];
            const d = @sqrt(dx * dx + dz * dz);
            var nn: usize = 1 + @as(usize, @intFromFloat(@floor(d / sample_dist)));
            if (nn >= max_verts_per_edge) nn = max_verts_per_edge - 1;
            if (nverts + nn >= max_verts) nn = max_verts - 1 - nverts;
            for (0..nn + 1) |k| {
                // 自己定的：nn == 0（顶点满了）时上游是 0/0，这里取 0
                const u: f32 = if (nn == 0) 0 else @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(nn));
                const pos = edge[k * 3 ..][0..3];
                pos[0] = vj[0] + dx * u;
                pos[1] = vj[1] + dy * u;
                pos[2] = vj[2] + dz * u;
                pos[1] = @as(f32, @floatFromInt(getHeight(pos[0], pos[1], pos[2], ics, chf.ch, height_search_radius, hp))) * chf.ch;
            }
            // 简化采样点（误差大的留下）
            var idx: [max_verts_per_edge]usize = undefined;
            idx[0] = 0;
            idx[1] = nn;
            var nidx: usize = 2;
            var k: usize = 0;
            while (k + 1 < nidx) {
                const a = idx[k];
                const b = idx[k + 1];
                const va = edge[a * 3 ..];
                const vb = edge[b * 3 ..];
                var maxd: f32 = 0;
                var maxi: ?usize = null;
                for (a + 1..b) |m| {
                    const dev = distancePtSeg(edge[m * 3 ..], va, vb);
                    if (dev > maxd) {
                        maxd = dev;
                        maxi = m;
                    }
                }
                if (maxi != null and maxd > sample_max_error * sample_max_error) {
                    var m = nidx;
                    while (m > k) : (m -= 1) idx[m] = idx[m - 1];
                    idx[k + 1] = maxi.?;
                    nidx += 1;
                } else {
                    k += 1;
                }
            }
            hull[nhull] = @intCast(j);
            nhull += 1;
            // 新顶点
            if (swapped) {
                var kk = nidx - 2;
                while (kk > 0) : (kk -= 1) {
                    verts[nverts * 3 ..][0..3].* = edge[idx[kk] * 3 ..][0..3].*;
                    hull[nhull] = @intCast(nverts);
                    nhull += 1;
                    nverts += 1;
                }
            } else {
                for (1..nidx - 1) |kk| {
                    verts[nverts * 3 ..][0..3].* = edge[idx[kk] * 3 ..][0..3].*;
                    hull[nhull] = @intCast(nverts);
                    nhull += 1;
                    nverts += 1;
                }
            }
        }
    } else {
        // 自己定的：不在边上加点时外壳就是原多边形（上游这时 nhull = 0，triangulateHull 读越界）
        for (0..nin) |i| hull[i] = @intCast(i);
        nhull = nin;
    }
    const hull_s = hull[0..nhull];

    // 很窄（细条或小三角形）时不加内部点
    if (min_extent < sample_dist * 2) {
        try triangulateHull(gpa, verts, hull_s, nin, tris);
        setTriFlags(tris.items, hull_s);
        return nverts;
    }
    // 先三角化外壳（细长三角形用这个比 Delaunay 好）
    try triangulateHull(gpa, verts, hull_s, nin, tris);
    if (tris.items.len == 0) return nverts; // 上游记警告

    if (sample_dist > 0) {
        // 网格状的采样点
        var bmin: [3]f32 = in[0..3].*;
        var bmax: [3]f32 = in[0..3].*;
        for (1..nin) |i| {
            for (0..3) |a| {
                bmin[a] = @min(bmin[a], in[i * 3 + a]);
                bmax[a] = @max(bmax[a], in[i * 3 + a]);
            }
        }
        const x0: i32 = @intFromFloat(@floor(bmin[0] / sample_dist));
        const x1: i32 = @intFromFloat(@ceil(bmax[0] / sample_dist));
        const z0: i32 = @intFromFloat(@floor(bmin[2] / sample_dist));
        const z1: i32 = @intFromFloat(@ceil(bmax[2] / sample_dist));
        const samples = &scratch.samples;
        samples.clearRetainingCapacity();
        var z = z0;
        while (z < z1) : (z += 1) {
            var x = x0;
            while (x < x1) : (x += 1) {
                const pt = [3]f32{ @as(f32, @floatFromInt(x)) * sample_dist, (bmax[1] + bmin[1]) * 0.5, @as(f32, @floatFromInt(z)) * sample_dist };
                // 离边太近的不要
                if (distToPoly(nin, in, &pt) > -sample_dist / 2) continue;
                try samples.appendSlice(gpa, &.{ x, getHeight(pt[0], pt[1], pt[2], ics, chf.ch, height_search_radius, hp), z, 0 });
            }
        }
        // 每次加误差最大的采样点，直到都加了或误差够小
        const nsamples = samples.items.len / 4;
        for (0..nsamples) |_| {
            if (nverts >= max_verts) break;
            var bestpt = [3]f32{ 0, 0, 0 };
            var bestd: f32 = 0;
            var besti: ?usize = null;
            for (0..nsamples) |i| {
                const s = samples.items[i * 4 ..];
                if (s[3] != 0) continue; // 已经加了
                // 采样位置抖一下，去掉网格对称造成的坏三角形
                const pt = [3]f32{
                    @as(f32, @floatFromInt(s[0])) * sample_dist + jitterX(i) * cs * 0.1,
                    @as(f32, @floatFromInt(s[1])) * chf.ch,
                    @as(f32, @floatFromInt(s[2])) * sample_dist + jitterY(i) * cs * 0.1,
                };
                if (tris.items.len == 0) continue;
                const d = distToTriMesh(&pt, verts[0 .. nverts * 3], tris.items);
                if (d < 0) continue; // 没落在网格上
                if (d > bestd) {
                    bestd = d;
                    besti = i;
                    bestpt = pt;
                }
            }
            // 误差够小了
            if (bestd <= sample_max_error or besti == null) break;
            samples.items[besti.? * 4 + 3] = 1;
            verts[nverts * 3 ..][0..3].* = bestpt;
            nverts += 1;
            // 重新三角化（上游的 TODO：改成增量加点）
            scratch.edges.clearRetainingCapacity();
            tris.clearRetainingCapacity();
            try delaunayHull(gpa, nverts, verts, hull_s, tris, &scratch.edges);
        }
    }
    // 三角形太多时截掉（上游记错误）
    if (tris.items.len / 4 > max_tris) tris.shrinkRetainingCapacity(max_tris * 4);
    setTriFlags(tris.items, hull_s);
    return nverts;
}

fn push3(gpa: Allocator, queue: *List, v1: i32, v2: i32, v3: i32) Allocator.Error!void {
    try queue.appendSlice(gpa, &.{ v1, v2, v3 });
}

/// 区域里一个采样都没有时，从离多边形顶点最近的区间出发走到多边形中心，作为填高度的种子（上游 seedArrayWithPolyCenter）
fn seedArrayWithPolyCenter(gpa: Allocator, chf: *const CompactHeightfield, poly: []const u16, verts: []const u16, bs: i32, hp: HeightPatch, array: *List) Allocator.Error!void {
    // 读紧凑高度场时加上边框（多边形网格的顶点已经去掉了边框）
    const offset = [9 * 2]i32{ 0, 0, -1, -1, 0, -1, 1, -1, 1, 0, 1, 1, 0, 1, -1, 1, -1, 0 };
    var start_x: i32 = 0;
    var start_y: i32 = 0;
    var start_span: i32 = -1;
    var dmin: i32 = unset_height;
    outer: for (poly) |pv| {
        for (0..9) |k| {
            if (dmin <= 0) break :outer;
            const v = verts[@as(usize, pv) * 3 ..];
            const ax = @as(i32, v[0]) + offset[k * 2];
            const ay: i32 = v[1];
            const az = @as(i32, v[2]) + offset[k * 2 + 1];
            if (ax < hp.xmin or ax >= hp.xmin + hp.width or az < hp.ymin or az >= hp.ymin + hp.height) continue;
            const c = chf.cells[@intCast((ax + bs) + (az + bs) * chf.width)];
            var i = c.index;
            while (i < c.index + c.count and dmin > 0) : (i += 1) {
                const d: i32 = @intCast(@abs(ay - @as(i32, chf.spans[i].y)));
                if (d < dmin) {
                    start_x = ax;
                    start_y = az;
                    start_span = @intCast(i);
                    dmin = d;
                }
            }
        }
    }
    std.debug.assert(start_span != -1);
    // 多边形中心
    var pcx: i32 = 0;
    var pcy: i32 = 0;
    for (poly) |pv| {
        pcx += verts[@as(usize, pv) * 3];
        pcy += verts[@as(usize, pv) * 3 + 2];
    }
    pcx = @divTrunc(pcx, @as(i32, @intCast(poly.len)));
    pcy = @divTrunc(pcy, @as(i32, @intCast(poly.len)));

    // 用栈做深度优先走到中心（多边形是凸的，但轮廓简化后直接走可能卡住，所以要记下中间节点）
    array.clearRetainingCapacity();
    try push3(gpa, array, start_x, start_y, start_span);
    var dirs = [4]u2{ 0, 1, 2, 3 };
    const data = hp.cells();
    @memset(data, 0);
    var cx: i32 = -1;
    var cy: i32 = -1;
    var ci: i32 = -1;
    while (true) {
        if (array.items.len < 3) break; // 没走到中心（上游记警告）
        ci = array.pop().?;
        cy = array.pop().?;
        cx = array.pop().?;
        if (cx == pcx and cy == pcy) break;
        // 已经在中心的 x 上时优先往 y 方向走，否则优先 x 方向
        const direct_dir: usize = @intCast(if (cx == pcx) hf_mod.dirForOffset(0, if (pcy > cy) 1 else -1) else hf_mod.dirForOffset(if (pcx > cx) 1 else -1, 0));
        // 直接的方向最后压栈，下一轮先走它
        std.mem.swap(u2, &dirs[direct_dir], &dirs[3]);
        const cs = chf.spans[@intCast(ci)];
        for (dirs) |dir| {
            if (hf_mod.getCon(cs, dir) == hf_mod.not_connected) continue;
            const new_x = cx + hf_mod.dirOffsetX(dir);
            const new_y = cy + hf_mod.dirOffsetZ(dir);
            const hpx = new_x - hp.xmin;
            const hpy = new_y - hp.ymin;
            if (hpx < 0 or hpx >= hp.width or hpy < 0 or hpy >= hp.height) continue;
            const di: usize = @intCast(hpx + hpy * hp.width);
            if (data[di] != 0) continue;
            data[di] = 1;
            try push3(gpa, array, new_x, new_y, @as(i32, @intCast(chf.cells[@intCast((new_x + bs) + (new_y + bs) * chf.width)].index)) + hf_mod.getCon(cs, dir));
        }
        std.mem.swap(u2, &dirs[direct_dir], &dirs[3]);
    }
    array.clearRetainingCapacity();
    // getHeightData 的种子是带边框的坐标
    try push3(gpa, array, cx + bs, cy + bs, ci);
    @memset(data, 0xffff);
    data[@intCast(cx - hp.xmin + (cy - hp.ymin) * hp.width)] = chf.spans[@intCast(ci)].y;
}

/// 多边形范围里的高度：同区域的区间直接拷高度，再从区域边上广度优先往外填（上游 getHeightData）
fn getHeightData(gpa: Allocator, chf: *const CompactHeightfield, poly: []const u16, verts: []const u16, bs: i32, hp: HeightPatch, queue: *List, region: u16) Allocator.Error!void {
    queue.clearRetainingCapacity();
    const data = hp.cells();
    @memset(data, unset_height);
    var empty = true;
    // 多边形是好几个区域合成的时不能这样采（可能和那些区域的多边形重叠，采到错的高度）
    if (region != hf_mod.multiple_regs) {
        for (0..@intCast(hp.height)) |hyu| {
            const hy: i32 = @intCast(hyu);
            const y = hp.ymin + hy + bs;
            for (0..@intCast(hp.width)) |hxu| {
                const hx: i32 = @intCast(hxu);
                const x = hp.xmin + hx + bs;
                const c = chf.cells[@intCast(x + y * chf.width)];
                for (c.index..c.index + c.count) |i| {
                    const s = chf.spans[i];
                    if (s.reg != region) continue;
                    data[@intCast(hx + hy * hp.width)] = s.y;
                    empty = false;
                    // 有邻居不在这个区域时，这里是填充的起点
                    var border = false;
                    for (0..4) |d| {
                        const dir: u2 = @intCast(d);
                        if (hf_mod.getCon(s, dir) != hf_mod.not_connected) {
                            const ai = chf.neighbor(x, y, s, dir);
                            if (chf.spans[ai].reg != region) {
                                border = true;
                                break;
                            }
                        }
                    }
                    if (border) try push3(gpa, queue, x, y, @intCast(i));
                    break;
                }
            }
        }
    }
    // 多边形里没有这个区域的区间（少见），或者可能重叠：从中心出发
    if (empty) try seedArrayWithPolyCenter(gpa, chf, poly, verts, bs, hp, queue);

    // 种子在多边形中间，广度优先采高度不会走到重叠的多边形上去
    const retract_size = 256;
    var head: usize = 0;
    while (head * 3 < queue.items.len) {
        const cx = queue.items[head * 3];
        const cy = queue.items[head * 3 + 1];
        const ci = queue.items[head * 3 + 2];
        head += 1;
        if (head >= retract_size) {
            // 用过的前段挪掉
            head = 0;
            const n = queue.items.len;
            if (n > retract_size * 3) std.mem.copyForwards(i32, queue.items[0 .. n - retract_size * 3], queue.items[retract_size * 3 ..]);
            queue.shrinkRetainingCapacity(n - retract_size * 3);
        }
        const cs = chf.spans[@intCast(ci)];
        for (0..4) |d| {
            const dir: u2 = @intCast(d);
            if (hf_mod.getCon(cs, dir) == hf_mod.not_connected) continue;
            const ax = cx + hf_mod.dirOffsetX(dir);
            const ay = cy + hf_mod.dirOffsetZ(dir);
            const hx = ax - hp.xmin - bs;
            const hy = ay - hp.ymin - bs;
            if (hx < 0 or hx >= hp.width or hy < 0 or hy >= hp.height) continue;
            const di: usize = @intCast(hx + hy * hp.width);
            if (data[di] != unset_height) continue;
            const ai = chf.neighbor(cx, cy, cs, dir);
            data[di] = chf.spans[ai].y;
            try push3(gpa, queue, ax, ay, @intCast(ai));
        }
    }
}

/// 给多边形网格建细节网格（上游 rcBuildPolyMeshDetail）。sample_dist 是边上和内部采样的间距（0 不采），
/// sample_max_error 是细节网格离高度场允许的最大误差
pub fn buildPolyMeshDetail(gpa: Allocator, mesh: *const PolyMesh, chf: *const CompactHeightfield, sample_dist: f32, sample_max_error: f32) Allocator.Error!PolyMeshDetail {
    var dmesh: PolyMeshDetail = .{};
    if (mesh.nverts == 0 or mesh.npolys == 0) return dmesh;
    const nvp = mesh.nvp;
    const cs = mesh.cs;
    const ch = mesh.ch;
    const orig = mesh.bmin;
    const border_size = mesh.border_size;
    const height_search_radius: i32 = @max(1, @as(i32, @intFromFloat(@ceil(mesh.max_edge_error))));

    var scratch: Scratch = .{};
    defer scratch.deinit(gpa);
    var verts: [256 * 3]f32 = undefined;
    var npoly_verts: usize = 0;
    var maxhw: i32 = 0;
    var maxhh: i32 = 0;

    const bounds = try gpa.alloc([4]i32, mesh.npolys);
    defer gpa.free(bounds);
    const poly = try gpa.alloc(f32, nvp * 3);
    defer gpa.free(poly);

    // 最大的多边形范围
    for (0..mesh.npolys) |i| {
        const p = mesh.poly(i);
        var xmin = chf.width;
        var xmax: i32 = 0;
        var ymin = chf.height;
        var ymax: i32 = 0;
        for (p[0..nvp]) |pv| {
            if (pv == hf_mod.mesh_null_idx) break;
            const v = mesh.verts[@as(usize, pv) * 3 ..];
            xmin = @min(xmin, @as(i32, v[0]));
            xmax = @max(xmax, @as(i32, v[0]));
            ymin = @min(ymin, @as(i32, v[2]));
            ymax = @max(ymax, @as(i32, v[2]));
            npoly_verts += 1;
        }
        xmin = @max(0, xmin - 1);
        xmax = @min(chf.width, xmax + 1);
        ymin = @max(0, ymin - 1);
        ymax = @min(chf.height, ymax + 1);
        bounds[i] = .{ xmin, xmax, ymin, ymax };
        if (xmin >= xmax or ymin >= ymax) continue;
        maxhw = @max(maxhw, xmax - xmin);
        maxhh = @max(maxhh, ymax - ymin);
    }
    var hp: HeightPatch = .{ .data = try gpa.alloc(u16, @intCast(maxhw * maxhh)) };
    defer gpa.free(hp.data);

    const vcap = npoly_verts + npoly_verts / 2;
    var out_meshes = try gpa.alloc(u32, mesh.npolys * 4);
    errdefer gpa.free(out_meshes);
    var out_verts: std.ArrayList(f32) = try .initCapacity(gpa, vcap * 3);
    errdefer out_verts.deinit(gpa);
    var out_tris: std.ArrayList(u8) = try .initCapacity(gpa, vcap * 2 * 4);
    errdefer out_tris.deinit(gpa);

    for (0..mesh.npolys) |i| {
        const p = mesh.poly(i);
        // 多边形顶点
        var npoly: usize = 0;
        for (p[0..nvp], 0..) |pv, j| {
            if (pv == hf_mod.mesh_null_idx) break;
            const v = mesh.verts[@as(usize, pv) * 3 ..];
            poly[j * 3] = @as(f32, @floatFromInt(v[0])) * cs;
            poly[j * 3 + 1] = @as(f32, @floatFromInt(v[1])) * ch;
            poly[j * 3 + 2] = @as(f32, @floatFromInt(v[2])) * cs;
            npoly += 1;
        }
        // 多边形范围里的高度
        hp.xmin = bounds[i][0];
        hp.ymin = bounds[i][2];
        hp.width = bounds[i][1] - bounds[i][0];
        hp.height = bounds[i][3] - bounds[i][2];
        try getHeightData(gpa, chf, p[0..npoly], mesh.verts, border_size, hp, &scratch.queue, mesh.regs[i]);
        // 细节网格
        const nverts = try buildPolyDetail(gpa, poly, npoly, sample_dist, sample_max_error, height_search_radius, chf, hp, &verts, &scratch);
        // 移到世界坐标（y 多加一个 ch，上游也不确定要不要）
        for (0..nverts) |j| {
            verts[j * 3] += orig[0];
            verts[j * 3 + 1] += orig[1] + chf.ch;
            verts[j * 3 + 2] += orig[2];
        }
        const ntris = scratch.tris.items.len / 4;
        out_meshes[i * 4 ..][0..4].* = .{ @intCast(out_verts.items.len / 3), @intCast(nverts), @intCast(out_tris.items.len / 4), @intCast(ntris) };
        try out_verts.appendSlice(gpa, verts[0 .. nverts * 3]);
        for (scratch.tris.items) |t| try out_tris.append(gpa, @intCast(t));
    }
    dmesh.meshes = out_meshes;
    out_meshes = &.{};
    dmesh.verts = try out_verts.toOwnedSlice(gpa);
    errdefer gpa.free(dmesh.verts);
    dmesh.tris = try out_tris.toOwnedSlice(gpa);
    return dmesh;
}

/// 多个细节网格合成一个（上游 rcMergePolyMeshDetails）
pub fn mergePolyMeshDetails(gpa: Allocator, meshes: []const *const PolyMeshDetail) Allocator.Error!PolyMeshDetail {
    var max_verts_n: usize = 0;
    var max_tris_n: usize = 0;
    var max_meshes: usize = 0;
    for (meshes) |m| {
        max_verts_n += m.verts.len;
        max_tris_n += m.tris.len;
        max_meshes += m.meshes.len;
    }
    var out: PolyMeshDetail = .{};
    errdefer out.deinit(gpa);
    out.meshes = try gpa.alloc(u32, max_meshes);
    out.tris = try gpa.alloc(u8, max_tris_n);
    out.verts = try gpa.alloc(f32, max_verts_n);
    var nm: usize = 0;
    var nv: usize = 0;
    var nt: usize = 0;
    for (meshes) |dm| {
        for (0..dm.nmeshes()) |j| {
            const src = dm.meshes[j * 4 ..][0..4];
            out.meshes[nm * 4 ..][0..4].* = .{ @as(u32, @intCast(nv)) + src[0], src[1], @as(u32, @intCast(nt)) + src[2], src[3] };
            nm += 1;
        }
        @memcpy(out.verts[nv * 3 ..][0..dm.verts.len], dm.verts);
        nv += dm.nverts();
        @memcpy(out.tris[nt * 4 ..][0..dm.tris.len], dm.tris);
        nt += dm.ntris();
    }
    return out;
}
