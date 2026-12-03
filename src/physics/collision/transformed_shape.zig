//! 带世界变换的形状：形状 + 质心的世界位置（f64）+ 旋转 + 缩放 + 来自哪个物体。从物体取出来（锁内）后，
//! 不再碰物体也能做查询。世界位置是 f64，查询前先减去一个基点再转 f32（离原点很远也不丢精度）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/TransformedShape.h / .cpp（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 不持有形状的引用（上游 RefConst）：调用方保证查询期间形状活着（物理系统里物体的形状换掉时延后释放，P4）；
//! - 双精度的射线 / 扫掠是这里的 RayCastD / ShapeCastD（上游 RRayCast / RShapeCast），矩阵不存 f64 的，存位置 + 旋转；
//! - 收集器有 `body` 字段时把物体编号填进去（上游 SetContext），过滤器拿不到物体编号（上游 ShapeFilter::mBodyID2，用到时加）。
//! 还没移植：CollectTransformedShapes、GetTriangles、GetSubShapeTransformedShape。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const shape_root = @import("../shape/root.zig");
const cd = @import("collide.zig");
const Shape = shape_root.Shape;
const query = shape_root.query;
const BodyId = query.BodyId;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Mat4 = math.Mat4;
const Quat = math.Quat;
const Aabb = math.Aabb;
const Face = geometry.convex_support.Face;
const SubShapeId = query.SubShapeId;
const SubShapeIdCreator = query.SubShapeIdCreator;

fn toF32(v: Vec3d) Vec3 {
    return math.cast(f32, v);
}
fn toF64(v: Vec3) Vec3d {
    return math.cast(f64, v);
}

/// 世界空间的射线：起点 f64，方向（含长度）f32
pub const RayCastD = struct {
    origin: Vec3d,
    direction: Vec3,

    pub fn pointAt(r: RayCastD, fraction: f32) Vec3d {
        return r.origin + toF64(math.scale(r.direction, fraction));
    }
};

/// 世界空间的形状扫掠：质心起点 f64
pub const ShapeCastD = struct {
    shape: *const Shape,
    scale: Vec3 = @splat(1),
    position_com: Vec3d,
    rotation: Quat = .identity,
    direction: Vec3,

    /// 相对 base 的 f32 扫掠
    pub fn relativeTo(c: ShapeCastD, base: Vec3d) cd.ShapeCast {
        return .init(c.shape, c.scale, Mat4.fromTrs(toF32(c.position_com - base), c.rotation, @splat(1)), c.direction);
    }
};

