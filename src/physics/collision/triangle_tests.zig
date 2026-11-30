//! 三角形参与的碰撞和扫掠测试：移植自 JoltPhysics 56d45090 UnitTests/Physics/CollideShapeTests.cpp、CastShapeTests.cpp
//! 里三角形的部分（MIT）。网格的那一半（sTestCastSphereTriangle(triangle_mesh)）等网格形状移植后加。
const std = @import("std");
const math = @import("math");
const root = @import("root.zig");
const geometry = @import("../geometry/root.zig");
const shape_root = @import("../shape/root.zig");
const settings_mod = @import("../settings.zig");
const Shape = shape_root.Shape;
const query = shape_root.query;
const no_filter = shape_root.no_filter;
const tri = root.triangles;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const testing = std.testing;
const gpa = testing.allocator;

const one: Vec3 = @splat(1);
const CollideHits = query.AllHits(root.CollideShapeResult);
const CollideClosest = query.ClosestHit(root.CollideShapeResult);
const CastHits = query.AllHits(root.ShapeCastResult);

fn expectVec(expected: Vec3, actual: Vec3, tol: f32) !void {
    if (!math.approxEq(expected, actual, tol)) {
        std.debug.print("expected {any}, got {any}\n", .{ expected, actual });
        return error.TestExpectedApproxEq;
    }
}

fn makeTriangle(v0: Vec3, v1: Vec3, v2: Vec3) !*Shape {
    return Shape.create(gpa, .{ .triangle = .{ .v = .{ v0, v1, v2 } } });
}

test "三角形：很小的三角形对很大的定向盒子（凸包），GJK 说不确定、EPA 说不碰" {
    const v0: Vec3 = .{ -81.5637589, -126.987244, -146.771729 };
    const v1: Vec3 = .{ -81.8749924, -127.270691, -146.544403 };
    const v2: Vec3 = .{ -81.6972275, -127.383545, -146.773254 };
    const pts = [_]Vec3{
        .{ 125.932892, -374.712250, 364.192169 }, .{ 319.492218, -73.2614441, 475.009613 },
        .{ -122.277550, -152.200287, 192.441437 }, .{ 71.2817841, 149.250519, 303.258881 },
        .{ -77.8921967, -359.410797, 678.579712 }, .{ 115.667137, -57.9600067, 789.397095 },
        .{ -326.102631, -136.898834, 506.828949 }, .{ -132.543304, 164.551971, 617.646362 },
    };
    const hull = try Shape.create(gpa, .{ .convex_hull = .{ .points = &pts, .max_convex_radius = 0 } });
    defer hull.release();
    var buf: shape_root.support.Buffer = undefined;
    const sup = hull.convexSupport(.include_convex_radius, one, &buf);
    const triangle: geometry.convex_support.TriangleSupport = .{ .v1 = v0, .v2 = v1, .v3 = v2 };
    var axis: Vec3 = .{ 1, 0, 0 };
    var epa: geometry.Epa = .{};
    var pen: geometry.epa.Penetration = undefined;
    try testing.expectEqual(.indeterminate, epa.stepGjk(&sup, sup.convex_radius, triangle, 0, settings_mod.default_collision_tolerance, &axis, &pen));
    try testing.expect(epa.stepEpa(&sup, triangle, settings_mod.default_penetration_tolerance) == null);
}

