//! 多边形网格（上游 RecastMesh.cpp）：每个轮廓三角化（耳切）、顶点合并，三角形贪心合成不超过 nvp 个顶点的凸多边形，
//! 去掉瓦片边上多余的顶点，算多边形之间的邻接；还有合并多个网格、复制网格。
//! 移植自 recastnavigation 9f4ce64 Recast/Source/RecastMesh.cpp（zlib）。
const std = @import("std");
const Real = @import("../real.zig").Real;
const V3 = hf_mod.V3;
const hf_mod = @import("heightfield.zig");
const contour = @import("contour.zig");
const Allocator = std.mem.Allocator;
const mesh_null_idx = hf_mod.mesh_null_idx;

pub const Error = Allocator.Error || error{ TooManyVertices, TooManyPolygons };

/// 多边形网格（格坐标；上游 rcPolyMesh）
pub const PolyMesh = struct {
    /// 顶点 [3 × 容量]，前 nverts 个有效
    verts: []u16 = &.{},
    /// 多边形和邻接 [maxpolys × 2 × nvp]：前 nvp 个是顶点（mesh_null_idx 结尾），后 nvp 个是每条边的邻居
    /// （mesh_null_idx 没有；最高位 0x8000 是瓦片边上的门口，低 4 位是方向）
    polys: []u16 = &.{},
    /// 每个多边形的区域编号
    regs: []u16 = &.{},
    /// 用户自己填的标志
    flags: []u16 = &.{},
    /// 区域类型
    areas: []u8 = &.{},
    nverts: usize = 0,
    npolys: usize = 0,
    maxpolys: usize = 0,
    nvp: usize = 0,
    bmin: V3 = .{ 0, 0, 0 },
    bmax: V3 = .{ 0, 0, 0 },
    cs: Real = 0,
    ch: Real = 0,
    border_size: i32 = 0,
    max_edge_error: Real = 0,

    pub fn deinit(m: *PolyMesh, gpa: Allocator) void {
        gpa.free(m.verts);
        gpa.free(m.polys);
        gpa.free(m.regs);
        gpa.free(m.flags);
        gpa.free(m.areas);
        m.* = undefined;
    }

    pub fn poly(m: *const PolyMesh, i: usize) []u16 {
        return m.polys[i * 2 * m.nvp ..][0 .. 2 * m.nvp];
    }
};

/// 多边形的边：poly[0] == poly[1] 是只有一个多边形的开放边，这时 poly_edge[1] 是 0xff 或（TileCache 标的）门口方向
pub const Edge = struct { vert: [2]u16, poly_edge: [2]u16, poly: [2]u16 };

/// 建边表（Eric Lengyel 的建边法；上游 buildMeshAdjacency 的前半）。keep_open：反向没配上的边也当开放边加进来
///（TileCache 要在开放边上标门口）。返回的切片调用方释放
pub fn buildEdges(gpa: Allocator, polys: []const u16, npolys: usize, nverts: usize, nvp: usize, comptime keep_open: bool) Allocator.Error![]Edge {
    const max_edges = npolys * nvp;
    const first_edge = try gpa.alloc(u16, nverts + max_edges);
    defer gpa.free(first_edge);
    const next_edge = first_edge[nverts..];
    const edges = try gpa.alloc(Edge, max_edges);
    errdefer gpa.free(edges);
    @memset(first_edge[0..nverts], mesh_null_idx);
    var edge_count: usize = 0;
    for (0..npolys) |i| {
        const t = polys[i * nvp * 2 ..];
        for (0..nvp) |j| {
            if (t[j] == mesh_null_idx) break;
            const v0 = t[j];
            const v1 = if (j + 1 >= nvp or t[j + 1] == mesh_null_idx) t[0] else t[j + 1];
            if (v0 < v1) {
                edges[edge_count] = .{ .vert = .{ v0, v1 }, .poly = .{ @intCast(i), @intCast(i) }, .poly_edge = .{ @intCast(j), 0xff } };
                next_edge[edge_count] = first_edge[v0];
                first_edge[v0] = @intCast(edge_count);
                edge_count += 1;
            }
        }
    }
    for (0..npolys) |i| {
        const t = polys[i * nvp * 2 ..];
        for (0..nvp) |j| {
            if (t[j] == mesh_null_idx) break;
            const v0 = t[j];
            const v1 = if (j + 1 >= nvp or t[j + 1] == mesh_null_idx) t[0] else t[j + 1];
            if (v0 > v1) {
                var found = false;
                var e = first_edge[v1];
                while (e != mesh_null_idx) : (e = next_edge[e]) {
                    const edge = &edges[e];
                    if (edge.vert[1] == v0 and edge.poly[0] == edge.poly[1]) {
                        edge.poly[1] = @intCast(i);
                        edge.poly_edge[1] = @intCast(j);
                        found = true;
                        break;
                    }
                }
                if (keep_open and !found) {
                    edges[edge_count] = .{ .vert = .{ v1, v0 }, .poly = .{ @intCast(i), @intCast(i) }, .poly_edge = .{ @intCast(j), 0xff } };
                    next_edge[edge_count] = first_edge[v1];
                    first_edge[v1] = @intCast(edge_count);
                    edge_count += 1;
                }
            }
        }
    }
    // 缩到实际长度（原地缩不了时会拷一份），调用方按这个长度释放
    return gpa.realloc(edges, edge_count);
}

