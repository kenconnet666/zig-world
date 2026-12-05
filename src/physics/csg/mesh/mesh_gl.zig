//! 和外部交换的网格格式（上游 MeshGLP / MeshGL / MeshGL64）：顶点属性交错存放（前三个是位置），
//! 三角形是属性顶点的序号；位置一样、属性不同的顶点拆成多个，用 merge 表告诉我们它们是同一个顶点。
//! 导入（上游 Impl(const MeshGLP&)）和导出（上游 GetMeshGLImpl）也在这里。
//! 移植自 Manifold v3.5.2 include/manifold/mesh.h、src/impl.h（Apache-2.0）。
//!
//! 和上游不同（自己定的）：序号总是 u32（不需要 40 亿以上的顶点）；不带半边切线（不移植光滑细分）。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("impl.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const IVec3 = common.IVec3;

/// F 是属性的浮点类型（f32 给渲染、f64 给精确交换）
pub fn MeshGLP(comptime F: type) type {
    return struct {
        const Self = @This();
        pub const Float = F;

        /// 每个顶点的属性个数（≥ 3，前三个是位置）
        num_prop: u32 = 3,
        /// 交错的顶点属性，长度 num_prop × 顶点数
        vert_properties: []const F = &.{},
        /// 三角形（逆时针看是外面），长度 3 × 三角形数
        tri_verts: []const u32 = &.{},
        /// 可选：位置一样的顶点，merge_from_vert[i] 合到 merge_to_vert[i]
        merge_from_vert: []const u32 = &.{},
        merge_to_vert: []const u32 = &.{},
        /// 可选：三角形按来源分成几段，第 i 段是 tri_verts[run_index[i] .. run_index[i + 1]]
        run_index: []const u32 = &.{},
        /// 可选：每段的原始网格编号
        run_original_id: []const u32 = &.{},
        /// 可选：每段相对原始网格的 3×4 变换（列主序，12 个数一段）
        run_transform: []const F = &.{},
        /// 可选：每段的标志：位 0 背面、位 1 属性 0..2 是世界坐标的顶点法线
        run_flags: []const u8 = &.{},
        /// 可选：每个三角形的来源面编号（简化时不折叠不同面编号之间的边）
        face_id: []const u32 = &.{},
        /// 允许的误差（比这小的边可以折叠）
        tolerance: F = 0,

        pub fn numVert(m: Self) usize {
            return m.vert_properties.len / m.num_prop;
        }
        pub fn numTri(m: Self) usize {
            return m.tri_verts.len / 3;
        }
        pub fn backside(m: Self, run: usize) bool {
            return run < m.run_flags.len and m.run_flags[run] & 1 != 0;
        }
        pub fn hasNormals(m: Self, run: usize) bool {
            return run < m.run_flags.len and m.run_flags[run] & 2 != 0;
        }
        pub fn position(m: Self, v: usize) math.Vec3d {
            const p = m.vert_properties[v * m.num_prop ..];
            return .{ p[0], p[1], p[2] };
        }

        /// 释放导出时分配的数组（自己拼的、借来的切片别调）
        pub fn deinit(m: Self, gpa: Allocator) void {
            gpa.free(m.vert_properties);
            gpa.free(m.tri_verts);
            gpa.free(m.merge_from_vert);
            gpa.free(m.merge_to_vert);
            gpa.free(m.run_index);
            gpa.free(m.run_original_id);
            gpa.free(m.run_transform);
            gpa.free(m.run_flags);
            gpa.free(m.face_id);
        }
    };
}

pub const MeshGL = MeshGLP(f32);
pub const MeshGL64 = MeshGLP(f64);

fn allFinite(comptime F: type, xs: []const F) bool {
    for (xs) |x| {
        if (!std.math.isFinite(x)) return false;
    }
    return true;
}

