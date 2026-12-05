//! 半边网格（上游 Manifold::Impl）：顶点位置（f64）、半边（起点 / 配对 / 属性顶点三列）、顶点属性、
//! 每个三角形的来源（TriRef）和网格编号到原始网格的关系；面法线、顶点法线、包围盒、epsilon / tolerance。
//! 保证是有向的 2 流形（每条半边有配对，起点终点互换）。
//! 移植自 Manifold v3.5.2 src/impl.h / impl.cpp、shared.h、properties.cpp（一部分）（Apache-2.0）。
//!
//! 和上游不同（自己定的）：容器是 std.ArrayList + 显式分配器（上游 Vec / SharedVec 写时复制，这里要复制时显式 clone）；
//! 网格编号到关系的表是按编号排好的数组（上游 std::map，要按编号顺序遍历）；不做取消 / 进度、切线（光滑）、OBJ 读写。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3d;
const IVec3 = common.IVec3;
const Box = math.Aabbd;
const Mat3x4 = math.Mat3x4d;
const sort = @import("sort.zig");
const edge_op = @import("edge_op.zig");
const collider_mod = @import("../boolean/collider.zig");
const trig = @import("../geometry/trig.zig");

/// 出错的原因（上游 Manifold::Error）
pub const Error = enum(u8) {
    no_error,
    non_finite_vertex,
    not_manifold,
    vertex_out_of_bounds,
    properties_wrong_length,
    missing_position_properties,
    merge_vectors_different_lengths,
    merge_index_out_of_bounds,
    transform_wrong_length,
    run_index_wrong_length,
    face_id_wrong_length,
    invalid_construction,
    result_too_large,
};

pub fn nextHalfedge(current: i32) i32 {
    return if (@mod(current, 3) == 2) current - 2 else current + 1;
}

pub fn prevHalfedge(current: i32) i32 {
    return if (@mod(current, 3) == 0) current + 2 else current - 1;
}

/// 一条半边的值（临时用；持久存储见 Halfedges）
pub const Halfedge = struct {
    start_vert: i32,
    end_vert: i32,
    paired_halfedge: i32,
    prop_vert: i32,

    pub fn isForward(h: Halfedge) bool {
        return h.start_vert < h.end_vert;
    }
};

/// 半边表：三列（起点、配对、属性顶点），终点是同一面下一条半边的起点（上游 Halfedges）
pub const Halfedges = struct {
    start: std.ArrayList(i32) = .empty,
    paired: std.ArrayList(i32) = .empty,
    prop_vert: std.ArrayList(i32) = .empty,

    pub fn deinit(h: *Halfedges, gpa: Allocator) void {
        h.start.deinit(gpa);
        h.paired.deinit(gpa);
        h.prop_vert.deinit(gpa);
    }

    pub fn clone(h: *const Halfedges, gpa: Allocator) Allocator.Error!Halfedges {
        var out: Halfedges = .{};
        errdefer out.deinit(gpa);
        out.start = try h.start.clone(gpa);
        out.paired = try h.paired.clone(gpa);
        out.prop_vert = try h.prop_vert.clone(gpa);
        return out;
    }

    pub fn size(h: *const Halfedges) usize {
        return h.start.items.len;
    }

    pub fn resize(h: *Halfedges, gpa: Allocator, n: usize) Allocator.Error!void {
        try h.start.resize(gpa, n);
        try h.paired.resize(gpa, n);
        try h.prop_vert.resize(gpa, n);
    }

    pub fn clear(h: *Halfedges) void {
        h.start.clearRetainingCapacity();
        h.paired.clearRetainingCapacity();
        h.prop_vert.clearRetainingCapacity();
    }

    pub fn startOf(h: *const Halfedges, i: i32) i32 {
        return h.start.items[@intCast(i)];
    }
    pub fn endOf(h: *const Halfedges, i: i32) i32 {
        return h.start.items[@intCast(nextHalfedge(i))];
    }
    pub fn pair(h: *const Halfedges, i: i32) i32 {
        return h.paired.items[@intCast(i)];
    }
    pub fn prop(h: *const Halfedges, i: i32) i32 {
        return h.prop_vert.items[@intCast(i)];
    }
    pub fn setStart(h: *Halfedges, i: i32, v: i32) void {
        h.start.items[@intCast(i)] = v;
    }
    pub fn setEnd(h: *Halfedges, i: i32, v: i32) void {
        h.start.items[@intCast(nextHalfedge(i))] = v;
    }
    pub fn setPair(h: *Halfedges, i: i32, p: i32) void {
        h.paired.items[@intCast(i)] = p;
    }
    pub fn setProp(h: *Halfedges, i: i32, p: i32) void {
        h.prop_vert.items[@intCast(i)] = p;
    }
    pub fn isForward(h: *const Halfedges, i: i32) bool {
        return h.startOf(i) < h.endOf(i);
    }
    pub fn get(h: *const Halfedges, i: i32) Halfedge {
        return .{ .start_vert = h.startOf(i), .end_vert = h.endOf(i), .paired_halfedge = h.pair(i), .prop_vert = h.prop(i) };
    }
    pub fn set(h: *Halfedges, i: i32, start_vert: i32, paired_halfedge: i32, prop_vert: i32) void {
        h.setStart(i, start_vert);
        h.setPair(i, paired_halfedge);
        h.setProp(i, prop_vert);
    }
    pub fn append(h: *Halfedges, gpa: Allocator, start_vert: i32, paired_halfedge: i32, prop_vert: i32) Allocator.Error!void {
        try h.start.append(gpa, start_vert);
        try h.paired.append(gpa, paired_halfedge);
        try h.prop_vert.append(gpa, prop_vert);
    }
};

