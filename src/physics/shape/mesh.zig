//! 三角网格形状：静态几何（地形、建筑）。三角形重排成 4 叉 BVH（bvh.zig）的叶子顺序，查询时自顶向下遍历。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/MeshShape.cpp（MIT）。
//!
//! 和上游不同（自己定的）：节点包围盒存 f32（上游压成半精度、按叶子块编码三角形），结构简单、不用保守扩大包围盒，
//! 内存多一些——等量过大网格的内存再决定要不要压缩；子形状编号直接是三角形序号（上游是块号 + 块内序号）；
//! 每个网格最多 256 种材质（上游 32 种），每片叶子最多 15 个三角形。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const active_edges = @import("../collision/active_edges.zig");
const MassProperties = @import("mass.zig").MassProperties;
const query = @import("query.zig");
const scale_helpers = @import("scale.zig");
const shape = @import("shape.zig");
const bvh = @import("bvh.zig");
const indexify = geometry.indexify;
const Box4 = geometry.Box4;
const aabox4 = geometry.aabox4;
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;
const Face = geometry.convex_support.Face;
const SubShapeId = query.SubShapeId;
const SubShapeIdCreator = query.SubShapeIdCreator;

pub const IndexedTriangle = indexify.IndexedTriangle;
pub const max_triangles_per_leaf = bvh.max_per_leaf;
pub const stack_size = bvh.stack_size;

