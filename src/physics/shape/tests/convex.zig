//! 形状的测试：移植自 JoltPhysics 56d45090 UnitTests/Physics/ShapeTests.cpp（不依赖物理系统的部分，MIT），
//! 加上自己的：每种凸形状的专用射线 / 点测试和 GJK 通用实现随机对比。
const std = @import("std");
const math = @import("math");
const geometry = @import("../../geometry/root.zig");
const root = @import("../root.zig");
const Shape = root.Shape;
const query = root.query;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const testing = std.testing;
const gpa = testing.allocator;

fn boxPoints(min: Vec3, max: Vec3) [8]Vec3 {
    var out: [8]Vec3 = undefined;
    for (0..8) |i| out[i] = .{ if (i & 4 != 0) max[0] else min[0], if (i & 2 != 0) max[1] else min[1], if (i & 1 != 0) max[2] else min[2] };
    return out;
}

/// 单位球面上均匀的 1026 个点：八面体细分 3 级。移植自 JoltPhysics 56d45090 Jolt/Math/Vec3.cpp 的 Vec3::sUnitSphere（MIT）。
const UnitSphere = struct {
    v: [1026]Vec3 = undefined,
    n: usize = 0,

    fn add(s: *UnitSphere, p: Vec3) void {
        for (s.v[0..s.n]) |q| if (math.isClose(q, p, 1.0e-6)) return;
        s.v[s.n] = p;
        s.n += 1;
    }

    fn subdivide(s: *UnitSphere, d1: Vec3, d2: Vec3, d3: Vec3, level: u32) void {
        const c1 = math.normalize(d1 + d2);
        const c2 = math.normalize(d2 + d3);
        const c3 = math.normalize(d3 + d1);
        s.add(c1);
        s.add(c2);
        s.add(c3);
        if (level > 0) {
            s.subdivide(d1, c1, c3, level - 1);
            s.subdivide(c1, c2, c3, level - 1);
            s.subdivide(c1, d2, c2, level - 1);
            s.subdivide(c3, c2, d3, level - 1);
        }
    }

    fn init() UnitSphere {
        var s: UnitSphere = .{};
        const x: Vec3 = .{ 1, 0, 0 };
        const y: Vec3 = .{ 0, 1, 0 };
        const z: Vec3 = .{ 0, 0, 1 };
        for ([_]Vec3{ x, -x, y, -y, z, -z }) |a| s.add(a);
        for ([_]Vec3{ z, -z }) |zz| for ([_]Vec3{ y, -y }) |yy| for ([_]Vec3{ x, -x }) |xx| s.subdivide(xx, yy, zz, 3);
        return s;
    }
};

fn expectVec(expected: Vec3, actual: Vec3, tol: f32) !void {
    if (!math.approxEq(expected, actual, tol)) {
        std.debug.print("expected {any}, got {any}\n", .{ expected, actual });
        return error.TestExpectedApproxEq;
    }
}

test "形状：盒子的凸包——质心、质量、惯性、内切半径" {
    const density = 1.5;
    const pts = boxPoints(.{ 5, 6, 7 }, .{ 10, 12, 14 });
    const s = try Shape.create(gpa, .{ .convex_hull = .{ .points = &pts, .density = density } });
    defer s.release();
    try expectVec(.{ 7.5, 9.0, 10.5 }, s.centerOfMass(), 1e-5);
    const ref = root.MassProperties.solidBox(.{ 5, 6, 7 }, density);
    try testing.expectApproxEqAbs(5.0 * 6.0 * 7.0 * density, ref.mass, 1e-6);
    const m = s.massProperties();
    try testing.expectApproxEqRel(ref.mass, m.mass, 1e-6);
    // 上游的 Mat44 比较是每列距离平方 ≤ 1e-4，即距离 ≤ 0.01
    inline for (0..4) |c| try testing.expect(math.length(ref.inertia.cols[c] - m.inertia.cols[c]) <= 0.01);
    try testing.expectApproxEqAbs(2.5, s.innerRadius(), 1e-5);
    try testing.expectApproxEqRel(5.0 * 6.0 * 7.0, s.volume(), 1e-5);
}