/// 邻接写进多边形的后 nvp 个槽；开放边上标了门口的写 0x8000 | 方向（上游 buildMeshAdjacency 的后半）
pub fn storeAdjacency(polys: []u16, nvp: usize, edges: []const Edge) void {
    for (edges) |e| {
        if (e.poly[0] != e.poly[1]) {
            polys[@as(usize, e.poly[0]) * nvp * 2 + nvp + e.poly_edge[0]] = e.poly[1];
            polys[@as(usize, e.poly[1]) * nvp * 2 + nvp + e.poly_edge[1]] = e.poly[0];
        } else if (e.poly_edge[1] != 0xff) {
            polys[@as(usize, e.poly[0]) * nvp * 2 + nvp + e.poly_edge[0]] = 0x8000 | e.poly_edge[1];
        }
    }
}

/// 多边形之间的邻接（上游 buildMeshAdjacency）
fn buildMeshAdjacency(gpa: Allocator, polys: []u16, npolys: usize, nverts: usize, nvp: usize) Allocator.Error!void {
    const edges = try buildEdges(gpa, polys, npolys, nverts, nvp, false);
    defer gpa.free(edges);
    storeAdjacency(polys, nvp, edges);
}

const vertex_bucket_count = 1 << 12;

fn computeVertexHash(x: u32, y: u32, z: u32) usize {
    const h1: u32 = 0x8da6b343; // 随便选的大素数
    const h2: u32 = 0xd8163841;
    const h3: u32 = 0xcb1ab31f;
    const n = h1 *% x +% h2 *% y +% h3 *% z;
    return n & (vertex_bucket_count - 1);
}

/// 加一个顶点；xz 一样、y 差不超过 2 的算同一个（上游 addVertex）
fn addVertex(x: u16, y: u16, z: u16, verts: []u16, first_vert: []i32, next_vert: []i32, nv: *usize) u16 {
    const bucket = computeVertexHash(x, 0, z);
    var i = first_vert[bucket];
    while (i != -1) {
        const v = verts[@as(usize, @intCast(i)) * 3 ..];
        if (v[0] == x and @abs(@as(i32, v[1]) - @as(i32, y)) <= 2 and v[2] == z) return @intCast(i);
        i = next_vert[@intCast(i)];
    }
    const ni = nv.*;
    nv.* += 1;
    verts[ni * 3] = x;
    verts[ni * 3 + 1] = y;
    verts[ni * 3 + 2] = z;
    next_vert[ni] = first_vert[bucket];
    first_vert[bucket] = @intCast(ni);
    return @intCast(ni);
}

// 二维整数几何判断：和 contour.zig（合并轮廓里的洞）共用一份（上游两个文件各抄了一份）
const prev = contour.prev;
const next = contour.next;
const left = contour.left;
const leftOn = contour.leftOn;
const intersectProp = contour.intersectProp;
const intersect = contour.intersect;
const vequal = contour.vequal;

/// 下标的低 28 位是顶点序号，最高位标「可以切掉」
const index_mask: u32 = 0x0fffffff;
const removable: u32 = 0x80000000;

fn vert(verts: []const i32, indices: []const u32, i: usize) []const i32 {
    return verts[@as(usize, indices[i] & index_mask) * 4 ..];
}

/// (i, j) 是不是对角线（不管和 i、j 相接的边；上游 diagonalie / diagonalieLoose）
fn diagonalie(comptime loose: bool, i: usize, j: usize, n: usize, verts: []const i32, indices: []const u32) bool {
    const d0 = vert(verts, indices, i);
    const d1 = vert(verts, indices, j);
    for (0..n) |k| {
        const k1 = next(k, n);
        if (k == i or k1 == i or k == j or k1 == j) continue;
        const p0 = vert(verts, indices, k);
        const p1 = vert(verts, indices, k1);
        if (vequal(d0, p0) or vequal(d1, p0) or vequal(d0, p1) or vequal(d1, p1)) continue;
        if (if (loose) intersectProp(d0, d1, p0, p1) else intersect(d0, d1, p0, p1)) return false;
    }
    return true;
}

/// 对角线 (i, j) 在 i 附近严格在多边形里面（上游 inCone / inConeLoose）
fn inCone(comptime loose: bool, i: usize, j: usize, n: usize, verts: []const i32, indices: []const u32) bool {
    const pi = vert(verts, indices, i);
    const pj = vert(verts, indices, j);
    const pi1 = vert(verts, indices, next(i, n));
    const pin1 = vert(verts, indices, prev(i, n));
    if (leftOn(pin1, pi, pi1)) {
        // 凸顶点
        if (loose) return leftOn(pi, pj, pin1) and leftOn(pj, pi, pi1);
        return left(pi, pj, pin1) and left(pj, pi, pi1);
    }
    // 凹顶点
    return !(leftOn(pi, pj, pi1) and leftOn(pj, pi, pin1));
}

fn diagonal(comptime loose: bool, i: usize, j: usize, n: usize, verts: []const i32, indices: []const u32) bool {
    return inCone(loose, i, j, n, verts, indices) and diagonalie(loose, i, j, n, verts, indices);
}