/// 从 MeshGL 建网格（上游 Impl(const MeshGLP&)）：检查输入，建半边，清理拓扑、去重属性、去掉退化三角形，排序。
/// 输入有问题时返回空网格，status 说明原因
pub fn fromMeshGL(gpa: Allocator, comptime F: type, mesh: MeshGLP(F)) Allocator.Error!Impl {
    var m: Impl = .init(gpa);
    errdefer m.deinit();
    const num_vert = mesh.numVert();
    const num_tri = mesh.numTri();
    if (num_vert == 0 and num_tri == 0) return m;
    const err: ?impl_mod.Error = blk: {
        if (num_vert < 4 or num_tri < 4) break :blk .not_manifold;
        if (mesh.num_prop < 3) break :blk .missing_position_properties;
        if (mesh.merge_from_vert.len != mesh.merge_to_vert.len) break :blk .merge_vectors_different_lengths;
        if (mesh.run_transform.len != 0 and 12 * mesh.run_original_id.len != mesh.run_transform.len) break :blk .transform_wrong_length;
        if (mesh.run_original_id.len != 0 and mesh.run_index.len != 0 and
            mesh.run_original_id.len + 1 != mesh.run_index.len and mesh.run_original_id.len != mesh.run_index.len) break :blk .run_index_wrong_length;
        if (mesh.face_id.len != 0 and mesh.face_id.len != num_tri) break :blk .face_id_wrong_length;
        if (!allFinite(F, mesh.vert_properties)) break :blk .non_finite_vertex;
        if (!allFinite(F, mesh.run_transform)) break :blk .invalid_construction;
        for (mesh.merge_from_vert, mesh.merge_to_vert) |from, to| {
            if (from >= num_vert or to >= num_vert) break :blk .merge_index_out_of_bounds;
        }
        for (mesh.tri_verts) |v| {
            if (v >= num_vert) break :blk .vertex_out_of_bounds;
        }
        break :blk null;
    };
    if (err) |e| {
        m.makeEmpty(e);
        return m;
    }

    // 属性顶点 → 顶点（合并表）
    var prop2vert: []i32 = &.{};
    defer gpa.free(prop2vert);
    if (mesh.merge_from_vert.len > 0) {
        prop2vert = try gpa.alloc(i32, num_vert);
        for (prop2vert, 0..) |*p, i| p.* = @intCast(i);
        for (mesh.merge_from_vert, mesh.merge_to_vert) |from, to| prop2vert[from] = @intCast(to);
    }

    const num_prop: usize = mesh.num_prop - 3;
    m.num_prop = num_prop;
    m.tolerance = mesh.tolerance;
    // 合并掉的重复位置之后由 removeUnreferencedVerts 去掉
    try m.vert_pos.resize(gpa, num_vert);
    try m.properties.resize(gpa, num_vert * num_prop);
    for (0..num_vert) |i| {
        const src = mesh.vert_properties[mesh.num_prop * i ..];
        m.vert_pos.items[i] = .{ src[0], src[1], src[2] };
        for (0..num_prop) |j| m.properties.items[i * num_prop + j] = src[3 + j];
    }

    // 每段一个网格编号
    const tri_ref = try gpa.alloc(impl_mod.TriRef, num_tri);
    defer gpa.free(tri_ref);
    const runs = @max(1, mesh.run_original_id.len);
    const run_index = try gpa.alloc(u32, runs + 1);
    defer gpa.free(run_index);
    if (mesh.run_index.len == 0) {
        run_index[0] = 0;
        run_index[runs] = @intCast(mesh.tri_verts.len);
    } else {
        @memcpy(run_index[0..@min(mesh.run_index.len, runs + 1)], mesh.run_index[0..@min(mesh.run_index.len, runs + 1)]);
        if (mesh.run_index.len < runs + 1) run_index[runs] = @intCast(mesh.tri_verts.len);
    }
    const start_id = impl_mod.reserveIds(@intCast(runs));
    for (0..runs) |i| {
        const mesh_id = start_id + @as(i32, @intCast(i));
        const original_id: i32 = if (mesh.run_original_id.len == 0) start_id else @intCast(mesh.run_original_id[i]);
        for (run_index[i] / 3..run_index[i + 1] / 3) |t| {
            tri_ref[t] = .{ .mesh_id = mesh_id, .original_id = original_id, .face_id = if (mesh.face_id.len == 0) -1 else @intCast(mesh.face_id[t]), .coplanar_id = @intCast(t) };
        }
        var rel: impl_mod.Relation = .{ .original_id = original_id, .has_normals = mesh.hasNormals(i) and num_prop >= 3 };
        if (mesh.run_transform.len != 0) {
            var a: [12]f64 = undefined;
            for (&a, mesh.run_transform[12 * i ..][0..12]) |*d, s| d.* = s;
            rel.transform = .fromArray(a);
            rel.back_side = mesh.backside(i);
        }
        try m.mesh_relation.mesh_id_transform.put(gpa, mesh_id, rel);
    }

    // 三角形：去掉合并后退化的
    var tri_prop: std.ArrayList(IVec3) = try .initCapacity(gpa, num_tri);
    defer tri_prop.deinit(gpa);
    var tri_vert: std.ArrayList(IVec3) = .empty;
    defer tri_vert.deinit(gpa);
    const needs_prop_map = num_prop > 0 and prop2vert.len > 0;
    if (needs_prop_map) try tri_vert.ensureTotalCapacity(gpa, num_tri);
    try m.mesh_relation.tri_ref.ensureTotalCapacity(gpa, num_tri);
    for (0..num_tri) |i| {
        var tp: IVec3 = undefined;
        var tv: IVec3 = undefined;
        for (0..3) |j| {
            const v = mesh.tri_verts[3 * i + j];
            tp[j] = @intCast(v);
            tv[j] = if (prop2vert.len == 0) @intCast(v) else prop2vert[v];
        }
        if (tv[0] == tv[1] or tv[1] == tv[2] or tv[2] == tv[0]) continue;
        if (needs_prop_map) {
            tri_prop.appendAssumeCapacity(tp);
            tri_vert.appendAssumeCapacity(tv);
        } else {
            tri_prop.appendAssumeCapacity(tv);
        }
        m.mesh_relation.tri_ref.appendAssumeCapacity(tri_ref[i]);
    }

    try m.createHalfedges(tri_prop.items, tri_vert.items);
    if (!m.isManifold()) {
        m.makeEmpty(.not_manifold);
        return m;
    }
    m.calculateBBox();
    m.setEpsilon(-1, F == f32);
    // 算顶点法线之前要先拆开捏在一起的顶点
    try m.cleanupTopology();
    try m.dedupePropVerts();
    try m.setNormalsAndCoplanar();
    try m.removeDegenerates(0);
    try m.removeUnreferencedVerts();
    try m.sortGeometry();
    if (!m.isFinite()) {
        m.makeEmpty(.non_finite_vertex);
        return m;
    }
    // 从输入网格建的不是原始网格（输入才是）
    m.mesh_relation.original_id = -1;
    return m;
}

