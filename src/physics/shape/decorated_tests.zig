//! 装饰形状的测试：移植自 JoltPhysics 56d45090 UnitTests/Physics/ShapeTests.cpp（缩放是否有效）、
//! CollidePointTests.cpp、RayShapeTests.cpp（TestScaledShapeRay）、OffsetCenterOfMassShapeTests.cpp（质量和惯性部分）（MIT），
//! 加上自己的：质心、包围盒、法线、引用计数。
const std = @import("std");
const math = @import("math");
const root = @import("root.zig");
const tu = @import("test_util.zig");
const Shape = root.Shape;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Quat = math.Quat;
const testing = std.testing;
const gpa = testing.allocator;

fn expectVec(expected: Vec3, actual: Vec3, tol: f32) !void {
    if (!math.approxEq(expected, actual, tol)) {
        std.debug.print("expected {any}, got {any}\n", .{ expected, actual });
        return error.TestExpectedApproxEq;
    }
}

fn axisAngle(axis: Vec3, angle: f32) Quat {
    return Quat.fromAxisAngle(math.normalize(axis), angle);
}

test "装饰形状：缩放是否有效" {
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    const triangle = try Shape.create(gpa, .{ .triangle = .{ .v = .{ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 } } } });
    defer triangle.release();

    const scaled = try Shape.create(gpa, .{ .scaled = .{ .inner = sphere, .scale = .{ 1, 2, 1 } } });
    defer scaled.release();
    try testing.expect(!scaled.isValidScale(@splat(0)));
    try testing.expect(!scaled.isValidScale(.{ 1, 1, 1 }));
    try testing.expect(scaled.isValidScale(.{ 1, 0.5, 1 }));
    try testing.expect(scaled.isValidScale(.{ -1, 0.5, 1 }));
    try testing.expect(!scaled.isValidScale(.{ 2, 1, 1 }));
    try testing.expect(!scaled.isValidScale(.{ 1, 2, 1 }));
    try testing.expect(!scaled.isValidScale(.{ 1, 1, 2 }));
    try expectVec(.{ 4, 2, 4 }, scaled.makeScaleValid(.{ 3, 3, 3 }), 0);
    try expectVec(.{ 4, 2, 4 }, scaled.makeScaleValid(.{ 4, 2, 4 }), 0);

    const scaled2 = try Shape.create(gpa, .{ .scaled = .{ .inner = scaled, .scale = .{ 1, 0.5, 1 } } });
    defer scaled2.release();
    try testing.expect(!scaled2.isValidScale(@splat(0)));
    try testing.expect(scaled2.isValidScale(.{ 2, 2, 2 }));
    try testing.expect(scaled2.isValidScale(.{ -1, 1, -1 }));
    try testing.expect(!scaled2.isValidScale(.{ 2, 1, 1 }));
    try testing.expect(!scaled2.isValidScale(.{ 1, 2, 1 }));
    try testing.expect(!scaled2.isValidScale(.{ 1, 1, 2 }));
    try expectVec(.{ 3, 3, 3 }, scaled2.makeScaleValid(.{ 3, 3, 3 }), 0);
    try expectVec(.{ 4, 4, 4 }, scaled2.makeScaleValid(.{ 5, 2, 5 }), 0);

    // 只能等比缩放的形状
    const rt = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = sphere, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 1, 0, 0 }, 0.1 * std.math.pi) } });
    defer rt.release();
    try testing.expect(!rt.isValidScale(@splat(0)));
    try testing.expect(rt.isValidScale(.{ 1, 1, 1 }));
    try testing.expect(rt.isValidScale(.{ 2, 2, 2 }));
    try testing.expect(!rt.isValidScale(.{ 2, 1, 1 }));
    try testing.expect(!rt.isValidScale(.{ 1, 2, 1 }));
    try testing.expect(!rt.isValidScale(.{ 1, 1, 2 }));

    // 里面是可以任意缩放的三角形
    const scaled_tri = try Shape.create(gpa, .{ .scaled = .{ .inner = triangle, .scale = .{ 10, 11, 12 } } });
    defer scaled_tri.release();
    const rt2 = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = scaled_tri, .position = .{ 4, 5, 6 } } });
    defer rt2.release();
    for ([_]Vec3{ .{ 1, 1, 1 }, .{ 2, 2, 2 }, .{ 2, 1, 1 }, .{ 1, 2, 1 }, .{ 1, 1, 2 } }) |s| try testing.expect(rt2.isValidScale(s));
    try testing.expect(!rt2.isValidScale(@splat(0)));

    // 转 90°：任意缩放都能搬过去
    const rt3 = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = triangle, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 0, 0, 1 }, -0.5 * std.math.pi) } });
    defer rt3.release();
    for ([_]Vec3{ .{ 1, 1, 1 }, .{ 2, 2, 2 }, .{ 2, 1, 1 }, .{ 1, 2, 1 }, .{ 1, 1, 2 } }) |s| try testing.expect(rt3.isValidScale(s));
    try testing.expect(!rt3.isValidScale(@splat(0)));

    // 转 45°：会切变，只有绕转轴方向可以不等比
    const rt4 = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = triangle, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 0, 0, 1 }, 0.25 * std.math.pi) } });
    defer rt4.release();
    try testing.expect(!rt4.isValidScale(@splat(0)));
    try testing.expect(rt4.isValidScale(.{ 1, 1, 1 }));
    try testing.expect(rt4.isValidScale(.{ 2, 2, 2 }));
    try testing.expect(!rt4.isValidScale(.{ 2, 1, 1 }));
    try testing.expect(!rt4.isValidScale(.{ 1, 2, 1 }));
    try testing.expect(rt4.isValidScale(.{ 1, 1, 2 }));

    // 圆柱绕 z 转 90°，y 转到 x：y、z 要等比
    const cyl = try Shape.create(gpa, .{ .cylinder = .{ .half_height = 1, .radius = 0.5 } });
    defer cyl.release();
    const rt5 = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = cyl, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 0, 0, 1 }, -0.5 * std.math.pi) } });
    defer rt5.release();
    try testing.expect(rt5.isValidScale(@splat(2)));
    try testing.expect(rt5.isValidScale(.{ 1, 2, 2 }));
    try testing.expect(rt5.isValidScale(.{ 1, 2, -2 }));
    try testing.expect(!rt5.isValidScale(.{ 2, 1, 2 }));
    try testing.expect(!rt5.isValidScale(.{ 2, 2, 1 }));
    try expectVec(@splat(2), rt5.makeScaleValid(@splat(2)), 1e-5);
    try expectVec(@splat(-2), rt5.makeScaleValid(@splat(-2)), 1e-5);
    try expectVec(.{ 1, 2, 2 }, rt5.makeScaleValid(.{ 1, 2, 2 }), 1e-5);
    try expectVec(.{ 1, 2, -2 }, rt5.makeScaleValid(.{ 1, 2, -2 }), 1e-5);
    try expectVec(.{ 2, 1.5, 1.5 }, rt5.makeScaleValid(.{ 2, 1, 2 }), 1e-5);
    try expectVec(.{ 2, 1.5, 1.5 }, rt5.makeScaleValid(.{ 2, 2, 1 }), 1e-5);
}

