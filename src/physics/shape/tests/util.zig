//! 形状测试共用的帮手：射线穿过形状的 7 种情形 × 4 种设置、点探测方向。
//! 移植自 JoltPhysics 56d45090 UnitTests/Physics/RayShapeTests.cpp 的 TestRayHelper、CollidePointTests.cpp 的探测点（MIT）。
const std = @import("std");
const math = @import("core").math;
const root = @import("../root.zig");
const Shape = root.Shape;
const query = root.query;
const Vec3 = math.Vec3;
const testing = std.testing;

/// 沿各个面的方向
pub const cube_probes = [_]Vec3{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, 0 }, .{ 0, 1, 0 }, .{ 0, 0, -1 }, .{ 0, 0, 1 } };
pub const cube_and_zero_probes = [_]Vec3{.{ 0, 0, 0 }} ++ cube_probes;

/// 点 p（形状坐标系，不是质心坐标系）在形状里。
pub fn expectPointInside(s: *const Shape, p: Vec3, inside: bool) !void {
    var all: query.AllHits(query.CollidePointResult) = .init(testing.allocator);
    defer all.deinit();
    s.collidePoint(p - s.centerOfMass(), .{}, &all, root.no_filter);
    try testing.expectEqual(@as(usize, if (inside) 1 else 0), all.hits.items.len);
}

const no_hit = std.math.floatMax(f32);

const Mode = enum { closest, solid_front, solid_back, hollow_front, hollow_back };

/// a、b 是形状表面上的两点（形状坐标系），射线沿 a→b 和 b→a 各测 7 种情形、5 种查询方式。
pub fn expectRayThrough(s: *const Shape, a: Vec3, b: Vec3) !void {
    inline for (@typeInfo(Mode).@"enum".field_names) |name| {
        const mode = @field(Mode, name);
        try raySegments(s, mode, a, b);
        try raySegments(s, mode, b, a);
    }
}

fn raySegments(s: *const Shape, comptime mode: Mode, a: Vec3, b: Vec3) !void {
    const d = b - a;
    const l1 = a - math.scale(d, 2);
    const l2 = a - math.scale(d, 0.1);
    const in1 = a + math.scale(d, 0.1);
    const in2 = b - math.scale(d, 0.1);
    const r1 = b + math.scale(d, 0.1);
    const r2 = b + math.scale(d, 2);
    const zero: Vec3 = @splat(0);
    try rayCase(s, mode, l1, l2 - l1, no_hit, no_hit); // -O---->-|--------|--------
    try rayCase(s, mode, l2, zero, no_hit, no_hit); // -----O>-|--------|--------
    try rayCase(s, mode, l2, in1 - l2, 0.5, no_hit); // ------O-|->------|--------
    try rayCase(s, mode, l2, r1 - l2, 0.1 / 1.2, 1.1 / 1.2); // ------O-|--------|->------
    try rayCase(s, mode, in2, zero, 0, no_hit); // --------|-----O>-|--------
    try rayCase(s, mode, in2, r1 - in2, 0, 0.5); // --------|------O-|->------
    try rayCase(s, mode, r1, r2 - l1, no_hit, no_hit); // --------|--------|-O---->-
}

fn rayCase(s: *const Shape, comptime mode: Mode, origin: Vec3, dir: Vec3, f1_in: f32, f2_in: f32) !void {
    const ray: query.RayCast = .{ .origin = origin - s.centerOfMass(), .direction = dir };
    if (mode == .closest) {
        var hit: query.RayCastResult = .{};
        const got = s.castRay(ray, .{}, &hit);
        try testing.expectEqual(f1_in != no_hit, got);
        if (got) try testing.expectApproxEqAbs(f1_in, hit.fraction, 1.0e-5);
        return;
    }
    const solid = mode == .solid_front or mode == .solid_back;
    const back = mode == .solid_back or mode == .hollow_back;
    var rs: query.RayCastSettings = .{ .treat_convex_as_solid = solid };
    rs.setBackFaceMode(if (back) .collide_with_back_faces else .ignore_back_faces);
    var all: query.AllHits(query.RayCastResult) = .init(testing.allocator);
    defer all.deinit();
    s.castRayAll(ray, rs, .{}, &all, root.no_filter);
    all.sort();
    const hits = all.hits.items;

    // 不当实心时，起点在里面（fraction 0）不算命中
    var f1 = f1_in;
    var f2 = f2_in;
    if (!solid and f1 == 0) {
        f1 = if (back) f2 else no_hit;
        f2 = no_hit;
    }
    if (!back) f2 = no_hit;
    const expected: usize = @as(usize, @intFromBool(f1 != no_hit)) + @intFromBool(f2 != no_hit);
    try testing.expectEqual(expected, hits.len);
    if (f1 != no_hit) try testing.expectApproxEqAbs(f1, hits[0].fraction, 1.0e-5);
    if (f2 != no_hit) try testing.expectApproxEqAbs(f2, hits[1].fraction, 1.0e-5);
}
