//! 碰撞和扫掠的测试：移植自 JoltPhysics 56d45090 UnitTests/Physics/CollideShapeTests.cpp、CastShapeTests.cpp（MIT）。
//! 上游用物理系统和窄相查询做的，这里直接调分派函数；RotatedTranslated / Scaled 形状还没移植的，把变换和缩放直接写进参数。
const std = @import("std");
const math = @import("math");
const root = @import("root.zig");
const shape_root = @import("../shape/root.zig");
const Shape = shape_root.Shape;
const query = shape_root.query;
const no_filter = shape_root.no_filter;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Quat = math.Quat;
const testing = std.testing;
const gpa = testing.allocator;

const one: Vec3 = @splat(1);

fn rotation(axis: Vec3, angle: f32) Mat4 {
    return Mat4.fromQuat(Quat.fromAxisAngle(axis, angle));
}

fn expectVec(expected: Vec3, actual: Vec3, tol: f32) !void {
    if (!math.approxEq(expected, actual, tol)) {
        std.debug.print("expected {any}, got {any}\n", .{ expected, actual });
        return error.TestExpectedApproxEq;
    }
}

/// 上游 sCompareCollideShapeResultSphere：两个球的接触点、穿透轴、深度
fn expectSphereContact(p1: Vec3, r1: f32, p2: Vec3, r2: f32, r: root.CollideShapeResult) !void {
    const dir = math.normalize(p2 - p1);
    try expectVec(p1 + math.scale(dir, r1), r.contact_point_on1, 1e-4);
    try expectVec(p2 - math.scale(dir, r2), r.contact_point_on2, 1e-4);
    try expectVec(dir, math.normalize(r.penetration_axis), 1e-4);
    try testing.expectApproxEqAbs(r1 + r2 - math.length(p2 - p1), r.penetration_depth, 1e-4);
}

test "碰撞：球对球（旋转过的形状也一样）" {
    const s1 = try Shape.create(gpa, .{ .sphere = .{ .radius = 2 } });
    defer s1.release();
    const s2 = try Shape.create(gpa, .{ .sphere = .{ .radius = 1.5 } });
    defer s2.release();
    const settings: root.CollideShapeSettings = .{ .active_edge_mode = .collide_with_all, .back_face_mode = .collide_with_back_faces };
    const cases = [_]struct { p1: Vec3, p2: Vec3, r1: Mat4, r2: Mat4 }{
        .{ .p1 = .{ 10, 11, 12 }, .p2 = .{ 13, 11, 12 }, .r1 = rotation(.{ 1, 0, 0 }, 0.1 * std.math.pi), .r2 = Mat4.identity },
        .{ .p1 = .{ 10, 21, 12 }, .p2 = .{ 13, 22, 12 }, .r1 = rotation(.{ 0, 0, 1 }, 0.3 * std.math.pi), .r2 = rotation(.{ 0, 1, 0 }, 0.2 * std.math.pi) },
    };
    for (cases) |c| {
        var col: query.AllHits(root.CollideShapeResult) = .init(gpa);
        defer col.deinit();
        col.body = .init(7, 0);
        root.collideShapeVsShape(s1, s2, one, one, c.r1.postTranslated(c.p1), c.r2.postTranslated(c.p2), .{}, .{}, settings, &col, no_filter);
        try testing.expectEqual(1, col.hits.items.len);
        try testing.expectEqual(7, col.hits.items[0].body2.index);
        try expectSphereContact(c.p1, 2, c.p2, 1.5, col.hits.items[0]);
    }
    // 离开后不碰
    var col: query.AllHits(root.CollideShapeResult) = .init(gpa);
    defer col.deinit();
    root.collideShapeVsShape(s1, s2, one, one, Mat4.translation(.{ 10, 11, 12 }), Mat4.translation(.{ 13, 22, 12 }), .{}, .{}, settings, &col, no_filter);
    try testing.expectEqual(0, col.hits.items.len);
}

