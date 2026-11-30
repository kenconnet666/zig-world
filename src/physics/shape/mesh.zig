//! 三角网格形状：静态几何（地形、建筑）。三角形重排成 4 叉 BVH 的叶子顺序，查询时自顶向下遍历，一次测 4 个子节点。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/MeshShape.cpp、AABBTree/AABBTreeBuilder.cpp、
//! TriangleSplitter/TriangleSplitterBinning.cpp（MIT）。
//!
//! 和上游不同（自己定的）：节点包围盒存 f32（上游压成半精度、按叶子块编码三角形），结构简单、不用保守扩大包围盒，
//! 内存多一些——等量过大网格的内存再决定要不要压缩；子形状编号直接是三角形序号（上游是块号 + 块内序号）；
//! 每个网格最多 256 种材质（上游 32 种），每片叶子最多 15 个三角形。
const std = @import("std");
const math = @import("math");
const geometry = @import("../geometry/root.zig");
const active_edges = @import("../collision/active_edges.zig");
const MassProperties = @import("mass.zig").MassProperties;
const query = @import("query.zig");
const scale_helpers = @import("scale.zig");
const shape = @import("shape.zig");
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
pub const max_triangles_per_leaf = 15;
/// 遍历栈的深度（4 叉树每层最多压 4 个，128 够几千万个三角形）
pub const stack_size = 128;

const leaf_bit: u32 = 0x8000_0000;
const empty_ref: u32 = 0xFFFF_FFFF;

fn leafRef(first: u32, count: u32) u32 {
    std.debug.assert(first < (1 << 27) and count <= max_triangles_per_leaf);
    return leaf_bit | (first << 4) | count;
}