test "三角形：和胶囊轴平行的三角形（三种情形）" {
    {
        const v1: Vec3 = .{ -0.479988575, -1.36185002, 0.269966960 };
        const v2: Vec3 = .{ -0.104996204, 0.388152480, 0.269967079 };
        const v3: Vec3 = .{ -0.104996204, -1.36185002, 0.269966960 };
        const t = try makeTriangle(v1, v2, v3);
        defer t.release();
        const capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = 0.5, .radius = 0.37 } });
        defer capsule.release();
        var col: CollideHits = .init(gpa);
        defer col.deinit();
        root.collideShapeVsShape(t, capsule, one, one, Mat4.identity, Mat4.identity, .{}, .{}, .{}, &col, no_filter);
        // 三角形和胶囊轴平行，穿透轴只在 xz 平面里
        const to_edge: Vec3 = .{ v3[0], 0, v3[2] };
        const len = math.length(to_edge);
        try testing.expectEqual(1, col.hits.items.len);
        const h = col.hits.items[0];
        try expectVec(-to_edge / @as(Vec3, @splat(len)), math.normalize(h.penetration_axis), 1e-5);
        try testing.expectApproxEqAbs(0.37 - len, h.penetration_depth, 1e-5);
    }
    {
        const v1: Vec3 = .{ -0.0904417038, -4.72410202, 0.307858467 };
        const v2: Vec3 = .{ -0.0904417038, 5.27589798, 0.307857513 };
        const v3: Vec3 = .{ 9.90955830, 5.27589798, 0.307864189 };
        const t = try makeTriangle(v1, v2, v3);
        defer t.release();
        const capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = 0.675, .radius = 0.42 } });
        defer capsule.release();
        var col: CollideHits = .init(gpa);
        defer col.deinit();
        root.collideShapeVsShape(t, capsule, one, one, Mat4.identity, Mat4.identity, .{}, .{}, .{}, &col, no_filter);
        try testing.expectEqual(1, col.hits.items.len);
        const h = col.hits.items[0];
        try expectVec(.{ 0, 0, -1 }, math.normalize(h.penetration_axis), 1e-5);
        try testing.expectApproxEqAbs(0.42 - v1[2], h.penetration_depth, 1e-5);
    }
    {
        const v1: Vec3 = .{ -0.474807739, 17.2921791, 0.212532043 };
        const v2: Vec3 = .{ -0.474807739, -2.70782185, 0.212535858 };
        const v3: Vec3 = .{ -0.857490540, -2.70782185, -0.711341858 };
        const t = try makeTriangle(v1, v2, v3);
        defer t.release();
        const capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = 0.649999976, .radius = 0.5 } });
        defer capsule.release();
        var col: CollideClosest = .{};
        root.collideShapeVsShape(capsule, t, one, one, Mat4.identity, Mat4.identity, .{}, .{}, .{ .max_separation_distance = 0.120000005 }, &col, no_filter);
        const h = col.hit.?;
        const n = math.normalize(math.cross(v2 - v1, v3 - v1));
        try expectVec(n, -math.normalize(h.penetration_axis), 1e-6);
        try testing.expectApproxEqAbs(0.5 + math.dot(v1, n), h.penetration_depth, 1e-6);
    }
}

test "三角形：和圆柱平行的三角形（非活动边）" {
    const cyl = try Shape.create(gpa, .{ .cylinder = .{ .half_height = 0.85, .radius = 0.25, .convex_radius = 0.02 } });
    defer cyl.release();
    var col: CollideClosest = .{};
    var c = tri.CollideConvexVsTriangles(CollideClosest).init(cyl, one, one, Mat4.translation(.{ -42.8155518, -4.32299995, 12.1734285 }), Mat4.identity, .empty, .{ .max_separation_distance = 0.001 }, &col);
    c.collide(.{ -42.7954292, -0.647318780, 12.4227943 }, .{ -29.9111290, -0.647318780, 12.4227943 }, .{ -42.7954292, -4.86970234, 12.4227943 }, 0, .empty);
    const h = col.hit.?;
    try testing.expect(h.penetration_depth < 1e-4);
    try testing.expect(math.isClose(math.normalize(h.penetration_axis), .{ 0, 0, 1 }, 1e-12));
}

