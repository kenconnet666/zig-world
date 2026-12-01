//! 物理世界：物体、宽相和步进。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/PhysicsSystem.h / .cpp、Body/BodyInterface.cpp（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 三个层过滤器（对象层 → 宽相层、对象层对宽相层、对象层对）是编译期类型参数，不是虚接口（physics.md "收集器、过滤器"那行）。
//! - 没有 BodyInterface / 锁接口：物体的增删和读写直接是世界的方法，只在两步之间调（物体存储没有逐物体的锁）。
//! - 物体按列存（`body/bodies.zig`），一步里的循环直接走运动列的活动段。
//!
//! 进度：P4b 只有积分（重力、阻尼、力、陀螺力、限速、位置和旋转、包围盒、睡眠）；接触、岛、求解器是 P4c。
const std = @import("std");
const math = @import("math");
const body_mod = @import("body/root.zig");
const broadphase = @import("broadphase/root.zig");
const PhysicsSettings = @import("settings.zig").PhysicsSettings;
const BodyId = @import("body/id.zig").BodyId;
const bodies_impl = @import("body/bodies.zig");
const Allocator = std.mem.Allocator;
const Bodies = body_mod.Bodies;
const CreationSettings = body_mod.CreationSettings;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;

/// 加进世界时要不要唤醒
pub const Activation = enum { activate, dont_activate };

pub const WorldSettings = struct {
    /// 物体数上限（物体列一次分配好）
    max_bodies: u32 = 65536,
    /// 宽相层数（每层一棵树）
    num_broad_phase_layers: u32 = 2,
};