/// 耳切三角化（每次切对角线最短的耳朵；上游 triangulate）。返回三角形数，轮廓乱了时是负的（已切出的个数）
fn triangulate(n_in: usize, verts: []const i32, indices: []u32, tris: []i32) i32 {
    var n = n_in;
    var ntris: usize = 0;
    // 能切的顶点打标记
    for (0..n) |i| {
        const n1 = next(i, n);
        const n2 = next(n1, n);
        if (diagonal(false, i, n2, n, verts, indices)) indices[n1] |= removable;
    }
    while (n > 3) {
        var min_len: i32 = -1;
        var mini: i32 = -1;
        for (0..n) |i| {
            const n1 = next(i, n);
            if (indices[n1] & removable != 0) {
                const p0 = vert(verts, indices, i);
                const p2 = vert(verts, indices, next(n1, n));
                const dx = p2[0] - p0[0];
                const dy = p2[2] - p0[2];
                const len = dx * dx + dy * dy;
                if (min_len < 0 or len < min_len) {
                    min_len = len;
                    mini = @intCast(i);
                }
            }
        }
        if (mini == -1) {
            // 轮廓有重叠的段时可能到这里：放松锥的判断再找
            min_len = -1;
            for (0..n) |i| {
                const n1 = next(i, n);
                const n2 = next(n1, n);
                if (diagonal(true, i, n2, n, verts, indices)) {
                    const p0 = vert(verts, indices, i);
                    const p2 = vert(verts, indices, next(n2, n));
                    const dx = p2[0] - p0[0];
                    const dy = p2[2] - p0[2];
                    const len = dx * dx + dy * dy;
                    if (min_len < 0 or len < min_len) {
                        min_len = len;
                        mini = @intCast(i);
                    }
                }
            }
            // 轮廓乱了（一般是简化太狠）
            if (mini == -1) return -@as(i32, @intCast(ntris));
        }
        var i: usize = @intCast(mini);
        var n1 = next(i, n);
        const n2 = next(n1, n);
        tris[ntris * 3] = @intCast(indices[i] & index_mask);
        tris[ntris * 3 + 1] = @intCast(indices[n1] & index_mask);
        tris[ntris * 3 + 2] = @intCast(indices[n2] & index_mask);
        ntris += 1;
        // 去掉 n1
        n -= 1;
        for (n1..n) |k| indices[k] = indices[k + 1];
        if (n1 >= n) n1 = 0;
        i = prev(n1, n);
        // 更新标记
        if (diagonal(false, prev(i, n), n1, n, verts, indices)) indices[i] |= removable else indices[i] &= index_mask;
        if (diagonal(false, i, next(n1, n), n, verts, indices)) indices[n1] |= removable else indices[n1] &= index_mask;
    }
    // 剩下的三角形
    tris[ntris * 3] = @intCast(indices[0] & index_mask);
    tris[ntris * 3 + 1] = @intCast(indices[1] & index_mask);
    tris[ntris * 3 + 2] = @intCast(indices[2] & index_mask);
    ntris += 1;
    return @intCast(ntris);
}

fn countPolyVerts(p: []const u16, nvp: usize) usize {
    for (0..nvp) |i| {
        if (p[i] == mesh_null_idx) return i;
    }
    return nvp;
}

fn uleft(a: []const u16, b: []const u16, c: []const u16) bool {
    return (@as(i32, b[0]) - a[0]) * (@as(i32, c[2]) - a[2]) - (@as(i32, c[0]) - a[0]) * (@as(i32, b[2]) - a[2]) < 0;
}

/// 两个多边形合起来的价值（共边的长度平方；不能合时 -1；上游 getPolyMergeValue）
fn getPolyMergeValue(pa: []const u16, pb: []const u16, verts: []const u16, ea: *i32, eb: *i32, nvp: usize) i32 {
    const na = countPolyVerts(pa, nvp);
    const nb = countPolyVerts(pb, nvp);
    // 合起来太大
    if (na + nb - 2 > nvp) return -1;
    // 找共边（找到的最后一对）
    ea.* = -1;
    eb.* = -1;
    for (0..na) |i| {
        var va0 = pa[i];
        var va1 = pa[(i + 1) % na];
        if (va0 > va1) std.mem.swap(u16, &va0, &va1);
        for (0..nb) |j| {
            var vb0 = pb[j];
            var vb1 = pb[(j + 1) % nb];
            if (vb0 > vb1) std.mem.swap(u16, &vb0, &vb1);
            if (va0 == vb0 and va1 == vb1) {
                ea.* = @intCast(i);
                eb.* = @intCast(j);
                break;
            }
        }
    }
    if (ea.* == -1 or eb.* == -1) return -1;
    const eau: usize = @intCast(ea.*);
    const ebu: usize = @intCast(eb.*);
    // 合起来还是凸的吗
    var va = pa[(eau + na - 1) % na];
    var vb = pa[eau];
    var vc = pb[(ebu + 2) % nb];
    if (!uleft(verts[@as(usize, va) * 3 ..], verts[@as(usize, vb) * 3 ..], verts[@as(usize, vc) * 3 ..])) return -1;
    va = pb[(ebu + nb - 1) % nb];
    vb = pb[ebu];
    vc = pa[(eau + 2) % na];
    if (!uleft(verts[@as(usize, va) * 3 ..], verts[@as(usize, vb) * 3 ..], verts[@as(usize, vc) * 3 ..])) return -1;
    va = pa[eau];
    vb = pa[(eau + 1) % na];
    const dx = @as(i32, verts[@as(usize, va) * 3]) - verts[@as(usize, vb) * 3];
    const dy = @as(i32, verts[@as(usize, va) * 3 + 2]) - verts[@as(usize, vb) * 3 + 2];
    return dx * dx + dy * dy;
}