test "碰撞：（缩放过的）球对缩放过的盒子" {
    // 盒子沿 x 放大 10 倍再绕 z 转 90°，x 轴朝上：顶面在 y = 11
    const inner_box = try Shape.create(gpa, .{ .box = .{ .half_extent = one } });
    defer inner_box.release();
    const box = try Shape.create(gpa, .{ .scaled = .{ .inner = inner_box, .scale = .{ 10, 1, 1 } } });
    defer box.release();
    const box_m = rotation(.{ 0, 0, 1 }, 0.5 * std.math.pi).postTranslated(.{ 0, 1, 0 });
    const settings: root.CollideShapeSettings = .{ .active_edge_mode = .collide_with_all, .back_face_mode = .collide_with_back_faces };
    // 普通的球；各层都缩放的球（0.1 的球包一层 ×5，查询再 ×2）
    const small = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.1 } });
    defer small.release();
    const spheres = [_]struct { s: shape_root.Settings, scale: f32 }{
        .{ .s = .{ .sphere = .{ .radius = 1 } }, .scale = 1 },
        .{ .s = .{ .scaled = .{ .inner = small, .scale = @splat(5) } }, .scale = 2 },
    };
    for (spheres) |sp| {
        const s = try Shape.create(gpa, sp.s);
        defer s.release();
        var col: query.AllHits(root.CollideShapeResult) = .init(gpa);
        defer col.deinit();
        root.collideShapeVsShape(s, box, @splat(sp.scale), one, Mat4.translation(.{ 0, 11, 0 }), box_m, .{}, .{}, settings, &col, no_filter);
        try testing.expectEqual(1, col.hits.items.len);
        const r = col.hits.items[0];
        try expectVec(.{ 0, 10, 0 }, r.contact_point_on1, 1e-4);
        try expectVec(.{ 0, 11, 0 }, r.contact_point_on2, 1e-4);
        try expectVec(.{ 0, -1, 0 }, math.normalize(r.penetration_axis), 1e-4);
        try testing.expectApproxEqAbs(1, r.penetration_depth, 1e-5);
    }
}

test "碰撞：很长的胶囊对嵌进去的盒子，按穿透深度挪开后刚好分开" {
    const box_min: Vec3 = .{ -1, -2, 0.5 };
    const box_max: Vec3 = .{ 2, -0.5, 3 };
    const inner_box = try Shape.create(gpa, .{ .box = .{ .half_extent = math.scale(box_max - box_min, 0.5) } });
    defer inner_box.release();
    const box = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = inner_box, .position = math.scale(box_min + box_max, 0.5) } });
    defer box.release();
    const box_transform: Mat4 = .{ .cols = .{
        .{ 0.516170502, -0.803887904, -0.295520246, 0 },
        .{ 0.815010250, 0.354940295, 0.458012700, 0 },
        .{ -0.263298869, -0.477264702, 0.838386655, 0 },
        .{ -10.2214508, -18.6808319, 40.7468987, 1 },
    } };
    // 和上游一样，变换直接当旋转平移形状的质心变换用
    const box_com = box_transform;
    const inner_capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = 75, .radius = 1.5 } });
    defer inner_capsule.release();
    const q = Quat.fromArray(.{ 0.499999970, -0.499999970, -0.499999970, 0.499999970 });
    const capsule = try Shape.create(gpa, .{ .rotated_translated = .{ .inner = inner_capsule, .position = .{ 0, 0, 75 }, .rotation = q } });
    defer capsule.release();
    const capsule_com = Mat4.translation(.{ -9.68538570, -18.0328083, 41.3212280 });
    const settings: root.CollideShapeSettings = .{ .active_edge_mode = .collide_with_all, .back_face_mode = .collide_with_back_faces };

    var col: query.AllHits(root.CollideShapeResult) = .init(gpa);
    defer col.deinit();
    root.collideShapeVsShape(capsule, box, one, one, capsule_com, box_com, .{}, .{}, settings, &col, no_filter);
    try testing.expectEqual(1, col.hits.items.len);
    const r = col.hits.items[0];
    const move = math.scale(math.normalize(r.penetration_axis), r.penetration_depth);
    col.hits.clearRetainingCapacity();
    root.collideShapeVsShape(capsule, box, one, one, capsule_com, box_com.postTranslated(math.scale(move, 1.01)), .{}, .{}, settings, &col, no_filter);
    try testing.expectEqual(0, col.hits.items.len);
    root.collideShapeVsShape(capsule, box, one, one, capsule_com, box_com.postTranslated(math.scale(move, 0.99)), .{}, .{}, settings, &col, no_filter);
    try testing.expectEqual(1, col.hits.items.len);
}

