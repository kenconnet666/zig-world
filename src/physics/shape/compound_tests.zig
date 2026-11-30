//! 复合形状的测试：移植自 JoltPhysics 56d45090 UnitTests/Physics/ShapeTests.cpp（缩放是否有效、空的可变复合形状）、
//! CollidePointTests.cpp、RayShapeTests.cpp、MutableCompoundShapeTests.cpp（MIT），加上自己的：质量、子形状编号、材质。
const std = @import("std");
const math = @import("math");
const root = @import("root.zig");
const tu = @import("test_util.zig");
const Shape = root.Shape;
const query = root.query;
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

const Kind = enum { static_compound, mutable_compound };

fn create(kind: Kind, subs: []const root.compound.SubShapeSettings) !*Shape {
    return switch (kind) {
        .static_compound => Shape.create(gpa, .{ .static_compound = .{ .sub_shapes = subs } }),
        .mutable_compound => Shape.create(gpa, .{ .mutable_compound = .{ .sub_shapes = subs } }),
    };
}

test "复合形状：缩放是否有效" {
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    const capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = 2, .radius = 0.5 } });
    defer capsule.release();
    const triangle = try Shape.create(gpa, .{ .triangle = .{ .v = .{ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 } } } });
    defer triangle.release();
    const scaled_tri = try Shape.create(gpa, .{ .scaled = .{ .inner = triangle, .scale = .{ 10, 11, 12 } } });
    defer scaled_tri.release();
    const pi = std.math.pi;
    for ([_]Kind{ .static_compound, .mutable_compound }) |kind| {
        // 只能等比缩放的形状
        const c1 = try create(kind, &.{
            .{ .shape = sphere, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 1, 0, 0 }, 0.1 * pi) },
            .{ .shape = capsule, .position = .{ 4, 5, 6 }, .rotation = axisAngle(.{ 0, 1, 0 }, 0.1 * pi) },
        });
        defer c1.release();
        try testing.expect(!c1.isValidScale(@splat(0)));
        try testing.expect(c1.isValidScale(.{ 1, 1, 1 }));
        try testing.expect(c1.isValidScale(.{ 2, 2, 2 }));
        try testing.expect(!c1.isValidScale(.{ 2, 1, 1 }));
        try testing.expect(!c1.isValidScale(.{ 1, 2, 1 }));
        try testing.expect(!c1.isValidScale(.{ 1, 1, 2 }));

        // 可以任意缩放的三角形；转 90° 也行
        const c2 = try create(kind, &.{ .{ .shape = triangle, .position = .{ 1, 2, 3 } }, .{ .shape = scaled_tri, .position = .{ 4, 5, 6 } } });
        defer c2.release();
        const c3 = try create(kind, &.{
            .{ .shape = triangle, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 0, 0, 1 }, -0.5 * pi) },
            .{ .shape = scaled_tri, .position = .{ 4, 5, 6 }, .rotation = axisAngle(.{ 0, 0, 1 }, 0.5 * pi) },
        });
        defer c3.release();
        for ([_]*Shape{ c2, c3 }) |c| {
            try testing.expect(!c.isValidScale(@splat(0)));
            for ([_]Vec3{ .{ 1, 1, 1 }, .{ 2, 2, 2 }, .{ 2, 1, 1 }, .{ 1, 2, 1 }, .{ 1, 1, 2 } }) |s| try testing.expect(c.isValidScale(s));
        }

        // 转 45°：会切变，只有绕转轴方向可以不等比
        const c4 = try create(kind, &.{
            .{ .shape = triangle, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 0, 0, 1 }, 0.25 * pi) },
            .{ .shape = triangle, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 0, 0, 1 }, -0.25 * pi) },
        });
        defer c4.release();
        try testing.expect(!c4.isValidScale(@splat(0)));
        try testing.expect(c4.isValidScale(.{ 1, 1, 1 }));
        try testing.expect(c4.isValidScale(.{ 2, 2, 2 }));
        try testing.expect(!c4.isValidScale(.{ 2, 1, 1 }));
        try testing.expect(!c4.isValidScale(.{ 1, 2, 1 }));
        try testing.expect(c4.isValidScale(.{ 1, 1, 2 }));
    }

    // 圆柱绕 z 转 90°（y 转到 x）：y、z 要等比；改不过来时整体等比（上游也只有这种退法）
    const cyl = try Shape.create(gpa, .{ .cylinder = .{ .half_height = 1, .radius = 0.5 } });
    defer cyl.release();
    const c5 = try create(.mutable_compound, &.{.{ .shape = cyl, .position = .{ 1, 2, 3 }, .rotation = axisAngle(.{ 0, 0, 1 }, -0.5 * pi) }});
    defer c5.release();
    try testing.expect(c5.isValidScale(@splat(2)));
    try testing.expect(c5.isValidScale(.{ 1, 2, 2 }));
    try testing.expect(c5.isValidScale(.{ 1, 2, -2 }));
    try testing.expect(!c5.isValidScale(.{ 2, 1, 2 }));
    try testing.expect(!c5.isValidScale(.{ 2, 2, 1 }));
    try expectVec(@splat(2), c5.makeScaleValid(@splat(2)), 1e-5);
    try expectVec(@splat(-2), c5.makeScaleValid(@splat(-2)), 1e-5);
    try expectVec(.{ 1, 2, 2 }, c5.makeScaleValid(.{ 1, 2, 2 }), 1e-5);
    try expectVec(.{ 1, 2, -2 }, c5.makeScaleValid(.{ 1, 2, -2 }), 1e-5);
    try expectVec(@splat(5.0 / 3.0), c5.makeScaleValid(.{ 2, 1, 2 }), 1e-5);
    try expectVec(@splat(5.0 / 3.0), c5.makeScaleValid(.{ 2, 2, 1 }), 1e-5);
}