pub const TransformedShape = struct {
    /// 质心的世界位置
    position_com: Vec3d = .{ 0, 0, 0 },
    rotation: Quat = .identity,
    shape: ?*const Shape = null,
    scale: Vec3 = @splat(1),
    body: BodyId = .invalid,
    /// 把复合形状展开成多个时，到这个形状的子形状编号前缀
    sub_shape_creator: SubShapeIdCreator = .{},

    /// 用形状自己的坐标系（不是质心）的世界变换构造
    pub fn fromWorld(s: *const Shape, position: Vec3d, rotation: Quat, scale: Vec3, body: BodyId) TransformedShape {
        var ts: TransformedShape = .{ .shape = s, .body = body };
        ts.setWorldTransform(position, rotation, scale);
        return ts;
    }

    pub fn setWorldTransform(ts: *TransformedShape, position: Vec3d, rotation: Quat, scale: Vec3) void {
        ts.position_com = position + toF64(rotation.rotate(scale * ts.shape.?.centerOfMass()));
        ts.rotation = rotation;
        ts.scale = scale;
    }

    /// 形状坐标系（不是质心）的世界变换
    pub fn worldTransform(ts: TransformedShape) math.Transform {
        const com = ts.rotation.rotate(ts.scale * ts.shape.?.centerOfMass());
        return .{ .position = ts.position_com - toF64(com), .rotation = ts.rotation, .scale = ts.scale };
    }

    /// 质心变换（不含缩放），平移减去 base
    pub fn comMatrixRelativeTo(ts: TransformedShape, base: Vec3d) Mat4 {
        return Mat4.fromTrs(toF32(ts.position_com - base), ts.rotation, @splat(1));
    }

    /// 世界包围盒（f32；离原点很远时用 worldBoundsRelativeTo）
    pub fn worldBounds(ts: TransformedShape) Aabb {
        const b = ts.worldBoundsRelativeTo(ts.position_com);
        const p = toF32(ts.position_com);
        return b.translated(p);
    }

    pub fn worldBoundsRelativeTo(ts: TransformedShape, base: Vec3d) Aabb {
        const s = ts.shape orelse return .empty;
        return s.worldBounds(ts.comMatrixRelativeTo(base), ts.scale);
    }

    /// 把编号里 sub_shape_creator 那一段去掉，变成相对 shape 的
    pub fn subShapeIdRelativeToShape(ts: TransformedShape, id: SubShapeId) SubShapeId {
        const p = id.pop(ts.sub_shape_creator.bit);
        std.debug.assert(ts.sub_shape_creator.bit == 0 or p.value == (ts.sub_shape_creator.id.value & ((@as(u32, 1) << @intCast(ts.sub_shape_creator.bit)) - 1)));
        return p.rest;
    }

    /// 射线换到形状的质心坐标系再除以缩放
    fn localRay(ts: TransformedShape, ray: RayCastD) query.RayCast {
        const inv = ts.rotation.conjugate();
        const inv_scale = @as(Vec3, @splat(1)) / ts.scale;
        return .{ .origin = inv.rotate(toF32(ray.origin - ts.position_com)) * inv_scale, .direction = inv.rotate(ray.direction) * inv_scale };
    }

    fn setBody(ts: TransformedShape, collector: anytype) void {
        if (@hasField(@TypeOf(collector.*), "body")) collector.body = ts.body;
    }

    /// 最近的命中（凸形状当实心、背面也算）；比 hit.fraction 近才更新
    pub fn castRay(ts: TransformedShape, ray: RayCastD, hit: *query.RayCastResult) bool {
        const s = ts.shape orelse return false;
        if (!s.castRay(ts.localRay(ray), ts.sub_shape_creator, hit)) return false;
        hit.body = ts.body;
        return true;
    }

    pub fn castRayAll(ts: TransformedShape, ray: RayCastD, settings: query.RayCastSettings, collector: anytype, filter: anytype) void {
        const s = ts.shape orelse return;
        ts.setBody(collector);
        s.castRayAll(ts.localRay(ray), settings, ts.sub_shape_creator, collector, filter);
    }

    /// 点在不在形状里（都当实心；网格要封闭才有意义）
    pub fn collidePoint(ts: TransformedShape, point: Vec3d, collector: anytype, filter: anytype) void {
        const s = ts.shape orelse return;
        ts.setBody(collector);
        const local = ts.rotation.conjugate().rotate(toF32(point - ts.position_com)) / ts.scale;
        s.collidePoint(local, ts.sub_shape_creator, collector, filter);
    }

    /// 形状（质心在 position_com、旋转 rotation、缩放 scale）和这个形状碰撞；结果相对 base
    pub fn collideShape(ts: TransformedShape, s1: *const Shape, scale1: Vec3, position_com1: Vec3d, rotation1: Quat, settings: cd.CollideShapeSettings, base: Vec3d, collector: anytype, filter: anytype) void {
        const s2 = ts.shape orelse return;
        ts.setBody(collector);
        const m1 = Mat4.fromTrs(toF32(position_com1 - base), rotation1, @splat(1));
        cd.collideShapeVsShape(s1, s2, scale1, ts.scale, m1, ts.comMatrixRelativeTo(base), .{}, ts.sub_shape_creator, settings, collector, filter);
    }

    /// 把形状扫向这个形状；结果相对 base
    pub fn castShape(ts: TransformedShape, cast: ShapeCastD, settings: cd.ShapeCastSettings, base: Vec3d, collector: anytype, filter: anytype) void {
        const s2 = ts.shape orelse return;
        ts.setBody(collector);
        cd.castShapeVsShapeWorld(cast.relativeTo(base), settings, s2, ts.scale, filter, ts.comMatrixRelativeTo(base), .{}, ts.sub_shape_creator, collector);
    }

    /// 子形状在世界位置 position 的表面法线（碰撞 / 扫掠结果的接触法线用 -normalize(penetration_axis)，这里只有面法线）
    pub fn worldSurfaceNormal(ts: TransformedShape, id: SubShapeId, position: Vec3d) Vec3 {
        const inv = ts.rotation.conjugate();
        const local = inv.rotate(toF32(position - ts.position_com)) / ts.scale;
        // 缩放的法线要乘逆转置，见 Scaled.surfaceNormal
        const n = ts.shape.?.surfaceNormal(ts.subShapeIdRelativeToShape(id), local) / ts.scale;
        return math.normalize(ts.rotation.rotate(n));
    }

    /// 朝 direction（世界）最远的面（含凸半径），顶点相对 base
    pub fn supportingFace(ts: TransformedShape, id: SubShapeId, direction: Vec3, base: Vec3d, out: *Face) void {
        const com = ts.comMatrixRelativeTo(base);
        ts.shape.?.supportingFace(ts.subShapeIdRelativeToShape(id), com.mulDirTransposed(direction), ts.scale, com, out);
    }

    pub fn material(ts: TransformedShape, id: SubShapeId) shape_root.Material {
        return ts.shape.?.material(ts.subShapeIdRelativeToShape(id));
    }
};

// ─── 测试：世界变换来回换、离原点很远时的精度、缩放后的法线、碰撞 / 扫掠相对基点、物体编号填进结果 ───

const testing = std.testing;
const gpa = testing.allocator;
const expectVec = @import("../testutil.zig").expectVec;