test "碰撞：没有凸半径的盒子对凸包，转一整圈法线都对" {
    const separation = 0.001;
    const box_gap = 0.5 * separation;
    const hull_height = 0.25;
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 0.25, 0.75, 0.375 }, .convex_radius = 0 } });
    defer box.release();
    const pts = [_]Vec3{
        .{ -2.5, -hull_height, -1.5 }, .{ -2.5, hull_height, -1.5 }, .{ 2.5, -hull_height, -1.5 }, .{ -2.5, -hull_height, 1.5 },
        .{ -2.5, hull_height, 1.5 },   .{ 2.5, hull_height, -1.5 },  .{ 2.5, -hull_height, 1.5 },  .{ 2.5, hull_height, 1.5 },
    };
    const hull = try Shape.create(gpa, .{ .convex_hull = .{ .points = &pts, .max_convex_radius = 0 } });
    defer hull.release();
    var angle: f32 = 0;
    for (0..481) |_| {
        angle += std.math.degreesToRadians(45.0) / 60.0;
        const hull_m = rotation(.{ 0, 1, 0 }, angle);
        const box_local = Mat4.translation(.{ 0.1, 1 + box_gap, -0.5 }).mul(rotation(.{ 0, 1, 0 }, std.math.degreesToRadians(-45.0)));
        const box_m = hull_m.mul(box_local);
        var col: query.ClosestHit(root.CollideShapeResult) = .{};
        root.collideShapeVsShape(box, hull, one, one, box_m, hull_m, .{}, .{}, .{ .max_separation_distance = separation }, &col, no_filter);
        const hit = col.hit.?;
        try testing.expectApproxEqAbs(hull_height + box_gap, hit.contact_point_on1[1], 1e-3);
        try testing.expectApproxEqAbs(hull_height, hit.contact_point_on2[1], 1e-5);
        try expectVec(.{ 0, -1, 0 }, math.normalizeOr(hit.penetration_axis, @splat(0)), 1e-3);
    }
    try testing.expect(angle >= 2 * std.math.pi);
}

test "碰撞：很大的最大分离距离" {
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(10) } });
    defer box.release();
    const distances = [_]f32{ 0, 0.5, 1, 5, 10, 50, 100, 500, 1000, 5000, 10000 };
    for (distances) |x| for (distances) |max_sep| {
        var col: query.ClosestHit(root.CollideShapeResult) = .{};
        root.collideShapeVsShape(box, sphere, one, one, Mat4.identity, Mat4.translation(.{ x, 0, 0 }), .{}, .{}, .{ .max_separation_distance = max_sep }, &col, no_filter);
        const expected = 10 - (x - 1);
        if (col.hit) |h| {
            try testing.expectApproxEqAbs(expected, h.penetration_depth, 1e-3);
        } else {
            try testing.expect(expected < -max_sep);
        }
    };
}

test "碰撞：收集面、反过来的结果" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = one, .convex_radius = 0 } });
    defer box.release();
    var col: query.AllHits(root.CollideShapeResult) = .init(gpa);
    defer col.deinit();
    // 两个盒子上下叠着，压进 0.1
    root.collideShapeVsShape(box, box, one, one, Mat4.identity, Mat4.translation(.{ 0.3, 1.9, 0.2 }), .{}, .{}, .{ .collect_faces_mode = .collect_faces }, &col, no_filter);
    try testing.expectEqual(1, col.hits.items.len);
    const r = col.hits.items[0];
    try testing.expectApproxEqAbs(0.1, r.penetration_depth, 1e-4);
    try testing.expectEqual(4, r.shape1_face.len);
    try testing.expectEqual(4, r.shape2_face.len);
    for (r.shape1_face.items()) |v| try testing.expectApproxEqAbs(1, v[1], 1e-5);
    for (r.shape2_face.items()) |v| try testing.expectApproxEqAbs(0.9, v[1], 1e-5);
    // 流形：上下两个面互相裁剪得到 4 个点
    var on1: root.manifold.ContactPoints = .{};
    var on2: root.manifold.ContactPoints = .{};
    root.manifold.betweenTwoFaces(r.contact_point_on1, r.contact_point_on2, r.penetration_axis, 0.2, &r.shape1_face, &r.shape2_face, &on1, &on2);
    try testing.expectEqual(4, on1.len);
    const rev = r.reversed();
    try expectVec(r.contact_point_on1, rev.contact_point_on2, 0);
    try expectVec(-r.penetration_axis, rev.penetration_axis, 0);
    try testing.expectEqual(r.shape1_face.len, rev.shape2_face.len);
}

// ─── 扫掠 ───

test "扫掠：圆柱对胶囊（缩小凸半径），一开始就贴着" {
    const capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = 2.03114343, .radius = 7.19732189 } });
    defer capsule.release();
    const cylinder = try Shape.create(gpa, .{ .cylinder = .{ .half_height = 0.3, .radius = 0.4975 } });
    defer cylinder.release();
    const cast: root.ShapeCast = .init(cylinder, one, Mat4.translation(.{ -0.951660156, -2.09155273, -7.63574218 }), .{ 0.00244140625, -0.0068359375, 0.0029296875 });
    var col: query.AllHits(root.ShapeCastResult) = .init(gpa);
    defer col.deinit();
    root.castShapeVsShapeWorld(cast, .{ .use_shrunken_shape_and_convex_radius = true }, capsule, one, no_filter, Mat4.identity, .{}, .{}, &col);
    try testing.expectEqual(1, col.hits.items.len);
    try testing.expectEqual(0, col.hits.items[0].fraction);
    try testing.expect(col.hits.items[0].contact.penetration_depth < 1e-4);
}