test "形状：凸包的支撑面包含沿该方向最远的顶点" {
    var prng = std.Random.DefaultPrng.init(0x1234);
    const rnd = prng.random();
    const coord = struct {
        fn f(r: std.Random) f32 {
            return r.float(f32) * 2 - 1;
        }
    }.f;
    for (0..10) |_| {
        // 随机点云的凸包有挨着小面的尖棱
        var points: [40]Vec3 = undefined;
        for (&points) |*p| p.* = .{ 0.15 * coord(rnd), 0.05 * coord(rnd), 0.075 * coord(rnd) };
        const s = try Shape.create(gpa, .{ .convex_hull = .{ .points = &points, .hull_tolerance = 1.0e-5 } });
        defer s.release();
        const center = s.centerOfMass();
        for (0..100) |_| {
            const dir = math.normalizeOr(Vec3{ coord(rnd), coord(rnd), coord(rnd) }, .{ 0, 1, 0 });
            var face: geometry.convex_support.Face = .{};
            s.supportingFace(.empty, dir, @splat(1), Mat4.identity, &face);
            var hull_max = -std.math.floatMax(f32);
            for (points) |v| hull_max = @max(hull_max, -math.dot(v - center, dir));
            var face_max = -std.math.floatMax(f32);
            for (face.items()) |v| face_max = @max(face_max, -math.dot(v, dir));
            try testing.expectApproxEqAbs(hull_max, face_max, 1e-4);
        }
    }
}

test "形状：胶囊和它的凸包的质量、惯性接近" {
    const half_height = 5.0;
    const radius = 3.0;
    const s = try Shape.create(gpa, .{ .capsule = .{ .half_height = half_height, .radius = radius, .density = 7 } });
    defer s.release();
    const mp = s.massProperties();
    const mass_cylinder = 2.0 * half_height * std.math.pi * radius * radius * 7.0;
    const mass_sphere = 4.0 / 3.0 * std.math.pi * radius * radius * radius * 7.0;
    try testing.expectApproxEqRel(mass_cylinder + mass_sphere, mp.mass, 1e-5);

    // 用支撑点建凸包
    var buf: root.support.Buffer = undefined;
    const sup = s.convexSupport(.include_convex_radius, @splat(1), &buf);
    const sphere = UnitSphere.init();
    try testing.expectEqual(1026, sphere.n);
    var pts: [1026]Vec3 = undefined;
    for (sphere.v, &pts) |d, *p| p.* = sup.support(d);
    const hull = try Shape.create(gpa, .{ .convex_hull = .{ .points = &pts, .density = 7 } });
    defer hull.release();
    const mh = hull.massProperties();
    // 凸包是近似、比胶囊小一点
    const mass_err = (mh.mass - mp.mass) / mp.mass;
    errdefer std.debug.print("质量误差 {d}，凸包顶点 {d}，惯性 {any} / {any}\n", .{ mass_err, hull.kind.convex_hull.positions.len, mh.inertia.cols, mp.inertia.cols });
    try testing.expect(mass_err > -0.05 and mass_err < 0);
    inline for (0..3) |c| inline for (0..3) |r| {
        if (c == r) {
            const e = (mh.inertia.cols[c][r] - mp.inertia.cols[c][r]) / mp.inertia.cols[c][r];
            try testing.expect(e > -0.05 and e < 0);
        } else {
            try testing.expectEqual(0, mp.inertia.cols[c][r]);
            try testing.expectApproxEqAbs(0, mh.inertia.cols[c][r] / mh.mass, 1e-3);
        }
    };
}