test "装饰形状：点测试（旋转平移、缩放、偏移质心）" {
    const half: Vec3 = .{ 0.1, 0.2, 0.3 };
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = half } });
    defer box.release();

    const translation: Vec3 = .{ 10, 11, 12 };
    const rotation = axisAngle(.{ 1, 2, 3 }, 0.3 * std.math.pi);
    const transform = Mat4.fromTrs(translation, rotation, @splat(1));
    const rt = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = box, .position = translation, .rotation = rotation } });
    defer rt.release();
    for (tu.cube_and_zero_probes) |p| try tu.expectPointInside(rt, transform.mulPoint(math.scale(half * p, 0.99)), true);
    for (tu.cube_probes) |p| try tu.expectPointInside(rt, transform.mulPoint(math.scale(half * p, 1.01)), false);

    const scale: Vec3 = .{ 2, 3, -4 };
    const scaled = try Shape.create(gpa, .{ .scaled = .{ .inner = box, .scale = scale } });
    defer scaled.release();
    for (tu.cube_and_zero_probes) |p| try tu.expectPointInside(scaled, scale * math.scale(half * p, 0.99), true);
    for (tu.cube_probes) |p| try tu.expectPointInside(scaled, scale * math.scale(half * p, 1.01), false);

    const offset = try Shape.create(gpa, .{ .offset_center_of_mass = .{ .inner = box, .offset = translation } });
    defer offset.release();
    for (tu.cube_and_zero_probes) |p| try tu.expectPointInside(offset, math.scale(half * p, 0.99), true);
    for (tu.cube_probes) |p| try tu.expectPointInside(offset, math.scale(half * p, 1.01), false);
}