test "三角形：退化成线 / 点的三角形对盒子、球" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = one } });
    defer box.release();
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    const m = Mat4.translation(.{ 2.5, 0, 0 });
    const Case = struct { v: [3]Vec3, p1: Vec3, axis: Vec3 };
    const cases = [_]Case{
        .{ .v = .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 2, 0, 0 } }, .p1 = .{ 1.5, 0, 0 }, .axis = .{ -1, 0, 0 } },
        .{ .v = .{ .{ 3, 0, 0 }, .{ 3, 0, 0 }, .{ 3, 0, 0 } }, .p1 = .{ 3.5, 0, 0 }, .axis = .{ 1, 0, 0 } },
    };
    for (cases) |cs| {
        {
            var col: CollideClosest = .{};
            var c = tri.CollideConvexVsTriangles(CollideClosest).init(box, one, one, m, Mat4.identity, .empty, .{}, &col);
            c.collide(cs.v[0], cs.v[1], cs.v[2], 0, .empty);
            const h = col.hit.?;
            try testing.expectApproxEqAbs(0.5, h.penetration_depth, 1e-5);
            try expectVec(cs.p1, h.contact_point_on1, 1e-5);
            try testing.expect(math.isClose(math.normalize(h.penetration_axis), cs.axis, 1e-12));
        }
        {
            var col: CollideClosest = .{};
            var c = tri.CollideSphereVsTriangles(CollideClosest).init(sphere, one, one, m, Mat4.identity, .empty, .{}, &col);
            c.collide(cs.v[0], cs.v[1], cs.v[2], 0, .empty);
            const h = col.hit.?;
            try testing.expectApproxEqAbs(0.5, h.penetration_depth, 1e-5);
            try expectVec(cs.p1, h.contact_point_on1, 1e-5);
            try testing.expect(math.isClose(math.normalize(h.penetration_axis), cs.axis, 1e-12));
        }
    }
}

test "三角形：三角形对盒子，很大的最大分离距离" {
    const x_tri = -0.1;
    const t = try makeTriangle(.{ x_tri, -10, 10 }, .{ x_tri, -10, -10 }, .{ x_tri, 10, 0 });
    defer t.release();
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(10) } });
    defer box.release();
    const distances = [_]f32{ 0, 0.5, 1, 5, 10, 50, 100, 500, 1000, 5000, 10000 };
    for (distances) |x| for (distances) |max_sep| {
        var col: CollideClosest = .{};
        root.collideShapeVsShape(t, box, one, one, Mat4.identity, Mat4.translation(.{ x, 0, 0 }), .{}, .{}, .{ .max_separation_distance = max_sep }, &col, no_filter);
        const expected = x_tri - (x - 10);
        if (col.hit) |h| {
            try testing.expectApproxEqAbs(expected, h.penetration_depth, 1e-3);
        } else {
            try testing.expect(expected < -max_sep);
        }
    };
}

test "三角形：三角形对三角形" {
    const pen = 0.01;
    const t1 = try makeTriangle(.{ -1, 0, 1 }, .{ 1, 0, 1 }, .{ 0, 0, -1 });
    defer t1.release();
    const t2 = try makeTriangle(.{ -1, 1, 0 }, .{ 1, 1, 0 }, .{ 0, -pen, 0 });
    defer t2.release();
    var col: CollideClosest = .{};
    root.collideShapeVsShape(t1, t2, one, one, Mat4.identity, Mat4.identity, .{}, .{}, .{}, &col, no_filter);
    const h = col.hit.?;
    try expectVec(@splat(0), h.contact_point_on1, 1e-5);
    try expectVec(.{ 0, -pen, 0 }, h.contact_point_on2, 1e-5);
    try testing.expectApproxEqAbs(pen, h.penetration_depth, 1e-5);
    try expectVec(.{ 0, 1, 0 }, math.normalize(h.penetration_axis), 1e-5);
}