test "扫掠：按穿透深度排序（一排 10 个盒子）" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 0.1, 2, 2 } } });
    defer box.release();
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    var settings: root.ShapeCastSettings = .{ .return_deepest_point = true, .collision_tolerance = 1e-5, .penetration_tolerance = 1e-5 };
    settings.setBackFaceMode(.collide_with_back_faces);
    const Run = struct {
        fn all(b: *const Shape, cast: root.ShapeCast, s: root.ShapeCastSettings, col: anytype) void {
            for (0..10) |i| {
                col.body = .init(@intCast(i), 0);
                root.castShapeVsShapeWorld(cast, s, b, one, no_filter, Mat4.translation(.{ 0.1 + 0.2 * @as(f32, @floatFromInt(i)), 0, 0 }), .{}, .{}, col);
            }
        }
    };
    {
        // 从 -5 扫到 5：先碰第一个
        var col: query.ClosestHit(root.ShapeCastResult) = .{};
        Run.all(box, .init(sphere, one, Mat4.translation(.{ -5, 0, 0 }), .{ 10, 0, 0 }), settings, &col);
        const h = col.hit.?;
        try testing.expectEqual(0, h.contact.body2.index);
        try testing.expectApproxEqAbs(0.4, h.fraction, 1e-5);
        try testing.expect(math.dot(math.normalize(h.contact.penetration_axis), .{ 1, 0, 0 }) > @cos(std.math.degreesToRadians(1.0)));
        try testing.expectApproxEqAbs(0, h.contact.penetration_depth, 1e-5);
        try expectVec(@splat(0), h.contact.contact_point_on1, 2e-3);
        try expectVec(@splat(0), h.contact.contact_point_on2, 2e-3);
        try testing.expect(!h.is_back_face_hit);
    }
    {
        // 从 5 扫到 -5：先碰最后一个
        var col: query.ClosestHit(root.ShapeCastResult) = .{};
        Run.all(box, .init(sphere, one, Mat4.translation(.{ 5, 0, 0 }), .{ -10, 0, 0 }), settings, &col);
        const h = col.hit.?;
        try testing.expectEqual(9, h.contact.body2.index);
        try testing.expectApproxEqAbs(0.2, h.fraction, 1e-4);
        try testing.expect(math.dot(math.normalize(h.contact.penetration_axis), .{ -1, 0, 0 }) > @cos(std.math.degreesToRadians(1.0)));
        try expectVec(.{ 2, 0, 0 }, h.contact.contact_point_on1, 4e-4);
        try expectVec(.{ 2, 0, 0 }, h.contact.contact_point_on2, 4e-4);
    }
    {
        // 从 1.05 出发：和所有盒子都相交，最深的是第 6 个（下标 5）
        var col: query.AllHits(root.ShapeCastResult) = .init(gpa);
        defer col.deinit();
        Run.all(box, .init(sphere, one, Mat4.translation(.{ 1.05, 0, 0 }), .{ 10, 0, 0 }), settings, &col);
        col.sort();
        try testing.expectEqual(10, col.hits.items.len);
        const r = col.hits.items[0];
        try testing.expectEqual(5, r.contact.body2.index);
        try testing.expectEqual(0, r.fraction);
        try testing.expect(math.dot(math.normalize(r.contact.penetration_axis), .{ 1, 0, 0 }) > @cos(std.math.degreesToRadians(1.0)));
        try testing.expectApproxEqAbs(1.05, r.contact.penetration_depth, 1e-5);
        try expectVec(.{ 2.05, 0, 0 }, r.contact.contact_point_on1, 2e-5);
        try expectVec(.{ 1, 0, 0 }, r.contact.contact_point_on2, 2e-5);
    }
}