/// pb 并进 pa（沿共边拼起来；上游 mergePolyVerts）
fn mergePolyVerts(pa: []u16, pb: []const u16, ea: usize, eb: usize, tmp: []u16, nvp: usize) void {
    const na = countPolyVerts(pa, nvp);
    const nb = countPolyVerts(pb, nvp);
    @memset(tmp[0..nvp], 0xffff);
    var n: usize = 0;
    for (0..na - 1) |i| {
        tmp[n] = pa[(ea + 1 + i) % na];
        n += 1;
    }
    for (0..nb - 1) |i| {
        tmp[n] = pb[(eb + 1 + i) % nb];
        n += 1;
    }
    @memcpy(pa[0..nvp], tmp[0..nvp]);
}

/// 一组多边形（每个 nvp 个顶点）贪心合并：每次合共边最长的一对，直到合不了（rcBuildPolyMesh 和 removeVertex 共用）。
/// 每合一次调 on_merge(ctx, 留下的, 去掉的)，然后最后一个多边形挪到去掉的位置
fn mergePolys(polys: []u16, npolys_in: usize, verts: []const u16, nvp: usize, tmp: []u16, ctx: anytype, comptime on_merge: fn (@TypeOf(ctx), usize, usize, usize) void) usize {
    var npolys = npolys_in;
    if (nvp <= 3) return npolys;
    while (true) {
        var best_val: i32 = 0;
        var best_pa: usize = 0;
        var best_pb: usize = 0;
        var best_ea: i32 = 0;
        var best_eb: i32 = 0;
        if (npolys >= 2) {
            for (0..npolys - 1) |j| {
                for (j + 1..npolys) |k| {
                    var ea: i32 = undefined;
                    var eb: i32 = undefined;
                    const v = getPolyMergeValue(polys[j * nvp ..], polys[k * nvp ..], verts, &ea, &eb, nvp);
                    if (v > best_val) {
                        best_val = v;
                        best_pa = j;
                        best_pb = k;
                        best_ea = ea;
                        best_eb = eb;
                    }
                }
            }
        }
        if (best_val <= 0) break;
        mergePolyVerts(polys[best_pa * nvp ..], polys[best_pb * nvp ..], @intCast(best_ea), @intCast(best_eb), tmp, nvp);
        on_merge(ctx, best_pa, best_pb, npolys - 1);
        if (best_pb != npolys - 1) @memcpy(polys[best_pb * nvp ..][0..nvp], polys[(npolys - 1) * nvp ..][0..nvp]);
        npolys -= 1;
    }
    return npolys;
}

fn noMergeData(_: void, _: usize, _: usize, _: usize) void {}

/// 去掉这个顶点后剩下的边还能围成多边形、而且只有两条开放边吗（上游 canRemoveVertex）
fn canRemoveVertex(gpa: Allocator, mesh: *const PolyMesh, rem: u16) Allocator.Error!bool {
    const nvp = mesh.nvp;
    var num_touched: usize = 0;
    var num_remaining_edges: i32 = 0;
    for (0..mesh.npolys) |i| {
        const p = mesh.poly(i);
        const nv = countPolyVerts(p, nvp);
        var num_removed: i32 = 0;
        for (p[0..nv]) |v| {
            if (v == rem) {
                num_touched += 1;
                num_removed += 1;
            }
        }
        if (num_removed != 0) num_remaining_edges += @as(i32, @intCast(nv)) - (num_removed + 1);
    }
    // 剩下的边太少，围不成多边形（比如三角形的尖上没有别的多边形共用这个顶点）
    if (num_remaining_edges <= 2) return false;

    // 和这个顶点相接的边
    const max_edges = num_touched * 2;
    const edges = try gpa.alloc([3]i32, max_edges);
    defer gpa.free(edges);
    var nedges: usize = 0;
    for (0..mesh.npolys) |i| {
        const p = mesh.poly(i);
        const nv = countPolyVerts(p, nvp);
        var k = nv - 1;
        for (0..nv) |j| {
            defer k = j;
            if (p[j] == rem or p[k] == rem) {
                var a: i32 = p[j];
                var b: i32 = p[k];
                if (b == rem) std.mem.swap(i32, &a, &b);
                var exists = false;
                for (edges[0..nedges]) |*e| {
                    if (e[1] == b) {
                        e[2] += 1;
                        exists = true;
                    }
                }
                if (!exists) {
                    edges[nedges] = .{ a, b, 1 };
                    nedges += 1;
                }
            }
        }
    }
    // 开放的边超过两条：两个不相邻的多边形共用这个顶点，不能去
    var open: u32 = 0;
    for (edges[0..nedges]) |e| {
        if (e[2] < 2) open += 1;
    }
    return open <= 2;
}

