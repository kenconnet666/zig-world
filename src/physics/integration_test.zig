//! 串起三部分的测试（Z13-3 的验收）：网格布尔挖出关卡 → 同一个三角网格类型放进物理世界当静态体 → 从物理世界建导航网格 → 找路。
//! 关卡放在离原点远的地方（x ≈ 1000、z ≈ 2000），顺带验证网格形状按精度规矩减去原点再转单精度。
const std = @import("std");
const math = @import("core").math;
const physics = @import("root.zig");
const Manifold = physics.csg.Manifold;
const Shape = physics.shape.Shape;
const dt = physics.navigation.detour;
const testing = std.testing;
const Vec3d = math.Vec3d;

const Layers = struct {
    pub fn broadPhaseLayer(_: Layers, l: u16) u8 {
        return @intCast(l);
    }
};
const AllPairs = struct {
    pub fn shouldCollide(_: AllPairs, _: u16, _: u16) bool {
        return true;
    }
};
const AllOvb = struct {
    pub fn shouldCollide(_: AllOvb, _: u16, _: u8) bool {
        return true;
    }
};

fn box(gpa: std.mem.Allocator, size: Vec3d, at: Vec3d) !Manifold {
    var b = try Manifold.cube(gpa, size, false);
    defer b.deinit();
    return b.translate(at);
}

test "物理包串起来：网格布尔挖出带门的墙 → 刚体的静态网格 → 从物理世界建导航网格 → 路径穿过门" {
    const gpa = testing.allocator;
    const o: Vec3d = .{ 1000, 0, 2000 };
    // 地面 20 × 20（顶面 y = 0），中间一道墙（x 9.5..10.5、高 3），墙上挖一个门（z 9..11、高 2.5）
    var floor = try box(gpa, .{ 20, 1, 20 }, o + Vec3d{ 0, -1, 0 });
    defer floor.deinit();
    var wall = try box(gpa, .{ 1, 3.5, 20 }, o + Vec3d{ 9.5, -0.5, 0 });
    defer wall.deinit();
    var door = try box(gpa, .{ 2, 2.5, 2 }, o + Vec3d{ 9, 0, 9 });
    defer door.deinit();
    var solid = try floor.boolean(&wall, .add);
    defer solid.deinit();
    var level = try solid.boolean(&door, .subtract);
    defer level.deinit();
    try testing.expectEqual(physics.csg.Error.no_error, level.status());

    // 同一个三角网格类型进物理：顶点相对物体位置（o）转单精度；布尔的来源标记不当材质
    var mesh = try level.toTriMesh(gpa);
    defer mesh.free(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var untagged = mesh;
    untagged.tags = &.{};
    const shape = try Shape.create(gpa, .{ .mesh = try physics.shape.Mesh.Settings.fromTriMesh(arena.allocator(), untagged, o) });
    defer shape.release();

    var world: physics.World(Layers, AllOvb, AllPairs) = undefined;
    try world.init(gpa, testing.io, .{ .max_bodies = 4, .max_body_pairs = 8, .max_contact_constraints = 8 }, .{}, .{}, .{});
    defer world.deinit();
    _ = try world.createAndAddBody(.{ .shape = shape, .position = o, .motion_type = .static, .object_layer = 0 }, .dont_activate);

    var pnm = physics.navigation.PhysicsNavMesh.init(gpa, .{});
    defer pnm.deinit();
    try pnm.rebuild(&world.bodies, null);
    // 从物理世界取回来的三角形和布尔的结果一样多，世界坐标对得上（单精度的相对量加双精度的位置）
    const back = pnm.geometry.mesh();
    try testing.expectEqual(mesh.triangles.len, back.triangles.len);
    const lo = back.bounds().min;
    try testing.expect(math.approxEq(lo, o + Vec3d{ 0, -1, 0 }, 1e-3));

    var q = try dt.Query.init(gpa, pnm.navMesh().?, 2048);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    const ext: Vec3d = .{ 1, 2, 1 };
    const a = try q.findNearestPoly(o + Vec3d{ 5, 0, 3 }, ext, &filter);
    const b = try q.findNearestPoly(o + Vec3d{ 15, 0, 3 }, ext, &filter);
    try testing.expect(a.ref != 0 and b.ref != 0);
    var path: [256]dt.PolyRef = undefined;
    const pr = try q.findPath(a.ref, b.ref, a.pt, b.pt, &filter, &path);
    try testing.expect(!pr.detail.partial_result);
    var pts: [64]Vec3d = undefined;
    const sp = try q.findStraightPath(a.pt, b.pt, path[0..pr.count], .{ .points = &pts }, 0);
    // 直线 10；墙挡着，要绕到 z ≈ 10 的门（两段各约 √(5² + 7²)）
    var len: f64 = 0;
    var through_door = false;
    for (pts[0..sp.count], 0..) |p, i| {
        if (i > 0) len += math.distance(pts[i - 1], p);
        const r = p - o;
        if (@abs(r[0] - 10) < 1.5 and r[2] > 8.5 and r[2] < 11.5) through_door = true;
    }
    try testing.expect(len > 14);
    try testing.expect(through_door);
}