test "复合形状：点测试（静态、可变）" {
    const t1: Vec3 = .{ 10, 11, 12 };
    const r1 = axisAngle(.{ 1, 2, 3 }, 0.3 * std.math.pi);
    const t2: Vec3 = .{ -1, -2, -3 };
    const r2 = axisAngle(.{ 4, 5, 6 }, 0.2 * std.math.pi);
    const m1 = Mat4.fromTrs(t1, r1, @splat(1));
    const m2 = Mat4.fromTrs(t2, r2, @splat(1));
    const half: Vec3 = .{ 0.1, 0.2, 0.3 };
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = half } });
    defer box.release();
    for ([_]Kind{ .static_compound, .mutable_compound }) |kind| {
        const c = try create(kind, &.{ .{ .shape = box, .position = t1, .rotation = r1 }, .{ .shape = box, .position = t2, .rotation = r2 } });
        defer c.release();
        for (tu.cube_and_zero_probes) |p| {
            const q = math.scale(half * p, 0.99);
            try tu.expectPointInside(c, m1.mulPoint(q), true);
            try tu.expectPointInside(c, m2.mulPoint(q), true);
        }
        for (tu.cube_probes) |p| {
            const q = math.scale(half * p, 1.01);
            try tu.expectPointInside(c, m1.mulPoint(q), false);
            try tu.expectPointInside(c, m2.mulPoint(q), false);
        }
    }
}

test "复合形状：射线（静态、可变）" {
    const pts = [_]Vec3{ .{ -2, -4, -6 }, .{ -2, -4, 7 }, .{ -2, 5, -6 }, .{ -2, 5, 7 }, .{ 3, -4, -6 }, .{ 3, -4, 7 }, .{ 3, 5, -6 }, .{ 3, 5, 7 } };
    const hull = try Shape.create(gpa, .{ .convex_hull = .{ .points = &pts } });
    defer hull.release();
    const p1: Vec3 = .{ 10, 20, 30 };
    const r1 = axisAngle(.{ 1, 0, 0 }, 0.1 * std.math.pi).mul(axisAngle(.{ 0, 1, 0 }, 0.2 * std.math.pi));
    const p2: Vec3 = .{ 40, 50, 60 };
    const r2 = axisAngle(.{ 0, 0, 1 }, 0.3 * std.math.pi);
    for ([_]Kind{ .static_compound, .mutable_compound }) |kind| {
        const c = try create(kind, &.{ .{ .shape = hull, .position = p1, .rotation = r1 }, .{ .shape = hull, .position = p2, .rotation = r2 } });
        defer c.release();
        for ([_]struct { p: Vec3, r: Quat }{ .{ .p = p1, .r = r1 }, .{ .p = p2, .r = r2 } }) |t| {
            try tu.expectRayThrough(c, t.p + t.r.rotate(.{ -2, 0, 0 }), t.p + t.r.rotate(.{ 3, 0, 0 }));
            try tu.expectRayThrough(c, t.p + t.r.rotate(.{ 0, -4, 0 }), t.p + t.r.rotate(.{ 0, 5, 0 }));
            try tu.expectRayThrough(c, t.p + t.r.rotate(.{ 0, 0, -6 }), t.p + t.r.rotate(.{ 0, 0, 7 }));
        }
    }
}