test "带变换的形状：世界变换来回换，质心偏移跟着旋转和缩放" {
    // 质心不在原点的凸包
    const pts = [_]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 0, 2, 0 }, .{ 2, 2, 0 }, .{ 0, 0, 2 }, .{ 2, 0, 2 }, .{ 0, 2, 2 }, .{ 2, 2, 2 } };
    const hull = try Shape.create(gpa, .{ .convex_hull = .{ .points = &pts } });
    defer hull.release();
    const q = Quat.fromAxisAngle(.{ 0, 1, 0 }, 0.5 * std.math.pi);
    const ts = TransformedShape.fromWorld(hull, .{ 100, 0, 0 }, q, .{ 2, 1, 1 }, .init(3, 0));
    // 质心 (1,1,1) 缩放成 (2,1,1)，绕 y 转 90° 成 (1,1,-2)
    try testing.expect(math.approxEq(ts.position_com, Vec3d{ 101, 1, -2 }, 1e-5));
    const w = ts.worldTransform();
    try testing.expect(math.approxEq(w.position, Vec3d{ 100, 0, 0 }, 1e-5));
    const b = ts.worldBounds();
    // 形状 [0,4]×[0,2]×[0,2] 转 90°：x ∈ [0,2]、z ∈ [-4,0]，再加上 (100,0,0)
    try expectVec(.{ 100, 0, -4 }, b.min, 1e-3);
    try expectVec(.{ 102, 2, 0 }, b.max, 1e-3);
}

test "带变换的形状：离原点 1e7 米的射线、点、碰撞仍然精确，结果带物体编号" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 0.5, 0.5, 0.5 }, .convex_radius = 0 } });
    defer box.release();
    const far: Vec3d = .{ 1.0e7 + 0.25, 3, -2.0e7 };
    const ts = TransformedShape.fromWorld(box, far, .identity, @splat(1), .init(42, 1));
    // 从盒子左边 2 米往右打 4 米：在 1.5 米处（fraction 0.375）碰到
    var hit: query.RayCastResult = .{};
    try testing.expect(ts.castRay(.{ .origin = far - Vec3d{ 2, 0, 0 }, .direction = .{ 4, 0, 0 } }, &hit));
    try testing.expectApproxEqAbs(0.375, hit.fraction, 1e-6);
    try testing.expectEqual(42, hit.body.index);
    try testing.expectEqual(1, hit.body.sequence);
    // f32 在 1e7 附近的间隔是 1：直接用 f32 世界坐标会差很多
    var all: query.AllHits(query.CollidePointResult) = .init(gpa);
    defer all.deinit();
    ts.collidePoint(far + Vec3d{ 0.45, 0, 0 }, &all, shape_root.no_filter);
    try testing.expectEqual(1, all.hits.items.len);
    try testing.expectEqual(42, all.hits.items[0].body.index);
    all.hits.clearRetainingCapacity();
    ts.collidePoint(far + Vec3d{ 0.55, 0, 0 }, &all, shape_root.no_filter);
    try testing.expectEqual(0, all.hits.items.len);

    // 球碰盒子，结果相对基点（就用盒子的质心）
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.5 } });
    defer sphere.release();
    var col: query.AllHits(cd.CollideShapeResult) = .init(gpa);
    defer col.deinit();
    ts.collideShape(sphere, @splat(1), far + Vec3d{ 0.75, 0, 0 }, .identity, .{}, far, &col, shape_root.no_filter);
    try testing.expectEqual(1, col.hits.items.len);
    try testing.expectApproxEqAbs(0.25, col.hits.items[0].penetration_depth, 1e-5);
    try testing.expectEqual(42, col.hits.items[0].body2.index);

    // 扫过去：从左边 3 米扫 4 米，半径 0.5 的球在 2 米处碰到
    var c2: query.ClosestHit(cd.ShapeCastResult) = .{};
    ts.castShape(.{ .shape = sphere, .position_com = far - Vec3d{ 3, 0, 0 }, .direction = .{ 4, 0, 0 } }, .{}, far, &c2, shape_root.no_filter);
    try testing.expectApproxEqAbs(0.5, c2.hit.?.fraction, 1e-5);
    try expectVec(.{ -0.5, 0, 0 }, c2.hit.?.contact.contact_point_on2, 1e-4);
}

test "带变换的形状：非等比缩放后的世界法线、支撑面、材质" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(1), .material = 5 } });
    defer box.release();
    // 盒子缩放 (2,1,1)、绕 z 转 90°：+x 面变成世界 +y 面，在 y = 2 处
    const q = Quat.fromAxisAngle(.{ 0, 0, 1 }, 0.5 * std.math.pi);
    const ts = TransformedShape.fromWorld(box, .{ 10, 0, 0 }, q, .{ 2, 1, 1 }, .invalid);
    try expectVec(.{ 0, 1, 0 }, ts.worldSurfaceNormal(.empty, Vec3d{ 10, 1.99, 0.3 }), 1e-5);
    try testing.expectEqual(5, ts.material(.empty));
    var face: Face = .{};
    ts.supportingFace(.empty, .{ 0, -1, 0 }, .{ 10, 0, 0 }, &face);
    // 朝 -y 最远的面：世界 y = 2（相对基点 (10,0,0)），4 个顶点
    try testing.expectEqual(4, face.items().len);
    for (face.items()) |v| try testing.expectApproxEqAbs(2, v[1], 1e-5);
}