test "形状：参数校验，零尺寸时凸半径收到 0" {
    try testing.expectError(error.InvalidHalfExtent, Shape.create(gpa, .{ .box = .{ .half_extent = .{ -1, 1, 1 } } }));
    try testing.expectError(error.InvalidConvexRadius, Shape.create(gpa, .{ .box = .{ .half_extent = @splat(1), .convex_radius = -1 } }));
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(0), .convex_radius = 1 } });
    defer box.release();
    try testing.expectEqual(0, box.kind.box.convex_radius);

    try testing.expectError(error.InvalidHeight, Shape.create(gpa, .{ .cylinder = .{ .half_height = -1, .radius = 1, .convex_radius = 1 } }));
    try testing.expectError(error.InvalidRadius, Shape.create(gpa, .{ .cylinder = .{ .half_height = 1, .radius = -1, .convex_radius = 1 } }));
    try testing.expectError(error.InvalidConvexRadius, Shape.create(gpa, .{ .cylinder = .{ .half_height = 1, .radius = 1, .convex_radius = -1 } }));
    const cyl = try Shape.create(gpa, .{ .cylinder = .{ .half_height = 0, .radius = 0, .convex_radius = 1 } });
    defer cyl.release();
    try testing.expectEqual(0, cyl.kind.cylinder.convex_radius);

    try testing.expectError(error.InvalidRadius, Shape.create(gpa, .{ .sphere = .{ .radius = 0 } }));
    try testing.expectError(error.TooFewPoints, Shape.create(gpa, .{ .convex_hull = .{ .points = &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 } } } }));
}

test "形状：引用计数" {
    const s = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    _ = s.acquire();
    s.release();
    try testing.expectEqual(1, s.refs.load(.monotonic));
    s.release(); // 释放（测试分配器会查泄漏）
}

test "形状：缩放是否有效" {
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    try testing.expect(sphere.isValidScale(.{ 2, -2, 2 }));
    try testing.expect(!sphere.isValidScale(.{ 2, 1, 2 }));
    try testing.expect(!sphere.isValidScale(.{ 0, 0, 0 }));
    try expectVec(.{ 2, 2, -2 }, sphere.makeScaleValid(.{ 1, 3, -2 }), 1e-6);
    const cyl = try Shape.create(gpa, .{ .cylinder = .{} });
    defer cyl.release();
    try testing.expect(cyl.isValidScale(.{ 2, 5, 2 }));
    try testing.expect(!cyl.isValidScale(.{ 2, 5, 3 }));
    const box = try Shape.create(gpa, .{ .box = .{} });
    defer box.release();
    try testing.expect(box.isValidScale(.{ 1, 2, 3 }));
    const tri = try Shape.create(gpa, .{ .triangle = .{} });
    defer tri.release();
    try testing.expect(tri.isValidScale(.{ 1, 2, 3 }));
    const rtri = try Shape.create(gpa, .{ .triangle = .{ .convex_radius = 0.1 } });
    defer rtri.release();
    try testing.expect(!rtri.isValidScale(.{ 1, 2, 3 }));
    const empty = try Shape.create(gpa, .{ .empty = .{} });
    defer empty.release();
    try testing.expect(empty.isValidScale(.{ 0, 0, 0 }));
}

/// GJK 通用实现的射线（和 shape.zig 的退回路径一样）
fn gjkRay(s: *const Shape, ray: query.RayCast) ?f32 {
    var buf: root.support.Buffer = undefined;
    const sup = s.convexSupport(.include_convex_radius, @splat(1), &buf);
    var g: geometry.Gjk = .{};
    var f: f32 = 1 + std.math.floatEps(f32);
    return if (g.castRay(ray.origin, ray.direction, 1e-4, &sup, &f)) f else null;
}

fn gjkPoint(s: *const Shape, p: Vec3) bool {
    var buf: root.support.Buffer = undefined;
    const sup = s.convexSupport(.include_convex_radius, @splat(1), &buf);
    var g: geometry.Gjk = .{};
    var v = p;
    return g.intersects(&sup, geometry.convex_support.PointSupport{ .point = p }, 1e-4, &v);
}