test "三角形：反过来的组合（三角形对球、对盒子）结果和正着的对调一致" {
    const t = try makeTriangle(.{ -5, 0, -5 }, .{ -5, 0, 5 }, .{ 5, 0, 0 });
    defer t.release();
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    const m = Mat4.translation(.{ 0, 0.8, 0 });
    var fwd: CollideClosest = .{};
    root.collideShapeVsShape(sphere, t, one, one, m, Mat4.identity, .{}, .{}, .{}, &fwd, no_filter);
    var rev: CollideClosest = .{};
    root.collideShapeVsShape(t, sphere, one, one, Mat4.identity, m, .{}, .{}, .{}, &rev, no_filter);
    const a = fwd.hit.?;
    const b = rev.hit.?;
    try testing.expectApproxEqAbs(0.2, a.penetration_depth, 1e-5);
    try testing.expectApproxEqAbs(a.penetration_depth, b.penetration_depth, 1e-5);
    try expectVec(a.contact_point_on1, b.contact_point_on2, 1e-5);
    try expectVec(-a.penetration_axis, b.penetration_axis, 1e-5);
}

// ─── 扫掠 ───

/// 上游 sTestCastSphereVertexOrEdge
fn castSphereVertexOrEdge(sphere: *const Shape, pos: Vec3, dir: Vec3, t: *const Shape) !void {
    var s: root.ShapeCastSettings = .{};
    s.setBackFaceMode(.collide_with_back_faces);
    var col: CastHits = .init(gpa);
    defer col.deinit();
    root.castShapeVsShapeLocal(.init(sphere, one, Mat4.translation(pos - dir), dir), s, t, one, no_filter, Mat4.identity, .{}, .{}, &col);
    try testing.expectEqual(1, col.hits.items.len);
    const r = col.hits.items[0];
    try testing.expectApproxEqAbs(1 - 0.2 / math.length(dir), r.fraction, 1e-4);
    try expectVec(math.normalize(dir), math.normalize(r.contact.penetration_axis), 1e-3);
    try testing.expectApproxEqAbs(0, r.contact.penetration_depth, 1e-3);
    try expectVec(pos, r.contact.contact_point_on1, 1e-3);
    try expectVec(pos, r.contact.contact_point_on2, 1e-3);
}

test "扫掠：球对三角形 / 对只有一个三角形的网格（正面、背面、一开始就相交、顶点、边）" {
    const t = try makeTriangle(.{ 50, 25, 0 }, .{ -50, 25, 0 }, .{ 0, -25, 0 });
    defer t.release();
    try castSphereTriangleChecks(t);
    const mesh = try Shape.create(gpa, .{ .mesh = .{ .vertices = &.{ .{ 50, 25, 0 }, .{ -50, 25, 0 }, .{ 0, -25, 0 } }, .triangles = &.{.{ .idx = .{ 0, 1, 2 } }} } });
    defer mesh.release();
    try castSphereTriangleChecks(mesh);
}

