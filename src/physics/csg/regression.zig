//! 回归测试：一组覆盖主要功能的用例，和 C++ 版 Manifold v3.5.2 的结果比（数值由对照测试生成，
//! 当时两边的顶点、三角形顺序和位置都逐个对过）。删掉 C++ 对照层以后靠它发现回归。
const std = @import("std");
const math = @import("core").math;
const common = @import("geometry/common.zig");
const Manifold = @import("manifold.zig").Manifold;
const testing = std.testing;
const gpa = testing.allocator;

const Expected = struct { vert: usize, tri: usize, genus: i32, prop_vert: usize, volume: f64, area: f64 };

// 由 compare.zig 的「回归测试的快照」生成（C++ 版 Manifold v3.5.2 的结果）
const expected = [_]Expected{
    .{ .vert = 308, .tri = 632, .genus = 5, .prop_vert = 308, .volume = 2.1301035187470996e-1, .area = 6.35522305340584e0 }, // 1
    .{ .vert = 924, .tri = 1844, .genus = 0, .prop_vert = 924, .volume = 6.00904980975661e0, .area = 1.6362277531881944e1 }, // 2
    .{ .vert = 52, .tri = 100, .genus = 0, .prop_vert = 52, .volume = 5.33460547974679e-1, .area = 3.674597783692869e0 }, // 3
    .{ .vert = 296, .tri = 624, .genus = 9, .prop_vert = 296, .volume = 3.260105679137109e0, .area = 2.7468324627645178e1 }, // 4
    .{ .vert = 1491, .tri = 2942, .genus = -9, .prop_vert = 1491, .volume = 9.180842380292106e0, .area = 5.395257900817911e1 }, // 5
    .{ .vert = 578, .tri = 1152, .genus = 0, .prop_vert = 578, .volume = 4.146860651680235e0, .area = 1.2497924639357377e1 }, // 6
    .{ .vert = 288, .tri = 572, .genus = 0, .prop_vert = 288, .volume = 1.1656522066789228e0, .area = 7.205138425696425e0 }, // 7
    .{ .vert = 46, .tri = 88, .genus = 0, .prop_vert = 46, .volume = 5.046899381502169e0, .area = 2.172510605099167e1 }, // 8
    .{ .vert = 36, .tri = 68, .genus = 0, .prop_vert = 36, .volume = 6.992037141058037e-1, .area = 5.892485725234745e0 }, // 9
    .{ .vert = 52, .tri = 100, .genus = 0, .prop_vert = 52, .volume = 5.334605479746791e-1, .area = 3.674597783692869e0 }, // 10
    .{ .vert = 308, .tri = 632, .genus = 5, .prop_vert = 492, .volume = 2.1301035187470996e-1, .area = 6.35522305340584e0 }, // 11
};

fn check(m: *const Manifold, e: Expected, case: usize) !void {
    errdefer std.debug.print("回归用例 {d} 不对\n", .{case});
    try testing.expectEqual(e.vert, m.numVert());
    try testing.expectEqual(e.tri, m.numTri());
    try testing.expectEqual(e.genus, m.genus());
    try testing.expectApproxEqRel(e.volume, m.volume(), 1e-12);
    try testing.expectApproxEqRel(e.area, m.surfaceArea(), 1e-12);
    const mesh = try m.meshGL(f64, -1);
    defer mesh.deinit(gpa);
    try testing.expectEqual(e.prop_vert, mesh.numVert());
}