fn pushFront(v: i32, arr: []i32, an: *usize) void {
    an.* += 1;
    var i = an.* - 1;
    while (i > 0) : (i -= 1) arr[i] = arr[i - 1];
    arr[0] = v;
}

fn pushBack(v: i32, arr: []i32, an: *usize) void {
    arr[an.*] = v;
    an.* += 1;
}

/// 去掉一个顶点：删掉用它的多边形，剩下的边围成的洞重新三角化、合并（上游 removeVertex）
fn removeVertex(gpa: Allocator, mesh: *PolyMesh, rem: u16, max_tris: usize) Error!void {
    const nvp = mesh.nvp;
    var num_removed: usize = 0;
    for (0..mesh.npolys) |i| {
        const p = mesh.poly(i);
        for (p[0..countPolyVerts(p, nvp)]) |v| {
            if (v == rem) num_removed += 1;
        }
    }
    const cap = num_removed * nvp;
    const edges = try gpa.alloc([4]i32, cap);
    defer gpa.free(edges);
    var nedges: usize = 0;
    const hole = try gpa.alloc(i32, cap);
    defer gpa.free(hole);
    var nhole: usize = 0;
    const hreg = try gpa.alloc(i32, cap);
    defer gpa.free(hreg);
    var nhreg: usize = 0;
    const harea = try gpa.alloc(i32, cap);
    defer gpa.free(harea);
    var nharea: usize = 0;

    var i: usize = 0;
    while (i < mesh.npolys) {
        const p = mesh.poly(i);
        const nv = countPolyVerts(p, nvp);
        const has_rem = std.mem.indexOfScalar(u16, p[0..nv], rem) != null;
        if (!has_rem) {
            i += 1;
            continue;
        }
        // 不和这个顶点相接的边
        var k = nv - 1;
        for (0..nv) |j| {
            defer k = j;
            if (p[j] != rem and p[k] != rem) {
                edges[nedges] = .{ p[k], p[j], mesh.regs[i], mesh.areas[i] };
                nedges += 1;
            }
        }
        // 删掉这个多边形（最后一个挪过来）
        const last = mesh.npolys - 1;
        if (i != last) @memcpy(p[0..nvp], mesh.poly(last)[0..nvp]);
        @memset(p[nvp..], 0xffff);
        mesh.regs[i] = mesh.regs[last];
        mesh.areas[i] = mesh.areas[last];
        mesh.npolys -= 1;
    }
    // 删掉顶点
    for (rem..mesh.nverts - 1) |vi| {
        mesh.verts[vi * 3] = mesh.verts[(vi + 1) * 3];
        mesh.verts[vi * 3 + 1] = mesh.verts[(vi + 1) * 3 + 1];
        mesh.verts[vi * 3 + 2] = mesh.verts[(vi + 1) * 3 + 2];
    }
    mesh.nverts -= 1;
    // 下标跟着改
    for (0..mesh.npolys) |pi| {
        const p = mesh.poly(pi);
        for (p[0..countPolyVerts(p, nvp)]) |*v| {
            if (v.* > rem) v.* -= 1;
        }
    }
    for (edges[0..nedges]) |*e| {
        if (e[0] > rem) e[0] -= 1;
        if (e[1] > rem) e[1] -= 1;
    }
    if (nedges == 0) return;

    // 从一条边开始，把相连的边接到洞的两头
    pushBack(edges[0][0], hole, &nhole);
    pushBack(edges[0][2], hreg, &nhreg);
    pushBack(edges[0][3], harea, &nharea);
    while (nedges > 0) {
        var matched = false;
        var ei: usize = 0;
        while (ei < nedges) {
            const ea = edges[ei][0];
            const eb = edges[ei][1];
            const r = edges[ei][2];
            const a = edges[ei][3];
            var add = false;
            if (hole[0] == eb) {
                // 接在洞的开头
                pushFront(ea, hole, &nhole);
                pushFront(r, hreg, &nhreg);
                pushFront(a, harea, &nharea);
                add = true;
            } else if (hole[nhole - 1] == ea) {
                // 接在洞的末尾
                pushBack(eb, hole, &nhole);
                pushBack(r, hreg, &nhreg);
                pushBack(a, harea, &nharea);
                add = true;
            }
            if (add) {
                edges[ei] = edges[nedges - 1];
                nedges -= 1;
                matched = true;
            } else {
                ei += 1;
            }
        }
        if (!matched) break;
    }

    const tris = try gpa.alloc(i32, nhole * 3);
    defer gpa.free(tris);
    const tverts = try gpa.alloc(i32, nhole * 4);
    defer gpa.free(tverts);
    const thole = try gpa.alloc(u32, nhole);
    defer gpa.free(thole);
    for (0..nhole) |hi| {
        const pi: usize = @intCast(hole[hi]);
        tverts[hi * 4] = mesh.verts[pi * 3];
        tverts[hi * 4 + 1] = mesh.verts[pi * 3 + 1];
        tverts[hi * 4 + 2] = mesh.verts[pi * 3 + 2];
        tverts[hi * 4 + 3] = 0;
        thole[hi] = @intCast(hi);
    }
    // 洞三角化（返回负数时上游只记警告）
    var ntris_i = triangulate(nhole, tverts, thole, tris);
    if (ntris_i < 0) ntris_i = -ntris_i;
    const ntris: usize = @intCast(ntris_i);

    // 三角形合回多边形
    const polys = try gpa.alloc(u16, (ntris + 1) * nvp);
    defer gpa.free(polys);
    const pregs = try gpa.alloc(u16, ntris);
    defer gpa.free(pregs);
    const pareas = try gpa.alloc(u8, ntris);
    defer gpa.free(pareas);
    const tmp_poly = polys[ntris * nvp ..];
    var npolys: usize = 0;
    @memset(polys[0 .. ntris * nvp], 0xffff);
    for (0..ntris) |j| {
        const t = tris[j * 3 ..][0..3];
        if (t[0] != t[1] and t[0] != t[2] and t[1] != t[2]) {
            polys[npolys * nvp] = @intCast(hole[@intCast(t[0])]);
            polys[npolys * nvp + 1] = @intCast(hole[@intCast(t[1])]);
            polys[npolys * nvp + 2] = @intCast(hole[@intCast(t[2])]);
            // 跨了好几个区域的标出来
            if (hreg[@intCast(t[0])] != hreg[@intCast(t[1])] or hreg[@intCast(t[1])] != hreg[@intCast(t[2])]) {
                pregs[npolys] = hf_mod.multiple_regs;
            } else {
                pregs[npolys] = @intCast(hreg[@intCast(t[0])]);
            }
            pareas[npolys] = @intCast(harea[@intCast(t[0])]);
            npolys += 1;
        }
    }
    if (npolys == 0) return;
    const Ctx = struct { regs: []u16, areas: []u8 };
    npolys = mergePolys(polys, npolys, mesh.verts, nvp, tmp_poly, Ctx{ .regs = pregs, .areas = pareas }, struct {
        fn f(c: Ctx, pa: usize, pb: usize, last: usize) void {
            if (c.regs[pa] != c.regs[pb]) c.regs[pa] = hf_mod.multiple_regs;
            c.regs[pb] = c.regs[last];
            c.areas[pb] = c.areas[last];
        }
    }.f);
    // 存起来
    for (0..npolys) |pi| {
        if (mesh.npolys >= max_tris) break;
        const p = mesh.poly(mesh.npolys);
        @memset(p, 0xffff);
        @memcpy(p[0..nvp], polys[pi * nvp ..][0..nvp]);
        mesh.regs[mesh.npolys] = pregs[pi];
        mesh.areas[mesh.npolys] = pareas[pi];
        mesh.npolys += 1;
        if (mesh.npolys > max_tris) return error.TooManyPolygons;
    }
}