/// 4 个子节点：包围盒（SoA）和引用（内部节点下标；叶子是 leaf_bit | 首个三角形 << 4 | 个数；空是 empty_ref）
pub const Node = struct {
    bounds: Box4,
    children: [4]u32,
};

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
    nodes: []Node,
    root: u32,
    bounds: Aabb,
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

        // 建二叉树，再收成 4 叉
        var b: Builder = try .init(gpa, s.vertices, tris.items, s.max_triangles_per_leaf);
        defer b.deinit();
        const broot = try b.build(0, @intCast(n));
        var nodes: std.ArrayList(Node) = .empty;
        errdefer nodes.deinit(gpa);
        const root = try b.collapse(&nodes, broot);

        // 按叶子顺序存三角形
        var self: Mesh = .{
            .vertices = try gpa.dupe([3]f32, s.vertices),
            .triangles = &.{},
            .flags = &.{},
            .material_index = &.{},
            .user_data = &.{},
            .materials = &.{},
            .nodes = &.{},
            .root = root,
            .bounds = b.nodes.items[broot].bounds,
            .triangle_bits = bits,
        };
        errdefer self.deinit(gpa);
        self.triangles = try gpa.alloc([3]u32, n);
        self.flags = try gpa.alloc(u8, n);
        if (s.materials.len > 0) self.material_index = try gpa.alloc(u8, n);
        if (s.per_triangle_user_data) self.user_data = try gpa.alloc(u32, n);
        for (b.sorted, 0..) |src, i| {
            const t = tris.items[src];
            self.triangles[i] = t.idx;
            self.flags[i] = edge_flags[src];
            if (self.material_index.len > 0) self.material_index[i] = @intCast(t.material);
            if (self.user_data.len > 0) self.user_data[i] = t.user_data;
        }
        self.materials = try gpa.dupe(shape.Material, s.materials);
        self.nodes = try nodes.toOwnedSlice(gpa);
        return self;
    }

    pub fn deinit(self: *Mesh, gpa: Allocator) void {
        gpa.free(self.vertices);
        gpa.free(self.triangles);
        gpa.free(self.flags);
        gpa.free(self.material_index);
        gpa.free(self.user_data);
        gpa.free(self.materials);
        gpa.free(self.nodes);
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
        return self.bounds;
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

    /// 自顶向下遍历。visitor（指针）要有：
    /// - `shouldAbort() bool`：停止整个遍历；
    /// - `shouldVisitNode(stack_top: usize) bool`：栈上这一项还要不要处理（按访问者自己记的距离剪枝）；
    /// - `visitNodes(bounds: *const Box4, children: *[4]u32, stack_top: usize) usize`：把要进去的子节点挪到前面（近的放后面，
    ///   先处理），返回个数；访问者可以把距离记在自己的栈的 [stack_top, stack_top + 个数)；
    /// - `visitTriangles(mesh: *const Mesh, first: u32, count: u32)`：一片叶子。
    pub fn walk(self: *const Mesh, visitor: anytype) void {
        var stack: [stack_size]u32 = undefined;
        stack[0] = self.root;
        var top: usize = 0;
        while (true) {
            const ref = stack[top];
            var pushed: usize = 0;
            if (ref == empty_ref) {
                // 空子节点：访问者没过滤掉也不做什么
            } else if (ref & leaf_bit != 0) {
                visitor.visitTriangles(self, (ref & ~leaf_bit) >> 4, ref & 0xF);
            } else {
                const node = &self.nodes[ref];
                var ids = node.children;
                pushed = visitor.visitNodes(&node.bounds, &ids, top);
                std.debug.assert(top + pushed <= stack_size);
                @memcpy(stack[top..][0..pushed], ids[0..pushed]);
            }
            if (visitor.shouldAbort()) return;
            // 新压的子节点盖住了当前项；没压就退一格
            var next: isize = @as(isize, @intCast(top + pushed)) - 1;
            while (next >= 0 and !visitor.shouldVisitNode(@intCast(next))) next -= 1;
            if (next < 0) return;
            top = @intCast(next);
        }
    }

    /// 逐个三角形遍历：visitor 不实现 visitTriangles，改实现 `visitTriangle(v0, v1, v2, active_edges: u8, id: SubShapeId)`。
    pub fn walkPerTriangle(self: *const Mesh, creator: SubShapeIdCreator, visitor: anytype) void {
        const Inner = @TypeOf(visitor);
        const W = struct {
            inner: Inner,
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
            pub fn visitTriangles(w: *@This(), mesh: *const Mesh, first: u32, count: u32) void {
                for (first..first + count) |i| {
                    const v = mesh.triangleVertices(i);
                    w.inner.visitTriangle(v[0], v[1], v[2], mesh.flags[i] & 0b111, w.creator.push(@intCast(i), w.bits).id);
                    if (w.inner.shouldAbort()) return;
                }
            }
        };
        var w: W = .{ .inner = visitor, .creator = creator, .bits = self.triangle_bits };
        self.walk(&w);
    }

    // ─── 射线和点 ───

    /// 最近的命中；比 hit.fraction 近才更新。
    pub fn castRay(self: *const Mesh, _: *const shape.Shape, ray: query.RayCast, creator: SubShapeIdCreator, hit: *query.RayCastResult) bool {
        const V = struct {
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
            pub fn visitTriangles(v: *@This(), mesh: *const Mesh, first: u32, count: u32) void {
                for (first..first + count) |i| {
                    const t = mesh.triangleVertices(i);
                    const f = geometry.ray.rayTriangle(v.ray.origin, v.ray.direction, t[0], t[1], t[2]);
                    if (f < v.hit.fraction) {
                        v.hit.fraction = f;
                        v.hit.sub_shape_id = v.creator.push(@intCast(i), v.bits).id;
                        v.found = true;
                    }
                }
            }
        };
        var v: V = .{ .hit = hit, .ray = ray, .inv = .init(ray.direction), .creator = creator, .bits = self.triangle_bits };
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
        if (!self.bounds.contains(point)) return;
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
            pub fn bodyId(_: *const @This()) u32 {
                return query.no_body;
            }
        };
        var counter: Counter = .{};
        var rs: query.RayCastSettings = .{};
        rs.setBackFaceMode(.collide_with_back_faces);
        self.castRayAll(s, .{ .origin = point, .direction = .{ 0, 1.1 * self.bounds.size()[1], 0 } }, rs, creator, &counter, filter);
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

// ─── 建树 ───

/// 二叉树：分割器用分桶的表面积启发（Gunther 等《Realtime Ray Tracing on GPU with BVH-based Packet Traversal》），
/// 然后收成 4 叉（每个节点取 4 个后代，和上游 AABBTreeToBuffer 一样）。
const Builder = struct {
    gpa: Allocator,
    vertices: []const [3]f32,
    tris: []const IndexedTriangle,
    centroids: []Vec3,
    /// 排好的三角形下标；叶子是其中连续的一段
    sorted: []u32,
    nodes: std.ArrayList(BNode) = .empty,
    max_per_leaf: u32,
    bins: []Bin,

    const none = std.math.maxInt(u32);
    const min_bins = 8;
    const max_bins = 128;
    const tris_per_bin = 6;

    const BNode = struct {
        bounds: Aabb,
        child: [2]u32 = .{ none, none },
        begin: u32 = 0,
        end: u32 = 0,

        fn isLeaf(n: BNode) bool {
            return n.child[0] == none;
        }
    };

    const Bin = struct {
        bounds: Aabb,
        min_centroid: f32,
        count: u32,
        acc_left: Aabb,
        acc_right: Aabb,
        count_left: u32,
        count_right: u32,
    };

    fn init(gpa: Allocator, vertices: []const [3]f32, tris: []const IndexedTriangle, max_per_leaf: u32) Allocator.Error!Builder {
        const centroids = try gpa.alloc(Vec3, tris.len);
        errdefer gpa.free(centroids);
        const sorted = try gpa.alloc(u32, tris.len);
        errdefer gpa.free(sorted);
        const bins = try gpa.alloc(Bin, max_bins * 3);
        for (tris, centroids, sorted, 0..) |t, *c, *srt, i| {
            const a: Vec3 = vertices[t.idx[0]];
            const b: Vec3 = vertices[t.idx[1]];
            const cc: Vec3 = vertices[t.idx[2]];
            c.* = (a + b + cc) / @as(Vec3, @splat(3));
            srt.* = @intCast(i);
        }
        return .{ .gpa = gpa, .vertices = vertices, .tris = tris, .centroids = centroids, .sorted = sorted, .max_per_leaf = max_per_leaf, .bins = bins };
    }

    fn deinit(b: *Builder) void {
        b.gpa.free(b.centroids);
        b.gpa.free(b.sorted);
        b.gpa.free(b.bins);
        b.nodes.deinit(b.gpa);
    }

    fn triBounds(b: *const Builder, ti: u32) Aabb {
        const t = b.tris[ti];
        return Aabb.fromTwoPoints(b.vertices[t.idx[0]], b.vertices[t.idx[1]]).addPoint(b.vertices[t.idx[2]]);
    }

    fn build(b: *Builder, begin: u32, end: u32) Allocator.Error!u32 {
        const count = end - begin;
        if (count > b.max_per_leaf) {
            // 分不开（三角形互相交叠或在三个轴上的投影重叠）时对半分：树效率差一些但能用
            const mid = b.split(begin, end) orelse (begin + count / 2);
            const idx: u32 = @intCast(b.nodes.items.len);
            try b.nodes.append(b.gpa, .{ .bounds = .empty });
            const l = try b.build(begin, mid);
            const r = try b.build(mid, end);
            const n = &b.nodes.items[idx];
            n.child = .{ l, r };
            n.bounds = b.nodes.items[l].bounds.merge(b.nodes.items[r].bounds);
            return idx;
        }
        var bounds: Aabb = .empty;
        for (b.sorted[begin..end]) |ti| bounds = bounds.merge(b.triBounds(ti));
        try b.nodes.append(b.gpa, .{ .bounds = bounds, .begin = begin, .end = end });
        return @intCast(b.nodes.items.len - 1);
    }

    /// 在三个轴上分桶，取表面积 × 三角形数之和最小的分割面；返回分割点（两边都不空），找不到返回 null。
    fn split(b: *Builder, begin: u32, end: u32) ?u32 {
        const idx = b.sorted[begin..end];
        var cmin: Vec3 = @splat(std.math.floatMax(f32));
        var cmax: Vec3 = @splat(-std.math.floatMax(f32));
        for (idx) |ti| {
            cmin = @min(cmin, b.centroids[ti]);
            cmax = @max(cmax, b.centroids[ti]);
        }
        const min_size = 1.0e-5;
        const size = @max(cmax - cmin, @as(Vec3, @splat(min_size)));
        const nb: u32 = std.math.clamp(@as(u32, @intCast(idx.len)) / tris_per_bin, min_bins, max_bins);
        const lo: [3]f32 = cmin;
        const sz: [3]f32 = size;
        for (0..3) |dim| for (0..nb) |k| {
            b.bins[nb * dim + k] = .{
                .bounds = .empty,
                .min_centroid = lo[dim] + sz[dim] * @as(f32, @floatFromInt(k + 1)) / @as(f32, @floatFromInt(nb)),
                .count = 0,
                .acc_left = .empty,
                .acc_right = .empty,
                .count_left = 0,
                .count_right = 0,
            };
        };
        const nbf: f32 = @floatFromInt(nb);
        for (idx) |ti| {
            const c: [3]f32 = b.centroids[ti];
            const tb = b.triBounds(ti);
            const f: [3]f32 = (b.centroids[ti] - cmin) / size * @as(Vec3, @splat(nbf));
            for (0..3) |dim| {
                const k: u32 = @min(@as(u32, @intFromFloat(@max(f[dim], 0))), nb - 1);
                const bin = &b.bins[nb * dim + k];
                bin.bounds = bin.bounds.merge(tb);
                bin.min_centroid = @min(bin.min_centroid, c[dim]);
                bin.count += 1;
            }
        }
        var best_cost = std.math.floatMax(f32);
        var best_dim: ?usize = null;
        var best_split: f32 = 0;
        for (0..3) |dim| {
            if (sz[dim] <= min_size) continue;
            const bins = b.bins[nb * dim ..][0..nb];
            var acc: Aabb = .empty;
            var cnt: u32 = 0;
            for (bins) |*bin| {
                // 分在这个桶的左边：不含它自己
                bin.acc_left = acc;
                bin.count_left = cnt;
                acc = acc.merge(bin.bounds);
                cnt += bin.count;
            }
            acc = .empty;
            cnt = 0;
            var k = nb;
            while (k > 0) {
                k -= 1;
                acc = acc.merge(bins[k].bounds);
                cnt += bins[k].count;
                bins[k].acc_right = acc;
                bins[k].count_right = cnt;
            }
            // 从 1 开始：分在 0 号桶左边等于全在右边
            for (bins[1..]) |bin| {
                const cost = area(bin.acc_left) * @as(f32, @floatFromInt(bin.count_left)) + area(bin.acc_right) * @as(f32, @floatFromInt(bin.count_right));
                if (cost < best_cost) {
                    best_cost = cost;
                    best_dim = dim;
                    best_split = bin.min_centroid;
                }
            }
        }
        const dim = best_dim orelse return null;
        // 按质心分成两段（< 分割值的在左）
        var s: usize = 0;
        var e: usize = idx.len;
        while (s < e) {
            while (s < e and comp(b.centroids[idx[s]], dim) < best_split) s += 1;
            while (s < e and comp(b.centroids[idx[e - 1]], dim) >= best_split) e -= 1;
            if (s < e) {
                e -= 1;
                std.mem.swap(u32, &idx[s], &idx[e]);
                s += 1;
            }
        }
        if (s == 0 or s == idx.len) return null;
        return begin + @as(u32, @intCast(s));
    }

    fn comp(v: Vec3, dim: usize) f32 {
        const a: [3]f32 = v;
        return a[dim];
    }

    /// 空盒子的表面积是 0（上游 AABox 也是）
    fn area(box: Aabb) f32 {
        return if (box.isEmpty()) 0 else box.surfaceArea();
    }

    /// 一个内部节点下面取 n 个后代：从两个子节点开始，轮流把还能展开的展开，直到够 n 个或全是叶子（上游 GetNChildren）。
    fn nChildren(b: *const Builder, node: u32, comptime n: usize, out: *[n]u32) usize {
        const nd = b.nodes.items[node];
        if (nd.isLeaf()) return 0;
        var len: usize = 2;
        out[0] = nd.child[0];
        out[1] = nd.child[1];
        var next: usize = 0;
        var all_leaves = true;
        while (len < n) {
            if (next >= len) {
                if (all_leaves) return len;
                next = 0;
                all_leaves = true;
            }
            const e = b.nodes.items[out[next]];
            if (!e.isLeaf()) {
                // 去掉它（后面的往前挪），两个子节点放到末尾
                std.mem.copyForwards(u32, out[next .. len - 1], out[next + 1 .. len]);
                out[len - 1] = e.child[0];
                out[len] = e.child[1];
                len += 1;
                all_leaves = false;
            } else {
                next += 1;
            }
        }
        return len;
    }

    /// 二叉树节点 → 4 叉树的引用（叶子直接编码，内部节点追加到 out）
    fn collapse(b: *Builder, out: *std.ArrayList(Node), node: u32) Allocator.Error!u32 {
        const nd = b.nodes.items[node];
        if (nd.isLeaf()) return leafRef(nd.begin, nd.end - nd.begin);
        var kids: [4]u32 = undefined;
        const k = b.nChildren(node, 4, &kids);
        const idx: u32 = @intCast(out.items.len);
        try out.append(b.gpa, .{ .bounds = .empty, .children = .{ empty_ref, empty_ref, empty_ref, empty_ref } });
        for (kids[0..k], 0..) |c, i| {
            const ref = try b.collapse(out, c);
            out.items[idx].bounds.set(i, b.nodes.items[c].bounds);
            out.items[idx].children[i] = ref;
        }
        return idx;
    }
};

/// 从不带下标的三角形列表建网格设置要用的顶点和下标（焊接 1e-4 以内的顶点）；结果归调用方。
pub fn indexifyTriangles(gpa: Allocator, tris: []const indexify.Triangle) Allocator.Error!indexify.Result {
    return indexify.indexify(gpa, tris, indexify.default_weld_distance);
}