/// 三角形翻面后半边的新位置（上游 FlipHalfedge）
fn flipHalfedge(halfedge: i32) i32 {
    const tri = @divTrunc(halfedge, 3);
    return 3 * tri + (2 - (halfedge - 3 * tri));
}

/// 三角形的来源（上游 TriRef）
pub const TriRef = struct {
    /// 网格实例的编号；meshID 和 coplanarID 都一样的两个三角形共面、来自同一个面
    mesh_id: i32,
    /// 来自哪个原始网格（重新贴 UV 之类用）
    original_id: i32,
    /// MeshGL 输入里给的面编号，原样传下去（不同面编号之间的边不折叠）；没给时 -1
    face_id: i32,
    /// 共面的三角形同一个值：开始是一个代表三角形的序号，布尔之后可能指向已经不在了的三角形
    coplanar_id: i32,

    pub fn sameFace(a: TriRef, b: TriRef) bool {
        return a.mesh_id == b.mesh_id and a.coplanar_id == b.coplanar_id and a.face_id == b.face_id;
    }
};

/// 网格实例相对原始网格的变换（上游 Relation）
pub const Relation = struct {
    original_id: i32 = -1,
    transform: Mat3x4 = .identity,
    back_side: bool = false,
    /// 这个实例的属性 0..2 是世界坐标的顶点法线
    has_normals: bool = false,
};

/// 网格编号 → 关系，按编号排好（上游 std::map<int, Relation>）
pub const MeshIdTransform = struct {
    ids: std.ArrayList(i32) = .empty,
    rels: std.ArrayList(Relation) = .empty,

    pub fn deinit(m: *MeshIdTransform, gpa: Allocator) void {
        m.ids.deinit(gpa);
        m.rels.deinit(gpa);
    }

    pub fn clone(m: *const MeshIdTransform, gpa: Allocator) Allocator.Error!MeshIdTransform {
        var out: MeshIdTransform = .{ .ids = try m.ids.clone(gpa) };
        errdefer out.ids.deinit(gpa);
        out.rels = try m.rels.clone(gpa);
        return out;
    }

    pub fn count(m: *const MeshIdTransform) usize {
        return m.ids.items.len;
    }

    fn index(m: *const MeshIdTransform, id: i32) struct { found: bool, i: usize } {
        const i = std.sort.lowerBound(i32, m.ids.items, id, struct {
            fn cmp(ctx: i32, x: i32) std.math.Order {
                return std.math.order(ctx, x);
            }
        }.cmp);
        return .{ .found = i < m.ids.items.len and m.ids.items[i] == id, .i = i };
    }

    pub fn get(m: *const MeshIdTransform, id: i32) ?*Relation {
        const r = m.index(id);
        return if (r.found) &m.rels.items[r.i] else null;
    }

    /// 插入或覆盖
    pub fn put(m: *MeshIdTransform, gpa: Allocator, id: i32, rel: Relation) Allocator.Error!void {
        const r = m.index(id);
        if (r.found) {
            m.rels.items[r.i] = rel;
            return;
        }
        try m.ids.insert(gpa, r.i, id);
        errdefer _ = m.ids.orderedRemove(r.i);
        try m.rels.insert(gpa, r.i, rel);
    }

    pub fn clear(m: *MeshIdTransform) void {
        m.ids.clearRetainingCapacity();
        m.rels.clearRetainingCapacity();
    }
};

pub const MeshRelation = struct {
    /// 这个网格是原始网格时它的编号，否则 -1
    original_id: i32 = -1,
    mesh_id_transform: MeshIdTransform = .{},
    tri_ref: std.ArrayList(TriRef) = .empty,

    pub fn deinit(m: *MeshRelation, gpa: Allocator) void {
        m.mesh_id_transform.deinit(gpa);
        m.tri_ref.deinit(gpa);
    }

    pub fn clone(m: *const MeshRelation, gpa: Allocator) Allocator.Error!MeshRelation {
        var out: MeshRelation = .{ .original_id = m.original_id, .mesh_id_transform = try m.mesh_id_transform.clone(gpa) };
        errdefer out.mesh_id_transform.deinit(gpa);
        out.tri_ref = try m.tri_ref.clone(gpa);
        return out;
    }
};

/// 网格编号的全局计数（上游 meshIDCounter_，从 1 开始）
var mesh_id_counter: std.atomic.Value(u32) = .init(1);

/// 领 n 个连续的网格编号，返回第一个（上游 ReserveIDs）
pub fn reserveIds(n: u32) i32 {
    return @intCast(mesh_id_counter.fetchAdd(n, .monotonic));
}

/// 下一个要发的网格编号（比现有的都大；布尔和合成用它做偏移，把不同输入的编号分开）
pub fn peekNextId() i32 {
    return @intCast(mesh_id_counter.load(.monotonic));
}

/// 并查集（路径减半）
pub const DisjointSets = struct {
    parent: []i32,

    pub fn init(gpa: Allocator, n: usize) Allocator.Error!DisjointSets {
        const parent = try gpa.alloc(i32, n);
        for (parent, 0..) |*p, i| p.* = @intCast(i);
        return .{ .parent = parent };
    }
    pub fn deinit(d: DisjointSets, gpa: Allocator) void {
        gpa.free(d.parent);
    }
    pub fn find(d: DisjointSets, x_in: i32) i32 {
        var x = x_in;
        while (d.parent[@intCast(x)] != x) {
            const p = d.parent[@intCast(x)];
            d.parent[@intCast(x)] = d.parent[@intCast(p)];
            x = p;
        }
        return x;
    }
    pub fn unite(d: DisjointSets, a: i32, b: i32) void {
        const ra = d.find(a);
        const rb = d.find(b);
        if (ra == rb) return;
        // 小的当根（结果和合并顺序无关）
        if (ra < rb) d.parent[@intCast(rb)] = ra else d.parent[@intCast(ra)] = rb;
    }
};