/// 物理世界。BpInterface：`broadPhaseLayer(ObjectLayer) BroadPhaseLayer`；
/// ObjectVsBp：`shouldCollide(ObjectLayer, BroadPhaseLayer) bool`；PairFilter：`shouldCollide(ObjectLayer, ObjectLayer) bool`
///（都可以是指针类型，比如 `*const layers.ObjectLayerPairFilterTable`）。
pub fn World(comptime BpInterface: type, comptime ObjectVsBp: type, comptime PairFilter: type) type {
    return struct {
        const Self = @This();

        gpa: Allocator,
        bodies: Bodies,
        broad_phase: broadphase.BroadPhase,
        bp_interface: BpInterface,
        ovb_filter: ObjectVsBp,
        pair_filter: PairFilter,
        settings: PhysicsSettings = .{},
        gravity: Vec3 = .{ 0, -9.81, 0 },
        /// 上一步子步的时长（算热启动的冲量比例）
        previous_step_delta_time: f32 = 0,
        /// 这一步热启动的冲量比例（P4c 的求解器用）
        warm_start_impulse_ratio: f32 = 0,
        /// 步进里复用的物体编号缓冲（活动物体的副本、要睡的物体）
        scratch: std.ArrayList(BodyId) = .empty,
        to_sleep: std.ArrayList(BodyId) = .empty,

        /// 原地初始化（宽相里有指回自己的指针）
        pub fn init(w: *Self, gpa: Allocator, io: std.Io, s: WorldSettings, bp_interface: BpInterface, ovb_filter: ObjectVsBp, pair_filter: PairFilter) !void {
            w.* = .{
                .gpa = gpa,
                .bodies = try .init(gpa, s.max_bodies),
                .broad_phase = undefined,
                .bp_interface = bp_interface,
                .ovb_filter = ovb_filter,
                .pair_filter = pair_filter,
            };
            errdefer w.bodies.deinit();
            try w.broad_phase.init(gpa, io, s.max_bodies, s.num_broad_phase_layers);
            errdefer w.broad_phase.deinit();
            try w.scratch.ensureTotalCapacity(gpa, s.max_bodies);
            try w.to_sleep.ensureTotalCapacity(gpa, s.max_bodies);
        }

        /// 连同剩下的物体一起释放
        pub fn deinit(w: *Self) void {
            w.broad_phase.deinit();
            w.bodies.deinit();
            w.scratch.deinit(w.gpa);
            w.to_sleep.deinit(w.gpa);
            w.* = undefined;
        }

        // ── 物体的增删 ──

        /// 建物体（还不在世界里，`addBodies` 之后才参与模拟）
        pub fn createBody(w: *Self, s: CreationSettings) !BodyId {
            return w.bodies.create(s, w.bp_interface);
        }

        /// 销毁物体（要先 `removeBodies`）
        pub fn destroyBody(w: *Self, id: BodyId) void {
            w.bodies.destroy(id);
        }

        /// 成批加进宽相；ids 的顺序会被宽相打乱（和上游一样）
        pub fn addBodies(w: *Self, ids: []BodyId, activation: Activation) !void {
            if (ids.len == 0) return;
            const state = try w.broad_phase.addBodiesPrepare(&w.bodies, ids);
            w.broad_phase.addBodiesFinalize(&w.bodies, ids, state);
            if (activation == .activate) w.bodies.activate(ids);
        }

        pub fn createAndAddBody(w: *Self, s: CreationSettings, activation: Activation) !BodyId {
            const id = try w.createBody(s);
            errdefer w.destroyBody(id);
            var one = [_]BodyId{id};
            try w.addBodies(&one, activation);
            return id;
        }

        /// 先入睡、再从宽相拿掉（上游 BodyInterface::RemoveBodies）；ids 的顺序会被打乱
        pub fn removeBodies(w: *Self, ids: []BodyId) void {
            w.bodies.deactivate(ids);
            w.broad_phase.removeBodies(&w.bodies, ids);
        }

        // ── 物体的读写（两步之间调） ──

        pub fn isActive(w: *const Self, id: BodyId) bool {
            std.debug.assert(w.bodies.isValid(id));
            return w.bodies.isActive(id.index);
        }

        /// 物体原点的世界位置
        pub fn position(w: *const Self, id: BodyId) Vec3d {
            std.debug.assert(w.bodies.isValid(id));
            return w.bodies.position(id.index);
        }

        pub fn centerOfMassPosition(w: *const Self, id: BodyId) Vec3d {
            std.debug.assert(w.bodies.isValid(id));
            return w.bodies.rows.items(.position)[id.index];
        }

        pub fn rotation(w: *const Self, id: BodyId) Quat {
            std.debug.assert(w.bodies.isValid(id));
            return w.bodies.rows.items(.rotation)[id.index];
        }

        /// 质心的线速度（静态物体是 0）
        pub fn linearVelocity(w: *const Self, id: BodyId) Vec3 {
            const m = w.motionRow(id) orelse return @splat(0);
            return w.bodies.motions.items(.linear_velocity)[m];
        }

        pub fn angularVelocity(w: *const Self, id: BodyId) Vec3 {
            const m = w.motionRow(id) orelse return @splat(0);
            return w.bodies.motions.items(.angular_velocity)[m];
        }

        /// 设速度（按自由度屏蔽、按上限截断），不是零时唤醒（上游 BodyInterface::SetLinearAndAngularVelocity）
        pub fn setVelocity(w: *Self, id: BodyId, linear: Vec3, angular: Vec3) void {
            const m = w.motionRow(id) orelse return;
            const ms = w.bodies.motions.slice();
            const dofs = ms.items(.allowed_dofs)[m];
            ms.items(.linear_velocity)[m] = bodies_impl.clampLength(bodies_impl.lockTranslation(linear, dofs), ms.items(.max_linear_velocity)[m]);
            ms.items(.angular_velocity)[m] = bodies_impl.clampLength(bodies_impl.lockRotation(angular, dofs), ms.items(.max_angular_velocity)[m]);
            if (!math.isNearZero(linear, near_zero) or !math.isNearZero(angular, near_zero)) w.wake(id);
        }

        pub fn setLinearVelocity(w: *Self, id: BodyId, v: Vec3) void {
            w.setVelocity(id, v, w.angularVelocity(id));
        }

        pub fn setAngularVelocity(w: *Self, id: BodyId, v: Vec3) void {
            w.setVelocity(id, w.linearVelocity(id), v);
        }

        /// 累加力（下一步用完清零）并唤醒；只对动态物体（上游 BodyInterface::AddForce）
        pub fn addForce(w: *Self, id: BodyId, force: Vec3) void {
            const m = w.dynamicRow(id) orelse return;
            w.bodies.motions.items(.force)[m] += force;
            w.wake(id);
        }

        pub fn addTorque(w: *Self, id: BodyId, torque: Vec3) void {
            const m = w.dynamicRow(id) orelse return;
            w.bodies.motions.items(.torque)[m] += torque;
            w.wake(id);
        }

        /// 唤醒（在宽相里才行）
        pub fn wake(w: *Self, id: BodyId) void {
            if (!w.bodies.rows.items(.flags)[id.index].in_broad_phase or w.bodies.isActive(id.index)) return;
            w.bodies.activate(&.{id});
        }

        fn motionRow(w: *const Self, id: BodyId) ?u32 {
            std.debug.assert(w.bodies.isValid(id));
            if (w.bodies.rows.items(.motion_type)[id.index] == .static) return null;
            const m = w.bodies.rows.items(.motion)[id.index];
            return if (m == body_mod.none) null else m;
        }

        fn dynamicRow(w: *const Self, id: BodyId) ?u32 {
            if (w.bodies.rows.items(.motion_type)[id.index] != .dynamic) return null;
            return w.motionRow(id);
        }

        // ── 步进 ──

        /// 前进 dt 秒，分 collision_steps 个子步（上游 PhysicsSystem::Update，单线程）
        pub fn step(w: *Self, dt: f32, collision_steps: u32) !void {
            std.debug.assert(collision_steps > 0 and dt >= 0);
            w.broad_phase.frameSync();
            // 没有活动物体或者时间没走：只整理宽相
            if (w.bodies.num_active == 0 or dt <= 0) {
                try w.updateBroadPhase();
                return;
            }
            const step_dt = dt / @as(f32, @floatFromInt(collision_steps));
            // 和上一步子步时长的比例给热启动用；限到 4 倍以内，防止帧长突变时冲量过大
            w.warm_start_impulse_ratio = if (w.previous_step_delta_time > 0) @min(step_dt / w.previous_step_delta_time, 4) else 0;
            w.previous_step_delta_time = step_dt;
            for (0..collision_steps) |i| {
                // 上游在找物体对的同时准备宽相的更新，积分前完成
                try w.updateBroadPhase();
                // 这一步开始时活动的物体才受重力（这一步里被唤醒的不受）
                w.applyGravity(step_dt, w.bodies.num_active);
                w.integrateVelocity(step_dt);
                w.checkSleepAndUpdateBounds(step_dt, i == collision_steps - 1);
            }
        }

        fn updateBroadPhase(w: *Self) !void {
            w.broad_phase.lockModifications();
            defer w.broad_phase.unlockModifications();
            const state = try w.broad_phase.updatePrepare(&w.bodies);
            w.broad_phase.updateFinalize(state);
        }

        /// 重力、累积的力和力矩、阻尼、陀螺力（上游 JobApplyGravity / MotionProperties::ApplyForceTorqueAndDragInternal）
        fn applyGravity(w: *Self, dt: f32, num_active: u32) void {
            const rows = w.bodies.rows.slice();
            const ms = w.bodies.motions.slice();
            const types = rows.items(.motion_type);
            const rotations = rows.items(.rotation);
            const flags = rows.items(.flags);
            for (ms.items(.body)[0..num_active], 0..) |id, m| {
                if (types[id.index] != .dynamic) continue;
                const rot = rotations[id.index];
                const dofs = ms.items(.allowed_dofs)[m];
                const lv = &ms.items(.linear_velocity)[m];
                const av = &ms.items(.angular_velocity)[m];
                if (flags[id.index].apply_gyroscopic_force) av.* = gyroscopic(av.*, rot, ms.items(.inertia_rotation)[m], ms.items(.inv_inertia_diagonal)[m], dt);
                const accel = math.scale(w.gravity, ms.items(.gravity_factor)[m]) + math.scale(ms.items(.force)[m], ms.items(.inv_mass)[m]);
                lv.* = bodies_impl.lockTranslation(lv.* + math.scale(accel, dt), dofs);
                av.* += math.scale(bodies_impl.worldInverseInertiaTimes(rot, ms.items(.inertia_rotation)[m], ms.items(.inv_inertia_diagonal)[m], dofs, ms.items(.torque)[m]), dt);
                // 阻尼 dv/dt = -c·v 的一阶近似：v₂ = v₁·(1 - c·dt)
                lv.* = math.scale(lv.*, @max(0, 1 - ms.items(.linear_damping)[m] * dt));
                av.* = math.scale(av.*, @max(0, 1 - ms.items(.angular_damping)[m] * dt));
                lv.* = bodies_impl.clampLength(lv.*, ms.items(.max_linear_velocity)[m]);
                av.* = bodies_impl.clampLength(av.*, ms.items(.max_angular_velocity)[m]);
            }
        }

        /// 辛欧拉：先转（角速度拆成轴和角），再按新速度平移（上游 JobIntegrateVelocity，连续碰撞检测是 P4d）
        fn integrateVelocity(w: *Self, dt: f32) void {
            const rows = w.bodies.rows.slice();
            const ms = w.bodies.motions.slice();
            const types = rows.items(.motion_type);
            for (ms.items(.body)[0..w.bodies.num_active], 0..) |id, m| {
                const i = id.index;
                const lv = &ms.items(.linear_velocity)[m];
                const av = &ms.items(.angular_velocity)[m];
                // 运动学物体不限速
                if (types[i] == .dynamic) {
                    lv.* = bodies_impl.clampLength(lv.*, ms.items(.max_linear_velocity)[m]);
                    av.* = bodies_impl.clampLength(av.*, ms.items(.max_angular_velocity)[m]);
                }
                const rot = &rows.items(.rotation)[i];
                rot.* = addRotationStep(rot.*, math.scale(av.*, dt));
                const delta = bodies_impl.lockTranslation(math.scale(lv.*, dt), ms.items(.allowed_dofs)[m]);
                rows.items(.position)[i] += math.cast(f64, delta);
            }
        }

        /// 更新包围盒；最后一个子步再检测睡眠、清掉累积的力（上游 CheckSleepAndUpdateBounds）。
        /// 没有接触时每个活动物体自成一个岛，按活动顺序处理；能睡的攒起来，最后按顺序入睡（和上游单线程的顺序一样）
        fn checkSleepAndUpdateBounds(w: *Self, dt: f32, is_last: bool) void {
            const active = w.bodies.activeBodies();
            w.scratch.clearRetainingCapacity();
            w.scratch.appendSliceAssumeCapacity(active);
            w.to_sleep.clearRetainingCapacity();
            const max_movement = w.settings.point_velocity_sleep_threshold * w.settings.time_before_sleep;
            for (w.scratch.items) |id| {
                w.bodies.updateBounds(id.index);
                if (!is_last) continue;
                const can_sleep = w.bodies.updateSleepState(id.index, dt, max_movement, w.settings.time_before_sleep);
                const m = w.bodies.rows.items(.motion)[id.index];
                w.bodies.motions.items(.force)[m] = @splat(0);
                w.bodies.motions.items(.torque)[m] = @splat(0);
                if (can_sleep and w.settings.allow_sleeping) w.to_sleep.appendAssumeCapacity(id);
            }
            // 通知宽相包围盒变了（会打乱数组）
            w.broad_phase.notifyBodiesAabbChanged(&w.bodies, w.scratch.items, false);
            w.bodies.deactivate(w.to_sleep.items);
        }
    };
}