/// 上游 sTestCastSphereTriangle：以原点为中心、法线 +z 的三角形（三角形形状或网格）
fn castSphereTriangleChecks(t: *const Shape) !void {
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.2 } });
    defer sphere.release();
    {
        // 正面
        var col: CastHits = .init(gpa);
        defer col.deinit();
        root.castShapeVsShapeLocal(.init(sphere, one, Mat4.translation(.{ 0, 0, 15 }), .{ 0, 0, -30 }), .{}, t, one, no_filter, Mat4.identity, .{}, .{}, &col);
        try testing.expectEqual(1, col.hits.items.len);
        const r = col.hits.items[0];
        try testing.expectApproxEqAbs((15 - 0.2) / 30.0, r.fraction, 1e-4);
        try expectVec(.{ 0, 0, -1 }, math.normalize(r.contact.penetration_axis), 1e-3);
        try testing.expectEqual(0, r.contact.penetration_depth);
        try expectVec(@splat(0), r.contact.contact_point_on1, 1e-3);
        try testing.expect(!r.is_back_face_hit);
    }
    {
        // 背面：默认忽略；打开后命中
        var col: CastHits = .init(gpa);
        defer col.deinit();
        const cast: root.ShapeCast = .init(sphere, one, Mat4.translation(.{ 0, 0, -15 }), .{ 0, 0, 30 });
        root.castShapeVsShapeLocal(cast, .{}, t, one, no_filter, Mat4.identity, .{}, .{}, &col);
        try testing.expectEqual(0, col.hits.items.len);
        var s: root.ShapeCastSettings = .{};
        s.setBackFaceMode(.collide_with_back_faces);
        root.castShapeVsShapeLocal(cast, s, t, one, no_filter, Mat4.identity, .{}, .{}, &col);
        try testing.expectEqual(1, col.hits.items.len);
        const r = col.hits.items[0];
        try testing.expectApproxEqAbs((15 - 0.2) / 30.0, r.fraction, 1e-4);
        try expectVec(.{ 0, 0, 1 }, math.normalize(r.contact.penetration_axis), 1e-3);
        try testing.expect(r.is_back_face_hit);
    }
    {
        // 一开始就从背面相交
        var col: CastHits = .init(gpa);
        defer col.deinit();
        const cast: root.ShapeCast = .init(sphere, one, Mat4.translation(.{ 0, 0, -0.1 }), .{ 0, 0, 15 });
        root.castShapeVsShapeLocal(cast, .{ .return_deepest_point = true }, t, one, no_filter, Mat4.identity, .{}, .{}, &col);
        try testing.expectEqual(0, col.hits.items.len);
        var s: root.ShapeCastSettings = .{ .return_deepest_point = true };
        s.setBackFaceMode(.collide_with_back_faces);
        root.castShapeVsShapeLocal(cast, s, t, one, no_filter, Mat4.identity, .{}, .{}, &col);
        try testing.expectEqual(1, col.hits.items.len);
        const r = col.hits.items[0];
        try testing.expectEqual(0, r.fraction);
        try expectVec(.{ 0, 0, 1 }, math.normalize(r.contact.penetration_axis), 1e-3);
        try testing.expectApproxEqAbs(0.1, r.contact.penetration_depth, 1e-3);
        try expectVec(.{ 0, 0, 0.1 }, r.contact.contact_point_on1, 1e-3);
        try expectVec(@splat(0), r.contact.contact_point_on2, 1e-3);
        try testing.expect(r.is_back_face_hit);
    }
    // 三个顶点、三条边
    try castSphereVertexOrEdge(sphere, .{ 50, 25, 0 }, .{ -10, -10, 0 }, t);
    try castSphereVertexOrEdge(sphere, .{ -50, 25, 0 }, .{ 10, -10, 0 }, t);
    try castSphereVertexOrEdge(sphere, .{ 0, -25, 0 }, .{ 0, 10, 0 }, t);
    try castSphereVertexOrEdge(sphere, .{ 0, 25, 0 }, .{ 0, -10, 0 }, t);
    try castSphereVertexOrEdge(sphere, .{ -25, 0, 0 }, .{ 10, 10, 0 }, t);
    try castSphereVertexOrEdge(sphere, .{ 25, 0, 0 }, .{ -10, 10, 0 }, t);
}

test "扫掠：球对退化的三角形不该命中" {
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.2 } });
    defer sphere.release();
    var col: CastHits = .init(gpa);
    defer col.deinit();
    var c = tri.CastSphereVsTriangles(CastHits).init(.init(sphere, one, Mat4.translation(.{ 14.8314590, 8.19055080, -4.30825043 }), .{ -0.0988006592, 5.96046448e-08, 0.000732421875 }), .{}, one, Mat4.identity, .{}, &col);
    c.castTriangle(.{ 14.5536213, 10.5973721, -0.00600051880 }, .{ 14.5536213, 10.5969315, -3.18638134 }, .{ 14.5536213, 10.5969315, -5.18637228 }, 0b111, .empty);
    try testing.expectEqual(0, col.hits.items.len);
}

