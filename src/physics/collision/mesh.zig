//! 凸形状 / 球对三角形组成的形状（网格、高度场）的碰撞和扫掠：遍历它们的层次结构，对包围盒过关的三角形调
//! triangles.zig 的逐个三角形对象。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/MeshShape.cpp、HeightFieldShape.cpp 的 sCollideConvexVs*、
//! sCollideSphereVs*、sCastConvexVs*、sCastSphereVs*（MIT）。
const std = @import("std");
const math = @import("math");
const geometry = @import("../geometry/root.zig");
const shape_root = @import("../shape/root.zig");
const cd = @import("collide.zig");
const triangles = @import("triangles.zig");
const Shape = shape_root.Shape;
const Mesh = shape_root.Mesh;
const query = shape_root.query;
const Box4 = geometry.Box4;
const aabox4 = geometry.aabox4;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const SubShapeId = query.SubShapeId;
const SubShapeIdCreator = query.SubShapeIdCreator;

const stack_size = shape_root.mesh.stack_size;

/// 三角形对象（collide 或 castTriangle）外面包一层遍历的接口。node_test(访问者, 缩放后的包围盒, 有效掩码, ids, top)
/// 决定进哪些子节点（高度场有没有碰撞的子节点，负缩放会把它们反着的包围盒翻成有效的，所以单独给掩码）。
fn Visitor(comptime Inner: type, comptime Collector: type, comptime node_test: anytype, comptime per_triangle: anytype) type {
    return struct {
        inner: Inner,
        collector: *Collector,
        scale: Vec3,
        dist: [stack_size]f32 = undefined,
        /// 给 node_test 用的额外数据
        ray_origin: Vec3 = @splat(0),
        inv: geometry.ray.InvDirection = undefined,
        extent: Vec3 = @splat(0),
        uses_distance: bool,

        pub fn shouldAbort(v: *const @This()) bool {
            return v.collector.shouldEarlyOut();
        }
        pub fn shouldVisitNode(v: *const @This(), top: usize) bool {
            return !v.uses_distance or v.dist[top] < positiveEarlyOut(v.collector);
        }
        pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, top: usize) usize {
            return node_test(v, b.scaled(v.scale), @as(aabox4.Mask, @splat(true)), ids, top);
        }
        pub fn visitNodesMasked(v: *@This(), b: *const Box4, valid: aabox4.Mask, ids: *[4]u32, top: usize) usize {
            return node_test(v, b.scaled(v.scale), valid, ids, top);
        }
        pub fn visitTriangle(v: *@This(), v0: Vec3, v1: Vec3, v2: Vec3, edges: u8, id: SubShapeId) void {
            per_triangle(&v.inner, v0, v1, v2, edges, id);
        }
    };
}

const positiveEarlyOut = cd.positiveEarlyOut;

fn collideTri(inner: anytype, v0: Vec3, v1: Vec3, v2: Vec3, edges: u8, id: SubShapeId) void {
    inner.collide(v0, v1, v2, edges, id);
}

fn castTri(inner: anytype, v0: Vec3, v1: Vec3, v2: Vec3, edges: u8, id: SubShapeId) void {
    inner.castTriangle(v0, v1, v2, edges, id);
}

fn overlapBox(v: anytype, b: Box4, valid: aabox4.Mask, ids: *[4]u32, _: usize) usize {
    return aabox4.compactTrue(b.overlapsBox(v.inner.bounds1_in_2) & valid, ids);
}

fn overlapSphere(v: anytype, b: Box4, valid: aabox4.Mask, ids: *[4]u32, _: usize) usize {
    return aabox4.compactTrue(b.overlapsSphere(v.inner.sphere_center_in2, v.inner.radius_plus_sep_sq) & valid, ids);
}

/// 扫掠：子节点包围盒按扫掠形状的半长扩大，再测射线；近的先处理
fn sweepNodes(v: anytype, b: Box4, valid: aabox4.Mask, ids: *[4]u32, top: usize) usize {
    const d = @select(f32, valid, b.enlarged(v.extent).rayDistance(v.ray_origin, v.inv), @as(math.Vec4, @splat(std.math.floatMax(f32))));
    return aabox4.sortReverseAndKeep(d, positiveEarlyOut(v.collector), ids, v.dist[top..][0..4]);
}

/// 网格或高度场的逐个三角形遍历
fn walkTriangles(s: *const Shape, creator: SubShapeIdCreator, visitor: anytype) void {
    switch (s.kind) {
        .mesh => |*m| m.walkPerTriangle(creator, visitor),
        .height_field => |*h| h.walkPerTriangle(creator, visitor),
        else => unreachable,
    }
}

pub fn collideConvexVsMesh(s1: *const Shape, s2: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, settings: cd.CollideShapeSettings, collector: anytype) void {
    const C = @TypeOf(collector.*);
    const Inner = triangles.CollideConvexVsTriangles(C);
    var v: Visitor(Inner, C, overlapBox, collideTri) = .{
        .inner = Inner.init(s1, scale1, scale2, m1, m2, c1.id, settings, collector),
        .collector = collector,
        .scale = scale2,
        .uses_distance = false,
    };
    walkTriangles(s2, c2, &v);
}

pub fn collideSphereVsMesh(s1: *const Shape, s2: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, settings: cd.CollideShapeSettings, collector: anytype) void {
    const C = @TypeOf(collector.*);
    const Inner = triangles.CollideSphereVsTriangles(C);
    var v: Visitor(Inner, C, overlapSphere, collideTri) = .{
        .inner = Inner.init(s1, scale1, scale2, m1, m2, c1.id, settings, collector),
        .collector = collector,
        .scale = scale2,
        .uses_distance = false,
    };
    walkTriangles(s2, c2, &v);
}

pub fn castConvexVsMesh(cast: cd.ShapeCast, settings: cd.ShapeCastSettings, s2: *const Shape, scale2: Vec3, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, collector: anytype) void {
    const C = @TypeOf(collector.*);
    const Inner = triangles.CastConvexVsTriangles(C);
    var v: Visitor(Inner, C, sweepNodes, castTri) = .{
        .inner = Inner.init(cast, settings, scale2, m2, c1, collector),
        .collector = collector,
        .scale = scale2,
        .uses_distance = true,
        .ray_origin = cast.shape_world_bounds.center(),
        .inv = .init(cast.direction),
        .extent = cast.shape_world_bounds.halfExtents() + @as(Vec3, @splat(settings.extra_convex_radius)),
    };
    walkTriangles(s2, c2, &v);
}

pub fn castSphereVsMesh(cast: cd.ShapeCast, settings: cd.ShapeCastSettings, s2: *const Shape, scale2: Vec3, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, collector: anytype) void {
    const C = @TypeOf(collector.*);
    const Inner = triangles.CastSphereVsTriangles(C);
    var v: Visitor(Inner, C, sweepNodes, castTri) = .{
        .inner = Inner.init(cast, settings, scale2, m2, c1, collector),
        .collector = collector,
        .scale = scale2,
        .uses_distance = true,
        .inv = .init(cast.direction),
    };
    v.ray_origin = v.inner.start;
    v.extent = @splat(v.inner.radius);
    walkTriangles(s2, c2, &v);
}