/// 和上游 Vec3::IsNearZero 的默认阈值一样
const near_zero: f32 = 1.0e-12;

/// 旋转一小步：角速度乘时长拆成轴和角，做一个四元数乘上去再单位化（上游 Body::AddRotationStep）
fn addRotationStep(q: Quat, w_dt: Vec3) Quat {
    const len = math.length(w_dt);
    if (len <= 1.0e-6) return q;
    return Quat.fromAxisAngle(math.scale(w_dt, 1 / len), len).mul(q).normalize();
}

/// 陀螺力 T = -ω × Iω，一步欧拉后把角动量的大小拉回原来的，免得凭空加能量（上游 MotionProperties::ApplyGyroscopicForceInternal）
fn gyroscopic(av: Vec3, rot: Quat, inertia_rotation: Quat, inv_diag: Vec3, dt: f32) Vec3 {
    const local_inertia: Vec3 = .{
        if (inv_diag[0] == 0) 0 else 1 / inv_diag[0],
        if (inv_diag[1] == 0) 0 else 1 / inv_diag[1],
        if (inv_diag[2] == 0) 0 else 1 / inv_diag[2],
    };
    const to_world = rot.mul(inertia_rotation);
    const local_av = to_world.conjugate().rotate(av);
    const momentum = local_inertia * local_av;
    var new_momentum = momentum - math.scale(math.cross(local_av, momentum), dt);
    const len_sq = math.dot(new_momentum, new_momentum);
    new_momentum = if (len_sq > 0) math.scale(new_momentum, @sqrt(math.dot(momentum, momentum) / len_sq)) else @splat(0);
    return to_world.rotate(inv_diag * new_momentum);
}