test "扫掠：盒子和球对退化成线 / 点的三角形" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = one } });
    defer box.release();
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    const Case = struct { start: Vec3, dir: Vec3, v: Vec3, v2: Vec3, v3: Vec3, deepest: bool, fraction: f32, p1: Vec3, p2: Vec3, depth: f32, axis: Vec3 };
    const cases = [_]Case{
        // 线
        .{ .start = .{ -2, 0, 0 }, .dir = .{ 2, 0, 0 }, .v = .{ 0, 0, 0 }, .v2 = .{ 1, 0, 0 }, .v3 = .{ 2, 0, 0 }, .deepest = false, .fraction = 0.5, .p1 = .{ 0, 0, 0 }, .p2 = .{ 0, 0, 0 }, .depth = 0, .axis = .{ 1, 0, 0 } },
        // 点
        .{ .start = .{ 3, 0, 0 }, .dir = .{ -2, 0, 0 }, .v = .{ 1, 0, 0 }, .v2 = .{ 1, 0, 0 }, .v3 = .{ 1, 0, 0 }, .deepest = false, .fraction = 0.5, .p1 = .{ 1, 0, 0 }, .p2 = .{ 1, 0, 0 }, .depth = 0, .axis = .{ -1, 0, 0 } },
        // 不动、一开始就相交的点
        .{ .start = .{ 1.5, 0, 0 }, .dir = .{ 0, 0, 0 }, .v = .{ 1, 0, 0 }, .v2 = .{ 1, 0, 0 }, .v3 = .{ 1, 0, 0 }, .deepest = true, .fraction = 0, .p1 = .{ 0.5, 0, 0 }, .p2 = .{ 1, 0, 0 }, .depth = 0.5, .axis = .{ -1, 0, 0 } },
    };
    for (cases) |cs| {
        {
            var col: CastHits = .init(gpa);
            defer col.deinit();
            var c = tri.CastConvexVsTriangles(CastHits).init(.init(box, one, Mat4.translation(cs.start), cs.dir), .{ .return_deepest_point = cs.deepest }, one, Mat4.identity, .{}, &col);
            c.castTriangle(cs.v, cs.v2, cs.v3, 0, .empty);
            try testing.expect(col.hits.items.len > 0);
            const h = col.hits.items[0];
            try testing.expectApproxEqAbs(cs.fraction, h.fraction, 1e-5);
            try expectVec(cs.p1, h.contact.contact_point_on1, 1e-4);
            try expectVec(cs.p2, h.contact.contact_point_on2, 1e-4);
            try testing.expectApproxEqAbs(cs.depth, h.contact.penetration_depth, 1e-4);
            try expectVec(cs.axis, math.normalize(h.contact.penetration_axis), 1e-4);
            try testing.expect(!h.is_back_face_hit);
        }
        {
            var col: CastHits = .init(gpa);
            defer col.deinit();
            var c = tri.CastSphereVsTriangles(CastHits).init(.init(sphere, one, Mat4.translation(cs.start), cs.dir), .{}, one, Mat4.identity, .{}, &col);
            c.castTriangle(cs.v, cs.v2, cs.v3, 0, .empty);
            try testing.expect(col.hits.items.len > 0);
            const h = col.hits.items[0];
            try testing.expectApproxEqAbs(cs.fraction, h.fraction, 1e-5);
            try expectVec(cs.p1, h.contact.contact_point_on1, 1e-4);
            try expectVec(cs.p2, h.contact.contact_point_on2, 1e-4);
            try testing.expectApproxEqAbs(cs.depth, h.contact.penetration_depth, 1e-4);
            try expectVec(cs.axis, math.normalize(h.contact.penetration_axis), 1e-4);
        }
    }
}