test "回归：和 C++ 版的结果比（布尔、批量、凸包、切割、拉伸、旋转体、细分简化、法线）" {
    var results: [11]Manifold = undefined;
    var n: usize = 0;
    defer for (results[0..n]) |*r| r.deinit();
    var cube = try Manifold.cube(gpa, .{ 1, 1, 1 }, true);
    defer cube.deinit();
    var ball = try Manifold.sphere(gpa, 0.6, 32);
    defer ball.deinit();
    var s1 = try Manifold.sphere(gpa, 1, 48);
    defer s1.deinit();
    var s2 = try s1.translate(.{ 0.5, 0.3, 0.2 });
    defer s2.deinit();
    var cyl0 = try Manifold.cylinder(gpa, 3, 0.4, -1, 24, true);
    defer cyl0.deinit();
    var cyl = try cyl0.transform(.{ .cols = .{ .{ 1, 0, 0 }, .{ 0, 0.8, 0.6 }, .{ 0, -0.6, 0.8 }, .{ 0.1, 0, 0 } } });
    defer cyl.deinit();
    // 1–3：三种布尔
    results[n] = try cube.boolean(&ball, .subtract);
    n += 1;
    results[n] = try s1.boolean(&s2, .add);
    n += 1;
    results[n] = try cube.boolean(&cyl, .intersect);
    n += 1;
    // 4：板子挖 9 个孔
    var slab = try Manifold.cube(gpa, .{ 3, 3, 0.5 }, false);
    defer slab.deinit();
    var hole0 = try Manifold.cylinder(gpa, 2, 0.3, -1, 16, true);
    defer hole0.deinit();
    var holes: [9]Manifold = undefined;
    for (&holes, 0..) |*h, i| h.* = try hole0.translate(.{ 0.5 + @as(f64, @floatFromInt(i % 3)), 0.5 + @as(f64, @floatFromInt(i / 3)), 0.25 });
    defer for (&holes) |*h| h.deinit();
    {
        var list: [10]*const Manifold = undefined;
        list[0] = &slab;
        for (&holes, 1..) |*h, i| list[i] = h;
        results[n] = try Manifold.batchBoolean(gpa, &list, .subtract);
        n += 1;
    }
    // 5：20 个球的并
    {
        var balls: [20]Manifold = undefined;
        var prng = std.Random.DefaultPrng.init(3);
        const rnd = prng.random();
        var small = try Manifold.sphere(gpa, 0.5, 16);
        defer small.deinit();
        for (&balls) |*b| b.* = try small.translate(.{ rnd.float(f64) * 3, rnd.float(f64) * 3, rnd.float(f64) * 3 });
        defer for (&balls) |*b| b.deinit();
        var list: [20]*const Manifold = undefined;
        for (&balls, 0..) |*b, i| list[i] = b;
        results[n] = try Manifold.batchBoolean(gpa, &list, .add);
        n += 1;
    }
    // 6：球的凸包；7：平面切球的一半
    results[n] = try s1.hull();
    n += 1;
    results[n] = try s1.trimByPlane(.{ 1, 1, 0.5 }, 0.3);
    n += 1;
    // 8：扭转拉伸的 L 形减立方体
    {
        const l_shape = [_]math.Vec2d{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } };
        var ex = try Manifold.extrude(gpa, &.{&l_shape}, 2, 4, 60, .{ 0.8, 0.8 });
        defer ex.deinit();
        results[n] = try ex.boolean(&cube, .subtract);
        n += 1;
    }
    // 9：圆环交立方体
    {
        const rect = [_]math.Vec2d{ .{ 1, -0.4 }, .{ 1.8, -0.4 }, .{ 1.8, 0.4 }, .{ 1, 0.4 } };
        var torus = try Manifold.revolve(gpa, &.{&rect}, 32, 360);
        defer torus.deinit();
        var big = try Manifold.cube(gpa, .{ 3, 3, 3 }, false);
        defer big.deinit();
        results[n] = try torus.boolean(&big, .intersect);
        n += 1;
    }
    // 10：按长度细分再简化；11：带孔立方体的法线
    {
        var r = try results[2].refineToLength(0.2);
        defer r.deinit();
        results[n] = try r.simplify(0.001);
        n += 1;
    }
    results[n] = try results[0].calculateNormals(0, 30);
    n += 1;

    for (results[0..n], expected, 1..) |*r, e, i| try check(r, e, i);
}