test "扫掠：二维的盒子贴着盒子表面往里扫" {
    const hull_pts = [_]Vec3{ .{ -5, -5, 1 }, .{ 5, -5, 1 }, .{ 5, 5, 1 }, .{ -5, 5, 1 }, .{ -5, -5, -1 }, .{ 5, -5, -1 }, .{ 5, 5, -1 }, .{ -5, 5, -1 } };
    const box = try Shape.create(gpa, .{ .convex_hull = .{ .points = &hull_pts, .max_convex_radius = 0 } });
    defer box.release();
    const flat_pts = [_]Vec3{ .{ -1, -1, 0 }, .{ 1, -1, 0 }, .{ 1, 1, 0 }, .{ -1, 1, 0 } };
    const flat = try Shape.create(gpa, .{ .convex_hull = .{ .points = &flat_pts, .max_convex_radius = 0 } });
    defer flat.release();
    var col: query.ClosestHit(root.ShapeCastResult) = .{};
    root.castShapeVsShapeLocal(.init(flat, one, Mat4.translation(.{ 0, 0, 1 }), .{ 0, 0, -10 }), .{ .return_deepest_point = true }, box, one, no_filter, Mat4.identity, .{}, .{}, &col);
    const h = col.hit.?;
    try testing.expectEqual(0, h.fraction);
    try expectVec(.{ 0, 0, -1 }, math.normalize(h.contact.penetration_axis), 1e-5);
    try testing.expectApproxEqAbs(0, h.contact.penetration_depth, 1e-5);
    try expectVec(.{ 0, 0, 1 }, h.contact.contact_point_on1, 1e-4);
    try expectVec(.{ 0, 0, 1 }, h.contact.contact_point_on2, 1e-4);
}

test "扫掠：额外的凸半径" {
    var settings: root.ShapeCastSettings = .{ .extra_convex_radius = 0.5, .return_deepest_point = true };
    settings.setBackFaceMode(.collide_with_back_faces);
    // 有效半径 2 的球（0.1 的球包一层 ×5，扫的时候再 ×4），从 y = 14 往下扫 0.8；
    // 目标顶面在 y = 11，加上 0.5 的额外半径扫 0.5 就碰到
    const small = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.1 } });
    defer small.release();
    const sphere = try Shape.create(gpa, .{ .scaled = .{ .inner = small, .scale = @splat(5) } });
    defer sphere.release();
    const cast: root.ShapeCast = .init(sphere, @splat(4), Mat4.translation(.{ 0, 14, 0 }), .{ 0, -0.8, 0 });
    const inner_box = try Shape.create(gpa, .{ .box = .{ .half_extent = one } });
    defer inner_box.release();
    const box = try Shape.create(gpa, .{ .scaled = .{ .inner = inner_box, .scale = .{ 10, 1, 1 } } });
    defer box.release();
    const tri = try Shape.create(gpa, .{ .triangle = .{ .v = .{ .{ 50, 10, 0 }, .{ -50, 10, 0 }, .{ 0, 10, 50 } } } });
    defer tri.release();
    const targets = [_]struct { s: *Shape, m: Mat4 }{
        .{ .s = box, .m = rotation(.{ 0, 0, 1 }, 0.5 * std.math.pi).postTranslated(.{ 0, 1, 0 }) },
        .{ .s = tri, .m = Mat4.translation(.{ 0, 1, 0 }) },
    };
    for (targets) |t| {
        var col: query.AllHits(root.ShapeCastResult) = .init(gpa);
        defer col.deinit();
        root.castShapeVsShapeWorld(cast, settings, t.s, one, no_filter, t.m, .{}, .{}, &col);
        try testing.expectEqual(1, col.hits.items.len);
        const r = col.hits.items[0];
        try testing.expectApproxEqAbs(0.5 / 0.8, r.fraction, 1e-5);
        try expectVec(.{ 0, -1, 0 }, math.normalize(r.contact.penetration_axis), 1e-5);
        try testing.expectEqual(0, r.contact.penetration_depth);
        try expectVec(.{ 0, 11, 0 }, r.contact.contact_point_on1, 1e-5);
        try expectVec(.{ 0, 11, 0 }, r.contact.contact_point_on2, 1e-5);
        try testing.expect(!r.is_back_face_hit);
    }
}