test "扫掠：三角形扫向盒子（反过来的组合）" {
    // 法线朝下：往下扫时盒子在三角形正面（法线朝上就是背面，默认忽略）
    const t = try makeTriangle(.{ -1, 0, -1 }, .{ 1, 0, 0 }, .{ -1, 0, 1 });
    defer t.release();
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = one } });
    defer box.release();
    var col: CastHits = .init(gpa);
    defer col.deinit();
    // 三角形从 y = 5 往下扫 10，盒子顶面在 y = 1
    root.castShapeVsShapeWorld(.init(t, one, Mat4.translation(.{ 0, 5, 0 }), .{ 0, -10, 0 }), .{}, box, one, no_filter, Mat4.identity, .{}, .{}, &col);
    try testing.expectEqual(1, col.hits.items.len);
    const r = col.hits.items[0];
    try testing.expectApproxEqAbs(0.4, r.fraction, 1e-4);
    try testing.expectApproxEqAbs(1, r.contact.contact_point_on2[1], 1e-4);
    try expectVec(.{ 0, -1, 0 }, math.normalize(r.contact.penetration_axis), 1e-4);
}

// ─── 网格 ───

const IndexedTriangle = shape_root.mesh.IndexedTriangle;

/// 起伏的地形（n×n 格，每格两个三角形，法线朝上，user_data 是原始序号）
fn terrain(comptime n: usize, seed: u64) struct { v: [(n + 1) * (n + 1)][3]f32, t: [n * n * 2]IndexedTriangle } {
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    var out: @TypeOf(terrain(n, seed)) = undefined;
    for (0..n + 1) |z| for (0..n + 1) |x| {
        out.v[z * (n + 1) + x] = .{ @floatFromInt(x), (rnd.float(f32) * 2 - 1) * 0.3, @floatFromInt(z) };
    };
    var k: usize = 0;
    for (0..n) |z| for (0..n) |x| {
        const a: u32 = @intCast(z * (n + 1) + x);
        const c = a + @as(u32, n) + 1;
        out.t[k] = .{ .idx = .{ a, c, c + 1 }, .user_data = @intCast(k) };
        out.t[k + 1] = .{ .idx = .{ a, c + 1, a + 1 }, .user_data = @intCast(k + 1) };
        k += 2;
    };
    return out;
}

fn depthLess(_: void, a: root.CollideShapeResult, b: root.CollideShapeResult) bool {
    return a.penetration_depth < b.penetration_depth;
}

test "网格：盒子 / 球对地形网格，和对每个三角形单独碰撞的结果一致" {
    const ter = terrain(10, 11);
    const mesh = try Shape.create(gpa, .{ .mesh = .{ .vertices = &ter.v, .triangles = &ter.t, .per_triangle_user_data = true } });
    defer mesh.release();
    const m = &mesh.kind.mesh;
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 1.3, 0.5, 0.8 } } });
    defer box.release();
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1.1 } });
    defer sphere.release();
    const m2 = Mat4.translation(.{ 0.5, -0.2, 0.3 });
    const settings: root.CollideShapeSettings = .{ .active_edge_mode = .collide_with_all, .collect_faces_mode = .collect_faces };
    for ([_]*const Shape{ box, sphere }) |s1| for ([_]Vec3{ .{ 4.3, 0.2, 5.1 }, .{ 0.1, 0.4, 0.2 }, .{ 9.5, -0.1, 3.3 } }) |p| {
        const m1 = Mat4.fromQuat(math.Quat.fromAxisAngle(math.normalize(Vec3{ 1, 2, 3 }), 0.4)).postTranslated(p);
        var got: CollideHits = .init(gpa);
        defer got.deinit();
        root.collideShapeVsShape(s1, mesh, one, one, m1, m2, .{}, .{}, settings, &got, no_filter);
        // 暴力：用逐个三角形的对象碰每一个
        var want: CollideHits = .init(gpa);
        defer want.deinit();
        for (0..m.triangleCount()) |i| {
            const tv = m.triangleVertices(i);
            const id = (query.SubShapeIdCreator{}).push(@intCast(i), m.triangle_bits).id;
            if (s1 == sphere) {
                var c = tri.CollideSphereVsTriangles(CollideHits).init(s1, one, one, m1, m2, .empty, settings, &want);
                c.collide(tv[0], tv[1], tv[2], 0b111, id);
            } else {
                var c = tri.CollideConvexVsTriangles(CollideHits).init(s1, one, one, m1, m2, .empty, settings, &want);
                c.collide(tv[0], tv[1], tv[2], 0b111, id);
            }
        }
        try testing.expect(want.hits.items.len > 0);
        try testing.expectEqual(want.hits.items.len, got.hits.items.len);
        std.mem.sort(root.CollideShapeResult, got.hits.items, {}, depthLess);
        std.mem.sort(root.CollideShapeResult, want.hits.items, {}, depthLess);
        for (got.hits.items, want.hits.items) |g, w| {
            try testing.expectApproxEqAbs(w.penetration_depth, g.penetration_depth, 1e-5);
            // 子形状编号 → 用户数据 → 原始三角形，和收集到的面对得上
            const orig = ter.t[m.triangleUserData(g.sub_shape_id2)];
            try expectVec(m2.mulPoint(ter.v[orig.idx[0]]), g.shape2_face.buf[0], 1e-5);
        }
    };
}

