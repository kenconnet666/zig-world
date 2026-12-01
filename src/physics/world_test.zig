//! 物理世界的测试（自己和解析解比）；和 C++ 版逐步对照在 oracle/compare.zig。
const std = @import("std");
const math = @import("math");
const root = @import("root.zig");
const Shape = root.shape.Shape;
const layers = root.broadphase.layers;
const testing = std.testing;
const gpa = testing.allocator;

/// 对象层 0 静态、其它动；什么都不过滤
const TwoLayers = struct {
    pub fn broadPhaseLayer(_: TwoLayers, l: layers.ObjectLayer) layers.BroadPhaseLayer {
        return if (l == 0) 0 else 1;
    }
};
const TestWorld = root.World(TwoLayers, @TypeOf(layers.allow_all_pairs), @TypeOf(layers.allow_all_pairs));

fn initWorld(w: *TestWorld, max_bodies: u32) !void {
    try w.init(gpa, testing.io, .{ .max_bodies = max_bodies }, .{}, layers.allow_all_pairs, layers.allow_all_pairs);
}

test "世界：自由落体和辛欧拉的解析解一样，子步、包围盒跟着动，静态物体不动" {
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.5 } });
    defer sphere.release();
    var w: TestWorld = undefined;
    try initWorld(&w, 8);
    defer w.deinit();
    w.gravity = .{ 0, -10, 0 };

    const ball = try w.createAndAddBody(.{ .shape = sphere, .position = .{ 0, 100, 0 }, .object_layer = 1, .linear_damping = 0 }, .activate);
    const ground = try w.createAndAddBody(.{ .shape = sphere, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    const dt: f32 = 1.0 / 60.0;
    const n = 60;
    for (0..n) |_| try w.step(dt, 1);
    // vₙ = n·g·dt，yₙ = y₀ + g·dt²·n(n+1)/2
    try testing.expectApproxEqRel(@as(f32, -10), w.linearVelocity(ball)[1], 1e-5);
    const want_y = 100 - 10 * dt * dt * n * (n + 1) / 2;
    try testing.expectApproxEqAbs(@as(f64, want_y), w.position(ball)[1], 1e-3);
    try testing.expectEqual(math.Vec3d{ 0, 0, 0 }, w.position(ground));
    try testing.expectApproxEqAbs(@as(f32, want_y - 0.5), w.bodies.worldBounds(ball.index).min[1], 1e-3);

    // 两个子步：一步 dt 走两次 dt/2
    const v0 = w.linearVelocity(ball)[1];
    try w.step(dt, 2);
    try testing.expectApproxEqRel(v0 - 10 * dt, w.linearVelocity(ball)[1], 1e-5);
}

test "世界：角速度积分成旋转、力和力矩用完清零、静止半秒后入睡、设速度唤醒" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 1, 0.5, 0.25 } } });
    defer box.release();
    var w: TestWorld = undefined;
    try initWorld(&w, 8);
    defer w.deinit();
    w.gravity = @splat(0);

    const spin = try w.createAndAddBody(.{ .shape = box, .object_layer = 1, .angular_damping = 0, .angular_velocity = .{ 0, std.math.pi, 0 } }, .activate);
    const rest = try w.createAndAddBody(.{ .shape = box, .object_layer = 1, .position = .{ 10, 0, 0 } }, .activate);
    for (0..30) |_| try w.step(1.0 / 60.0, 1);
    // 半秒转了 90°：本地 +x 朝向世界 -z
    const x = w.rotation(spin).rotate(.{ 1, 0, 0 });
    try testing.expectApproxEqAbs(@as(f32, -1), x[2], 1e-4);
    try testing.expect(w.isActive(spin));
    // 不动的那个过了 0.5 秒睡了
    try testing.expect(!w.isActive(rest));
    try testing.expectEqual(@as(u32, 1), w.bodies.num_active);

    // 力：一步后速度增加 F/m·dt，力清零
    w.addForce(rest, .{ 0, 0, 1000 });
    try testing.expect(w.isActive(rest));
    const mass = box.massProperties().mass;
    try w.step(1.0 / 60.0, 1);
    const vz = w.linearVelocity(rest)[2];
    try testing.expectApproxEqRel(1000 / mass / 60.0 * (1 - 0.05 / 60.0), vz, 1e-5);
    try w.step(1.0 / 60.0, 1);
    try testing.expectApproxEqRel(vz * (1 - 0.05 / 60.0), w.linearVelocity(rest)[2], 1e-5);

    // 设速度会唤醒，删掉时先入睡
    var ids = [_]root.BodyId{ spin, rest };
    w.removeBodies(&ids);
    try testing.expectEqual(@as(u32, 0), w.bodies.num_active);
    w.destroyBody(spin);
    w.destroyBody(rest);
}
