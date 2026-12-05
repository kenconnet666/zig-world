//! 网格的排序和重排（上游 sort.cpp）：顶点、三角形按莫顿码排序（空间上挨着的在内存里也挨着），
//! 顺便去掉标成删除的顶点（NaN）和三角形（配对 -1），然后建碰撞树、压缩属性。
//! 移植自 Manifold v3.5.2 src/sort.cpp（Apache-2.0）。不移植 MeshGL::Merge（按距离合并开口边的顶点，我们的资源用不上）。
//!
//! 稳定排序都写成「键 << 32 | 序号」的整数排序（键相同按序号，和稳定排序结果一样，快）。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("impl.zig");
const collider = @import("../boolean/collider.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Box = math.Aabbd;
const Vec3 = math.Vec3d;

/// 标成删除的顶点 / 三角形的莫顿码：排到最后（正常的码只用 30 位）
const no_code: u32 = 0xFFFFFFFF;

fn mortonCode(p: Vec3, bbox: Box) u32 {
    if (std.math.isNan(p[0])) return no_code;
    return collider.mortonCode(p, bbox);
}

/// 按 key 稳定排序，vals 跟着动（LSD 基数排序：11 位一趟，所有 key 都一样的位跳过）。
/// 和上游的 stable_sort 结果一样，大数组上比比较排序快得多
pub fn radixSort(gpa: Allocator, keys: []u64, vals: []u32) Allocator.Error!void {
    std.debug.assert(keys.len == vals.len);
    const n = keys.len;
    if (n < 2) return;
    var any: u64 = 0;
    var all: u64 = ~@as(u64, 0);
    for (keys) |k| {
        any |= k;
        all &= k;
    }
    const varying = any ^ all;
    if (varying == 0) return;
    const tmp_keys = try gpa.alloc(u64, n);
    defer gpa.free(tmp_keys);
    const tmp_vals = try gpa.alloc(u32, n);
    defer gpa.free(tmp_vals);
    const digit_bits = 11;
    const buckets = 1 << digit_bits;
    var count: [buckets]u32 = undefined;
    var src_k = keys;
    var src_v = vals;
    var dst_k = tmp_keys;
    var dst_v = tmp_vals;
    var shift: u7 = 0;
    while (shift < 64) : (shift += digit_bits) {
        const s: u6 = @intCast(shift);
        if ((varying >> s) & (buckets - 1) == 0) continue;
        @memset(&count, 0);
        for (src_k) |k| count[@intCast((k >> s) & (buckets - 1))] += 1;
        var acc: u32 = 0;
        for (&count) |*c| {
            const x = c.*;
            c.* = acc;
            acc += x;
        }
        for (src_k, src_v) |k, v| {
            const d: usize = @intCast((k >> s) & (buckets - 1));
            dst_k[count[d]] = k;
            dst_v[count[d]] = v;
            count[d] += 1;
        }
        std.mem.swap([]u64, &src_k, &dst_k);
        std.mem.swap([]u32, &src_v, &dst_v);
    }
    if (src_k.ptr != keys.ptr) {
        @memcpy(keys, src_k);
        @memcpy(vals, src_v);
    }
}

/// 按 keys 稳定排序后的新→旧序号；返回的切片调用方释放
fn sortedOrder(gpa: Allocator, keys: []const u32) Allocator.Error![]i32 {
    const k64 = try gpa.alloc(u64, keys.len);
    defer gpa.free(k64);
    for (k64, keys) |*o, k| o.* = k;
    const idx = try gpa.alloc(u32, keys.len);
    for (idx, 0..) |*v, i| v.* = @intCast(i);
    errdefer gpa.free(idx);
    try radixSort(gpa, k64, idx);
    return @ptrCast(idx); // 安全：序号 < keys.len（i32 范围内），u32 和 i32 同大小
}

/// 有效的个数：排好序后第一个 no_code 之前
fn countValid(keys: []const u32, new2old: []const i32) usize {
    var n = new2old.len;
    while (n > 0 and keys[@intCast(new2old[n - 1])] == no_code) n -= 1;
    return n;
}

/// list = old[new2old]（上游 Permute）
pub fn permute(comptime T: type, gpa: Allocator, list: *std.ArrayList(T), new2old: []const i32) Allocator.Error!void {
    var out: std.ArrayList(T) = try .initCapacity(gpa, new2old.len);
    for (new2old) |o| out.appendAssumeCapacity(list.items[@intCast(o)]);
    list.deinit(gpa);
    list.* = out;
}

/// 半边建好之后整理网格（上游 SortGeometry）：顶点、三角形按莫顿码排序并去掉删除的，建碰撞树，压缩属性
pub fn sortGeometry(m: *Impl) Allocator.Error!void {
    if (m.halfedge.size() == 0) {
        m.collider.clear();
        return;
    }
    const gpa = m.gpa;
    try sortVerts(m);
    const face_box = try gpa.alloc(Box, m.numTri());
    defer gpa.free(face_box);
    const face_morton = try gpa.alloc(u32, m.numTri());
    defer gpa.free(face_morton);
    m.getFaceBoxMorton(face_box, face_morton);
    const n = try sortFaces(m, face_box, face_morton);
    if (m.halfedge.size() == 0) {
        m.collider.clear();
        return;
    }
    try m.collider.build(gpa, face_box[0..n], face_morton[0..n]);
    m.bbox = m.collider.boundingBox();
    try compactProps(m);
}

/// 顶点按莫顿码排序，去掉 NaN 顶点（上游 SortVerts）
fn sortVerts(m: *Impl) Allocator.Error!void {
    const gpa = m.gpa;
    const num_vert = m.numVert();
    const morton = try gpa.alloc(u32, num_vert);
    defer gpa.free(morton);
    for (morton, m.vert_pos.items) |*c, p| c.* = mortonCode(p, m.bbox);
    const new2old = try sortedOrder(gpa, morton);
    defer gpa.free(new2old);
    try reindexVerts(m, new2old, num_vert);
    const kept = new2old[0..countValid(morton, new2old)];
    try permute(Vec3, gpa, &m.vert_pos, kept);
    if (m.vert_normal.items.len == num_vert) try permute(Vec3, gpa, &m.vert_normal, kept);
}

/// 半边改指新的顶点序号（上游 ReindexVerts）；没有属性时属性顶点跟着顶点
pub fn reindexVerts(m: *Impl, new2old: []const i32, old_num_vert: usize) Allocator.Error!void {
    const old2new = try m.gpa.alloc(i32, old_num_vert);
    defer m.gpa.free(old2new);
    for (new2old, 0..) |o, i| old2new[@intCast(o)] = @intCast(i);
    const has_prop = m.num_prop > 0;
    const h = &m.halfedge;
    for (h.start.items, h.prop_vert.items) |*s, *p| {
        if (s.* < 0) continue;
        s.* = old2new[@intCast(s.*)];
        if (!has_prop) p.* = s.*;
    }
}

/// 去掉没被引用的属性顶点（上游 CompactProps）
fn compactProps(m: *Impl) Allocator.Error!void {
    const num_prop = m.num_prop;
    if (num_prop == 0) return;
    const gpa = m.gpa;
    const num_verts = m.properties.items.len / num_prop;
    const keep = try gpa.alloc(bool, num_verts);
    defer gpa.free(keep);
    @memset(keep, false);
    for (m.halfedge.prop_vert.items) |p| keep[@intCast(p)] = true;
    const old2new = try gpa.alloc(i32, num_verts);
    defer gpa.free(old2new);
    var n: i32 = 0;
    // 就地往前挪（新位置总不在旧位置后面）
    const props = m.properties.items;
    for (keep, old2new, 0..) |k, *o, i| {
        o.* = n;
        if (!k) continue;
        const dst: usize = @intCast(n);
        if (dst != i) @memcpy(props[dst * num_prop ..][0..num_prop], props[i * num_prop ..][0..num_prop]);
        n += 1;
    }
    m.properties.shrinkRetainingCapacity(@as(usize, @intCast(n)) * num_prop);
    for (m.halfedge.prop_vert.items) |*p| p.* = old2new[@intCast(p.*)];
}

/// 每个三角形的包围盒和中心的莫顿码（上游 GetFaceBoxMorton）；删除了的三角形给 no_code
pub fn getFaceBoxMorton(m: *const Impl, face_box: []Box, face_morton: []u32) void {
    const h = &m.halfedge;
    const pos = m.vert_pos.items;
    for (face_box, face_morton, 0..) |*b, *c, f| {
        const face: i32 = @intCast(f);
        b.* = .{};
        if (h.pair(3 * face) < 0) {
            c.* = no_code;
            continue;
        }
        var center = math.splat(math.Vec3d, 0);
        for (0..3) |i| {
            const p = pos[@intCast(h.startOf(3 * face + @as(i32, @intCast(i))))];
            center += p;
            b.* = b.addPoint(p);
        }
        center /= math.splat(math.Vec3d, 3);
        c.* = mortonCode(center, m.bbox);
    }
}

/// 三角形按莫顿码排序、去掉删除的（上游 SortFaces）；face_box / face_morton 也就地排好，返回剩下的个数
fn sortFaces(m: *Impl, face_box: []Box, face_morton: []u32) Allocator.Error!usize {
    const gpa = m.gpa;
    const order = try sortedOrder(gpa, face_morton);
    defer gpa.free(order);
    const n = countValid(face_morton, order);
    const new2old = order[0..n];
    const box_tmp = try gpa.dupe(Box, face_box);
    defer gpa.free(box_tmp);
    const morton_tmp = try gpa.dupe(u32, face_morton);
    defer gpa.free(morton_tmp);
    for (new2old, 0..) |o, i| {
        face_box[i] = box_tmp[@intCast(o)];
        face_morton[i] = morton_tmp[@intCast(o)];
    }
    try gatherFaces(m, new2old);
    return n;
}

/// 按新→旧把一个旧三角形的三条半边写到新位置，配对改指新序号（上游 ReindexFace）
fn reindexFace(dst: *impl_mod.Halfedges, src: *const impl_mod.Halfedges, new_face: usize, old_face: i32, face_old2new: []const i32) void {
    for (0..3) |i| {
        const old_edge = 3 * old_face + @as(i32, @intCast(i));
        const paired = src.pair(old_edge);
        const paired_face = @divTrunc(paired, 3);
        const offset = paired - 3 * paired_face;
        const new_pair = 3 * face_old2new[@intCast(paired_face)] + offset;
        dst.set(@intCast(3 * new_face + i), src.startOf(old_edge), new_pair, src.prop(old_edge));
    }
}

/// 只留下 new2old 里的三角形，按新顺序（上游 GatherFaces）
pub fn gatherFaces(m: *Impl, new2old: []const i32) Allocator.Error!void {
    const gpa = m.gpa;
    const old_num_tri = m.numTri();
    if (m.mesh_relation.tri_ref.items.len == old_num_tri) try permute(impl_mod.TriRef, gpa, &m.mesh_relation.tri_ref, new2old);
    if (m.face_normal.items.len == old_num_tri) try permute(Vec3, gpa, &m.face_normal, new2old);
    var old = m.halfedge;
    defer old.deinit(gpa);
    m.halfedge = .{};
    const face_old2new = try gpa.alloc(i32, old_num_tri);
    defer gpa.free(face_old2new);
    @memset(face_old2new, 0);
    for (new2old, 0..) |o, i| face_old2new[@intCast(o)] = @intCast(i);
    try m.halfedge.resize(gpa, 3 * new2old.len);
    for (new2old, 0..) |o, i| reindexFace(&m.halfedge, &old, i, o, face_old2new);
}

/// 从另一个网格按新→旧取三角形（上游 GatherFaces(old, faceNew2Old)），顶点不动
pub fn gatherFacesFrom(m: *Impl, old: *const Impl, new2old: []const i32) Allocator.Error!void {
    const gpa = m.gpa;
    const tri_ref = &m.mesh_relation.tri_ref;
    try tri_ref.resize(gpa, new2old.len);
    for (tri_ref.items, new2old) |*r, o| r.* = old.mesh_relation.tri_ref.items[@intCast(o)];
    const src_t = &old.mesh_relation.mesh_id_transform;
    for (src_t.ids.items, src_t.rels.items) |id, rel| try m.mesh_relation.mesh_id_transform.put(gpa, id, rel);
    if (old.num_prop > 0) {
        m.num_prop = old.num_prop;
        m.properties.clearRetainingCapacity();
        try m.properties.appendSlice(gpa, old.properties.items);
    }
    if (old.face_normal.items.len == old.numTri()) {
        try m.face_normal.resize(gpa, new2old.len);
        for (m.face_normal.items, new2old) |*n, o| n.* = old.face_normal.items[@intCast(o)];
    }
    const face_old2new = try gpa.alloc(i32, old.numTri());
    defer gpa.free(face_old2new);
    @memset(face_old2new, 0);
    for (new2old, 0..) |o, i| face_old2new[@intCast(o)] = @intCast(i);
    try m.halfedge.resize(gpa, 3 * new2old.len);
    for (new2old, 0..) |o, i| reindexFace(&m.halfedge, &old.halfedge, i, o, face_old2new);
}

/// 每个三角形里起点最小的半边放第一个，再修好配对（上游 ReorderHalfedges；布尔运算里三角形的半边顺序不确定，这样结果才确定）
pub fn reorderHalfedges(m: *Impl) void {
    const h = &m.halfedge;
    const num_tri = h.size() / 3;
    for (0..num_tri) |t| {
        const tri: i32 = @intCast(t);
        const face = [3]impl_mod.Halfedge{ h.get(3 * tri), h.get(3 * tri + 1), h.get(3 * tri + 2) };
        if (face[0].start_vert < 0) continue;
        var index: usize = 0;
        for (1..3) |i| {
            if (face[i].start_vert < face[index].start_vert) index = i;
        }
        for (0..3) |i| {
            const f = face[(index + i) % 3];
            h.set(3 * tri + @as(i32, @intCast(i)), f.start_vert, f.paired_halfedge, f.prop_vert);
        }
    }
    for (0..num_tri) |t| {
        const tri: i32 = @intCast(t);
        for (0..3) |i| {
            const curr = 3 * tri + @as(i32, @intCast(i));
            const start = h.startOf(curr);
            if (start < 0) break;
            const opposite = @divTrunc(h.pair(curr), 3);
            var index: i32 = -1;
            for (0..3) |j| {
                if (start == h.endOf(opposite * 3 + @as(i32, @intCast(j)))) index = @intCast(j);
            }
            h.setPair(curr, opposite * 3 + index);
        }
    }
}