/// 从轮廓建多边形：每个轮廓三角化、顶点合并、三角形合成凸多边形，去掉标了 removable_flag 的顶点；不算邻接。
/// rcBuildPolyMesh 和 TileCache 的 dtBuildTileCachePolyMesh 前半段一样（上游各抄了一份），这里共用。
/// 轮廓顶点的第四个数里带标志；网格的 flags 和边界、格大小由调用方填
pub fn buildPolys(gpa: Allocator, conts: []const contour.Contour, nvp: usize, removable_flag: i32) Error!PolyMesh {
    var mesh: PolyMesh = .{ .nvp = nvp };
    errdefer mesh.deinit(gpa);
    var max_vertices: usize = 0;
    var max_tris: usize = 0;
    var max_verts_per_cont: usize = 0;
    for (conts) |c| {
        // 跳过空的轮廓
        if (c.nverts() < 3) continue;
        max_vertices += c.nverts();
        max_tris += c.nverts() - 2;
        max_verts_per_cont = @max(max_verts_per_cont, c.nverts());
    }
    if (max_vertices >= 0xfffe) return error.TooManyVertices;

    const vflags = try gpa.alloc(u8, max_vertices);
    defer gpa.free(vflags);
    @memset(vflags, 0);
    mesh.verts = try gpa.alloc(u16, max_vertices * 3);
    @memset(mesh.verts, 0);
    mesh.polys = try gpa.alloc(u16, max_tris * nvp * 2);
    @memset(mesh.polys, 0xffff);
    mesh.regs = try gpa.alloc(u16, max_tris);
    @memset(mesh.regs, 0);
    mesh.areas = try gpa.alloc(u8, max_tris);
    @memset(mesh.areas, 0);
    mesh.maxpolys = max_tris;

    const next_vert = try gpa.alloc(i32, max_vertices);
    defer gpa.free(next_vert);
    @memset(next_vert, 0);
    const first_vert = try gpa.alloc(i32, vertex_bucket_count);
    defer gpa.free(first_vert);
    @memset(first_vert, -1);
    const indices = try gpa.alloc(u32, max_verts_per_cont);
    defer gpa.free(indices);
    const tris = try gpa.alloc(i32, max_verts_per_cont * 3);
    defer gpa.free(tris);
    const polys = try gpa.alloc(u16, (max_verts_per_cont + 1) * nvp);
    defer gpa.free(polys);
    const tmp_poly = polys[max_verts_per_cont * nvp ..];

    for (conts) |cont| {
        if (cont.nverts() < 3) continue;
        const nv = cont.nverts();
        // 三角化
        for (indices[0..nv], 0..) |*ix, j| ix.* = @intCast(j);
        var ntris_i = triangulate(nv, cont.verts, indices, tris);
        // 三角化坏了（不该发生，上游只记警告）
        if (ntris_i <= 0) ntris_i = -ntris_i;
        const ntris: usize = @intCast(ntris_i);
        // 加顶点（合并重复的）
        for (0..nv) |j| {
            const v = cont.verts[j * 4 ..];
            const ix = addVertex(@truncate(@as(u32, @bitCast(v[0]))), @truncate(@as(u32, @bitCast(v[1]))), @truncate(@as(u32, @bitCast(v[2]))), mesh.verts, first_vert, next_vert, &mesh.nverts);
            indices[j] = ix;
            // 瓦片边上的顶点之后要去掉
            if (v[3] & removable_flag != 0) vflags[ix] = 1;
        }
        // 初始的多边形（三角形）
        var npolys: usize = 0;
        @memset(polys[0 .. max_verts_per_cont * nvp], 0xffff);
        for (0..ntris) |j| {
            const t = tris[j * 3 ..][0..3];
            if (t[0] != t[1] and t[0] != t[2] and t[1] != t[2]) {
                polys[npolys * nvp] = @intCast(indices[@intCast(t[0])]);
                polys[npolys * nvp + 1] = @intCast(indices[@intCast(t[1])]);
                polys[npolys * nvp + 2] = @intCast(indices[@intCast(t[2])]);
                npolys += 1;
            }
        }
        if (npolys == 0) continue;
        npolys = mergePolys(polys, npolys, mesh.verts, nvp, tmp_poly, {}, noMergeData);
        // 存起来
        for (0..npolys) |j| {
            @memcpy(mesh.poly(mesh.npolys)[0..nvp], polys[j * nvp ..][0..nvp]);
            mesh.regs[mesh.npolys] = cont.reg;
            mesh.areas[mesh.npolys] = cont.area;
            mesh.npolys += 1;
            if (mesh.npolys > max_tris) return error.TooManyPolygons;
        }
    }

    // 去掉瓦片边上的顶点
    var i: usize = 0;
    while (i < mesh.nverts) {
        if (vflags[i] != 0 and try canRemoveVertex(gpa, &mesh, @intCast(i))) {
            try removeVertex(gpa, &mesh, @intCast(i), max_tris);
            // removeVertex 里已经减了 nverts
            for (i..mesh.nverts) |j| vflags[j] = vflags[j + 1];
            continue;
        }
        i += 1;
    }
    return mesh;
}