test "形状：专用射线、点测试和 GJK 通用实现一致" {
    const hull_pts = boxPoints(.{ -1, -0.5, -0.7 }, .{ 0.8, 0.6, 0.5 }) ++ [_]Vec3{ .{ 0, 1.2, 0 }, .{ 0, -1.1, 0.1 } };
    const shapes = [_]root.Settings{
        .{ .sphere = .{ .radius = 0.8 } },
        .{ .box = .{ .half_extent = .{ 0.5, 0.8, 1.1 } } },
        .{ .capsule = .{ .half_height = 0.7, .radius = 0.4 } },
        .{ .cylinder = .{ .half_height = 0.9, .radius = 0.6 } },
        .{ .convex_hull = .{ .points = &hull_pts, .max_convex_radius = 0 } },
    };
    var prng = std.Random.DefaultPrng.init(42);
    const rnd = prng.random();
    for (shapes) |settings| {
        const s = try Shape.create(gpa, settings);
        defer s.release();
        var hits: usize = 0;
        for (0..500) |_| {
            const from = Vec3{ rnd.float(f32) * 6 - 3, rnd.float(f32) * 6 - 3, rnd.float(f32) * 6 - 3 };
            const to = Vec3{ rnd.float(f32) * 2 - 1, rnd.float(f32) * 2 - 1, rnd.float(f32) * 2 - 1 };
            const ray: query.RayCast = .{ .origin = from, .direction = (to - from) * @as(Vec3, @splat(1.5)) };
            var hit: query.RayCastResult = .{};
            const got = s.castRay(ray, .{}, &hit);
            const ref = gjkRay(s, ray);
            if (got != (ref != null)) {
                // 擦边：GJK 有容差，命中点离表面很近时两边可能不一致
                const f = if (got) hit.fraction else ref.?;
                var near = false;
                const p = ray.pointAt(f);
                for ([_]Vec3{ .{ 1e-3, 0, 0 }, .{ -1e-3, 0, 0 }, .{ 0, 1e-3, 0 }, .{ 0, -1e-3, 0 }, .{ 0, 0, 1e-3 }, .{ 0, 0, -1e-3 } }) |d| {
                    if (gjkPoint(s, p + d) != gjkPoint(s, p - d)) near = true;
                }
                try testing.expect(near);
                continue;
            }
            if (got) {
                hits += 1;
                try testing.expectApproxEqAbs(ref.?, hit.fraction, 2e-3);
            }
            // 点测试
            const p = from * @as(Vec3, @splat(0.4));
            var col: query.AnyHit(query.CollidePointResult) = .{};
            s.collidePoint(p, .{}, &col, root.no_filter);
            if ((col.hit != null) != gjkPoint(s, p)) {
                // 点贴着表面时允许不一致
                try testing.expect(gjkPoint(s, p + Vec3{ 1e-3, 1e-3, 1e-3 }) != gjkPoint(s, p - Vec3{ 1e-3, 1e-3, 1e-3 }) or
                    gjkPoint(s, p + Vec3{ 1e-3, -1e-3, 1e-3 }) != gjkPoint(s, p - Vec3{ 1e-3, -1e-3, 1e-3 }));
            }
        }
        try testing.expect(hits > 20);
    }
}