test "扫掠：（缩放过的）球对缩放过的盒子，一开始就重叠" {
    var settings: root.ShapeCastSettings = .{ .return_deepest_point = true };
    settings.setBackFaceMode(.collide_with_back_faces);
    const inner_box = try Shape.create(gpa, .{ .box = .{ .half_extent = one } });
    defer inner_box.release();
    const box = try Shape.create(gpa, .{ .scaled = .{ .inner = inner_box, .scale = .{ 10, 1, 1 } } });
    defer box.release();
    const box_m = rotation(.{ 0, 0, 1 }, 0.5 * std.math.pi).postTranslated(.{ 0, 1, 0 });
    const small = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.1 } });
    defer small.release();
    const spheres = [_]struct { s: shape_root.Settings, scale: f32 }{
        .{ .s = .{ .sphere = .{ .radius = 1 } }, .scale = 1 },
        .{ .s = .{ .scaled = .{ .inner = small, .scale = @splat(5) } }, .scale = 2 },
    };
    for (spheres) |sp| {
        const s = try Shape.create(gpa, sp.s);
        defer s.release();
        var col: query.AllHits(root.ShapeCastResult) = .init(gpa);
        defer col.deinit();
        root.castShapeVsShapeWorld(.init(s, @splat(sp.scale), Mat4.translation(.{ 0, 11, 0 }), .{ 0, 1, 0 }), settings, box, one, no_filter, box_m, .{}, .{}, &col);
        try testing.expectEqual(1, col.hits.items.len);
        const r = col.hits.items[0];
        try testing.expectApproxEqAbs(0, r.fraction, 1e-6);
        try expectVec(.{ 0, -1, 0 }, math.normalize(r.contact.penetration_axis), 1e-3);
        try testing.expectApproxEqAbs(1, r.contact.penetration_depth, 1e-5);
        try expectVec(.{ 0, 10, 0 }, r.contact.contact_point_on1, 1e-3);
        try expectVec(.{ 0, 11, 0 }, r.contact.contact_point_on2, 1e-3);
        try testing.expect(!r.is_back_face_hit);
    }
}

test "扫掠：一开始就相交、偏离中心的两个盒子" {
    const big = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 1.5, 0.5, 1.5 } } });
    defer big.release();
    const small = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(0.5) } });
    defer small.release();
    var col: query.ClosestHit(root.ShapeCastResult) = .{};
    root.castShapeVsShapeWorld(.init(small, one, Mat4.translation(.{ 0.01, 0.95, 0 }), .{ 0, -0.5, 0 }), .{}, big, one, no_filter, Mat4.identity, .{}, .{}, &col);
    const h = col.hit.?;
    try testing.expectEqual(0, h.fraction);
    try testing.expect(!h.is_back_face_hit);
}

test "扫掠：扫不到时不报，结果反过来" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = one } });
    defer box.release();
    var col: query.AllHits(root.ShapeCastResult) = .init(gpa);
    defer col.deinit();
    // 扫掠长度不够
    root.castShapeVsShapeWorld(.init(box, one, Mat4.translation(.{ -5, 0, 0 }), .{ 2, 0, 0 }), .{}, box, one, no_filter, Mat4.identity, .{}, .{}, &col);
    try testing.expectEqual(0, col.hits.items.len);
    root.castShapeVsShapeWorld(.init(box, one, Mat4.translation(.{ -5, 0, 0 }), .{ 4, 0, 0 }), .{}, box, one, no_filter, Mat4.identity, .{}, .{}, &col);
    try testing.expectEqual(1, col.hits.items.len);
    const r = col.hits.items[0];
    try testing.expectApproxEqAbs(0.75, r.fraction, 1e-4);
    const rev = r.reversed(.{ 4, 0, 0 });
    try expectVec(r.contact.contact_point_on2 - Vec3{ 3, 0, 0 }, rev.contact.contact_point_on1, 1e-5);
}

/// 装饰形状和"内层形状 + 换算后的缩放、变换"等价的写法
const Plain = struct { s: *Shape, scale: Vec3, local: Mat4 };

fn closestCollide(s1: *const Shape, s2: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4) ?root.CollideShapeResult {
    var col: query.ClosestHit(root.CollideShapeResult) = .{};
    root.collideShapeVsShape(s1, s2, scale1, scale2, m1, m2, .{}, .{}, .{ .active_edge_mode = .collide_with_all }, &col, no_filter);
    return col.hit;
}

fn closestCast(cast: root.ShapeCast, s2: *const Shape, scale2: Vec3, m2: Mat4) ?root.ShapeCastResult {
    var col: query.ClosestHit(root.ShapeCastResult) = .{};
    root.castShapeVsShapeWorld(cast, .{}, s2, scale2, no_filter, m2, .{}, .{}, &col);
    return col.hit;
}

fn expectSameContact(a: ?root.CollideShapeResult, b: ?root.CollideShapeResult) !void {
    try testing.expectEqual(a == null, b == null);
    const x = a orelse return;
    const y = b.?;
    try expectVec(x.contact_point_on1, y.contact_point_on1, 1e-4);
    try expectVec(x.contact_point_on2, y.contact_point_on2, 1e-4);
    try testing.expectApproxEqAbs(x.penetration_depth, y.penetration_depth, 1e-4);
}