/// 导出成 MeshGL（上游 GetMeshGLImpl）：三角形按（原始编号、网格编号）分段，属性不同的顶点拆开并记进合并表。
/// normal_idx ≥ 0 时把第 normal_idx 个额外属性起的三个数当法线变换、单位化
pub fn toMeshGL(gpa: Allocator, m: *const Impl, comptime F: type, normal_idx: i32) Allocator.Error!MeshGLP(F) {
    const num_prop = m.num_prop;
    const num_tri = m.numTri();
    const is_original = m.mesh_relation.original_id >= 0;
    const update_normals = !is_original and normal_idx >= 0;
    const out_num_prop: u32 = @intCast(3 + num_prop);

    var tolerance: F = @floatCast(m.tolerance);
    if (F == f32) tolerance = @max(tolerance, @as(F, @floatCast(std.math.floatEps(f32) * m.bbox.maxAbsCoord())));

    // 三角形分段（原始网格保持原来的顺序）
    const tri_ref = m.mesh_relation.tri_ref.items;
    const new2old = try gpa.alloc(u32, num_tri);
    defer gpa.free(new2old);
    for (new2old, 0..) |*t, i| t.* = @intCast(i);
    if (!is_original) {
        std.sort.block(u32, new2old, tri_ref, struct {
            fn lt(r: []const impl_mod.TriRef, a: u32, b: u32) bool {
                return if (r[a].original_id == r[b].original_id) r[a].mesh_id < r[b].mesh_id else r[a].original_id < r[b].original_id;
            }
        }.lt);
    }

    var tri_verts = try gpa.alloc(u32, 3 * num_tri);
    errdefer gpa.free(tri_verts);
    const face_id = try gpa.alloc(u32, num_tri);
    errdefer gpa.free(face_id);
    var run_index: std.ArrayList(u32) = .empty;
    errdefer run_index.deinit(gpa);
    var run_original_id: std.ArrayList(u32) = .empty;
    errdefer run_original_id.deinit(gpa);
    var run_flags: std.ArrayList(u8) = .empty;
    errdefer run_flags.deinit(gpa);
    var run_transform: std.ArrayList(F) = .empty;
    errdefer run_transform.deinit(gpa);

    const Runs = struct {
        index: *std.ArrayList(u32),
        original: *std.ArrayList(u32),
        flags: *std.ArrayList(u8),
        transform: *std.ArrayList(F),
        is_original: bool,
        gpa: Allocator,

        fn add(r: @This(), tri: usize, rel: impl_mod.Relation) Allocator.Error!void {
            try r.index.append(r.gpa, @intCast(3 * tri));
            try r.original.append(r.gpa, @bitCast(rel.original_id));
            try r.flags.append(r.gpa, @as(u8, @intFromBool(rel.back_side)) | (@as(u8, @intFromBool(rel.has_normals)) << 1));
            // 原始网格的变换总是单位阵，不导出
            if (!r.is_original) {
                inline for (0..4) |col| inline for (0..3) |row| try r.transform.append(r.gpa, @floatCast(rel.transform.cols[col][row]));
            }
        }
    };
    const runs: Runs = .{ .index = &run_index, .original = &run_original_id, .flags = &run_flags, .transform = &run_transform, .is_original = is_original, .gpa = gpa };
    // 还没出现过的网格编号（最后给没有三角形的原始网格补空段）
    const used = try gpa.alloc(bool, m.mesh_relation.mesh_id_transform.count());
    defer gpa.free(used);
    @memset(used, false);
    var last_id: i32 = -1;
    for (0..num_tri) |t| {
        const old = new2old[t];
        const ref = tri_ref[old];
        face_id[t] = @bitCast(if (ref.face_id >= 0) ref.face_id else ref.coplanar_id);
        for (0..3) |i| tri_verts[3 * t + i] = @intCast(m.halfedge.startOf(@intCast(3 * old + i)));
        if (ref.mesh_id != last_id) {
            const ids = m.mesh_relation.mesh_id_transform.ids.items;
            var rel: impl_mod.Relation = .{};
            if (std.mem.findScalar(i32, ids, ref.mesh_id)) |k| {
                if (!used[k]) rel = m.mesh_relation.mesh_id_transform.rels.items[k];
                used[k] = true;
            }
            try runs.add(t, rel);
            last_id = ref.mesh_id;
        }
    }
    for (used, m.mesh_relation.mesh_id_transform.rels.items) |u, rel| {
        if (!u) try runs.add(num_tri, rel);
    }
    try run_index.append(gpa, @intCast(3 * num_tri));

    var vert_props: std.ArrayList(F) = .empty;
    errdefer vert_props.deinit(gpa);
    var merge_from: std.ArrayList(u32) = .empty;
    errdefer merge_from.deinit(gpa);
    var merge_to: std.ArrayList(u32) = .empty;
    errdefer merge_to.deinit(gpa);

    if (num_prop == 0) {
        try vert_props.resize(gpa, 3 * m.numVert());
        for (m.vert_pos.items, 0..) |v, i| {
            inline for (0..3) |k| vert_props.items[3 * i + k] = @floatCast(v[k]);
        }
    } else {
        // 位置一样、属性不同的顶点拆开（第一次出现的顶点序号记下，之后的进合并表）
        const vert2idx = try gpa.alloc(i32, m.numVert());
        defer gpa.free(vert2idx);
        @memset(vert2idx, -1);
        var seen: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        defer seen.deinit(gpa);
        try vert_props.ensureTotalCapacity(gpa, m.numPropVert() * out_num_prop);
        for (0..run_original_id.items.len) |run| {
            for (run_index.items[run] / 3..run_index.items[run + 1] / 3) |t| {
                for (0..3) |i| {
                    const prop: u32 = @intCast(m.halfedge.prop(@intCast(3 * new2old[t] + i)));
                    const vert = tri_verts[3 * t + i];
                    const gop = try seen.getOrPut(gpa, (@as(u64, vert) << 32) | prop);
                    if (gop.found_existing) {
                        tri_verts[3 * t + i] = gop.value_ptr.*;
                        continue;
                    }
                    const idx: u32 = @intCast(vert_props.items.len / out_num_prop);
                    gop.value_ptr.* = idx;
                    tri_verts[3 * t + i] = idx;
                    const start = vert_props.items.len;
                    const p = m.vert_pos.items[vert];
                    inline for (0..3) |k| try vert_props.append(gpa, @floatCast(p[k]));
                    for (m.properties.items[prop * num_prop ..][0..num_prop]) |x| try vert_props.append(gpa, @floatCast(x));
                    if (update_normals) {
                        const n0 = start + 3 + @as(usize, @intCast(normal_idx));
                        var normal: math.Vec3d = .{ vert_props.items[n0], vert_props.items[n0 + 1], vert_props.items[n0 + 2] };
                        const run_has_n = run_flags.items[run] & 2 != 0;
                        if (!run_has_n) {
                            var a: [12]f64 = undefined;
                            for (&a, run_transform.items[12 * run ..][0..12]) |*d, s| d.* = s;
                            const sign: f64 = if (run_flags.items[run] & 1 != 0) -1 else 1;
                            normal = math.Mat3x4d.fromArray(a).normalMatrix().scale(sign).mulVec(normal);
                        }
                        normal = math.normalize(normal);
                        inline for (0..3) |k| vert_props.items[n0 + k] = @floatCast(normal[k]);
                    }
                    if (vert2idx[vert] == -1) {
                        vert2idx[vert] = @intCast(idx);
                    } else {
                        try merge_from.append(gpa, idx);
                        try merge_to.append(gpa, @intCast(vert2idx[vert]));
                    }
                }
            }
        }
    }

    return .{
        .num_prop = out_num_prop,
        .vert_properties = try vert_props.toOwnedSlice(gpa),
        .tri_verts = tri_verts,
        .merge_from_vert = try merge_from.toOwnedSlice(gpa),
        .merge_to_vert = try merge_to.toOwnedSlice(gpa),
        .run_index = try run_index.toOwnedSlice(gpa),
        .run_original_id = try run_original_id.toOwnedSlice(gpa),
        .run_transform = try run_transform.toOwnedSlice(gpa),
        .run_flags = try run_flags.toOwnedSlice(gpa),
        .face_id = face_id,
        .tolerance = tolerance,
    };
}