/// 基本形体（上游 Impl::Shape）
pub const Shape = enum { tetrahedron, cube, octahedron };

pub const Impl = struct {
    gpa: Allocator,
    bbox: Box = .{},
    epsilon: f64 = -1,
    tolerance: f64 = -1,
    num_prop: usize = 0,
    status: Error = .no_error,
    vert_pos: std.ArrayList(Vec3) = .empty,
    halfedge: Halfedges = .{},
    properties: std.ArrayList(f64) = .empty,
    vert_normal: std.ArrayList(Vec3) = .empty,
    face_normal: std.ArrayList(Vec3) = .empty,
    mesh_relation: MeshRelation = .{},
    collider: collider_mod.Collider = .{},

    pub fn init(gpa: Allocator) Impl {
        return .{ .gpa = gpa };
    }

    // 排序和重排（sort.zig）
    pub const sortGeometry = sort.sortGeometry;
    pub const getFaceBoxMorton = sort.getFaceBoxMorton;
    pub const gatherFaces = sort.gatherFaces;
    pub const gatherFacesFrom = sort.gatherFacesFrom;
    pub const reorderHalfedges = sort.reorderHalfedges;
    pub const reindexVerts = sort.reindexVerts;
    // 拓扑清理和简化（edge_op.zig）
    pub const cleanupTopology = edge_op.cleanupTopology;
    pub const simplifyTopology = edge_op.simplifyTopology;
    pub const removeDegenerates = edge_op.removeDegenerates;

    /// 单位四面体 / 立方体（第一卦限）/ 八面体，再过一个变换（上游 Impl(Shape, mat3x4)）
    pub fn fromShape(gpa: Allocator, shape: Shape, t: Mat3x4) Allocator.Error!Impl {
        const verts: []const Vec3, const tris: []const IVec3 = switch (shape) {
            .tetrahedron => .{
                &.{ .{ -1, -1, 1 }, .{ -1, 1, -1 }, .{ 1, -1, -1 }, .{ 1, 1, 1 } },
                &.{ .{ 2, 0, 1 }, .{ 0, 3, 1 }, .{ 2, 3, 0 }, .{ 3, 2, 1 } },
            },
            .cube => .{
                &.{ .{ 0, 0, 0 }, .{ 0, 0, 1 }, .{ 0, 1, 0 }, .{ 0, 1, 1 }, .{ 1, 0, 0 }, .{ 1, 0, 1 }, .{ 1, 1, 0 }, .{ 1, 1, 1 } },
                &.{ .{ 1, 0, 4 }, .{ 2, 4, 0 }, .{ 1, 3, 0 }, .{ 3, 1, 5 }, .{ 3, 2, 0 }, .{ 3, 7, 2 }, .{ 5, 4, 6 }, .{ 5, 1, 4 }, .{ 6, 4, 2 }, .{ 7, 6, 2 }, .{ 7, 3, 5 }, .{ 7, 5, 6 } },
            },
            .octahedron => .{
                &.{ .{ 1, 0, 0 }, .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } },
                &.{ .{ 0, 2, 4 }, .{ 1, 5, 3 }, .{ 2, 1, 4 }, .{ 3, 5, 0 }, .{ 1, 3, 4 }, .{ 0, 5, 2 }, .{ 3, 0, 4 }, .{ 2, 5, 1 } },
            },
        };
        var m: Impl = .init(gpa);
        errdefer m.deinit();
        try m.vert_pos.ensureTotalCapacity(gpa, verts.len);
        for (verts) |v| m.vert_pos.appendAssumeCapacity(t.mulPoint(v));
        try m.createHalfedges(tris, &.{});
        try m.initializeOriginal();
        m.calculateBBox();
        m.setEpsilon(-1, false);
        try m.sortGeometry();
        try m.setNormalsAndCoplanar();
        return m;
    }

    pub fn deinit(m: *Impl) void {
        const gpa = m.gpa;
        m.vert_pos.deinit(gpa);
        m.halfedge.deinit(gpa);
        m.properties.deinit(gpa);
        m.vert_normal.deinit(gpa);
        m.face_normal.deinit(gpa);
        m.mesh_relation.deinit(gpa);
        m.collider.deinit(gpa);
        m.* = undefined;
    }

    /// 深拷贝
    pub fn clone(m: *const Impl) Allocator.Error!Impl {
        const gpa = m.gpa;
        var out: Impl = .{ .gpa = gpa, .bbox = m.bbox, .epsilon = m.epsilon, .tolerance = m.tolerance, .num_prop = m.num_prop, .status = m.status };
        errdefer out.deinit();
        out.vert_pos = try m.vert_pos.clone(gpa);
        out.halfedge = try m.halfedge.clone(gpa);
        out.properties = try m.properties.clone(gpa);
        out.vert_normal = try m.vert_normal.clone(gpa);
        out.face_normal = try m.face_normal.clone(gpa);
        out.mesh_relation = try m.mesh_relation.clone(gpa);
        out.collider = try m.collider.clone(gpa);
        return out;
    }

    pub fn isEmpty(m: *const Impl) bool {
        return m.numTri() == 0;
    }
    pub fn numVert(m: *const Impl) usize {
        return m.vert_pos.items.len;
    }
    pub fn numEdge(m: *const Impl) usize {
        return m.halfedge.size() / 2;
    }
    pub fn numTri(m: *const Impl) usize {
        return m.halfedge.size() / 3;
    }
    pub fn numPropVert(m: *const Impl) usize {
        return if (m.num_prop == 0) m.numVert() else m.properties.items.len / m.num_prop;
    }

    /// 亏格（欧拉示性数 χ = V - E + F，亏格 = 1 - χ / 2）
    pub fn genus(m: *const Impl) i32 {
        const chi: i64 = @as(i64, @intCast(m.numVert())) - @as(i64, @intCast(m.numEdge())) + @as(i64, @intCast(m.numTri()));
        return @intCast(1 - @divTrunc(chi, 2));
    }

    /// 变成空网格（上游 MakeEmpty）
    pub fn makeEmpty(m: *Impl, status: Error) void {
        m.bbox = .{};
        m.vert_pos.clearRetainingCapacity();
        m.halfedge.clear();
        m.vert_normal.clearRetainingCapacity();
        m.face_normal.clearRetainingCapacity();
        m.mesh_relation.mesh_id_transform.clear();
        m.mesh_relation.tri_ref.clearRetainingCapacity();
        m.mesh_relation.original_id = -1;
        m.collider.clear();
        m.status = status;
    }

    /// 绕顶点走一圈：从 halfedge 出发，每次跳到 next(pair(当前))（上游 ForVert）
    pub fn forVert(m: *const Impl, halfedge: i32, ctx: anytype, comptime f: fn (@TypeOf(ctx), i32) void) void {
        var current = halfedge;
        while (true) {
            current = nextHalfedge(m.halfedge.pair(current));
            f(ctx, current);
            if (current == halfedge) break;
        }
    }

    /// 所有顶点都是有限数（上游 IsFinite）
    pub fn isFinite(m: *const Impl) bool {
        for (m.vert_pos.items) |v| {
            if (!math.isFinite(v)) return false;
        }
        return true;
    }

    /// 包围盒（忽略 NaN；不是有限的就变空网格；上游 CalculateBBox）
    pub fn calculateBBox(m: *Impl) void {
        var lo = math.splat(math.Vec3d, std.math.inf(f64));
        var hi = math.splat(math.Vec3d, -std.math.inf(f64));
        for (m.vert_pos.items) |v| {
            if (std.math.isNan(v[0])) continue;
            lo = @min(lo, v);
            hi = @max(hi, v);
        }
        m.bbox = .{ .min = lo, .max = hi };
        if (!m.bbox.isFinite()) m.makeEmpty(.no_error);
    }

    /// 按包围盒定 epsilon，min_epsilon 是下限（上游 SetEpsilon）
    pub fn setEpsilon(m: *Impl, min_epsilon: f64, use_single: bool) void {
        m.epsilon = common.maxEpsilon(min_epsilon, m.bbox);
        var min_tol = m.epsilon;
        if (use_single) min_tol = @max(min_tol, std.math.floatEps(f32) * m.bbox.maxAbsCoord());
        m.tolerance = @max(m.tolerance, min_tol);
    }

    /// 是有向的流形、数据结构自洽（上游 IsManifold）
    pub fn isManifold(m: *const Impl) bool {
        const h = &m.halfedge;
        const n = h.size();
        if (n == 0) return true;
        if (n % 3 != 0) return false;
        for (0..n) |e| {
            const edge: i32 = @intCast(e);
            const start = h.startOf(edge);
            const end = h.endOf(edge);
            const p = h.pair(edge);
            if (start == -1 and end == -1 and p == -1) continue;
            if (h.startOf(nextHalfedge(edge)) == -1 or h.startOf(nextHalfedge(nextHalfedge(edge))) == -1) return false;
            if (p == -1) return false;
            if (h.pair(p) != edge or start == end or start != h.endOf(p) or end != h.startOf(p)) return false;
        }
        return true;
    }

    /// 体积或表面积（Kahan 求和；上游 GetProperty）
    pub fn getProperty(m: *const Impl, comptime what: enum { volume, surface_area }) f64 {
        if (m.isEmpty()) return 0;
        var value: f64 = 0;
        var compensation: f64 = 0;
        for (0..m.numTri()) |t| {
            const tri: i32 = @intCast(t);
            const v = m.vert_pos.items[@intCast(m.halfedge.startOf(3 * tri))];
            const c = math.cross(m.vert_pos.items[@intCast(m.halfedge.startOf(3 * tri + 1))] - v, m.vert_pos.items[@intCast(m.halfedge.startOf(3 * tri + 2))] - v);
            const value1 = switch (what) {
                .volume => math.dot(c, v) / 6.0,
                .surface_area => math.length(c) / 2.0,
            };
            const t1 = value + value1;
            compensation += (value - t1) + value1;
            value = t1;
        }
        return value + compensation;
    }

    /// 没被半边引用的顶点标成 NaN（之后排序时去掉；上游 RemoveUnreferencedVerts）
    pub fn removeUnreferencedVerts(m: *Impl) Allocator.Error!void {
        const keep = try m.gpa.alloc(bool, m.numVert());
        defer m.gpa.free(keep);
        @memset(keep, false);
        for (m.halfedge.start.items) |s| {
            if (s >= 0) keep[@intCast(s)] = true;
        }
        for (keep, m.vert_pos.items) |k, *v| {
            if (!k) v.* = math.splat(math.Vec3d, std.math.nan(f64));
        }
    }

    /// 这个网格成为一个新的原始网格（上游 InitializeOriginal）
    pub fn initializeOriginal(m: *Impl) Allocator.Error!void {
        const mesh_id = reserveIds(1);
        m.mesh_relation.original_id = mesh_id;
        const tri_ref = &m.mesh_relation.tri_ref;
        const old_len = tri_ref.items.len;
        try tri_ref.resize(m.gpa, m.numTri());
        for (tri_ref.items, 0..) |*r, i| {
            r.* = .{ .mesh_id = mesh_id, .original_id = mesh_id, .face_id = -1, .coplanar_id = if (i < old_len) r.coplanar_id else -1 };
        }
        const had_normals = m.allHaveNormals();
        m.mesh_relation.mesh_id_transform.clear();
        try m.mesh_relation.mesh_id_transform.put(m.gpa, mesh_id, .{ .original_id = mesh_id, .has_normals = had_normals });
    }

    /// 每个网格实例都带法线（属性 0..2）
    pub fn allHaveNormals(m: *const Impl) bool {
        const rels = m.mesh_relation.mesh_id_transform.rels.items;
        if (rels.len == 0) return false;
        for (rels) |r| {
            if (!r.has_normals) return false;
        }
        return true;
    }

    /// 面法线和共面分组（面积大的三角形先当代表，向邻居扩张；上游 SetNormalsAndCoplanar），再算顶点法线
    pub fn setNormalsAndCoplanar(m: *Impl) Allocator.Error!void {
        const gpa = m.gpa;
        const n_tri = m.numTri();
        try m.face_normal.resize(gpa, n_tri);
        const TriPriority = struct { area2: f64, tri: i32 };
        const prio = try gpa.alloc(TriPriority, n_tri);
        defer gpa.free(prio);
        const tri_ref = m.mesh_relation.tri_ref.items;
        const h = &m.halfedge;
        for (prio, 0..) |*p, t| {
            const tri: i32 = @intCast(t);
            tri_ref[t].coplanar_id = -1;
            if (h.startOf(3 * tri) < 0) {
                p.* = .{ .area2 = 0, .tri = tri };
                continue;
            }
            const v = m.vert_pos.items[@intCast(h.startOf(3 * tri))];
            const n = math.cross(m.vert_pos.items[@intCast(h.endOf(3 * tri))] - v, m.vert_pos.items[@intCast(h.endOf(3 * tri + 1))] - v);
            m.face_normal.items[t] = math.normalizeRaw(n);
            if (std.math.isNan(m.face_normal.items[t][0])) m.face_normal.items[t] = .{ 0, 0, 1 };
            p.* = .{ .area2 = math.lengthSq(n), .tri = tri };
        }
        // 按面积从大到小稳定排序（非负的浮点数按位比大小和按值一样，取反就是从大到小）
        {
            const keys = try gpa.alloc(u64, n_tri);
            defer gpa.free(keys);
            const order = try gpa.alloc(u32, n_tri);
            defer gpa.free(order);
            for (keys, order, prio, 0..) |*k, *o, p, i| {
                k.* = ~@as(u64, @bitCast(p.area2));
                o.* = @intCast(i);
            }
            try sort.radixSort(gpa, keys, order);
            const copy = try gpa.dupe(TriPriority, prio);
            defer gpa.free(copy);
            for (prio, order) |*p, o| p.* = copy[o];
        }
        var interior: std.ArrayList(i32) = .empty;
        defer interior.deinit(gpa);
        for (prio) |tp| {
            const t: usize = @intCast(tp.tri);
            if (tri_ref[t].coplanar_id >= 0) continue;
            tri_ref[t].coplanar_id = tp.tri;
            if (h.startOf(3 * tp.tri) < 0) continue;
            const base = m.vert_pos.items[@intCast(h.startOf(3 * tp.tri))];
            const normal = m.face_normal.items[t];
            interior.clearRetainingCapacity();
            try interior.appendSlice(gpa, &.{ 3 * tp.tri, 3 * tp.tri + 1, 3 * tp.tri + 2 });
            while (interior.items.len > 0) {
                const hh = nextHalfedge(h.pair(interior.pop().?));
                const ht: usize = @intCast(@divTrunc(hh, 3));
                if (tri_ref[ht].coplanar_id >= 0) continue;
                const v = m.vert_pos.items[@intCast(h.endOf(hh))];
                if (@abs(math.dot(v - base, normal)) < m.tolerance) {
                    tri_ref[ht].coplanar_id = tp.tri;
                    m.face_normal.items[ht] = normal;
                    if (interior.items.len == 0 or hh != h.pair(interior.items[interior.items.len - 1])) {
                        try interior.append(gpa, hh);
                    } else {
                        _ = interior.pop();
                    }
                    try interior.append(gpa, nextHalfedge(hh));
                }
            }
        }
        try m.calculateVertNormals();
    }

    /// 顶点法线：周围面法线按角度加权（上游 CalculateVertNormals）
    pub fn calculateVertNormals(m: *Impl) Allocator.Error!void {
        const gpa = m.gpa;
        const n_vert = m.numVert();
        try m.vert_normal.resize(gpa, n_vert);
        const first = try gpa.alloc(i32, n_vert);
        defer gpa.free(first);
        @memset(first, std.math.maxInt(i32));
        for (m.halfedge.start.items, 0..) |s, i| {
            if (s < 0) continue;
            const v: usize = @intCast(s);
            first[v] = @min(first[v], @as(i32, @intCast(i)));
        }
        const Ctx = struct { m: *const Impl, normal: *Vec3 };
        for (first, m.vert_normal.items) |f, *out| {
            if (f == std.math.maxInt(i32)) {
                out.* = math.splat(math.Vec3d, 0);
                continue;
            }
            var normal = math.splat(math.Vec3d, 0);
            m.forVert(f, Ctx{ .m = m, .normal = &normal }, struct {
                fn each(c: Ctx, edge: i32) void {
                    const h = &c.m.halfedge;
                    const p = c.m.vert_pos.items;
                    const v0 = p[@intCast(h.startOf(edge))];
                    const v1 = p[@intCast(h.endOf(edge))];
                    const v2 = p[@intCast(h.endOf(nextHalfedge(edge)))];
                    const curr = math.normalizeRaw(v1 - v0);
                    const prev = math.normalizeRaw(v0 - v2);
                    // 退化三角形不算
                    if (!std.math.isFinite(curr[0]) or !std.math.isFinite(prev[0])) return;
                    const d = -math.dot(prev, curr);
                    const phi: f64 = if (d >= 1) 0 else if (d <= -1) std.math.pi else trig.acos(d);
                    c.normal.* += math.splat(math.Vec3d, phi) * c.m.face_normal.items[@intCast(@divTrunc(edge, 3))];
                }
            }.each);
            out.* = math.normalize(normal);
        }
    }

    /// 由三角形建半边（上游 CreateHalfedges）。tri_vert 为空时 tri_prop 同时是顶点和属性顶点序号，
    /// 否则 tri_prop 是属性顶点、tri_vert 是顶点。正好相对的两个三角形一起标成删除（起点 -1）。
    /// 配对：半边按（正向？、小顶点、大顶点、序号）排序，前一半是反向的、后一半是正向的，第 i 个和第 i + E 个配对
    /// （上游顶点多时按小顶点分桶再排，顺序和这里一样）。
    pub fn createHalfedges(m: *Impl, tri_prop: []const IVec3, tri_vert: []const IVec3) Allocator.Error!void {
        const gpa = m.gpa;
        const num_tri = tri_prop.len;
        const num_he = 3 * num_tri;
        const Tmp = struct { start: i32, end: i32, prop: i32 };
        const tmp = try gpa.alloc(Tmp, num_he);
        defer gpa.free(tmp);
        const keys = try gpa.alloc(u64, num_he);
        defer gpa.free(keys);
        const ids_u = try gpa.alloc(u32, num_he);
        defer gpa.free(ids_u);
        for (0..num_tri) |tri| {
            const props = tri_prop[tri];
            const verts = if (tri_vert.len == 0) props else tri_vert[tri];
            for (0..3) |i| {
                const e = 3 * tri + i;
                const v0 = verts[i];
                const v1 = verts[(i + 1) % 3];
                tmp[e] = .{ .start = v0, .end = v1, .prop = props[i] };
                const lo: u64 = @intCast(@min(v0, v1));
                const hi: u64 = @intCast(@max(v0, v1));
                keys[e] = (@as(u64, @intFromBool(v0 < v1)) << 63) | (lo << 32) | hi;
                ids_u[e] = @intCast(e);
            }
        }
        // 稳定排序：同一个键按序号
        try sort.radixSort(gpa, keys, ids_u);
        const ids: []i32 = @ptrCast(ids_u); // 安全：序号都 < num_he（i32 范围内），u32 和 i32 同大小

        // 正好相对的三角形标成删除（可能留下没人引用的顶点，之后去掉）
        const num_edge: i32 = @intCast(num_he / 2);
        const removed = try gpa.alloc(bool, num_he);
        defer gpa.free(removed);
        @memset(removed, false);
        const Pairing = struct {
            tmp: []const Tmp,
            ids: []i32,
            removed: []bool,
            num_edge: i32,

            fn h(p: @This(), x: i32) Tmp {
                return p.tmp[@intCast(x)];
            }
            fn id(p: @This(), x: i32) i32 {
                return p.ids[@intCast(x)];
            }
            fn isRemoved(p: @This(), x: i32) bool {
                return p.removed[@intCast(p.id(x))];
            }

            fn body(p: @This(), i: i32, consecutive_start: i32, segment_end: i32) i32 {
                const pair0 = p.id(i);
                const h0 = p.h(pair0);
                var k = consecutive_start + p.num_edge;
                while (true) {
                    const pair1 = p.id(k);
                    const h1 = p.h(pair1);
                    if (h0.start != h1.end or h0.end != h1.start) break;
                    if (!p.removed[@intCast(pair1)] and p.h(nextHalfedge(pair0)).end == p.h(nextHalfedge(pair1)).end) {
                        p.removed[@intCast(pair0)] = true;
                        p.removed[@intCast(pair1)] = true;
                        const target = i + p.num_edge;
                        if (target != k) {
                            // 挤掉删除的位置，让剩下的边还能对上、相对顺序不变（删掉的留在原处）
                            const dir: i32 = if (target < k) 1 else -1;
                            var a = k;
                            var b = k + dir;
                            while (true) {
                                while (true) {
                                    a -= dir;
                                    const in_range = if (dir > 0) a >= target else a <= target;
                                    if (!(in_range and p.isRemoved(a))) break;
                                }
                                if (!(if (dir > 0) a >= target else a <= target)) break;
                                while (true) {
                                    b -= dir;
                                    if (!(p.isRemoved(b) and b != k)) break;
                                }
                                p.ids[@intCast(b)] = p.id(a);
                            }
                            p.ids[@intCast(target)] = pair1;
                        }
                        break;
                    }
                    k += 1;
                    if (k >= segment_end + p.num_edge) break;
                }
                if (i + 1 == segment_end) return consecutive_start;
                const h1 = p.h(p.id(i + 1));
                if (h1.start == h0.start and h1.end == h0.end) return consecutive_start;
                return i + 1;
            }
        };
        const pairing: Pairing = .{ .tmp = tmp, .ids = ids, .removed = removed, .num_edge = num_edge };
        var consecutive_start: i32 = 0;
        var i: i32 = 0;
        while (i < num_edge) : (i += 1) consecutive_start = pairing.body(i, consecutive_start, num_edge);

        const h = &m.halfedge;
        h.clear();
        try h.resize(gpa, num_he);
        for (0..@intCast(num_edge)) |e| {
            const pair0 = ids[e];
            const pair1 = ids[e + @as(usize, @intCast(num_edge))];
            if (!removed[@intCast(pair0)]) {
                h.set(pair0, tmp[@intCast(pair0)].start, pair1, tmp[@intCast(pair0)].prop);
                h.set(pair1, tmp[@intCast(pair1)].start, pair0, tmp[@intCast(pair1)].prop);
            } else {
                h.set(pair0, -1, -1, 0);
                h.set(pair1, -1, -1, 0);
            }
        }
    }

    /// 两边属性完全相等（浮点数逐位）的属性顶点合并成一个，没人引用的之后由 compactProps 去掉（上游 DedupePropVerts）
    pub fn dedupePropVerts(m: *Impl) Allocator.Error!void {
        const num_prop = m.num_prop;
        if (num_prop == 0) return;
        const gpa = m.gpa;
        const h = &m.halfedge;
        const props = m.properties.items;
        const tri_ref = m.mesh_relation.tri_ref.items;
        const n_pv = m.numPropVert();
        const uf: DisjointSets = try .init(gpa, n_pv);
        defer uf.deinit(gpa);
        for (0..h.size()) |e| {
            const edge: i32 = @intCast(e);
            const p = h.pair(edge);
            if (p < 0) continue;
            if (tri_ref[e / 3].mesh_id != tri_ref[@intCast(@divTrunc(p, 3))].mesh_id) continue;
            const prop0: usize = @intCast(h.prop(edge));
            const prop1: usize = @intCast(h.prop(nextHalfedge(p)));
            if (std.mem.eql(f64, props[num_prop * prop0 ..][0..num_prop], props[num_prop * prop1 ..][0..num_prop])) {
                uf.unite(@intCast(prop0), @intCast(prop1));
            }
        }
        // 每组用序号最大的一个（同上游 label2vert 的取法）
        const rep = try gpa.alloc(i32, n_pv);
        defer gpa.free(rep);
        for (0..n_pv) |v| rep[@intCast(uf.find(@intCast(v)))] = @intCast(v);
        for (h.prop_vert.items) |*p| p.* = rep[@intCast(uf.find(p.*))];
    }

    /// 三角形 tri 所属的网格实例带不带法线（上游 TriHasNormals）
    pub fn triHasNormals(rel: *const MeshRelation, tri: usize) bool {
        const r = rel.mesh_id_transform.get(rel.tri_ref.items[tri].mesh_id) orelse return false;
        return r.has_normals;
    }

    /// 带法线的网格实例，属性 0..2 按法线变换并重新单位化。属性布局 properties[(offset + prop) * stride + i]
    /// （上游 EagerTransformPropNormals）
    pub fn eagerTransformPropNormals(gpa: Allocator, halfedge: *const Halfedges, rel: *const MeshRelation, normal_transform: math.Mat3d, properties: []f64, num_prop_vert: usize, stride: usize, offset: usize) Allocator.Error!void {
        for (rel.mesh_id_transform.rels.items) |r| {
            if (r.has_normals) break;
        } else return;
        const visited = try gpa.alloc(bool, num_prop_vert);
        defer gpa.free(visited);
        @memset(visited, false);
        for (0..halfedge.size()) |e| {
            if (!triHasNormals(rel, e / 3)) continue;
            const prop = halfedge.prop(@intCast(e));
            if (prop < 0 or visited[@intCast(prop)]) continue;
            visited[@intCast(prop)] = true;
            const base = (offset + @as(usize, @intCast(prop))) * stride;
            const n = math.normalize(normal_transform.mulVec(.{ properties[base], properties[base + 1], properties[base + 2] }));
            properties[base] = n[0];
            properties[base + 1] = n[1];
            properties[base + 2] = n[2];
        }
    }

    /// 仿射变换后的新网格（上游 Transform）。行列式为负时三角形翻面；轴对齐的变换直接变换碰撞树，否则只重算包围盒
    pub fn transform(m: *const Impl, t: Mat3x4) Allocator.Error!Impl {
        if (t.eql(.identity)) return m.clone();
        const gpa = m.gpa;
        var r: Impl = .init(gpa);
        errdefer r.deinit();
        if (m.status != .no_error) {
            r.status = m.status;
            return r;
        }
        if (!t.isFinite()) {
            r.makeEmpty(.non_finite_vertex);
            return r;
        }
        r.mesh_relation = try m.mesh_relation.clone(gpa);
        r.epsilon = m.epsilon;
        r.tolerance = m.tolerance;
        r.num_prop = m.num_prop;
        r.properties = try m.properties.clone(gpa);
        r.bbox = m.bbox;
        r.halfedge = try m.halfedge.clone(gpa);
        r.mesh_relation.original_id = -1;
        for (r.mesh_relation.mesh_id_transform.rels.items) |*rel| rel.transform = t.mul(rel.transform);

        try r.vert_pos.resize(gpa, m.numVert());
        for (r.vert_pos.items, m.vert_pos.items) |*o, v| o.* = t.mulPoint(v);
        const nt = t.normalMatrix();
        try r.face_normal.resize(gpa, m.face_normal.items.len);
        for (r.face_normal.items, m.face_normal.items) |*o, n| o.* = transformNormal(nt, n);
        try r.vert_normal.resize(gpa, m.vert_normal.items.len);
        for (r.vert_normal.items, m.vert_normal.items) |*o, n| o.* = transformNormal(nt, n);
        if (m.num_prop >= 3) try eagerTransformPropNormals(gpa, &m.halfedge, &m.mesh_relation, nt, r.properties.items, m.numPropVert(), m.num_prop, 0);

        if (t.linear().determinant() < 0) {
            for (0..r.numTri()) |tri| r.flipTri(@intCast(tri));
        }
        r.calculateBBox();
        // epsilon 按线性部分的范数放大，再和平移带来的精度损失取大
        r.epsilon *= t.linear().spectralNorm();
        r.setEpsilon(r.epsilon, false);
        if (!r.isEmpty()) {
            r.collider = try m.collider.clone(gpa);
            if (collider_mod.isAxisAligned(t)) {
                r.collider.transform(t);
            } else {
                const face_box = try gpa.alloc(Box, r.numTri());
                defer gpa.free(face_box);
                const face_morton = try gpa.alloc(u32, r.numTri());
                defer gpa.free(face_morton);
                r.getFaceBoxMorton(face_box, face_morton);
                try r.collider.updateBoxes(gpa, face_box);
            }
        }
        return r;
    }

    fn transformNormal(nt: math.Mat3d, n: Vec3) Vec3 {
        const out = math.normalizeRaw(nt.mulVec(n));
        return if (std.math.isNan(out[0])) math.splat(math.Vec3d, 0) else out;
    }

    /// 三角形翻面：半边反向、配对跟着换位置（上游 FlipTris）。
    /// 和上游不同：属性顶点跟着起点走（上游把旧半边的属性留在反向后的半边上，起点和属性对不上，是上游的问题）
    fn flipTri(m: *Impl, tri: i32) void {
        const h = &m.halfedge;
        var start: [3]i32 = undefined;
        var pair: [3]i32 = undefined;
        var prop: [3]i32 = undefined;
        for (0..3) |i| {
            const old: i32 = 3 * tri + @as(i32, @intCast(i));
            start[i] = h.startOf(old);
            pair[i] = h.pair(old);
            prop[i] = h.prop(old);
        }
        // 新半边 i = 旧半边 2 - i 反向：起点是旧半边 2 - i 的终点 = 旧半边 (3 - i) % 3 的起点
        for (0..3) |i| {
            const from = (3 - i) % 3;
            h.set(3 * tri + @as(i32, @intCast(i)), start[from], flipHalfedge(pair[2 - i]), prop[from]);
        }
    }

    /// 所有网格编号换成新的（表示这些网格的新实例；上游 IncrementMeshIDs）
    pub fn incrementMeshIds(m: *Impl) void {
        const ids = m.mesh_relation.mesh_id_transform.ids.items;
        const first = reserveIds(@intCast(ids.len));
        // 旧编号按序排着，新编号按同样的顺序连续分配，表仍然有序
        for (m.mesh_relation.tri_ref.items) |*r| {
            const idx = std.sort.binarySearch(i32, ids, r.mesh_id, struct {
                fn cmp(ctx: i32, x: i32) std.math.Order {
                    return std.math.order(ctx, x);
                }
            }.cmp) orelse continue;
            r.mesh_id = first + @as(i32, @intCast(idx));
        }
        for (ids, 0..) |*id, i| id.* = first + @as(i32, @intCast(i));
    }
};