test "网格：扫掠的最近命中和逐个三角形暴力求的一致；网格作形状 1（反向）" {
    const ter = terrain(10, 13);
    const mesh = try Shape.create(gpa, .{ .mesh = .{ .vertices = &ter.v, .triangles = &ter.t } });
    defer mesh.release();
    const m = &mesh.kind.mesh;
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 0.4, 0.3, 0.5 } } });
    defer box.release();
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.35 } });
    defer sphere.release();
    var prng = std.Random.DefaultPrng.init(17);
    const rnd = prng.random();
    for (0..40) |_| for ([_]*const Shape{ box, sphere }) |s1| {
        const start: Vec3 = .{ 1 + rnd.float(f32) * 8, 2, 1 + rnd.float(f32) * 8 };
        const dir: Vec3 = .{ rnd.float(f32) * 2 - 1, -4, rnd.float(f32) * 2 - 1 };
        const cast: root.ShapeCast = .init(s1, one, Mat4.translation(start), dir);
        var got: query.ClosestHit(root.ShapeCastResult) = .{};
        root.castShapeVsShapeLocal(cast, .{}, mesh, one, no_filter, Mat4.identity, .{}, .{}, &got);
        var want: query.ClosestHit(root.ShapeCastResult) = .{};
        for (0..m.triangleCount()) |i| {
            const tv = m.triangleVertices(i);
            if (s1 == sphere) {
                var c = tri.CastSphereVsTriangles(@TypeOf(want)).init(cast, .{}, one, Mat4.identity, .{}, &want);
                c.castTriangle(tv[0], tv[1], tv[2], 0b111, .empty);
            } else {
                var c = tri.CastConvexVsTriangles(@TypeOf(want)).init(cast, .{}, one, Mat4.identity, .{}, &want);
                c.castTriangle(tv[0], tv[1], tv[2], 0b111, .empty);
            }
        }
        try testing.expectEqual(want.hit != null, got.hit != null);
        if (want.hit) |w| try testing.expectApproxEqAbs(w.fraction, got.hit.?.fraction, 1e-5);
    };
    // 网格作形状 1：结果和把网格作形状 2 的对调
    const m1 = Mat4.translation(.{ 5.2, 0.1, 4.7 });
    var fwd: CollideHits = .init(gpa);
    defer fwd.deinit();
    root.collideShapeVsShape(box, mesh, one, one, m1, Mat4.identity, .{}, .{}, .{}, &fwd, no_filter);
    var rev: CollideHits = .init(gpa);
    defer rev.deinit();
    root.collideShapeVsShape(mesh, box, one, one, Mat4.identity, m1, .{}, .{}, .{}, &rev, no_filter);
    try testing.expect(fwd.hits.items.len > 0);
    try testing.expectEqual(fwd.hits.items.len, rev.hits.items.len);
    for (fwd.hits.items, rev.hits.items) |a, b| {
        try testing.expectEqual(a.sub_shape_id2.value, b.sub_shape_id1.value);
        try expectVec(-a.penetration_axis, b.penetration_axis, 0);
    }
}