/// 从轮廓建多边形网格（上游 rcBuildPolyMesh）。nvp：每个多边形最多几个顶点（给 Detour 用时 ≤ 6）
pub fn buildPolyMesh(gpa: Allocator, cset: *const contour.ContourSet, nvp: usize) Error!PolyMesh {
    var mesh = try buildPolys(gpa, cset.conts.items, nvp, hf_mod.border_vertex);
    errdefer mesh.deinit(gpa);
    mesh.bmin = cset.bmin;
    mesh.bmax = cset.bmax;
    mesh.cs = cset.cs;
    mesh.ch = cset.ch;
    mesh.border_size = cset.border_size;
    mesh.max_edge_error = cset.max_error;

    // 邻接
    try buildMeshAdjacency(gpa, mesh.polys, mesh.npolys, mesh.nverts, nvp);

    // 瓦片边上的门口
    if (mesh.border_size > 0) {
        const w = cset.width;
        const h = cset.height;
        for (0..mesh.npolys) |pi| {
            const p = mesh.poly(pi);
            for (0..nvp) |j| {
                if (p[j] == mesh_null_idx) break;
                // 跳过连上的边
                if (p[nvp + j] != mesh_null_idx) continue;
                var nj = j + 1;
                if (nj >= nvp or p[nj] == mesh_null_idx) nj = 0;
                const va = mesh.verts[@as(usize, p[j]) * 3 ..];
                const vb = mesh.verts[@as(usize, p[nj]) * 3 ..];
                if (va[0] == 0 and vb[0] == 0) {
                    p[nvp + j] = 0x8000 | 0;
                } else if (va[2] == h and vb[2] == h) {
                    p[nvp + j] = 0x8000 | 1;
                } else if (va[0] == w and vb[0] == w) {
                    p[nvp + j] = 0x8000 | 2;
                } else if (va[2] == 0 and vb[2] == 0) {
                    p[nvp + j] = 0x8000 | 3;
                }
            }
        }
    }
    // 标志由用户填
    mesh.flags = try gpa.alloc(u16, mesh.npolys);
    @memset(mesh.flags, 0);
    return mesh;
}