// ─── 测试（自己和解析解比；和 C++ 版逐步对照在 oracle/compare.zig） ───

const testing = std.testing;
const Shape = @import("shape/root.zig").Shape;
const layers = broadphase.layers;

/// 对象层 0 静态、其它动；什么都不过滤
const TwoLayers = struct {
    pub fn broadPhaseLayer(_: TwoLayers, l: layers.ObjectLayer) layers.BroadPhaseLayer {
        return if (l == 0) 0 else 1;
    }
};
const TestWorld = World(TwoLayers, @TypeOf(layers.allow_all_pairs), @TypeOf(layers.allow_all_pairs));

fn initWorld(w: *TestWorld, max_bodies: u32) !void {
    try w.init(testing.allocator, testing.io, .{ .max_bodies = max_bodies }, .{}, layers.allow_all_pairs, layers.allow_all_pairs);
}

test "世界：自由落体和辛欧拉的解析解一样，子步、包围盒跟着动，静态物体不动" {
    const sphere = try Shape.create(testing.allocator, .{ .sphere = .{ .radius = 0.5 } });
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
    const box = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = .{ 1, 0.5, 0.25 } } });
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
    var ids = [_]BodyId{ spin, rest };
    w.removeBodies(&ids);
    try testing.expectEqual(@as(u32, 0), w.bodies.num_active);
    w.destroyBody(spin);
    w.destroyBody(rest);
}