const testing = std.testing;

test "半边：下一条 / 上一条、网格编号表按编号排序" {
    try testing.expectEqual(@as(i32, 1), nextHalfedge(0));
    try testing.expectEqual(@as(i32, 3), nextHalfedge(5));
    try testing.expectEqual(@as(i32, 5), prevHalfedge(3));
    var t: MeshIdTransform = .{};
    defer t.deinit(testing.allocator);
    try t.put(testing.allocator, 7, .{ .original_id = 1 });
    try t.put(testing.allocator, 3, .{ .original_id = 2 });
    try t.put(testing.allocator, 7, .{ .original_id = 3 });
    try testing.expectEqualSlices(i32, &.{ 3, 7 }, t.ids.items);
    try testing.expectEqual(@as(i32, 3), t.get(7).?.original_id);
    try testing.expect(t.get(5) == null);
}

test "基本形体：半边、排序、法线、体积；变换和镜像" {
    const gpa = testing.allocator;
    var cube: Impl = try .fromShape(gpa, .cube, .identity);
    defer cube.deinit();
    try testing.expectEqual(@as(usize, 8), cube.numVert());
    try testing.expectEqual(@as(usize, 12), cube.numTri());
    try testing.expect(cube.isManifold());
    try testing.expectEqual(@as(i32, 0), cube.genus());
    try testing.expectApproxEqAbs(@as(f64, 1), cube.getProperty(.volume), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 6), cube.getProperty(.surface_area), 1e-12);
    // 每个面两个三角形共面
    var groups: usize = 0;
    for (cube.mesh_relation.tri_ref.items, 0..) |r, i| {
        if (r.coplanar_id == @as(i32, @intCast(i))) groups += 1;
    }
    try testing.expectEqual(@as(usize, 6), groups);
    var oct: Impl = try .fromShape(gpa, .octahedron, .identity);
    defer oct.deinit();
    try testing.expectApproxEqAbs(@as(f64, 4.0 / 3.0), oct.getProperty(.volume), 1e-12);

    // 旋转 30° 加平移：体积不变，包围盒换了
    const c = @cos(std.math.pi / 6.0);
    const s = @sin(std.math.pi / 6.0);
    var rot = try cube.transform(.{ .cols = .{ .{ c, s, 0 }, .{ -s, c, 0 }, .{ 0, 0, 1 }, .{ 5, 0, 0 } } });
    defer rot.deinit();
    try testing.expectApproxEqAbs(@as(f64, 1), rot.getProperty(.volume), 1e-12);
    try testing.expect(rot.isManifold());
    try testing.expectApproxEqAbs(@as(f64, 5 - s), rot.bbox.min[0], 1e-12);
    // 镜像：三角形翻面后体积仍然是正的，配对自洽
    var mirror = try cube.transform(.{ .cols = .{ .{ -1, 0, 0 }, .{ 0, 2, 0 }, .{ 0, 0, 1 }, .{ 0, 0, 0 } } });
    defer mirror.deinit();
    try testing.expect(mirror.isManifold());
    try testing.expectApproxEqAbs(@as(f64, 2), mirror.getProperty(.volume), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, -1), mirror.collider.boundingBox().min[0], 1e-12);

    // 清理拓扑对干净的网格什么都不做
    var copy = try cube.clone();
    defer copy.deinit();
    try copy.removeDegenerates(0);
    try copy.simplifyTopology(0);
    try copy.sortGeometry();
    try testing.expectEqual(@as(usize, 12), copy.numTri());
    try copy.dedupePropVerts();
    copy.reorderHalfedges();
    try testing.expect(copy.isManifold());
    copy.incrementMeshIds();
}