test "装饰形状：缩放过的凸包的射线（含翻成里外颠倒）" {
    // 偏离中心的盒子凸包，质心不在原点
    const pts = [_]Vec3{ .{ -2, -4, -6 }, .{ -2, -4, 7 }, .{ -2, 5, -6 }, .{ -2, 5, 7 }, .{ 3, -4, -6 }, .{ 3, -4, 7 }, .{ 3, 5, -6 }, .{ 3, 5, 7 } };
    const hull = try Shape.create(gpa, .{ .convex_hull = .{ .points = &pts } });
    defer hull.release();

    const s1 = try Shape.create(gpa, .{ .scaled = .{ .inner = hull, .scale = .{ 2, 3, 4 } } });
    defer s1.release();
    try tu.expectRayThrough(s1, .{ -4, 0, 0 }, .{ 6, 0, 0 });
    try tu.expectRayThrough(s1, .{ 0, -12, 0 }, .{ 0, 15, 0 });
    try tu.expectRayThrough(s1, .{ 0, 0, -24 }, .{ 0, 0, 28 });

    const s2 = try Shape.create(gpa, .{ .scaled = .{ .inner = hull, .scale = .{ -2, 3, 4 } } });
    defer s2.release();
    try tu.expectRayThrough(s2, .{ -6, 0, 0 }, .{ 4, 0, 0 });
    try tu.expectRayThrough(s2, .{ 0, -12, 0 }, .{ 0, 15, 0 });
    try tu.expectRayThrough(s2, .{ 0, 0, -24 }, .{ 0, 0, 28 });
}

test "装饰形状：旋转平移、偏移质心的射线" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 1, 2, 3 } } });
    defer box.release();
    // 绕 z 转 90°：x 方向的半长变成 2
    const rt = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = box, .position = .{ 5, 6, 7 }, .rotation = axisAngle(.{ 0, 0, 1 }, 0.5 * std.math.pi) } });
    defer rt.release();
    try tu.expectRayThrough(rt, .{ 3, 6, 7 }, .{ 7, 6, 7 });
    try tu.expectRayThrough(rt, .{ 5, 5, 7 }, .{ 5, 7, 7 });
    try tu.expectRayThrough(rt, .{ 5, 6, 4 }, .{ 5, 6, 10 });
    // 偏移质心不改变形状的位置
    const off = try Shape.create(gpa, .{ .offset_center_of_mass = .{ .inner = box, .offset = .{ 3, -1, 2 } } });
    defer off.release();
    try tu.expectRayThrough(off, .{ -1, 0, 0 }, .{ 1, 0, 0 });
    try tu.expectRayThrough(off, .{ 0, 0, -3 }, .{ 0, 0, 3 });
}