/// 多个多边形网格合成一个（瓦片边上的门口只在合并后的外边上保留；上游 rcMergePolyMeshes）
pub fn mergePolyMeshes(gpa: Allocator, meshes: []const *const PolyMesh) Allocator.Error!PolyMesh {
    var mesh: PolyMesh = .{};
    if (meshes.len == 0) return mesh;
    errdefer mesh.deinit(gpa);
    mesh.nvp = meshes[0].nvp;
    mesh.cs = meshes[0].cs;
    mesh.ch = meshes[0].ch;
    mesh.bmin = meshes[0].bmin;
    mesh.bmax = meshes[0].bmax;
    var max_verts: usize = 0;
    var max_polys: usize = 0;
    var max_verts_per_mesh: usize = 0;
    for (meshes) |m| {
        inline for (0..3) |k| {
            mesh.bmin[k] = @min(mesh.bmin[k], m.bmin[k]);
            mesh.bmax[k] = @max(mesh.bmax[k], m.bmax[k]);
        }
        max_verts_per_mesh = @max(max_verts_per_mesh, m.nverts);
        max_verts += m.nverts;
        max_polys += m.npolys;
    }
    const nvp = mesh.nvp;
    mesh.verts = try gpa.alloc(u16, max_verts * 3);
    mesh.polys = try gpa.alloc(u16, max_polys * 2 * nvp);
    @memset(mesh.polys, 0xffff);
    mesh.regs = try gpa.alloc(u16, max_polys);
    @memset(mesh.regs, 0);
    mesh.areas = try gpa.alloc(u8, max_polys);
    @memset(mesh.areas, 0);
    mesh.flags = try gpa.alloc(u16, max_polys);
    @memset(mesh.flags, 0);
    mesh.maxpolys = max_polys;
    const next_vert = try gpa.alloc(i32, max_verts);
    defer gpa.free(next_vert);
    @memset(next_vert, 0);
    const first_vert = try gpa.alloc(i32, vertex_bucket_count);
    defer gpa.free(first_vert);
    @memset(first_vert, -1);
    const vremap = try gpa.alloc(u16, max_verts_per_mesh);
    defer gpa.free(vremap);
    @memset(vremap, 0);

    for (meshes) |pm| {
        const ox: u16 = @intFromFloat(@floor((pm.bmin[0] - mesh.bmin[0]) / mesh.cs + 0.5));
        const oz: u16 = @intFromFloat(@floor((pm.bmin[2] - mesh.bmin[2]) / mesh.cs + 0.5));
        const is_min_x = ox == 0;
        const is_min_z = oz == 0;
        const is_max_x = @as(u16, @intFromFloat(@floor((mesh.bmax[0] - pm.bmax[0]) / mesh.cs + 0.5))) == 0;
        const is_max_z = @as(u16, @intFromFloat(@floor((mesh.bmax[2] - pm.bmax[2]) / mesh.cs + 0.5))) == 0;
        const on_border = is_min_x or is_min_z or is_max_x or is_max_z;
        for (0..pm.nverts) |j| {
            const v = pm.verts[j * 3 ..];
            vremap[j] = addVertex(v[0] +% ox, v[1], v[2] +% oz, mesh.verts, first_vert, next_vert, &mesh.nverts);
        }
        for (0..pm.npolys) |j| {
            const tgt = mesh.poly(mesh.npolys);
            const src = pm.poly(j);
            mesh.regs[mesh.npolys] = pm.regs[j];
            mesh.areas[mesh.npolys] = pm.areas[j];
            mesh.flags[mesh.npolys] = pm.flags[j];
            mesh.npolys += 1;
            for (0..nvp) |k| {
                if (src[k] == mesh_null_idx) break;
                tgt[k] = vremap[src[k]];
            }
            if (on_border) {
                for (nvp..nvp * 2) |k| {
                    if (src[k] & 0x8000 != 0 and src[k] != 0xffff) {
                        const keep = switch (src[k] & 0xf) {
                            0 => is_min_x, // x- 门口
                            1 => is_max_z, // z+ 门口
                            2 => is_max_x, // x+ 门口
                            3 => is_min_z, // z- 门口
                            else => false,
                        };
                        if (keep) tgt[k] = src[k];
                    }
                }
            }
        }
    }
    try buildMeshAdjacency(gpa, mesh.polys, mesh.npolys, mesh.nverts, nvp);
    return mesh;
}

/// 复制多边形网格（上游 rcCopyPolyMesh）
pub fn copyPolyMesh(gpa: Allocator, src: *const PolyMesh) Allocator.Error!PolyMesh {
    var dst: PolyMesh = .{ .nverts = src.nverts, .npolys = src.npolys, .maxpolys = src.npolys, .nvp = src.nvp, .bmin = src.bmin, .bmax = src.bmax, .cs = src.cs, .ch = src.ch, .border_size = src.border_size, .max_edge_error = src.max_edge_error };
    errdefer dst.deinit(gpa);
    dst.verts = try gpa.dupe(u16, src.verts[0 .. src.nverts * 3]);
    dst.polys = try gpa.dupe(u16, src.polys[0 .. src.npolys * 2 * src.nvp]);
    dst.regs = try gpa.dupe(u16, src.regs[0..src.npolys]);
    dst.areas = try gpa.dupe(u8, src.areas[0..src.npolys]);
    dst.flags = try gpa.dupe(u16, src.flags[0..src.npolys]);
    return dst;
}
