//! 带世界变换的形状的测试：世界变换来回换、离原点很远时的精度、缩放后的法线、碰撞 / 扫掠相对基点、物体编号填进结果。
const std = @import("std");
const math = @import("math");
const root = @import("root.zig");
const shape_root = @import("../shape/root.zig");
const Shape = shape_root.Shape;
const query = shape_root.query;
const BodyId = query.BodyId;
const TransformedShape = root.TransformedShape;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const testing = std.testing;
const gpa = testing.allocator;

fn expectVec(expected: Vec3, actual: Vec3, tol: f32) !void {
    if (!math.approxEq(expected, actual, tol)) {
        std.debug.print("expected {any}, got {any}\n", .{ expected, actual });
        return error.TestExpectedApproxEq;
    }
}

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
    var col: query.AllHits(root.CollideShapeResult) = .init(gpa);
    defer col.deinit();
    ts.collideShape(sphere, @splat(1), far + Vec3d{ 0.75, 0, 0 }, .identity, .{}, far, &col, shape_root.no_filter);
    try testing.expectEqual(1, col.hits.items.len);
    try testing.expectApproxEqAbs(0.25, col.hits.items[0].penetration_depth, 1e-5);
    try testing.expectEqual(42, col.hits.items[0].body2.index);

    // 扫过去：从左边 3 米扫 4 米，半径 0.5 的球在 2 米处碰到
    var c2: query.ClosestHit(root.ShapeCastResult) = .{};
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
    var face: @import("../geometry/root.zig").convex_support.Face = .{};
    ts.supportingFace(.empty, .{ 0, -1, 0 }, .{ 10, 0, 0 }, &face);
    // 朝 -y 最远的面：世界 y = 2（相对基点 (10,0,0)），4 个顶点
    try testing.expectEqual(4, face.items().len);
    for (face.items()) |v| try testing.expectApproxEqAbs(2, v[1], 1e-5);
}