test "碰撞 / 扫掠：装饰形状和直接给内层形状换算后的变换结果一样（两侧、反向）" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 0.5, 0.8, 1.1 } } });
    defer box.release();
    const q = Quat.fromAxisAngle(math.normalize(Vec3{ 1, 2, 3 }), 0.7);
    const decorated = [_]struct { s: shape_root.Settings, plain: Plain }{
        .{ .s = .{ .scaled = .{ .inner = box, .scale = .{ 2, 0.5, 1.5 } } }, .plain = .{ .s = box, .scale = .{ 2, 0.5, 1.5 }, .local = Mat4.identity } },
        .{ .s = .{ .rotated_translated = .{ .inner = box, .position = .{ 0.3, -0.2, 0.1 }, .rotation = q } }, .plain = .{ .s = box, .scale = one, .local = Mat4.fromQuat(q) } },
        .{ .s = .{ .offset_center_of_mass = .{ .inner = box, .offset = .{ 0.4, 0.1, -0.3 } } }, .plain = .{ .s = box, .scale = one, .local = Mat4.translation(.{ -0.4, -0.1, 0.3 }) } },
    };
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.6 } });
    defer sphere.release();
    const tri = try Shape.create(gpa, .{ .triangle = .{ .v = .{ .{ -2, 0, -2 }, .{ 0, 0, 2 }, .{ 2, 0, -2 } } } });
    defer tri.release();
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();
    for (decorated) |d| {
        const ds = try Shape.create(gpa, d.s);
        defer ds.release();
        const p = d.plain;
        var hits: usize = 0;
        for (0..200) |_| {
            const pos = Vec3{ rnd.float(f32) * 4 - 2, rnd.float(f32) * 4 - 2, rnd.float(f32) * 4 - 2 };
            const m = Mat4.fromTrs(pos, Quat.fromAxisAngle(math.normalize(pos + Vec3{ 0.1, 0.2, 0.3 }), rnd.float(f32) * 6), @splat(1));
            const m_plain = m.mul(p.local);
            // 装饰形状在第 2 个、第 1 个；三角形对装饰形状走"反向"再拆包
            const r2 = closestCollide(sphere, ds, one, one, Mat4.identity, m);
            try expectSameContact(closestCollide(sphere, p.s, one, p.scale, Mat4.identity, m_plain), r2);
            if (r2 != null) hits += 1;
            try expectSameContact(closestCollide(p.s, sphere, p.scale, one, m_plain, Mat4.identity), closestCollide(ds, sphere, one, one, m, Mat4.identity));
            try expectSameContact(closestCollide(tri, p.s, one, p.scale, Mat4.identity, m_plain), closestCollide(tri, ds, one, one, Mat4.identity, m));
            // 扫掠：装饰形状当被扫的、当扫的
            const dir = math.scale(-pos, 1.5);
            const c_plain = closestCast(.init(sphere, one, Mat4.translation(pos), dir), p.s, p.scale, m_plain.postTranslated(-pos));
            const c_dec = closestCast(.init(sphere, one, Mat4.translation(pos), dir), ds, one, m.postTranslated(-pos));
            try testing.expectEqual(c_plain == null, c_dec == null);
            if (c_plain) |c| try testing.expectApproxEqAbs(c.fraction, c_dec.?.fraction, 1e-4);
            const k_plain = closestCast(.init(p.s, p.scale, m_plain, dir), sphere, one, Mat4.identity);
            const k_dec = closestCast(.init(ds, one, m, dir), sphere, one, Mat4.identity);
            try testing.expectEqual(k_plain == null, k_dec == null);
            if (k_plain) |c| {
                try testing.expectApproxEqAbs(c.fraction, k_dec.?.fraction, 1e-4);
                try expectSameContact(c.contact, k_dec.?.contact);
            }
        }
        try testing.expect(hits > 20);
    }
}