test "形状：射线全部命中——实心、背面、提前结束" {
    const s = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(1) } });
    defer s.release();
    // 从外面穿过：正面 0.25，背面 0.75
    const ray: query.RayCast = .{ .origin = .{ -2, 0, 0 }, .direction = .{ 4, 0, 0 } };
    var all: query.AllHits(query.RayCastResult) = .init(gpa);
    defer all.deinit();
    var rs: query.RayCastSettings = .{};
    s.castRayAll(ray, rs, .{}, &all, root.no_filter);
    try testing.expectEqual(1, all.hits.items.len);
    try testing.expectApproxEqAbs(0.25, all.hits.items[0].fraction, 1e-6);
    all.hits.clearRetainingCapacity();
    rs.back_face_mode_convex = .collide_with_back_faces;
    s.castRayAll(ray, rs, .{}, &all, root.no_filter);
    all.sort();
    try testing.expectEqual(2, all.hits.items.len);
    try testing.expectApproxEqAbs(0.75, all.hits.items[1].fraction, 1e-6);

    // 起点在里面：实心时 fraction = 0，不当实心时只有背面
    const inside: query.RayCast = .{ .origin = .{ 0, 0, 0 }, .direction = .{ 2, 0, 0 } };
    all.hits.clearRetainingCapacity();
    s.castRayAll(inside, .{}, .{}, &all, root.no_filter);
    try testing.expectEqual(0, all.hits.items[0].fraction);
    all.hits.clearRetainingCapacity();
    s.castRayAll(inside, .{ .treat_convex_as_solid = false, .back_face_mode_convex = .collide_with_back_faces }, .{}, &all, root.no_filter);
    try testing.expectEqual(1, all.hits.items.len);
    try testing.expectApproxEqAbs(0.5, all.hits.items[0].fraction, 1e-6);

    // 用 GJK 退回路径的形状（胶囊）的背面
    const cap = try Shape.create(gpa, .{ .capsule = .{ .half_height = 1, .radius = 0.5 } });
    defer cap.release();
    all.hits.clearRetainingCapacity();
    cap.castRayAll(.{ .origin = .{ -2, 0, 0 }, .direction = .{ 4, 0, 0 } }, rs, .{}, &all, root.no_filter);
    all.sort();
    try testing.expectEqual(2, all.hits.items.len);
    try testing.expectApproxEqAbs(0.375, all.hits.items[0].fraction, 1e-3);
    try testing.expectApproxEqAbs(0.625, all.hits.items[1].fraction, 1e-3);

    // 三角形默认忽略背面
    const tri = try Shape.create(gpa, .{ .triangle = .{ .v = .{ .{ -1, 0, -1 }, .{ 0, 0, 1 }, .{ 1, 0, -1 } } } });
    defer tri.release();
    var closest: query.ClosestHit(query.RayCastResult) = .{};
    tri.castRayAll(.{ .origin = .{ 0, 1, 0 }, .direction = .{ 0, -2, 0 } }, .{}, .{}, &closest, root.no_filter);
    try testing.expectApproxEqAbs(0.5, closest.hit.?.fraction, 1e-6);
    closest = .{};
    tri.castRayAll(.{ .origin = .{ 0, -1, 0 }, .direction = .{ 0, 2, 0 } }, .{}, .{}, &closest, root.no_filter);
    try testing.expect(closest.hit == null);
}

test "形状：包围盒和表面法线" {
    const cap = try Shape.create(gpa, .{ .capsule = .{ .half_height = 1, .radius = 0.5 } });
    defer cap.release();
    const m = Mat4.fromTrs(.{ 10, 0, 0 }, math.Quat.fromAxisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0), @splat(1));
    const b = cap.worldBounds(m, @splat(2));
    try expectVec(.{ 7, -1, -1 }, b.min, 1e-5);
    try expectVec(.{ 13, 1, 1 }, b.max, 1e-5);
    try expectVec(.{ 0, 1, 0 }, cap.surfaceNormal(.empty, .{ 0, 1.5, 0 }), 1e-6);
    try expectVec(.{ 1, 0, 0 }, cap.surfaceNormal(.empty, .{ 0.5, 0.2, 0 }), 1e-6);
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 1, 2, 3 } } });
    defer box.release();
    try expectVec(.{ 0, 0, -1 }, box.surfaceNormal(.empty, .{ 0.2, 0.5, -2.99 }), 0);
    const pts = boxPoints(@splat(-1), @splat(1));
    const hull = try Shape.create(gpa, .{ .convex_hull = .{ .points = &pts } });
    defer hull.release();
    try expectVec(.{ 1, 0, 0 }, hull.surfaceNormal(.empty, .{ 0.99, 0.2, 0.1 }), 1e-5);
    // 缩小了凸半径的支撑点：盒子顶点往里推了 r（三个面）
    var buf: root.support.Buffer = undefined;
    const sup = hull.convexSupport(.exclude_convex_radius, @splat(1), &buf);
    try testing.expect(sup.convex_radius > 0);
    const r = sup.convex_radius;
    try expectVec(@splat(1 - r), sup.support(.{ 1, 1, 1 }), 1e-5);
}