test "装饰形状：质心、质量、惯性、包围盒、法线" {
    const half: Vec3 = .{ 0.5, 1, 1.5 };
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = half } });
    defer box.release();
    const mass = 8 * half[0] * half[1] * half[2] * root.default_density;
    const iy = mass / 12 * (4 * half[0] * half[0] + 4 * half[2] * half[2]);

    // 偏移质心：平行轴定理
    const off = try Shape.create(gpa, .{ .offset_center_of_mass = .{ .inner = box, .offset = .{ 5, 0, 0 } } });
    defer off.release();
    const mp = off.massProperties();
    try testing.expectApproxEqRel(mass, mp.mass, 1e-6);
    try testing.expectApproxEqRel(iy + mass * 25, mp.inertia.cols[1][1], 1e-5);
    try expectVec(.{ 5, 0, 0 }, off.centerOfMass(), 0);
    try expectVec(.{ -5.5, -1, -1.5 }, off.localBounds().min, 1e-6);
    const wb = off.worldBounds(Mat4.translation(.{ 5, 0, 0 }), @splat(2));
    // 质心在世界 (5, 0, 0)，缩放 2 后盒子中心在质心 -10 处
    try expectVec(.{ -6, -2, -3 }, wb.min, 1e-5);
    try expectVec(.{ -4, 2, 3 }, wb.max, 1e-5);
    try expectVec(.{ 1, 0, 0 }, off.surfaceNormal(.empty, .{ -4.5, 0.1, 0.2 }), 1e-6);

    // 旋转平移：绕 z 转 90°，惯性的 x、y 对调
    const rt = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = box, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 0, 0, 1 }, 0.5 * std.math.pi) } });
    defer rt.release();
    const inner_mp = box.massProperties();
    const rmp = rt.massProperties();
    try testing.expectApproxEqRel(inner_mp.inertia.cols[0][0], rmp.inertia.cols[1][1], 1e-5);
    try testing.expectApproxEqRel(inner_mp.inertia.cols[1][1], rmp.inertia.cols[0][0], 1e-5);
    try expectVec(.{ 1, 2, 3 }, rt.centerOfMass(), 0);
    try expectVec(.{ -1, -0.5, -1.5 }, rt.localBounds().min, 1e-5);
    try expectVec(.{ 0, 1, 0 }, rt.surfaceNormal(.empty, .{ 0.2, 0.49, 0 }), 1e-5);
    try testing.expectApproxEqRel(box.volume(), rt.volume(), 1e-6);

    // 缩放：质心、体积、内切半径跟着缩放；负缩放的内切半径取绝对值（上游会变负）
    const pts = [_]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 0, 2, 0 }, .{ 2, 2, 0 }, .{ 0, 0, 2 }, .{ 2, 0, 2 }, .{ 0, 2, 2 }, .{ 2, 2, 2 } };
    const hull = try Shape.create(gpa, .{ .convex_hull = .{ .points = &pts } });
    defer hull.release();
    const sc = try Shape.create(gpa, .{ .scaled = .{ .inner = hull, .scale = .{ -1, 2, 3 } } });
    defer sc.release();
    try expectVec(.{ -1, 2, 3 }, sc.centerOfMass(), 1e-5);
    try testing.expectApproxEqRel(8 * 6, sc.volume(), 1e-5);
    try testing.expectApproxEqRel(hull.innerRadius(), sc.innerRadius(), 1e-6);
    try expectVec(.{ 0, 0, -1 }, sc.surfaceNormal(.empty, .{ 0.1, 0.2, -2.99 }), 1e-5);
    try expectVec(.{ 1, 0, 0 }, sc.surfaceNormal(.empty, .{ 0.99, 0.2, 0.1 }), 1e-5);
}

test "装饰形状：引用计数——内层形状活得比外层久" {
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    const scaled = try Shape.create(gpa, .{ .scaled = .{ .inner = sphere, .scale = @splat(2) } });
    try testing.expectEqual(2, sphere.refs.load(.monotonic));
    sphere.release();
    try testing.expectEqual(1, sphere.refs.load(.monotonic));
    try testing.expectApproxEqRel(2, scaled.innerRadius(), 1e-6);
    scaled.release(); // 连带释放内层（测试分配器会查泄漏）

    const box = try Shape.create(gpa, .{ .box = .{} });
    defer box.release();
    try testing.expectError(error.ZeroScale, Shape.create(gpa, .{ .scaled = .{ .inner = box, .scale = .{ 1, 0, 1 } } }));
    try testing.expectEqual(1, box.refs.load(.monotonic));
}