pub const Mesh = struct {
    vertices: [][3]f32,
    /// 按叶子顺序
    triangles: [][3]u32,
    /// 低 3 位：v0-v1、v1-v2、v2-v0 是不是活动边
    flags: []u8,
    /// 每个三角形用 materials 里的第几个；没有材质时为空
    material_index: []u8,
    /// 每个三角形的用户数据；没要时为空
    user_data: []u32,
    materials: []shape.Material,
    /// 三角形已按叶子顺序存，不留 order
    tree: bvh.Tree,
    /// 子形状编号里三角形序号占几位
    triangle_bits: u6,

    pub const has_sub_shapes = true;

    pub const Settings = struct {
        /// 三角形引用的顶点
        vertices: []const [3]f32 = &.{},
        /// 逆时针；单面（射线 / 碰撞 / 扫掠可以选背面也算）。退化和重复的三角形建的时候去掉
        triangles: []const IndexedTriangle = &.{},
        /// 三角形的 material 是这里的下标；为空时都要是 0
        materials: []const shape.Material = &.{},
        /// 每片叶子最多几个三角形 [1, 15]：小的快、大的省内存
        max_triangles_per_leaf: u8 = 8,
        /// 两个三角形的夹角大于它（余弦小于它）时公共边算活动边；负数让所有边都是活动边。默认 cos(5°)
        active_edge_cos_threshold: f32 = 0.996195,
        /// 存三角形的 user_data（多约 25% 内存）
        per_triangle_user_data: bool = false,

        /// 从三角网格建（core.math.TriMesh，物理里统一的网格类型）：顶点是世界坐标，按精度规矩先减去 origin 再转单精度
        ///（origin 就是放这个形状的物体位置）；网格的标记当材质下标（有标记时调用方要给 materials）。
        /// 顶点和三角形放在 a 里，建完形状就可以释放（用 arena 合适）
        pub fn fromTriMesh(a: Allocator, m: math.TriMesh, origin: math.Vec3d) Allocator.Error!Settings {
            const verts = try a.alloc([3]f32, m.vertices.len);
            for (verts, m.vertices) |*o, v| o.* = math.cast(f32, @as(math.Vec3d, v) - origin);
            const tris = try a.alloc(IndexedTriangle, m.triangles.len);
            for (tris, m.triangles, 0..) |*o, t, i| o.* = .{ .idx = t, .material = m.tag(i) orelse 0 };
            return .{ .vertices = verts, .triangles = tris };
        }
    };

    pub const Error = Allocator.Error || error{
        NoTriangles,
        InvalidVertexIndex,
        TooManyMaterials,
        InvalidMaterialIndex,
        InvalidMaxTrianglesPerLeaf,
        /// 三角形太多，子形状编号放不下
        TooManyTriangles,
    };

    pub fn initAlloc(gpa: Allocator, s: Settings) Error!Mesh {
        if (s.max_triangles_per_leaf < 1 or s.max_triangles_per_leaf > max_triangles_per_leaf) return error.InvalidMaxTrianglesPerLeaf;
        if (s.materials.len > 256) return error.TooManyMaterials;

        // 去掉退化和重复的三角形
        var tris: std.ArrayList(IndexedTriangle) = try .initCapacity(gpa, s.triangles.len);
        defer tris.deinit(gpa);
        {
            var seen: std.AutoHashMapUnmanaged([3]u32, void) = .empty;
            defer seen.deinit(gpa);
            try seen.ensureTotalCapacity(gpa, @intCast(s.triangles.len));
            for (s.triangles) |t| {
                for (t.idx) |i| if (i >= s.vertices.len) return error.InvalidVertexIndex;
                if (if (s.materials.len == 0) t.material != 0 else t.material >= s.materials.len) return error.InvalidMaterialIndex;
                if (t.isDegenerate(s.vertices)) continue;
                const gop = seen.getOrPutAssumeCapacity(t.lowestIndexFirst().idx);
                if (gop.found_existing) continue;
                tris.appendAssumeCapacity(t);
            }
        }
        if (tris.items.len == 0) return error.NoTriangles;
        const n = tris.items.len;
        const bits: u6 = if (n <= 1) 0 else @intCast(std.math.log2_int_ceil(usize, n));
        if (bits > SubShapeId.max_bits) return error.TooManyTriangles;

        const edge_flags = try gpa.alloc(u8, n);
        defer gpa.free(edge_flags);
        try findActiveEdges(gpa, s.vertices, tris.items, s.active_edge_cos_threshold, edge_flags);

        // 建树：分割用三角形的重心
        const item_bounds = try gpa.alloc(Aabb, n);
        defer gpa.free(item_bounds);
        const centroids = try gpa.alloc(Vec3, n);
        defer gpa.free(centroids);
        for (tris.items, item_bounds, centroids) |t, *ib, *c| {
            const a: Vec3 = s.vertices[t.idx[0]];
            const b: Vec3 = s.vertices[t.idx[1]];
            const cc: Vec3 = s.vertices[t.idx[2]];
            ib.* = Aabb.fromTwoPoints(a, b).addPoint(cc);
            c.* = (a + b + cc) / @as(Vec3, @splat(3));
        }
        var tree = bvh.Tree.build(gpa, item_bounds, centroids, s.max_triangles_per_leaf) catch |e| return switch (e) {
            error.TooManyItems => error.TooManyTriangles,
            error.OutOfMemory => error.OutOfMemory,
        };
        const order = tree.order;
        defer gpa.free(order);
        tree.order = &.{};

        // 按叶子顺序存三角形
        var self: Mesh = .{
            .vertices = &.{},
            .triangles = &.{},
            .flags = &.{},
            .material_index = &.{},
            .user_data = &.{},
            .materials = &.{},
            .tree = tree,
            .triangle_bits = bits,
        };
        errdefer self.deinit(gpa);
        self.vertices = try gpa.dupe([3]f32, s.vertices);
        self.triangles = try gpa.alloc([3]u32, n);
        self.flags = try gpa.alloc(u8, n);
        if (s.materials.len > 0) self.material_index = try gpa.alloc(u8, n);
        if (s.per_triangle_user_data) self.user_data = try gpa.alloc(u32, n);
        for (order, 0..) |src, i| {
            const t = tris.items[src];
            self.triangles[i] = t.idx;
            self.flags[i] = edge_flags[src];
            if (self.material_index.len > 0) self.material_index[i] = @intCast(t.material);
            if (self.user_data.len > 0) self.user_data[i] = t.user_data;
        }
        self.materials = try gpa.dupe(shape.Material, s.materials);
        return self;
    }

    pub fn deinit(self: *Mesh, gpa: Allocator) void {
        gpa.free(self.vertices);
        gpa.free(self.triangles);
        gpa.free(self.flags);
        gpa.free(self.material_index);
        gpa.free(self.user_data);
        gpa.free(self.materials);
        self.tree.deinit(gpa);
        self.* = undefined;
    }

    pub fn triangleCount(self: *const Mesh) usize {
        return self.triangles.len;
    }

    pub fn triangleVertices(self: *const Mesh, i: usize) [3]Vec3 {
        const t = self.triangles[i];
        return .{ self.vertices[t[0]], self.vertices[t[1]], self.vertices[t[2]] };
    }

    /// 子形状编号 → 三角形序号
    pub fn triangleOf(self: *const Mesh, id: SubShapeId) u32 {
        const p = id.pop(self.triangle_bits);
        std.debug.assert(p.rest.isEmpty());
        return p.value;
    }

    pub fn triangleUserData(self: *const Mesh, id: SubShapeId) u32 {
        return if (self.user_data.len > 0) self.user_data[self.triangleOf(id)] else 0;
    }

    pub fn localBounds(self: *const Mesh) Aabb {
        return self.tree.bounds;
    }

    pub fn innerRadius(_: *const Mesh) f32 {
        return 0;
    }

    pub fn volume(_: *const Mesh) f32 {
        return 0;
    }

    /// 任意网格没有体积，返回无效的质量；动态的网格物体要自己给质量（最好是封闭、绕序一致的网格）。
    pub fn massProperties(_: *const Mesh) MassProperties {
        return .{};
    }

    pub fn material(self: *const Mesh, id: SubShapeId) shape.Material {
        if (self.materials.len == 0) return 0;
        return self.materials[self.material_index[self.triangleOf(id)]];
    }

    pub fn subShapeIdBits(self: *const Mesh) u6 {
        return self.triangle_bits;
    }

    pub fn surfaceNormal(self: *const Mesh, id: SubShapeId, _: Vec3) Vec3 {
        const v = self.triangleVertices(self.triangleOf(id));
        return math.normalize(math.cross(v[2] - v[1], v[0] - v[1]));
    }

    pub fn supportingFace(self: *const Mesh, id: SubShapeId, _: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
        const v = self.triangleVertices(self.triangleOf(id));
        const t = m.mul(Mat4.scaling(scale));
        out.append(t.mulPoint(v[0]));
        // 缩放把网格内外翻转时交换绕序
        if (scale_helpers.isInsideOut(scale)) {
            out.append(t.mulPoint(v[2]));
            out.append(t.mulPoint(v[1]));
        } else {
            out.append(t.mulPoint(v[1]));
            out.append(t.mulPoint(v[2]));
        }
    }

    // ─── 遍历 ───

    /// 自顶向下遍历（访问者的约定见 bvh.Tree.walk；叶子里的三角形就是 [first, first + count)）。
    pub fn walk(self: *const Mesh, visitor: anytype) void {
        self.tree.walk(visitor);
    }

    /// 逐个三角形遍历：visitor 不实现 visitLeaf，改实现 `visitTriangle(v0, v1, v2, active_edges: u8, id: SubShapeId)`。
    pub fn walkPerTriangle(self: *const Mesh, creator: SubShapeIdCreator, visitor: anytype) void {
        const Inner = @TypeOf(visitor);
        const W = struct {
            inner: Inner,
            mesh: *const Mesh,
            creator: SubShapeIdCreator,
            bits: u6,
            pub fn shouldAbort(w: *const @This()) bool {
                return w.inner.shouldAbort();
            }
            pub fn shouldVisitNode(w: *const @This(), top: usize) bool {
                return w.inner.shouldVisitNode(top);
            }
            pub fn visitNodes(w: *@This(), b: *const Box4, ids: *[4]u32, top: usize) usize {
                return w.inner.visitNodes(b, ids, top);
            }
            pub fn visitLeaf(w: *@This(), first: u32, count: u32) void {
                for (first..first + count) |i| {
                    const v = w.mesh.triangleVertices(i);
                    w.inner.visitTriangle(v[0], v[1], v[2], w.mesh.flags[i] & 0b111, w.creator.push(@intCast(i), w.bits).id);
                    if (w.inner.shouldAbort()) return;
                }
            }
        };
        var w: W = .{ .inner = visitor, .mesh = self, .creator = creator, .bits = self.triangle_bits };
        self.walk(&w);
    }

    // ─── 射线和点 ───

    /// 最近的命中；比 hit.fraction 近才更新。
    pub fn castRay(self: *const Mesh, _: *const shape.Shape, ray: query.RayCast, creator: SubShapeIdCreator, hit: *query.RayCastResult) bool {
        const V = struct {
            mesh: *const Mesh,
            hit: *query.RayCastResult,
            ray: query.RayCast,
            inv: geometry.ray.InvDirection,
            creator: SubShapeIdCreator,
            bits: u6,
            found: bool = false,
            dist: [stack_size]f32 = undefined,
            pub fn shouldAbort(v: *const @This()) bool {
                return v.hit.fraction <= 0;
            }
            pub fn shouldVisitNode(v: *const @This(), top: usize) bool {
                return v.dist[top] < v.hit.fraction;
            }
            pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, top: usize) usize {
                return aabox4.sortReverseAndKeep(b.rayDistance(v.ray.origin, v.inv), v.hit.fraction, ids, v.dist[top..][0..4]);
            }
            pub fn visitLeaf(v: *@This(), first: u32, count: u32) void {
                for (first..first + count) |i| {
                    const t = v.mesh.triangleVertices(i);
                    const f = geometry.ray.rayTriangle(v.ray.origin, v.ray.direction, t[0], t[1], t[2]);
                    if (f < v.hit.fraction) {
                        v.hit.fraction = f;
                        v.hit.sub_shape_id = v.creator.push(@intCast(i), v.bits).id;
                        v.found = true;
                    }
                }
            }
        };
        var v: V = .{ .mesh = self, .hit = hit, .ray = ray, .inv = .init(ray.direction), .creator = creator, .bits = self.triangle_bits };
        self.walk(&v);
        return v.found;
    }

    pub fn castRayAll(self: *const Mesh, s: *const shape.Shape, ray: query.RayCast, rs: query.RayCastSettings, creator: SubShapeIdCreator, collector: anytype, filter: anytype) void {
        if (!filter.shouldCollide(s, creator.id)) return;
        const C = @TypeOf(collector);
        const V = struct {
            collector: C,
            ray: query.RayCast,
            inv: geometry.ray.InvDirection,
            back_face: query.BackFaceMode,
            dist: [stack_size]f32 = undefined,
            pub fn shouldAbort(v: *const @This()) bool {
                return v.collector.shouldEarlyOut();
            }
            pub fn shouldVisitNode(v: *const @This(), top: usize) bool {
                return v.dist[top] < v.collector.earlyOutFraction();
            }
            pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, top: usize) usize {
                return aabox4.sortReverseAndKeep(b.rayDistance(v.ray.origin, v.inv), v.collector.earlyOutFraction(), ids, v.dist[top..][0..4]);
            }
            pub fn visitTriangle(v: *@This(), v0: Vec3, v1: Vec3, v2: Vec3, _: u8, id: SubShapeId) void {
                if (v.back_face == .ignore_back_faces and math.dot(math.cross(v1 - v0, v2 - v0), v.ray.direction) > 0) return;
                const f = geometry.ray.rayTriangle(v.ray.origin, v.ray.direction, v0, v1, v2);
                if (f < v.collector.earlyOutFraction()) v.collector.addHit(query.RayCastResult{ .fraction = f, .sub_shape_id = id, .body = v.collector.bodyId() });
            }
        };
        var v: V = .{ .collector = collector, .ray = ray, .inv = .init(ray.direction), .back_face = rs.back_face_mode_triangles };
        self.walkPerTriangle(creator, &v);
    }

    /// 点在不在网格里：往上射一条比包围盒高 10% 的射线（背面也算），命中奇数次就在里面（网格要封闭）。
    pub fn collidePoint(self: *const Mesh, s: *const shape.Shape, point: Vec3, creator: SubShapeIdCreator, collector: anytype, filter: anytype) void {
        const bounds = self.tree.bounds;
        if (!bounds.contains(point)) return;
        const Counter = struct {
            count: u32 = 0,
            last: SubShapeId = .empty,
            pub fn addHit(c: *@This(), h: query.RayCastResult) void {
                c.count += 1;
                c.last = h.sub_shape_id;
            }
            pub fn earlyOutFraction(_: *const @This()) f32 {
                return query.RayCastResult.initial_early_out;
            }
            pub fn shouldEarlyOut(_: *const @This()) bool {
                return false;
            }
            pub fn bodyId(_: *const @This()) query.BodyId {
                return .invalid;
            }
        };
        var counter: Counter = .{};
        var rs: query.RayCastSettings = .{};
        rs.setBackFaceMode(.collide_with_back_faces);
        self.castRayAll(s, .{ .origin = point, .direction = .{ 0, 1.1 * bounds.size()[1], 0 } }, rs, creator, &counter, filter);
        if (counter.count & 1 == 1) collector.addHit(query.CollidePointResult{ .body = collector.bodyId(), .sub_shape_id = counter.last });
    }
};