test "碰撞 / 扫掠：复合形状和逐个子形状直接给变换的结果一样（静态、可变，两侧、反向）" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 0.5, 0.8, 1.1 } } });
    defer box.release();
    const capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = 0.6, .radius = 0.3 } });
    defer capsule.release();
    const tri = try Shape.create(gpa, .{ .triangle = .{ .v = .{ .{ -1, 0, -1 }, .{ 0, 0, 1 }, .{ 1, 0, -1 } } } });
    defer tri.release();
    const Sub = struct { s: *Shape, p: Vec3, r: Quat };
    const subs = [_]Sub{
        .{ .s = box, .p = .{ -1, 0.2, 0 }, .r = Quat.fromAxisAngle(math.normalize(Vec3{ 1, 2, 3 }), 0.7) },
        .{ .s = capsule, .p = .{ 1.2, -0.3, 0.4 }, .r = Quat.fromAxisAngle(.{ 0, 0, 1 }, 1.1) },
        .{ .s = tri, .p = .{ 0, -1, 0.5 }, .r = .identity },
    };
    var settings: [subs.len]shape_root.compound.SubShapeSettings = undefined;
    for (subs, &settings) |d, *s| s.* = .{ .shape = d.s, .position = d.p, .rotation = d.r };
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.4 } });
    defer sphere.release();
    const scale: f32 = 1.5;
    var prng = std.Random.DefaultPrng.init(11);
    const rnd = prng.random();
    for ([_]bool{ false, true }) |mutable| {
        const c = try Shape.create(gpa, if (mutable) .{ .mutable_compound = .{ .sub_shapes = &settings } } else .{ .static_compound = .{ .sub_shapes = &settings } });
        defer c.release();
        const com = c.centerOfMass();
        var hits: usize = 0;
        var cast_hits: usize = 0;
        for (0..200) |_| {
            const pos = Vec3{ rnd.float(f32) * 5 - 2.5, rnd.float(f32) * 5 - 2.5, rnd.float(f32) * 5 - 2.5 };
            const m = Mat4.fromTrs(pos, Quat.fromAxisAngle(math.normalize(pos + Vec3{ 0.3, 0.2, 0.1 }), rnd.float(f32) * 6), @splat(1));
            // 每个子形状单独：质心坐标系 = m · 平移(缩放 · (位置 + 旋转 · 子形状质心 - 复合形状质心)) · 旋转
            var expected: [subs.len]?root.CollideShapeResult = undefined;
            var expected_rev: [subs.len]?root.CollideShapeResult = undefined;
            var sub_m: [subs.len]Mat4 = undefined;
            for (subs, 0..) |d, i| {
                sub_m[i] = m.mul(Mat4.fromTrs(math.scale(d.p + d.r.rotate(d.s.centerOfMass()) - com, scale), d.r, @splat(1)));
                expected[i] = closestCollide(sphere, d.s, one, @splat(scale), Mat4.identity, sub_m[i]);
                expected_rev[i] = closestCollide(d.s, sphere, @splat(scale), one, sub_m[i], Mat4.identity);
            }
            // 复合形状在第 2 个、第 1 个：命中按子形状编号对回去
            inline for (.{ false, true }) |first| {
                var all: query.AllHits(root.CollideShapeResult) = .init(gpa);
                defer all.deinit();
                if (first) {
                    root.collideShapeVsShape(c, sphere, @splat(scale), one, m, Mat4.identity, .{}, .{}, .{ .active_edge_mode = .collide_with_all }, &all, no_filter);
                } else {
                    root.collideShapeVsShape(sphere, c, one, @splat(scale), Mat4.identity, m, .{}, .{}, .{ .active_edge_mode = .collide_with_all }, &all, no_filter);
                }
                const exp = if (first) expected_rev else expected;
                var n: usize = 0;
                for (exp) |e| n += @intFromBool(e != null);
                try testing.expectEqual(n, all.hits.items.len);
                for (all.hits.items) |h| {
                    const id = if (first) h.sub_shape_id1 else h.sub_shape_id2;
                    try expectSameContact(exp[id.pop(2).value], h);
                }
                if (!first) hits += n;
            }
            // 扫掠：球从原点扫过复合形状的质心；复合形状从 m 扫过原点的球。取最近的
            const dir = math.scale(pos, 1.5);
            var best: ?f32 = null;
            var best_k: ?f32 = null;
            for (subs, 0..) |d, i| {
                if (closestCast(.init(sphere, one, Mat4.identity, dir), d.s, @splat(scale), sub_m[i])) |r| best = @min(best orelse r.fraction, r.fraction);
                if (closestCast(.init(d.s, @splat(scale), sub_m[i], -dir), sphere, one, Mat4.identity)) |r| best_k = @min(best_k orelse r.fraction, r.fraction);
            }
            const got = closestCast(.init(sphere, one, Mat4.identity, dir), c, @splat(scale), m);
            try testing.expectEqual(best == null, got == null);
            if (best) |b| try testing.expectApproxEqAbs(b, got.?.fraction, 1e-4);
            const got_k = closestCast(.init(c, @splat(scale), m, -dir), sphere, one, Mat4.identity);
            try testing.expectEqual(best_k == null, got_k == null);
            if (best_k) |b| try testing.expectApproxEqAbs(b, got_k.?.fraction, 1e-4);
            if (got != null and got_k != null) cast_hits += 1;
        }
        try testing.expect(hits > 20);
        try testing.expect(cast_hits > 100);
    }
}