/// 点（形状坐标系）命中的子形状；没命中返回 null
fn hitSubShape(s: *const Shape, p: Vec3) !?*Shape {
    var all: query.AllHits(query.CollidePointResult) = .init(gpa);
    defer all.deinit();
    s.collidePoint(p - s.centerOfMass(), .{}, &all, root.no_filter);
    try testing.expect(all.hits.items.len <= 1);
    if (all.hits.items.len == 0) return null;
    const mc = &s.kind.mutable_compound;
    return mc.sub_shapes.items[mc.subShapeIndex(all.hits.items[0].sub_shape_id).index].shape;
}

fn expectBounds(s: *const Shape, min: Vec3, max: Vec3) !void {
    const b = s.localBounds();
    try expectVec(min, b.min, 1e-5);
    try expectVec(max, b.max, 1e-5);
}

fn expectSubs(s: *const Shape, expected: []const *Shape) !void {
    const subs = s.kind.mutable_compound.subShapes();
    try testing.expectEqual(expected.len, subs.len);
    for (subs, expected) |sub, e| try testing.expectEqual(e, sub.shape);
}

test "可变复合形状：增删子形状" {
    var spheres: [5]*Shape = undefined;
    for (&spheres, [_]f32{ 1, 2, 3, 4, 1 }) |*s, r| s.* = try Shape.create(gpa, .{ .sphere = .{ .radius = r } });
    defer for (spheres) |s| s.release();
    const s1, const s2, const s3, const s4, const s5 = spheres;
    const c = try create(.mutable_compound, &.{.{ .shape = s1 }});
    defer c.release();
    const mc = &c.kind.mutable_compound;

    try expectSubs(c, &.{s1});
    try expectBounds(c, @splat(-1), @splat(1));
    try testing.expectEqual(s1, try hitSubShape(c, @splat(0)));

    try testing.expectEqual(0, try mc.addShape(.{ 10, 0, 0 }, .identity, s2, 0, 0)); // 插到最前
    try expectSubs(c, &.{ s2, s1 });
    try expectBounds(c, .{ -1, -2, -2 }, .{ 12, 2, 2 });
    try testing.expectEqual(s1, try hitSubShape(c, @splat(0)));
    try testing.expectEqual(s2, try hitSubShape(c, .{ 10, 0, 0 }));

    try testing.expectEqual(2, try mc.addShape(.{ 20, 0, 0 }, .identity, s3, 0, 2)); // 插到最后
    try expectSubs(c, &.{ s2, s1, s3 });
    try expectBounds(c, .{ -1, -3, -3 }, .{ 23, 3, 3 });
    try testing.expectEqual(s3, try hitSubShape(c, .{ 20, 0, 0 }));

    mc.removeShape(1);
    try expectSubs(c, &.{ s2, s3 });
    try expectBounds(c, .{ 8, -3, -3 }, .{ 23, 3, 3 });
    try testing.expectEqual(null, try hitSubShape(c, @splat(0)));
    try testing.expectEqual(s2, try hitSubShape(c, .{ 10, 0, 0 }));
    try testing.expectEqual(s3, try hitSubShape(c, .{ 20, 0, 0 }));

    try testing.expectEqual(2, try mc.addShape(@splat(0), .identity, s4, 0, null));
    try expectSubs(c, &.{ s2, s3, s4 });
    try expectBounds(c, @splat(-4), .{ 23, 4, 4 });
    try testing.expectEqual(s4, try hitSubShape(c, @splat(0)));

    try testing.expectEqual(1, try mc.addShape(.{ 15, 0, 0 }, .identity, s5, 0, 1)); // 插到中间
    try expectSubs(c, &.{ s2, s5, s3, s4 });
    try expectBounds(c, @splat(-4), .{ 23, 4, 4 });
    try testing.expectEqual(s4, try hitSubShape(c, @splat(0)));
    try testing.expectEqual(s2, try hitSubShape(c, .{ 10, 0, 0 }));
    try testing.expectEqual(s5, try hitSubShape(c, .{ 15, 0, 0 }));
    try testing.expectEqual(s3, try hitSubShape(c, .{ 20, 0, 0 }));

    mc.removeShape(3);
    try expectSubs(c, &.{ s2, s5, s3 });
    try expectBounds(c, .{ 8, -3, -3 }, .{ 23, 3, 3 });
    try testing.expectEqual(null, try hitSubShape(c, @splat(0)));
    try testing.expectEqual(s5, try hitSubShape(c, .{ 15, 0, 0 }));

    mc.removeShape(1);
    try expectSubs(c, &.{ s2, s3 });
    try testing.expectEqual(null, try hitSubShape(c, .{ 15, 0, 0 }));

    mc.removeShape(1);
    try expectSubs(c, &.{s2});
    try expectBounds(c, .{ 8, -2, -2 }, .{ 12, 2, 2 });
    try testing.expectEqual(null, try hitSubShape(c, .{ 20, 0, 0 }));

    mc.removeShape(0);
    try expectSubs(c, &.{});
    try expectBounds(c, @splat(0), @splat(0));
    try testing.expectEqual(null, try hitSubShape(c, .{ 10, 0, 0 }));
}