// ─── 活动边 ───

/// 每条边连着的三角形：一个（边界）是活动边；两个看夹角；三个以上全是活动边。
fn findActiveEdges(gpa: Allocator, vertices: []const [3]f32, tris: []const IndexedTriangle, cos_threshold: f32, flags: []u8) Allocator.Error!void {
    if (cos_threshold < 0) {
        @memset(flags, 0b111);
        return;
    }
    @memset(flags, 0);
    const EdgeTris = struct { count: u32 = 0, tri: [2]u32 = undefined };
    const key = struct {
        fn of(a: u32, b: u32) u64 {
            return (@as(u64, @min(a, b)) << 32) | @max(a, b);
        }
        /// 边在三角形里是第几条
        fn index(t: IndexedTriangle, k: u64) u3 {
            for (0..3) |e| if (of(t.idx[e], t.idx[(e + 1) % 3]) == k) return @intCast(e);
            unreachable;
        }
    };
    var map: std.AutoHashMapUnmanaged(u64, EdgeTris) = .empty;
    defer map.deinit(gpa);
    try map.ensureTotalCapacity(gpa, @intCast(tris.len * 3));
    for (tris, 0..) |t, ti| {
        for (0..3) |e| {
            const gop = map.getOrPutAssumeCapacity(key.of(t.idx[e], t.idx[(e + 1) % 3]));
            if (!gop.found_existing) gop.value_ptr.* = .{};
            const et = gop.value_ptr;
            if (et.count < 2) {
                et.tri[et.count] = @intCast(ti);
                et.count += 1;
            } else {
                // 三个以上三角形共用：这条边对第三个起的三角形是活动边
                flags[ti] |= @as(u8, 1) << @intCast(e);
                et.count = 3;
            }
        }
    }
    var it = map.iterator();
    while (it.next()) |entry| {
        const k = entry.key_ptr.*;
        const et = entry.value_ptr.*;
        const num_active: u32 = switch (et.count) {
            1 => 1,
            2 => blk: {
                const t1 = tris[et.tri[0]];
                const t2 = tris[et.tri[1]];
                const e1 = key.index(t1, k);
                const e2 = key.index(t2, k);
                const a1: Vec3 = vertices[t1.idx[e1]];
                const b1: Vec3 = vertices[t1.idx[(@as(usize, e1) + 1) % 3]];
                const c1: Vec3 = vertices[t1.idx[(@as(usize, e1) + 2) % 3]];
                const a2: Vec3 = vertices[t2.idx[e2]];
                const b2: Vec3 = vertices[t2.idx[(@as(usize, e2) + 1) % 3]];
                const c2: Vec3 = vertices[t2.idx[(@as(usize, e2) + 2) % 3]];
                const n1 = math.Plane.fromPointsCcw(a1, b1, c1).normal();
                const n2 = math.Plane.fromPointsCcw(a2, b2, c2).normal();
                break :blk if (active_edges.isEdgeActive(n1, n2, b1 - a1, cos_threshold)) 2 else 0;
            },
            else => 2, // 第三个起已经标过了
        };
        for (0..num_active) |i| {
            const ti = et.tri[i];
            flags[ti] |= @as(u8, 1) << key.index(tris[ti], k);
        }
    }
}

/// 从不带下标的三角形列表建网格设置要用的顶点和下标（焊接 1e-4 以内的顶点）；结果归调用方。
pub fn indexifyTriangles(gpa: Allocator, tris: []const indexify.Triangle) Allocator.Error!indexify.Result {
    return indexify.indexify(gpa, tris, indexify.default_weld_distance);
}