const testing = std.testing;

test "MeshGL：导入、导出往返（带属性、合并表）" {
    const gpa = testing.allocator;
    // 立方体，每个面四个顶点（属性 = 面法线），用合并表连起来
    var c: Impl = try .fromShape(gpa, .cube, .identity);
    defer c.deinit();
    const plain = try toMeshGL(gpa, &c, f32, -1);
    defer plain.deinit(gpa);
    try testing.expectEqual(@as(usize, 8), plain.numVert());
    try testing.expectEqual(@as(usize, 12), plain.numTri());
    var back = try fromMeshGL(gpa, f32, plain);
    defer back.deinit();
    try testing.expectEqual(impl_mod.Error.no_error, back.status);
    try testing.expectEqual(@as(usize, 8), back.numVert());
    try testing.expectApproxEqAbs(@as(f64, 1), back.getProperty(.volume), 1e-6);

    // 带属性：每个三角形的角各自一份属性（全是不同的值），合并表把位置一样的连起来
    var props: std.ArrayList(f64) = .empty;
    defer props.deinit(gpa);
    var tris: std.ArrayList(u32) = .empty;
    defer tris.deinit(gpa);
    var from: std.ArrayList(u32) = .empty;
    defer from.deinit(gpa);
    var to: std.ArrayList(u32) = .empty;
    defer to.deinit(gpa);
    for (0..plain.numTri()) |t| {
        for (0..3) |i| {
            const v = plain.tri_verts[3 * t + i];
            const idx: u32 = @intCast(props.items.len / 4);
            const p = plain.position(v);
            try props.appendSlice(gpa, &.{ p[0], p[1], p[2], @floatFromInt(t) });
            try tris.append(gpa, idx);
            try from.append(gpa, idx);
            try to.append(gpa, v);
        }
    }
    // 合并到的目标也得在属性表里：前 8 个属性顶点就是原来的 8 个顶点
    var all_props: std.ArrayList(f64) = .empty;
    defer all_props.deinit(gpa);
    for (0..8) |v| {
        const p = plain.position(v);
        try all_props.appendSlice(gpa, &.{ p[0], p[1], p[2], -1 });
    }
    try all_props.appendSlice(gpa, props.items);
    for (tris.items, from.items) |*t, *f| {
        t.* += 8;
        f.* += 8;
    }
    const with_props: MeshGL64 = .{ .num_prop = 4, .vert_properties = all_props.items, .tri_verts = tris.items, .merge_from_vert = from.items, .merge_to_vert = to.items };
    var m = try fromMeshGL(gpa, f64, with_props);
    defer m.deinit();
    try testing.expectEqual(impl_mod.Error.no_error, m.status);
    try testing.expectEqual(@as(usize, 8), m.numVert());
    try testing.expectEqual(@as(usize, 1), m.num_prop);
    // 同一个三角形里的角属性一样，相邻三角形属性不同：每个三角形 3 个属性顶点
    try testing.expectEqual(@as(usize, 36), m.numPropVert());
    const out = try toMeshGL(gpa, &m, f64, -1);
    defer out.deinit(gpa);
    try testing.expectEqual(@as(usize, 36), out.numVert());
    try testing.expectEqual(@as(usize, 36 - 8), out.merge_from_vert.len);
    try testing.expectEqual(@as(usize, 1), out.run_original_id.len);

    // 坏输入
    var bad = try fromMeshGL(gpa, f64, .{ .num_prop = 3, .vert_properties = all_props.items[0..9], .tri_verts = tris.items[0..3] });
    defer bad.deinit();
    try testing.expectEqual(impl_mod.Error.not_manifold, bad.status);
}