test "可变复合形状：重算质心" {
    const b1 = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(1) } });
    defer b1.release();
    const b2 = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(1) } });
    defer b2.release();
    const c = try create(.mutable_compound, &.{.{ .shape = b1, .position = .{ -1, 0, 0 } }});
    defer c.release();
    const mc = &c.kind.mutable_compound;
    try expectVec(.{ -1, 0, 0 }, c.centerOfMass(), 0);
    try expectBounds(c, @splat(-1), @splat(1));
    try testing.expectEqual(b1, try hitSubShape(c, .{ -0.5, 0, 0 }));

    _ = try mc.addShape(.{ 1, 0, 0 }, .identity, b2, 0, null);
    try expectVec(.{ -1, 0, 0 }, c.centerOfMass(), 0);
    try expectBounds(c, @splat(-1), .{ 3, 1, 1 });
    try testing.expectEqual(b1, try hitSubShape(c, .{ -0.5, 0, 0 }));
    try testing.expectEqual(b2, try hitSubShape(c, .{ 0.5, 0, 0 }));

    mc.adjustCenterOfMass();
    try expectVec(@splat(0), c.centerOfMass(), 1e-6);
    try expectBounds(c, .{ -2, -1, -1 }, .{ 2, 1, 1 });
    try testing.expectEqual(b1, try hitSubShape(c, .{ -0.5, 0, 0 }));
    try testing.expectEqual(b2, try hitSubShape(c, .{ 0.5, 0, 0 }));

    // 批量改位置：两个盒子往上挪 5
    mc.modifyShapes(0, &.{ .{ -1, 5, 0 }, .{ 1, 5, 0 } }, &.{ .identity, .identity });
    try expectBounds(c, .{ -2, 4, -1 }, .{ 2, 6, 1 });
    try testing.expectEqual(null, try hitSubShape(c, .{ 0.5, 0, 0 }));
    try testing.expectEqual(b2, try hitSubShape(c, .{ 0.5, 5, 0 }));
}

test "可变复合形状：空的" {
    const c = try create(.mutable_compound, &.{});
    defer c.release();
    try expectBounds(c, @splat(0), @splat(0));
    // 世界包围盒是一个点（宽相里不能有空盒子）
    const pos: Vec3 = .{ 100, 200, 300 };
    const wb = c.worldBounds(Mat4.fromTrs(pos, axisAngle(@splat(1), 0.1 * std.math.pi), @splat(1)), .{ 1, 2, 3 });
    try expectVec(pos, wb.min, 0);
    try expectVec(pos, wb.max, 0);
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(1) } });
    defer box.release();
    _ = try c.kind.mutable_compound.addShape(@splat(0), .identity, box, 0, null);
    try expectBounds(c, @splat(-1), @splat(1));
    c.kind.mutable_compound.removeShape(0);
    try expectBounds(c, @splat(0), @splat(0));
}

test "复合形状：质量、体积、质心等于拼起来的实心盒子" {
    // 两个 1×1×1 的盒子沿 x 拼成 2×1×1
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(0.5), .convex_radius = 0 } });
    defer box.release();
    const whole = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 1, 0.5, 0.5 }, .convex_radius = 0 } });
    defer whole.release();
    for ([_]Kind{ .static_compound, .mutable_compound }) |kind| {
        const c = try create(kind, &.{ .{ .shape = box, .position = .{ 3.5, 1, 0 } }, .{ .shape = box, .position = .{ 4.5, 1, 0 } } });
        defer c.release();
        try expectVec(.{ 4, 1, 0 }, c.centerOfMass(), 1e-6);
        try testing.expectApproxEqRel(whole.volume(), c.volume(), 1e-6);
        const a = c.massProperties();
        const b = whole.massProperties();
        try testing.expectApproxEqRel(b.mass, a.mass, 1e-6);
        try testing.expect(a.inertia.approxEq(b.inertia, 1e-2));
        try expectBounds(c, .{ -1, -0.5, -0.5 }, .{ 1, 0.5, 0.5 });
        try testing.expectApproxEqRel(0.5, c.innerRadius(), 1e-6);
    }
}

test "复合形状：子形状编号逐层压、材质和法线按编号找回" {
    const tri_v = [_][3]f32{ .{ 0, 0, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 0 }, .{ 1, 0, 1 } };
    const tris = [_]root.mesh.IndexedTriangle{ .{ .idx = .{ 0, 1, 2 }, .material = 0 }, .{ .idx = .{ 1, 3, 2 }, .material = 1 } };
    const mesh = try Shape.create(gpa, .{ .mesh = .{ .vertices = &tri_v, .triangles = &tris, .materials = &.{ 7, 9 } } });
    defer mesh.release();
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.5 } });
    defer sphere.release();
    // 3 个子形状占 2 位，里层复合形状 2 个占 1 位，网格 2 个三角形占 1 位
    const inner = try create(.static_compound, &.{ .{ .shape = sphere, .position = .{ 0, 5, 0 } }, .{ .shape = mesh } });
    defer inner.release();
    const outer = try create(.static_compound, &.{ .{ .shape = sphere, .position = .{ 0, -5, 0 } }, .{ .shape = sphere, .position = .{ 5, 0, 0 } }, .{ .shape = inner, .position = .{ 20, 0, 0 } } });
    defer outer.release();
    try testing.expectEqual(4, outer.subShapeIdBits());

    // 从上往下打到网格的第二个三角形（x、z 都靠近 1 的那半边）
    const com = outer.centerOfMass();
    var hit: query.RayCastResult = .{};
    const target = Vec3{ 20.8, 0, 0.8 };
    try testing.expect(outer.castRay(.{ .origin = target + Vec3{ 0, 1, 0 } - com, .direction = .{ 0, -2, 0 } }, .{}, &hit));
    try testing.expectApproxEqAbs(0.5, hit.fraction, 1e-5);
    try testing.expectEqual(9, outer.material(hit.sub_shape_id));
    try expectVec(.{ 0, 1, 0 }, outer.surfaceNormal(hit.sub_shape_id, target - com), 1e-5);
    // 编号：外层 2（第 3 个子形状），里层 1，三角形 1
    const p0 = hit.sub_shape_id.pop(2);
    try testing.expectEqual(2, p0.value);
    try testing.expectEqual(1, p0.rest.pop(1).value);
}

test "复合形状：没有子形状、编号位数溢出时报错" {
    try testing.expectError(error.NoSubShapes, Shape.create(gpa, .{ .static_compound = .{} }));
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    // 每层 3 个子形状占 2 位，17 层 = 34 位（每层只有一个往下套，不然叶子有 3^16 个）
    var cur = sphere.acquire();
    var depth: usize = 0;
    while (depth < 16) : (depth += 1) {
        const next = try create(.static_compound, &.{ .{ .shape = cur }, .{ .shape = sphere, .position = .{ 1, 0, 0 } }, .{ .shape = sphere, .position = .{ 2, 0, 0 } } });
        cur.release();
        cur = next;
    }
    defer cur.release();
    try testing.expectEqual(32, cur.subShapeIdBits());
    try testing.expectError(error.SubShapeIdOverflow, create(.mutable_compound, &.{ .{ .shape = cur }, .{ .shape = sphere }, .{ .shape = sphere } }));
}
