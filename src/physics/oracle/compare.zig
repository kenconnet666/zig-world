//! 移植版（physics）和 C++ 版 Jolt（jolt）逐步对照：同样的场景两边各跑一遍，每步比
//! 活动物体的顺序（逐个相同）、位姿和速度（允许浮点误差：Jolt 的三角函数是自己的多项式近似、编译器可能用 FMA）。
//! 移植完成、删掉 C++ 版时一起删。
const std = @import("std");
const math = @import("math");
const jolt = @import("jolt");
const physics = @import("physics");
const Shape = physics.shape.Shape;
const BodyId = physics.BodyId;
const testing = std.testing;
const gpa = testing.allocator;

// ─── 层：按 jolt.WorldDesc 的同一套表实现三个过滤器 ───

const Layers = struct {
    desc: *const jolt.WorldDesc,

    pub fn broadPhaseLayer(l: Layers, layer: u16) u8 {
        return l.desc.broad_phase_of_layer[layer];
    }
};

const PairFilter = struct {
    desc: *const jolt.WorldDesc,

    pub fn shouldCollide(f: PairFilter, a: u16, b: u16) bool {
        return (f.desc.collision_masks[a] >> @intCast(b)) & 1 != 0 or (f.desc.collision_masks[b] >> @intCast(a)) & 1 != 0;
    }
};

/// 对象层和宽相层能碰：这个宽相层里有一个对象层和它能碰（和 ObjectVsBroadPhaseLayerFilterTable 的建表方法一样）
const ObjectVsBpFilter = struct {
    desc: *const jolt.WorldDesc,

    pub fn shouldCollide(f: ObjectVsBpFilter, layer: u16, bp: u8) bool {
        const pairs: PairFilter = .{ .desc = f.desc };
        for (0..f.desc.layer_count) |other| {
            if (f.desc.broad_phase_of_layer[other] == bp and pairs.shouldCollide(layer, @intCast(other))) return true;
        }
        return false;
    }
};

const ZigWorld = physics.World(Layers, ObjectVsBpFilter, PairFilter);

fn shapeOf(d: jolt.BodyDesc) !*Shape {
    const s = d.size;
    return switch (d.shape) {
        .box => Shape.create(gpa, .{ .box = .{ .half_extent = s, .convex_radius = @min(0.05, @min(s[0], @min(s[1], s[2]))) } }),
        .sphere => Shape.create(gpa, .{ .sphere = .{ .radius = s[0] } }),
        .capsule => Shape.create(gpa, .{ .capsule = .{ .half_height = s[0], .radius = s[1] } }),
        .cylinder => Shape.create(gpa, .{ .cylinder = .{ .half_height = s[0], .radius = s[1], .convex_radius = @min(0.05, @min(s[0], s[1])) } }),
        .grid_mesh => gridMesh(s[0], @intFromFloat(s[1])),
    };
}

/// y = 0 的平面网格（和 jolt.cpp 的 JW_SHAPE_GRID_MESH 一样的顶点和三角形顺序）
fn gridMesh(h: f32, n: u32) !*Shape {
    const mesh = physics.shape.mesh;
    const vertices = try gpa.alloc([3]f32, (n + 1) * (n + 1));
    defer gpa.free(vertices);
    for (0..n + 1) |j| for (0..n + 1) |i| {
        vertices[j * (n + 1) + i] = .{ -h + 2 * h * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)), 0, -h + 2 * h * @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(n)) };
    };
    const triangles = try gpa.alloc(mesh.IndexedTriangle, 2 * n * n);
    defer gpa.free(triangles);
    for (0..n) |j| for (0..n) |i| {
        const a: u32 = @intCast(j * (n + 1) + i);
        const c = a + n + 1;
        triangles[2 * (j * n + i)] = .{ .idx = .{ a, c, c + 1 } };
        triangles[2 * (j * n + i) + 1] = .{ .idx = .{ a, c + 1, a + 1 } };
    };
    return Shape.create(gpa, .{ .mesh = .{ .vertices = vertices, .triangles = triangles } });
}

fn settingsOf(d: jolt.BodyDesc, shape: *Shape) physics.body.CreationSettings {
    return .{
        .shape = shape,
        .position = d.position,
        .rotation = math.Quat.fromArray(d.rotation).normalize(),
        .linear_velocity = d.linear_velocity,
        .angular_velocity = d.angular_velocity,
        .motion_type = switch (d.motion) {
            .static => .static,
            .kinematic => .kinematic,
            .dynamic => .dynamic,
        },
        .object_layer = d.layer,
        .friction = d.friction,
        .restitution = d.restitution,
        .motion_quality = if (d.linear_cast) .linear_cast else .discrete,
        .is_sensor = d.is_sensor,
        .enhanced_internal_edge_removal = d.enhanced_internal_edge_removal,
        .override_mass_properties = if (d.mass > 0) .calculate_inertia else .calculate_mass_and_inertia,
        .mass_properties_override = .{ .mass = d.mass },
    };
}

/// 一个约束：设置和两个物体在 bodies 里的下标（body1 是 null 时固定到世界）
const ConstraintSpec = struct {
    desc: jolt.ConstraintDesc,
    body1: ?usize,
    body2: usize,
};

fn springOf(s: jolt.Spring) physics.constraints.SpringSettings {
    return .{ .mode = @enumFromInt(s.mode), .frequency_or_stiffness = s.frequency_or_stiffness, .damping = s.damping };
}

/// jolt.ConstraintDesc 换成移植版的设置
fn constraintOf(d: jolt.ConstraintDesc) physics.constraints.ConstraintSettings {
    const space: physics.constraints.Space = if (d.world_space) .world_space else .local_to_body_com;
    return .{
        .priority = d.priority,
        .num_velocity_steps_override = d.num_velocity_steps,
        .num_position_steps_override = d.num_position_steps,
        .kind = switch (d.type) {
            .fixed => .{ .fixed = .{ .space = space, .auto_detect_point = d.auto_detect_point, .point1 = d.point1, .axis_x1 = d.axis_x1, .axis_y1 = d.axis_y1, .point2 = d.point2, .axis_x2 = d.axis_x2, .axis_y2 = d.axis_y2 } },
            .point => .{ .point = .{ .space = space, .point1 = d.point1, .point2 = d.point2 } },
            .distance => .{ .distance = .{ .space = space, .point1 = d.point1, .point2 = d.point2, .min_distance = d.limit_min, .max_distance = d.limit_max, .limits_spring = springOf(d.limits_spring) } },
            .hinge => .{ .hinge = .{ .space = space, .point1 = d.point1, .hinge_axis1 = d.axis_x1, .normal_axis1 = d.axis_y1, .point2 = d.point2, .hinge_axis2 = d.axis_x2, .normal_axis2 = d.axis_y2, .limits_min = d.limit_min, .limits_max = d.limit_max, .limits_spring = springOf(d.limits_spring), .max_friction_torque = d.max_friction, .motor = motorOf(d) } },
            .cone => .{ .cone = .{ .space = space, .point1 = d.point1, .twist_axis1 = d.axis_x1, .point2 = d.point2, .twist_axis2 = d.axis_x2, .half_cone_angle = d.half_cone_angle } },
            .swing_twist => .{ .swing_twist = .{ .space = space, .position1 = d.point1, .twist_axis1 = d.axis_x1, .plane_axis1 = d.axis_y1, .position2 = d.point2, .twist_axis2 = d.axis_x2, .plane_axis2 = d.axis_y2, .swing_type = @enumFromInt(d.swing_type), .normal_half_cone_angle = d.half_cone_angle, .plane_half_cone_angle = d.plane_half_cone_angle, .twist_min_angle = d.twist_min, .twist_max_angle = d.twist_max, .max_friction_torque = d.max_friction, .swing_motor = motorOf(d), .twist_motor = motorOf(d) } },
            .six_dof => .{ .six_dof = .{ .space = space, .position1 = d.point1, .axis_x1 = d.axis_x1, .axis_y1 = d.axis_y1, .position2 = d.point2, .axis_x2 = d.axis_x2, .axis_y2 = d.axis_y2, .swing_type = @enumFromInt(d.swing_type), .max_friction = d.dof_max_friction, .limit_min = d.dof_limit_min, .limit_max = d.dof_limit_max, .limits_spring = @splat(springOf(d.limits_spring)), .motor = @splat(motorOf(d)) } },
            .slider => .{ .slider = .{ .space = space, .auto_detect_point = d.auto_detect_point, .point1 = d.point1, .slider_axis1 = d.axis_x1, .normal_axis1 = d.axis_y1, .point2 = d.point2, .slider_axis2 = d.axis_x2, .normal_axis2 = d.axis_y2, .limits_min = d.limit_min, .limits_max = d.limit_max, .limits_spring = springOf(d.limits_spring), .max_friction_force = d.max_friction, .motor = motorOf(d) } },
        },
    };
}

fn motorOf(d: jolt.ConstraintDesc) physics.constraints.MotorSettings {
    return .{ .spring = springOf(d.motor_spring), .min_force_limit = d.motor_min_force, .max_force_limit = d.motor_max_force, .min_torque_limit = d.motor_min_torque, .max_torque_limit = d.motor_max_torque };
}

/// 建好之后设马达状态和目标（和 jolt.cpp 里一样的顺序）
fn applyMotor(c: *physics.constraints.Constraint, d: jolt.ConstraintDesc) void {
    const state: physics.constraints.MotorState = @enumFromInt(d.motor_state);
    switch (c.joint) {
        .hinge => |*h| {
            h.setMotorState(state);
            h.target_angular_velocity = d.target_velocity;
            h.setTargetAngle(d.target_position);
        },
        .slider => |*s| {
            s.setMotorState(state);
            s.target_velocity = d.target_velocity;
            s.setTargetPosition(d.target_position);
        },
        .swing_twist => |*s| {
            s.setSwingMotorState(state);
            s.setTwistMotorState(@enumFromInt(d.twist_motor_state));
            s.target_angular_velocity = d.target_angular_velocity;
            s.setTargetOrientationCS(math.Quat.fromArray(d.target_orientation));
        },
        .six_dof => |*s| {
            for (d.dof_motor_state, 0..) |m, i| s.setMotorState(@enumFromInt(i), @enumFromInt(m));
            s.target_velocity = d.dof_target_velocity;
            s.target_position = d.dof_target_position;
            s.target_angular_velocity = d.target_angular_velocity;
            s.setTargetOrientationCS(math.Quat.fromArray(d.target_orientation));
        },
        else => {},
    }
}

const Scenario = struct {
    desc: jolt.WorldDesc,
    bodies: []const jolt.BodyDesc,
    constraints: []const ConstraintSpec = &.{},
    steps: u32,
    dt: f32 = 1.0 / 60.0,
    collision_steps: u32 = 1,
    /// 位置允许的最大偏差（米）和 1 - |q₁·q₂| 的上限
    tolerance: f64 = 1e-4,
    /// 线速度、角速度允许的最大偏差（m/s、rad/s）；null 时和 tolerance 一样
    velocity_tolerance: ?f64 = null,
    /// 每步比接触事件（种类、子形状对、传感器逐个相同，法线和穿透深度按容差）
    contact_events: bool = false,
};

/// 一步的接触事件：C++ 版按回调顺序记的排成和移植版 drain 一样的顺序再逐个比；返回这一步的事件数
fn compareContactEvents(step: usize, cw: *jolt.World, events: *physics.constraints.ContactEvents) !usize {
    var buf: [1024]jolt.ContactEvent = undefined;
    const n = cw.takeContactEvents(&buf);
    try testing.expect(n <= buf.len);
    const cs = buf[0..n];
    std.sort.pdq(jolt.ContactEvent, cs, {}, struct {
        fn lt(_: void, a: jolt.ContactEvent, b: jolt.ContactEvent) bool {
            if (a.kind != b.kind) return a.kind < b.kind;
            if (a.body1 != b.body1) return a.body1 < b.body1;
            if (a.body2 != b.body2) return a.body2 < b.body2;
            if (a.sub1 != b.sub1) return a.sub1 < b.sub1;
            return a.sub2 < b.sub2;
        }
    }.lt);
    const zs = events.drain();
    defer events.clear();
    try testing.expectEqual(@as(u32, 0), events.dropped.load(.monotonic));
    errdefer {
        std.debug.print("step {d}: contact events differ\n jolt:", .{step});
        for (cs) |c| std.debug.print(" ({d} {d}/{x} {d}/{x} n {any} d {d} s {d})", .{ c.kind, c.body1 & 0x7fffff, c.sub1, c.body2 & 0x7fffff, c.sub2, c.normal, c.penetration_depth, c.is_sensor });
        std.debug.print("\n zig: ", .{});
        for (zs) |z| std.debug.print(" ({d} {d}/{x} {d}/{x} n {any} d {d} s {})", .{ @intFromEnum(z.kind), z.pair.body1 & 0x7fffff, z.pair.sub1, z.pair.body2 & 0x7fffff, z.pair.sub2, z.normal, z.penetration_depth, z.is_sensor });
        std.debug.print("\n", .{});
    }
    try testing.expectEqual(cs.len, zs.len);
    for (cs, zs) |c, z| {
        try testing.expectEqual(c.kind, @intFromEnum(z.kind));
        try testing.expectEqual(c.body1, z.pair.body1);
        try testing.expectEqual(c.sub1, z.pair.sub1);
        try testing.expectEqual(c.body2, z.pair.body2);
        try testing.expectEqual(c.sub2, z.pair.sub2);
        try testing.expectEqual(c.is_sensor != 0, z.is_sensor);
        // 持续的接触是新算的还是从缓存抄的（法线跟着物体 2 转、深度按接触点估）取决于相对位姿变化的阈值，
        // 慢慢转的静止物体在两边可能差一步（旋转差 1e-7 量级就够），所以只对添加事件（一定是新算的）比几何
        if (c.kind != 0) continue;
        const zn: [3]f32 = z.normal;
        for (0..3) |k| try testing.expectApproxEqAbs(c.normal[k], zn[k], 1e-3);
        try testing.expectApproxEqAbs(c.penetration_depth, z.penetration_depth, 1e-3);
    }
    return n;
}

/// 整个过程里的最大偏差和最后的活动物体数
const Report = struct {
    position: f64 = 0,
    rotation: f64 = 0,
    linear: f64 = 0,
    angular: f64 = 0,
    active_at_end: usize = 0,
    /// 比过的接触事件总数
    contact_events: usize = 0,
};

/// 两边同样的世界：物体按同样的顺序建，编号一样。desc 要比 Worlds 活得久（过滤器引用它）
const Worlds = struct {
    cw: *jolt.World,
    zw: ZigWorld,
    cids: []jolt.Body,
    zids: []BodyId,

    fn init(ws: *Worlds, desc: *const jolt.WorldDesc, bodies: []const jolt.BodyDesc) !void {
        try jolt.init(.{ .allocator = gpa, .worker_threads = 0 });
        errdefer jolt.deinit();
        ws.cw = try jolt.World.create(desc.*);
        errdefer ws.cw.destroy();
        const n = bodies.len;
        ws.cids = try gpa.alloc(jolt.Body, n);
        errdefer gpa.free(ws.cids);
        try testing.expectEqual(n, ws.cw.addBodies(bodies, ws.cids));

        try ws.zw.init(gpa, testing.io, .{ .max_bodies = desc.max_bodies, .num_broad_phase_layers = desc.broad_phase_layer_count }, .{ .desc = desc }, .{ .desc = desc }, .{ .desc = desc });
        errdefer ws.zw.deinit();
        ws.zw.gravity = desc.gravity;
        ws.zids = try gpa.alloc(BodyId, n);
        errdefer gpa.free(ws.zids);
        // 和 jw_world_add_bodies 一样：按顺序建，静态的一批不唤醒，其余的一批唤醒
        var fixed: std.ArrayList(BodyId) = .empty;
        defer fixed.deinit(gpa);
        var moving: std.ArrayList(BodyId) = .empty;
        defer moving.deinit(gpa);
        for (bodies, ws.zids) |d, *id| {
            const shape = try shapeOf(d);
            defer shape.release();
            id.* = try ws.zw.createBody(settingsOf(d, shape));
            try (if (d.motion == .static) &fixed else &moving).append(gpa, id.*);
        }
        try ws.zw.addBodies(fixed.items, .dont_activate);
        try ws.zw.addBodies(moving.items, .activate);
        // 编号（下标 + 序号）两边一样
        for (ws.cids, ws.zids) |c, z| try testing.expectEqual(@intFromEnum(c), z.raw());
    }

    fn deinit(ws: *Worlds) void {
        gpa.free(ws.zids);
        ws.zw.deinit();
        gpa.free(ws.cids);
        ws.cw.destroy();
        jolt.deinit();
    }
};

/// 两边各建一个世界跑同样的场景，每步比较
fn run(s: Scenario) !Report {
    var ws: Worlds = undefined;
    try ws.init(&s.desc, s.bodies);
    defer ws.deinit();
    const cw = ws.cw;
    const zw = &ws.zw;
    const cids = ws.cids;
    const zids = ws.zids;
    const n = s.bodies.len;
    for (s.constraints) |c| {
        _ = try cw.addConstraint(c.desc, if (c.body1) |i| cids[i] else .invalid, cids[c.body2]);
        const id = try zw.addConstraint(constraintOf(c.desc), if (c.body1) |i| zids[i] else .invalid, zids[c.body2]);
        applyMotor(zw.constraint(id).?, c.desc);
    }

    const c_active = try gpa.alloc(jolt.Body, n);
    defer gpa.free(c_active);
    const positions = try gpa.alloc([3]f64, n);
    defer gpa.free(positions);
    const rotations = try gpa.alloc([4]f32, n);
    defer gpa.free(rotations);
    const linear = try gpa.alloc([3]f32, n);
    defer gpa.free(linear);
    const angular = try gpa.alloc([3]f32, n);
    defer gpa.free(angular);

    var events = try physics.constraints.ContactEvents.init(gpa, 1024);
    defer events.deinit(gpa);
    if (s.contact_events) {
        cw.recordContacts();
        zw.setContactListener(events.listener());
    }

    var worst: Report = .{};
    for (0..s.steps) |step| {
        try cw.step(s.dt, s.collision_steps);
        try zw.step(s.dt, s.collision_steps);
        if (s.contact_events) worst.contact_events += try compareContactEvents(step, cw, &events);

        // 活动物体：个数和顺序都一样（唤醒排末尾、入睡用最后一个填洞）
        const na = cw.activeBodies(c_active);
        const za = zw.bodies.activeBodies();
        if (na != za.len) {
            std.debug.print("step {d}: active count jolt {d} zig {d}\n", .{ step, na, za.len });
            return error.ActiveCountMismatch;
        }
        for (c_active[0..na], za) |c, z| if (@intFromEnum(c) != z.raw()) {
            std.debug.print("step {d}: active order differs\n jolt:", .{step});
            for (c_active[0..na]) |x| std.debug.print(" {d}", .{@intFromEnum(x) & 0x7fffff});
            std.debug.print("\n zig: ", .{});
            for (za) |x| std.debug.print(" {d}", .{x.index});
            std.debug.print("\n", .{});
            return error.ActiveOrderMismatch;
        };

        _ = cw.poses(cids, positions, rotations);
        _ = cw.velocities(cids, linear, angular);
        // 偏差最大的物体（超差时报出来，好查是哪个约束 / 场景里的哪个物体）
        var worst_body: usize = 0;
        var worst_body_dev: f64 = 0;
        for (zids, positions, rotations, linear, angular, 0..) |id, p, r, lv, av, bi| {
            const zp: [3]f64 = zw.position(id);
            const zr: [4]f32 = zw.rotation(id).v;
            const zl: [3]f32 = zw.linearVelocity(id);
            const zav: [3]f32 = zw.angularVelocity(id);
            var dev: f64 = 0;
            for (0..3) |k| {
                worst.position = @max(worst.position, @abs(zp[k] - p[k]));
                worst.linear = @max(worst.linear, @abs(@as(f64, zl[k]) - lv[k]));
                worst.angular = @max(worst.angular, @abs(@as(f64, zav[k]) - av[k]));
                dev = @max(dev, @abs(zp[k] - p[k]), @abs(@as(f64, zav[k]) - av[k]) * 0.01);
            }
            if (dev > worst_body_dev) {
                worst_body_dev = dev;
                worst_body = bi;
            }
            const dot = @as(f64, zr[0]) * r[0] + @as(f64, zr[1]) * r[1] + @as(f64, zr[2]) * r[2] + @as(f64, zr[3]) * r[3];
            worst.rotation = @max(worst.rotation, 1 - @abs(dot));
        }
        const vt = s.velocity_tolerance orelse s.tolerance;
        if (worst.position > s.tolerance or worst.rotation > s.tolerance or worst.linear > vt or worst.angular > vt) {
            std.debug.print("step {d}: deviation too large {any}, worst body {d}\n", .{ step, worst, worst_body });
            return error.Diverged;
        }
        worst.active_at_end = na;
    }
    return worst;
}

/// 随机形状、位姿、速度的物体，摆在格子上互不相碰。
/// 格点加随机偏移：规整的格子里各轴跨度只差浮点噪声，建树时按哪个轴分取决于包围盒的最后一位
///（Jolt 的 C++ 开了 FMA，和我们差一个 ulp 很常见），活动顺序就对不上
fn randomBodies(buf: []jolt.BodyDesc, seed: u64, max_speed: f32, max_spin: f32) void {
    var prng: std.Random.DefaultPrng = .init(seed);
    const rnd = prng.random();
    const side: usize = @intFromFloat(@ceil(std.math.cbrt(@as(f64, @floatFromInt(buf.len)))));
    for (buf, 0..) |*d, i| {
        const axis = math.normalize(math.Vec3{ rnd.float(f32) - 0.5, rnd.float(f32) - 0.5, rnd.float(f32) - 0.5 });
        const q = math.Quat.fromAxisAngle(axis, rnd.float(f32) * 6.28);
        const shape: jolt.Shape = @enumFromInt(i % 4);
        d.* = .{
            .position = .{
                @as(f64, @floatFromInt((i % side) * 10)) + (rnd.float(f64) - 0.5) * 4,
                @as(f64, @floatFromInt((i / side % side) * 10)) + (rnd.float(f64) - 0.5) * 4,
                @as(f64, @floatFromInt(i / (side * side) * 10)) + (rnd.float(f64) - 0.5) * 4,
            },
            .rotation = q.v,
            .linear_velocity = .{ (rnd.float(f32) - 0.5) * 2 * max_speed, (rnd.float(f32) - 0.5) * 2 * max_speed, (rnd.float(f32) - 0.5) * 2 * max_speed },
            .angular_velocity = .{ (rnd.float(f32) - 0.5) * 2 * max_spin, (rnd.float(f32) - 0.5) * 2 * max_spin, (rnd.float(f32) - 0.5) * 2 * max_spin },
            .shape = shape,
            .size = switch (shape) {
                .box => .{ 0.2 + rnd.float(f32), 0.2 + rnd.float(f32), 0.2 + rnd.float(f32) },
                .sphere => .{ 0.2 + rnd.float(f32), 0, 0 },
                else => .{ 0.2 + rnd.float(f32), 0.2 + rnd.float(f32) * 0.5, 0 },
            },
            .motion = if (i % 7 == 6) .kinematic else .dynamic,
        };
    }
}

/// 谁也不和谁碰（P4c 之前只对照积分）
const no_collisions: jolt.WorldDesc = .{ .max_bodies = 1024, .collision_masks = @splat(0) };

test "对照：随机形状自由落体加旋转（含运动学物体），两秒内位姿和速度一致" {
    var bodies: [64]jolt.BodyDesc = undefined;
    randomBodies(&bodies, 1, 5, 6);
    _ = try run(.{ .desc = no_collisions, .bodies = &bodies, .steps = 120 });
}

test "对照：一帧两个子步、帧长 1/30" {
    var bodies: [40]jolt.BodyDesc = undefined;
    randomBodies(&bodies, 2, 3, 3);
    _ = try run(.{ .desc = no_collisions, .bodies = &bodies, .steps = 60, .dt = 1.0 / 30.0, .collision_steps = 2 });
}

test "对照：没有重力时慢的物体陆续入睡，活动顺序一步步一样" {
    var desc = no_collisions;
    desc.gravity = .{ 0, 0, 0 };
    var bodies: [50]jolt.BodyDesc = undefined;
    // 速度 0～0.12 m/s：一半左右在阈值以下，阻尼让快的也慢慢停下
    randomBodies(&bodies, 3, 0.07, 0.05);
    for (&bodies) |*d| d.motion = .dynamic;
    const r = try run(.{ .desc = desc, .bodies = &bodies, .steps = 240 });
    // 真的有物体睡了，也还有没睡的（入睡和填洞都走到了）
    try testing.expect(r.active_at_end > 0 and r.active_at_end < bodies.len);
}

test "对照：静态物体、给定质量" {
    var bodies: [20]jolt.BodyDesc = undefined;
    randomBodies(&bodies, 4, 2, 2);
    for (bodies[0..5]) |*d| {
        d.motion = .static;
        d.layer = jolt.Layer.static;
    }
    for (bodies[5..10]) |*d| d.mass = 3;
    _ = try run(.{ .desc = no_collisions, .bodies = &bodies, .steps = 90 });
}

// ─── 有碰撞的场景（P4c） ───

/// 静态地面（顶面在 y = 0）
const ground: jolt.BodyDesc = .{ .position = .{ 0, -1, 0 }, .size = .{ 50, 1, 50 }, .motion = .static, .layer = jolt.Layer.static };

test "对照：球落到地面上停稳、入睡" {
    const bodies = [_]jolt.BodyDesc{ ground, .{ .position = .{ 0, 3, 0 }, .shape = .sphere, .size = .{ 0.5, 0, 0 } } };
    // 实测最大偏差：位置 3e-7 米、速度 5e-7 m/s
    const r = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .steps = 180, .tolerance = 1e-5, .contact_events = true });
    try testing.expectEqual(0, r.active_at_end);
}

test "对照：弹性球弹几下" {
    var ball: jolt.BodyDesc = .{ .position = .{ 0, 4, 0 }, .shape = .sphere, .size = .{ 0.5, 0, 0 }, .restitution = 0.8 };
    ball.linear_velocity = .{ 1, 0, 0 };
    const bodies = [_]jolt.BodyDesc{ ground, ball };
    // 实测最大偏差：位置 8e-7 米、速度 2e-6 m/s
    _ = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .steps = 180, .tolerance = 1e-5, .contact_events = true });
}

test "对照：斜着的盒子、胶囊、圆柱落地翻倒停稳" {
    var bodies: [7]jolt.BodyDesc = undefined;
    bodies[0] = ground;
    const shapes = [_]jolt.Shape{ .box, .capsule, .cylinder, .box, .capsule, .cylinder };
    for (bodies[1..], shapes, 0..) |*d, sh, i| {
        const q = math.Quat.fromAxisAngle(math.normalize(math.Vec3{ 1, 0.3, 0.5 }), 0.7 + @as(f32, @floatFromInt(i)) * 0.4);
        d.* = .{ .position = .{ @as(f64, @floatFromInt(i)) * 3 - 7.5, 2, 0 }, .rotation = q.v, .shape = sh, .size = if (sh == .box) .{ 0.6, 0.3, 0.4 } else .{ 0.4, 0.3, 0 }, .friction = 0.5 };
    }
    // 翻倒时接触点来回变，浮点误差会被放大：实测位置 3e-5 米、线速度 5e-4 m/s、角速度 1.3e-3 rad/s
    const r = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .steps = 240, .tolerance = 1e-4, .velocity_tolerance = 1e-2, .contact_events = true });
    try testing.expectEqual(0, r.active_at_end);
}

test "对照：高速子弹（线性扫掠）打薄墙和动态方块" {
    var bodies: [14]jolt.BodyDesc = undefined;
    bodies[0] = ground;
    // 薄墙：x = 0，z 在 -4～4
    bodies[1] = .{ .position = .{ 0, 2, 0 }, .size = .{ 0.05, 2, 4 }, .motion = .static, .layer = jolt.Layer.static };
    // 墙外侧的两个方块靶子
    bodies[2] = .{ .position = .{ 4, 0.5, 5.5 }, .size = .{ 0.5, 0.5, 0.5 } };
    bodies[3] = .{ .position = .{ 4, 1.55, 5.5 }, .size = .{ 0.5, 0.5, 0.5 } };
    var prng: std.Random.DefaultPrng = .init(7);
    const rnd = prng.random();
    for (bodies[4..], 0..) |*d, i| {
        const zs = [_]f64{ -3, -1, 1, 3, 5.5 };
        d.* = .{
            .position = .{ -10 - rnd.float(f64), 0.5 + rnd.float(f64) * 2, zs[i % zs.len] + (rnd.float(f64) - 0.5) * 0.4 },
            .linear_velocity = .{ 150 + rnd.float(f32) * 150, (rnd.float(f32) - 0.5) * 4, 0 },
            .angular_velocity = .{ rnd.float(f32) * 10, rnd.float(f32) * 10, rnd.float(f32) * 10 },
            .shape = if (i % 2 == 0) .sphere else .box,
            .size = if (i % 2 == 0) .{ 0.1, 0, 0 } else .{ 0.1, 0.1, 0.1 },
            .linear_cast = true,
            .restitution = if (i % 3 == 0) 0.5 else 0,
        };
    }
    // 实测：第一次撞上时位置差 1e-8 米，速度差 1.7e-4 m/s（300 m/s 的 6e-7）、角速度差 3.6e-3 rad/s
    //（小子弹惯量小，撞上后角速度直接到上限；接触点来自 EPA 扫掠，迭代到 1e-4 的容差就停，两边舍入不同差在这个量级）；
    // 60 步内位置 8e-4 米、线速度 6.6e-3 m/s、角速度 6e-2 rad/s
    _ = try run(.{ .desc = .{ .max_bodies = 32 }, .bodies = &bodies, .steps = 60, .tolerance = 2e-3, .velocity_tolerance = 0.1, .contact_events = true });
}

test "对照：穿过传感器（静态传感器不挡、动态传感器穿过地面）" {
    var bodies: [6]jolt.BodyDesc = undefined;
    bodies[0] = ground;
    bodies[1] = .{ .position = .{ 0, 3, 0 }, .size = .{ 2, 0.5, 2 }, .motion = .static, .layer = jolt.Layer.static, .is_sensor = true };
    for (bodies[2..5], 0..) |*d, i| d.* = .{ .position = .{ @as(f64, @floatFromInt(i)) - 1, 6, 0.3 }, .size = .{ 0.3, 0.3, 0.3 } };
    bodies[5] = .{ .position = .{ 5, 2, 0 }, .shape = .sphere, .size = .{ 0.5, 0, 0 }, .is_sensor = true };
    // 实测：位置 2e-6 米、速度 2e-6 m/s
    _ = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .steps = 120, .tolerance = 1e-5, .contact_events = true });
}

test "对照：一小堆方块" {
    var bodies: [21]jolt.BodyDesc = undefined;
    bodies[0] = ground;
    var prng: std.Random.DefaultPrng = .init(42);
    const rnd = prng.random();
    for (bodies[1..], 0..) |*d, i| d.* = .{
        .position = .{ rnd.float(f64) * 2 - 1, 1 + @as(f64, @floatFromInt(i)) * 0.6, rnd.float(f64) * 2 - 1 },
        .rotation = math.Quat.fromAxisAngle(.{ 0, 1, 0 }, rnd.float(f32) * 3).v,
        .size = .{ 0.25, 0.25, 0.25 },
    };
    // 堆叠是混沌的：偏差从浮点误差起指数增长（实测 30 步 2e-7 米、60 步 6e-6 米 / 角速度 1.6e-3、90 步 7.6e-4 米），
    // 活动顺序 100 步内每步都一样。只比前 60 步
    _ = try run(.{ .desc = .{ .max_bodies = 64 }, .bodies = &bodies, .steps = 60, .tolerance = 1e-4, .velocity_tolerance = 1e-2, .contact_events = true });
}

test "对照：点约束的链子从水平摆下" {
    // 8 节方块水平排开，第一节挂在世界上，相邻两节在接缝处用点约束连着
    var bodies: [8]jolt.BodyDesc = undefined;
    var specs: [8]ConstraintSpec = undefined;
    for (&bodies, &specs, 0..) |*b, *c, i| {
        const x: f64 = @as(f64, @floatFromInt(i)) * 0.5 + 0.25;
        b.* = .{ .position = .{ x, 5, 0 }, .size = .{ 0.2, 0.05, 0.05 }, .angular_velocity = .{ 0, 0.1 * @as(f32, @floatFromInt(i)), 0 } };
        const joint: [3]f64 = .{ x - 0.25, 5, 0 };
        c.* = .{ .desc = .{ .type = .point, .point1 = joint, .point2 = joint }, .body1 = if (i == 0) null else i - 1, .body2 = i };
    }
    // 实测：120 步内位置 1.5e-6 米、线速度 7.6e-6、角速度 4.5e-5
    _ = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .constraints = &specs, .steps = 120, .tolerance = 1e-5, .velocity_tolerance = 1e-3 });
}

test "对照：距离约束（硬杆、只限最大的绳子、软弹簧）和固定约束（焊在一起的两个盒子落地、焊在世界上）" {
    var bodies: [8]jolt.BodyDesc = undefined;
    bodies[0] = ground;
    // 硬杆：世界点 (-4, 6, 0) 到球，球带初速度绕着转
    bodies[1] = .{ .position = .{ -3, 6, 0 }, .shape = .sphere, .size = .{ 0.2, 0, 0 }, .linear_velocity = .{ 0, 0, 2 } };
    // 绳子：最长 1.5，盒子从支点下 0.5 米处落下绷紧
    bodies[2] = .{ .position = .{ 0, 5.5, 0 }, .size = .{ 0.2, 0.2, 0.2 } };
    // 软弹簧：频率 2 Hz、阻尼 0.3，挂着上下弹
    bodies[3] = .{ .position = .{ 3, 5, 0 }, .size = .{ 0.2, 0.2, 0.2 } };
    // 焊在一起的两个盒子（斜着落地）
    bodies[4] = .{ .position = .{ 6, 2, 0 }, .rotation = math.Quat.fromAxisAngle(.{ 0, 0, 1 }, 0.4).v, .size = .{ 0.3, 0.3, 0.3 } };
    bodies[5] = .{ .position = .{ 6.6, 2.2, 0.1 }, .size = .{ 0.2, 0.4, 0.2 } };
    // 焊在世界上的盒子（自动取锚点），另一个盒子砸在它上面
    bodies[6] = .{ .position = .{ -6, 3, 0 }, .size = .{ 0.5, 0.1, 0.5 } };
    bodies[7] = .{ .position = .{ -6, 4, 0.1 }, .size = .{ 0.2, 0.2, 0.2 } };
    const specs = [_]ConstraintSpec{
        .{ .desc = .{ .type = .distance, .point1 = .{ -4, 6, 0 }, .point2 = .{ -3, 6, 0 } }, .body1 = null, .body2 = 1 },
        .{ .desc = .{ .type = .distance, .point1 = .{ 0, 6, 0 }, .point2 = .{ 0, 5.5, 0 }, .limit_min = 0, .limit_max = 1.5 }, .body1 = null, .body2 = 2 },
        .{ .desc = .{ .type = .distance, .point1 = .{ 3, 6, 0 }, .point2 = .{ 3, 5, 0 }, .limits_spring = .{ .frequency_or_stiffness = 2, .damping = 0.3 } }, .body1 = null, .body2 = 3 },
        .{ .desc = .{ .type = .fixed, .auto_detect_point = true }, .body1 = 4, .body2 = 5 },
        .{ .desc = .{ .type = .fixed, .auto_detect_point = true }, .body1 = null, .body2 = 6 },
    };
    // 实测：120 步内位置 1.3e-6 米、线速度 4.8e-5、角速度 2.2e-4（焊着的盒子落地碰撞），入睡顺序一样
    _ = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .constraints = &specs, .steps = 120, .tolerance = 1e-5, .velocity_tolerance = 1e-3 });
}

test "对照：铰链（限位的摆、带摩擦的门、速度马达、位置马达、两节铰链臂）" {
    const pi = std.math.pi;
    var bodies: [6]jolt.BodyDesc = undefined;
    // 摆：绕 z 轴，限在 ±45°，从水平放下会撞到限位
    bodies[0] = .{ .position = .{ -6, 5, 0 }, .size = .{ 0.5, 0.05, 0.05 } };
    // 门：绕竖直轴，给初始角速度，摩擦让它停下
    bodies[1] = .{ .position = .{ -2, 5, 0.5 }, .size = .{ 0.05, 0.5, 0.5 }, .angular_velocity = .{ 0, 3, 0 }, .linear_velocity = .{ -1.5, 0, 0 } };
    // 速度马达驱动的风车（力矩有上限）
    bodies[2] = .{ .position = .{ 2, 5, 0 }, .size = .{ 0.6, 0.05, 0.05 } };
    // 位置马达把臂转到 60°（弹簧 3 Hz）
    bodies[3] = .{ .position = .{ 6.5, 5, 0 }, .size = .{ 0.5, 0.05, 0.05 } };
    // 两节臂：第二节铰在第一节末端
    bodies[4] = .{ .position = .{ 0.5, 8, 0 }, .size = .{ 0.5, 0.05, 0.05 } };
    bodies[5] = .{ .position = .{ 1.5, 8, 0 }, .size = .{ 0.5, 0.05, 0.05 }, .angular_velocity = .{ 0, 0, 1 } };
    const z: [3]f32 = .{ 0, 0, 1 };
    const x: [3]f32 = .{ 1, 0, 0 };
    const y: [3]f32 = .{ 0, 1, 0 };
    const specs = [_]ConstraintSpec{
        .{ .desc = .{ .type = .hinge, .point1 = .{ -6.5, 5, 0 }, .point2 = .{ -6.5, 5, 0 }, .axis_x1 = z, .axis_y1 = x, .axis_x2 = z, .axis_y2 = x, .limit_min = -pi / 4.0, .limit_max = pi / 4.0 }, .body1 = null, .body2 = 0 },
        .{ .desc = .{ .type = .hinge, .point1 = .{ -2, 5, 0 }, .point2 = .{ -2, 5, 0 }, .axis_x1 = y, .axis_y1 = x, .axis_x2 = y, .axis_y2 = x, .limit_min = -pi, .limit_max = pi, .max_friction = 2 }, .body1 = null, .body2 = 1 },
        .{ .desc = .{ .type = .hinge, .point1 = .{ 2, 5, 0 }, .point2 = .{ 2, 5, 0 }, .axis_x1 = z, .axis_y1 = x, .axis_x2 = z, .axis_y2 = x, .limit_min = -pi, .limit_max = pi, .motor_state = 1, .target_velocity = 4, .motor_min_torque = -5, .motor_max_torque = 5 }, .body1 = null, .body2 = 2 },
        .{ .desc = .{ .type = .hinge, .point1 = .{ 6, 5, 0 }, .point2 = .{ 6, 5, 0 }, .axis_x1 = z, .axis_y1 = x, .axis_x2 = z, .axis_y2 = x, .limit_min = -pi, .limit_max = pi, .motor_state = 2, .target_position = pi / 3.0, .motor_spring = .{ .frequency_or_stiffness = 3, .damping = 0.7 } }, .body1 = null, .body2 = 3 },
        .{ .desc = .{ .type = .hinge, .point1 = .{ 0, 8, 0 }, .point2 = .{ 0, 8, 0 }, .axis_x1 = z, .axis_y1 = x, .axis_x2 = z, .axis_y2 = x, .limit_min = -pi, .limit_max = pi }, .body1 = null, .body2 = 4 },
        .{ .desc = .{ .type = .hinge, .point1 = .{ 1, 8, 0 }, .point2 = .{ 1, 8, 0 }, .axis_x1 = z, .axis_y1 = x, .axis_x2 = z, .axis_y2 = x, .limit_min = -pi / 2.0, .limit_max = pi / 2.0 }, .body1 = 4, .body2 = 5 },
    };
    // 实测：120 步内位置 1.2e-6 米、线速度 4.3e-6、角速度 9.5e-6
    _ = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .constraints = &specs, .steps = 120, .tolerance = 1e-5, .velocity_tolerance = 1e-4 });
}

test "对照：滑动（斜轨上滑到限位、带摩擦、速度马达、位置马达、两个动态物体之间）" {
    var bodies: [6]jolt.BodyDesc = undefined;
    bodies[0] = .{ .position = .{ -6, 5, 0 }, .size = .{ 0.2, 0.2, 0.2 } };
    bodies[1] = .{ .position = .{ -2, 5, 0 }, .size = .{ 0.2, 0.2, 0.2 } };
    bodies[2] = .{ .position = .{ 2, 5, 0 }, .size = .{ 0.2, 0.2, 0.2 } };
    bodies[3] = .{ .position = .{ 6, 5, 0 }, .size = .{ 0.2, 0.2, 0.2 } };
    // 两个动态物体：重的是物体 1，自动取锚点
    bodies[4] = .{ .position = .{ 0, 9, 0 }, .size = .{ 0.4, 0.4, 0.4 } };
    bodies[5] = .{ .position = .{ 0.8, 9, 0 }, .size = .{ 0.2, 0.2, 0.2 }, .angular_velocity = .{ 1, 2, 0 } };
    const diag = math.normalize(math.Vec3{ 1, -1, 0 });
    const d: [3]f32 = diag;
    const n: [3]f32 = math.normalizedPerpendicular(diag);
    const x: [3]f32 = .{ 1, 0, 0 };
    const y: [3]f32 = .{ 0, 1, 0 };
    const big = std.math.floatMax(f32);
    const specs = [_]ConstraintSpec{
        .{ .desc = .{ .type = .slider, .point1 = .{ -6, 5, 0 }, .point2 = .{ -6, 5, 0 }, .axis_x1 = d, .axis_y1 = n, .axis_x2 = d, .axis_y2 = n, .limit_min = -0.5, .limit_max = 1 }, .body1 = null, .body2 = 0 },
        .{ .desc = .{ .type = .slider, .point1 = .{ -2, 5, 0 }, .point2 = .{ -2, 5, 0 }, .axis_x1 = d, .axis_y1 = n, .axis_x2 = d, .axis_y2 = n, .limit_min = -big, .limit_max = big, .max_friction = 3 }, .body1 = null, .body2 = 1 },
        .{ .desc = .{ .type = .slider, .point1 = .{ 2, 5, 0 }, .point2 = .{ 2, 5, 0 }, .axis_x1 = y, .axis_y1 = x, .axis_x2 = y, .axis_y2 = x, .limit_min = -big, .limit_max = big, .motor_state = 1, .target_velocity = 1, .motor_min_force = -200, .motor_max_force = 200 }, .body1 = null, .body2 = 2 },
        .{ .desc = .{ .type = .slider, .point1 = .{ 6, 5, 0 }, .point2 = .{ 6, 5, 0 }, .axis_x1 = y, .axis_y1 = x, .axis_x2 = y, .axis_y2 = x, .limit_min = -2, .limit_max = 2, .motor_state = 2, .target_position = 1, .motor_spring = .{ .frequency_or_stiffness = 2, .damping = 0.5 } }, .body1 = null, .body2 = 3 },
        .{ .desc = .{ .type = .slider, .auto_detect_point = true, .axis_x1 = x, .axis_y1 = y, .axis_x2 = x, .axis_y2 = y, .limit_min = -0.3, .limit_max = 0.3 }, .body1 = 4, .body2 = 5 },
    };
    // 实测：120 步内位置 1.1e-6 米、线速度 1.5e-6、角速度 1.2e-6
    _ = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .constraints = &specs, .steps = 120, .tolerance = 1e-5, .velocity_tolerance = 1e-4 });
}

test "对照：锥约束和摆动-扭转约束（锥 / 金字塔摆动限位、扭转限位、摩擦、速度 / 位置马达）" {
    const pi = std.math.pi;
    var bodies: [7]jolt.BodyDesc = undefined;
    // 各自挂在世界上、水平伸出的杆，带一点绕自身的转动（试扭转限位）
    for (&bodies, 0..) |*b, i| {
        const x: f64 = -9 + @as(f64, @floatFromInt(i)) * 3;
        b.* = .{ .position = .{ x + 0.5, 5, 0 }, .size = .{ 0.5, 0.06, 0.1 }, .angular_velocity = .{ 3, 0, 0.5 } };
    }
    const x_axis: [3]f32 = .{ 1, 0, 0 };
    const y_axis: [3]f32 = .{ 0, 1, 0 };
    var specs: [7]ConstraintSpec = undefined;
    for (&specs, 0..) |*c, i| {
        const x: f64 = -9 + @as(f64, @floatFromInt(i)) * 3;
        c.* = .{ .desc = .{ .type = .swing_twist, .point1 = .{ x, 5, 0 }, .point2 = .{ x, 5, 0 }, .axis_x1 = x_axis, .axis_y1 = y_axis, .axis_x2 = x_axis, .axis_y2 = y_axis, .half_cone_angle = pi / 6.0, .plane_half_cone_angle = pi / 4.0, .twist_min = -pi / 8.0, .twist_max = pi / 4.0 }, .body1 = null, .body2 = i };
    }
    // 0：锥约束 30°
    specs[0].desc.type = .cone;
    // 1：锥形摆动限位 + 扭转限位（默认那组）
    // 2：金字塔摆动限位
    specs[2].desc.swing_type = 1;
    // 3：摆动只能绕一个轴（法线半锥角 0），扭转锁住
    specs[3].desc.half_cone_angle = 0;
    specs[3].desc.twist_min = 0;
    specs[3].desc.twist_max = 0;
    // 4：带摩擦，扭转放开
    specs[4].desc.max_friction = 0.5;
    specs[4].desc.twist_min = -pi;
    specs[4].desc.twist_max = pi;
    // 5：摆动和扭转都用速度马达
    specs[5].desc.motor_state = 1;
    specs[5].desc.twist_motor_state = 1;
    specs[5].desc.target_angular_velocity = .{ 1, 0.5, -0.5 };
    specs[5].desc.motor_min_torque = -20;
    specs[5].desc.motor_max_torque = 20;
    // 6：位置马达转到一个目标朝向
    specs[6].desc.motor_state = 2;
    specs[6].desc.twist_motor_state = 2;
    specs[6].desc.target_orientation = math.Quat.fromAxisAngle(math.normalize(math.Vec3{ 0.2, 0.3, 1 }), 0.5).v;
    specs[6].desc.motor_spring = .{ .frequency_or_stiffness = 3, .damping = 0.8 };
    // 摆动限位是病态的：刚越过限位时转动轴是两个几乎一样的方向的叉积，差一位就是另一个轴；撞到限位是不光滑的事件。
    // 实测：移植版和自己比（初始角速度差 1e-7）120 步内位置差到 9e-5 米、角速度 2.6e-3，和 C++ 版比是同一个量级；
    // 只有摆动和扭转限位一起的那个在第 55 步两边撞限位差了一步（之后又靠拢），所以只比前 50 步
    _ = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .constraints = &specs, .steps = 50, .tolerance = 1e-4, .velocity_tolerance = 1e-2 });
}

test "对照：六自由度约束（固定 / 限位 / 放开 / 软限位、摩擦、平移和转动的速度 / 位置马达）" {
    const pi = std.math.pi;
    const big = std.math.floatMax(f32);
    const n = 8;
    var bodies: [n]jolt.BodyDesc = undefined;
    // 各自挂在世界上、水平伸出的杆，带一点转动
    for (&bodies, 0..) |*b, i| {
        const x: f64 = -12 + @as(f64, @floatFromInt(i)) * 3;
        b.* = .{ .position = .{ x + 0.5, 5, 0 }, .size = .{ 0.5, 0.06, 0.1 }, .angular_velocity = .{ 2, 0, 0.5 } };
    }
    var specs: [n]ConstraintSpec = undefined;
    for (&specs, 0..) |*c, i| {
        const x: f64 = -12 + @as(f64, @floatFromInt(i)) * 3;
        c.* = .{ .desc = .{ .type = .six_dof, .point1 = .{ x, 5, 0 }, .point2 = .{ x, 5, 0 } }, .body1 = null, .body2 = i };
    }
    const fixed_min: [3]f32 = @splat(big);
    const fixed_max: [3]f32 = @splat(-big);
    // 0：布娃娃关节：平移全固定，扶转和锥形摆动限位
    specs[0].desc.dof_limit_min = fixed_min ++ [3]f32{ -pi / 8.0, -pi / 4.0, -pi / 6.0 };
    specs[0].desc.dof_limit_max = fixed_max ++ [3]f32{ pi / 4.0, pi / 4.0, pi / 6.0 };
    // 1：全固定（平移 x 固定在 0.2）
    specs[1].desc.dof_limit_min = [3]f32{ 0.2, big, big } ++ [3]f32{ big, big, big };
    specs[1].desc.dof_limit_max = [3]f32{ 0.2, -big, -big } ++ [3]f32{ -big, -big, -big };
    // 2：平移 x 限在 [-0.5, 1]、y 限在 [-0.3, 0]、z 固定，转动放开
    specs[2].desc.dof_limit_min = [3]f32{ -0.5, -0.3, big } ++ [3]f32{ -big, -big, -big };
    specs[2].desc.dof_limit_max = [3]f32{ 1, 0, -big } ++ [3]f32{ big, big, big };
    // 3：平移放开、带摩擦，转动固定（转动下限不是 0：绕 z 偏 0.3）
    specs[3].desc.dof_limit_min = [3]f32{ -big, -big, -big } ++ [3]f32{ 0, 0, 0.3 };
    specs[3].desc.dof_limit_max = [3]f32{ big, big, big } ++ [3]f32{ 0, 0, 0.3 };
    specs[3].desc.dof_max_friction = .{ 2, 3, 2, 0, 0, 0 };
    // 4：马达：平移 x 速度、y 位置，z 固定；转动 x 速度，y、z 带摩擦
    specs[4].desc.dof_limit_min = [3]f32{ -big, -big, big } ++ [3]f32{ -big, -big, -big };
    specs[4].desc.dof_limit_max = [3]f32{ big, big, -big } ++ [3]f32{ big, big, big };
    specs[4].desc.dof_motor_state = .{ 1, 2, 0, 1, 0, 0 };
    specs[4].desc.dof_target_velocity = .{ 0.5, 0, 0 };
    specs[4].desc.dof_target_position = .{ 0, 0.4, 0 };
    specs[4].desc.target_angular_velocity = .{ 1.5, 0, 0 };
    specs[4].desc.dof_max_friction = .{ 0, 0, 0, 0, 0.3, 0.3 };
    specs[4].desc.motor_min_force = -100;
    specs[4].desc.motor_max_force = 100;
    specs[4].desc.motor_min_torque = -10;
    specs[4].desc.motor_max_torque = 10;
    // 5：平移固定，转动 y、z 位置马达转到目标朝向（只留摆动部分），x 放开
    specs[5].desc.dof_limit_min = fixed_min ++ [3]f32{ -big, -big, -big };
    specs[5].desc.dof_limit_max = fixed_max ++ [3]f32{ big, big, big };
    specs[5].desc.dof_motor_state = .{ 0, 0, 0, 0, 2, 2 };
    specs[5].desc.target_orientation = math.Quat.fromAxisAngle(math.normalize(math.Vec3{ 0.2, 0.3, 1 }), 0.5).v;
    specs[5].desc.motor_spring = .{ .frequency_or_stiffness = 3, .damping = 0.8 };
    // 6：软限位：平移 y 限在 [-0.2, 0.2]（弹簧）、x、z 固定，转动锥形限位。
    // 金字塔限位和摆动-扭转约束共用一个部件（那边对照过）：这里接上软限位后和摆动-扭转一样混沌
    // （实测差异在 1e-6 待到第 56 步，之后指数增长、第 66 步两边撞限位差一步），所以这里不用
    specs[6].desc.dof_limit_min = [3]f32{ big, -0.2, big } ++ [3]f32{ -pi / 6.0, -pi / 4.0, -pi / 4.0 };
    specs[6].desc.dof_limit_max = [3]f32{ -big, 0.2, -big } ++ [3]f32{ pi / 6.0, pi / 4.0, pi / 4.0 };
    specs[6].desc.limits_spring = .{ .frequency_or_stiffness = 4, .damping = 0.5 };
    // 7：全部位置和速度马达（平移和转动都放开）
    specs[7].desc.dof_motor_state = @splat(3);
    specs[7].desc.dof_target_position = .{ 0.3, -0.2, 0.1 };
    specs[7].desc.dof_target_velocity = .{ 0.1, 0, 0 };
    specs[7].desc.target_angular_velocity = .{ 0, 0.2, 0 };
    specs[7].desc.target_orientation = math.Quat.fromAxisAngle(math.normalize(math.Vec3{ 1, 0.5, 0 }), 0.7).v;
    specs[7].desc.motor_spring = .{ .frequency_or_stiffness = 2, .damping = 1 };
    // 实测：120 步内位置 2.5e-6 米、线速度 3.7e-5、角速度 1.8e-3（软限位那个，之前碰过锥形限位）
    _ = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .constraints = &specs, .steps = 120, .tolerance = 1e-4, .velocity_tolerance = 1e-2 });
}

test "对照：大堆方块（一个大岛，拆分求解）" {
    // 8 × 8 × 4 个方块紧挨着落下：几步之后连成一个几百个接触的岛（超过 128 个就拆分）
    var bodies: [257]jolt.BodyDesc = undefined;
    bodies[0] = ground;
    var prng: std.Random.DefaultPrng = .init(3);
    const rnd = prng.random();
    for (bodies[1..], 0..) |*d, i| {
        const x: f64 = @floatFromInt(i % 8);
        const z: f64 = @floatFromInt((i / 8) % 8);
        const y: f64 = @floatFromInt(i / 64);
        // 横向间隙 0.002～0.018（不重叠、在推测接触距离 0.02 里），前后左右也连着
        d.* = .{ .position = .{ x * 1.01 - 4 + rnd.float(f64) * 0.008, 0.52 + y * 1.02, z * 1.01 - 4 + rnd.float(f64) * 0.008 }, .size = .{ 0.5, 0.5, 0.5 } };
    }
    // 实测：前 3 步逐位相同（拆成 6 组 + 不并行的一组），之后位置最多 6.9e-6 米、速度 6.5e-5，约 35 步整堆入睡，活动顺序每步一样
    _ = try run(.{ .desc = .{ .max_bodies = 300 }, .bodies = &bodies, .steps = 60, .tolerance = 2e-5, .velocity_tolerance = 1e-3 });
}

test "对照：世界查询（最近的射线命中、球扫掠、球碰撞的全部命中）" {
    const npq = physics.narrow_phase_query;
    const query = physics.shape.query;
    var bodies: [65]jolt.BodyDesc = undefined;
    bodies[0] = ground;
    randomBodies(bodies[1..], 5, 2, 2);
    for (bodies[1..]) |*d| d.position[1] += 2;
    const desc: jolt.WorldDesc = .{ .max_bodies = 128 };
    var ws: Worlds = undefined;
    try ws.init(&desc, &bodies);
    defer ws.deinit();
    // 走几步，物体有了旋转和移动（两边的位姿差 1e-6 量级）
    for (0..10) |_| {
        try ws.cw.step(1.0 / 60.0, 1);
        try ws.zw.step(1.0 / 60.0, 1);
    }
    const q = ws.zw.narrowPhaseQuery();
    var prng: std.Random.DefaultPrng = .init(9);
    const rnd = prng.random();
    var counts: [3]usize = .{ 0, 0, 0 };
    var c_hits: [64]jolt.QueryHit = undefined;
    for (0..400) |_| {
        const origin: [3]f64 = .{ rnd.float(f64) * 40 - 5, rnd.float(f64) * 30, rnd.float(f64) * 40 - 5 };
        const dir: [3]f32 = math.scale(math.normalize(math.Vec3{ rnd.float(f32) - 0.5, rnd.float(f32) - 0.5, rnd.float(f32) - 0.5 }), 40);

        // 射线
        const cr = ws.cw.castRay(origin, dir);
        var zr: query.RayCastResult = .{};
        const zhit = q.castRay(.{ .origin = origin, .direction = dir }, &zr, npq.all_broad_phase_layers, npq.all_object_layers, npq.all_bodies);
        try testing.expectEqual(cr != null, zhit);
        if (cr) |c| {
            counts[0] += 1;
            try testing.expectEqual(c.body, zr.body.raw());
            try testing.expectEqual(c.sub_shape, zr.sub_shape_id.value);
            try testing.expectApproxEqAbs(c.fraction, zr.fraction, 1e-5);
        }

        // 球扫掠
        const radius = 0.3 + rnd.float(f32) * 0.7;
        const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = radius } });
        defer sphere.release();
        const cs = ws.cw.castSphere(radius, origin, dir);
        var zs: query.ClosestHit(physics.collision.ShapeCastResult) = .{};
        q.castShape(.{ .shape = sphere, .position_com = origin, .direction = dir }, .{}, origin, &zs, npq.all_broad_phase_layers, npq.all_object_layers, npq.all_bodies, physics.shape.no_filter);
        try testing.expectEqual(cs != null, zs.hit != null);
        if (cs) |c| {
            counts[1] += 1;
            const z = zs.hit.?;
            try testing.expectEqual(c.body, z.contact.body2.raw());
            try testing.expectEqual(c.sub_shape, z.contact.sub_shape_id2.value);
            try testing.expectApproxEqAbs(c.fraction, z.fraction, 1e-4);
            try expectHitClose(c, z.contact);
        }

        // 球碰撞（放在射线中点附近，大一点好碰到东西）
        const center: [3]f64 = .{ origin[0] + dir[0] * 0.5, origin[1] + dir[1] * 0.5, origin[2] + dir[2] * 0.5 };
        const big = try Shape.create(gpa, .{ .sphere = .{ .radius = radius * 4 } });
        defer big.release();
        const n = ws.cw.collideSphere(radius * 4, center, 0.1, &c_hits);
        try testing.expect(n <= c_hits.len);
        var all: query.AllHits(physics.collision.CollideShapeResult) = .init(gpa);
        defer all.deinit();
        q.collideShape(big, @splat(1), center, .identity, .{ .max_separation_distance = 0.1 }, center, &all, npq.all_broad_phase_layers, npq.all_object_layers, npq.all_bodies, physics.shape.no_filter);
        std.sort.pdq(physics.collision.CollideShapeResult, all.hits.items, {}, struct {
            fn lt(_: void, a: physics.collision.CollideShapeResult, b: physics.collision.CollideShapeResult) bool {
                if (a.body2.raw() != b.body2.raw()) return a.body2.raw() < b.body2.raw();
                return a.sub_shape_id2.value < b.sub_shape_id2.value;
            }
        }.lt);
        try testing.expectEqual(n, all.hits.items.len);
        for (c_hits[0..n], all.hits.items) |c, z| {
            counts[2] += 1;
            try testing.expectEqual(c.body, z.body2.raw());
            try testing.expectEqual(c.sub_shape, z.sub_shape_id2.value);
            try expectHitClose(c, z);
        }
    }
    // 实测命中数：射线 135、扫掠 159、碰撞 90，物体和子形状逐个相同
    for (counts) |c| try testing.expect(c > 50);
}

test "对照：在三角形网格地面上滑动 / 滚动（强化的去内部边开 / 关）" {
    var bodies: [9]jolt.BodyDesc = undefined;
    bodies[0] = .{ .shape = .grid_mesh, .size = .{ 10, 20, 0 }, .motion = .static, .layer = jolt.Layer.static };
    // 斜着滑过网格的箱子和滚动的球，偶数号开强化的去内部边
    for (bodies[1..], 0..) |*d, i| {
        const z: f64 = -6 + @as(f64, @floatFromInt(i)) * 1.6;
        const shape: jolt.Shape = if (i % 3 == 2) .sphere else .box;
        d.* = .{
            .position = .{ -6, if (shape == .sphere) 0.31 else 0.26, z },
            .shape = shape,
            .size = if (shape == .sphere) .{ 0.3, 0, 0 } else .{ 0.25, 0.25, 0.25 },
            .linear_velocity = .{ 4, 0, 0.5 },
            .friction = 0.1,
            .enhanced_internal_edge_removal = i % 2 == 0,
        };
    }
    // 实测：120 步位置 4.4e-5 米、线速度 9.1e-4、角速度 6.0e-3（最大的是没开去内部边、在网格上翻滚的箱子）。
    // 网格的子形状编号两边编码不同，所以不比接触事件
    _ = try run(.{ .desc = .{ .max_bodies = 16 }, .bodies = &bodies, .steps = 120, .tolerance = 1e-4, .velocity_tolerance = 1e-2 });
}

test "对照：虚拟角色（落地、撞墙、推箱子、上台阶、陡坡滑下，ExtendedUpdate 逐帧）" {
    const cv = physics.character_virtual;
    const pi = std.math.pi;
    const bodies = [_]jolt.BodyDesc{
        ground,
        // 墙面在 x = 4.5；台阶顶面 0.2、从 z = 8 开始；60° 的斜面在 x = -20
        .{ .position = .{ 5, 2, 0 }, .size = .{ 0.5, 2, 3 }, .motion = .static, .layer = jolt.Layer.static },
        .{ .position = .{ 0, 0.1, 10 }, .size = .{ 10, 0.1, 2 }, .motion = .static, .layer = jolt.Layer.static },
        .{ .position = .{ -20, 0, 0 }, .rotation = math.Quat.fromAxisAngle(.{ 0, 0, 1 }, pi / 3.0).v, .size = .{ 3, 0.5, 3 }, .motion = .static, .layer = jolt.Layer.static },
        .{ .position = .{ -3, 0.3, 0 }, .size = .{ 0.3, 0.3, 0.3 }, .mass = 10, .friction = 0 },
    };
    const desc: jolt.WorldDesc = .{ .max_bodies = 16, .gravity = .{ 0, -9.81, 0 } };
    var ws: Worlds = undefined;
    try ws.init(&desc, &bodies);
    defer ws.deinit();
    const cdesc: jolt.CharacterDesc = .{};
    const capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = cdesc.capsule_half_height, .radius = cdesc.capsule_radius } });
    defer capsule.release();
    const starts = [_][3]f64{ .{ 0, 0.5, 0 }, .{ -20, 3, 0 } };
    var cc: [2]*jolt.Character = undefined;
    var zc: [2]cv.CharacterVirtual = undefined;
    for (starts, 0..) |p, i| {
        cc[i] = jolt.Character.create(ws.cw, cdesc, p).?;
        zc[i] = try .init(gpa, .{ .shape = capsule, .shape_offset = cdesc.shape_offset, .max_slope_angle = cdesc.max_slope_angle, .mass = cdesc.mass, .max_strength = cdesc.max_strength, .character_padding = cdesc.character_padding }, p, .identity, 0, &ws.zw);
    }
    defer for (cc, &zc) |c, *z| {
        c.destroy();
        z.deinit(&ws.zw);
    };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const filters = cv.defaultFilters(&ws.zw, @intCast(cdesc.layer));
    const dt: f32 = 1.0 / 60.0;
    const gravity = desc.gravity;
    var worst_position: f64 = 0;
    for (0..560) |frame| {
        // 脚本：站一秒、往 +x 撞墙、往 -x 推箱子、往 +z 上台阶（斜面上的那个一直不走）
        const walk: [3]f32 = if (frame < 60) .{ 0, 0, 0 } else if (frame < 180) .{ 3, 0, 0 } else if (frame < 330) .{ -3, 0, 0 } else .{ 0, 0, 3 };
        for (cc, &zc, 0..) |c, *z, i| {
            const h: [3]f32 = if (i == 0) walk else .{ 0, 0, 0 };
            // 两边各自按自己的状态算速度（和上游示例一样）：在地上 = 地面速度 + 水平，否则加重力
            const cs = c.state();
            c.setLinearVelocity(characterVelocity(cs.ground_state == 0, cs.ground_velocity, cs.linear_velocity, h, gravity, dt));
            c.extendedUpdate(ws.cw, dt, gravity);
            z.linear_velocity = characterVelocity(z.ground_state == .on_ground, z.ground_velocity, z.linear_velocity, h, gravity, dt);
            try z.extendedUpdate(&ws.zw, dt, gravity, .{}, filters, arena.allocator());
            _ = arena.reset(.retain_capacity);
        }
        try ws.cw.step(dt, 1);
        try ws.zw.step(dt, 1);
        for (cc, &zc, 0..) |c, *z, i| {
            const cs = c.state();
            var dev: f64 = 0;
            const zp: [3]f64 = z.position;
            for (0..3) |k| dev = @max(dev, @abs(cs.position[k] - zp[k]));
            worst_position = @max(worst_position, dev);
            if (dev > 1e-4 or cs.ground_state != @intFromEnum(z.ground_state)) {
                std.debug.print("frame {d} character {d}: jolt {any} {d}, zig {any} {}\n", .{ frame, i, cs.position, cs.ground_state, z.position, z.ground_state });
                return error.Diverged;
            }
        }
    }
    // 剧情确实走到了：箱子被推走、上了台阶、斜面上的滑下来了
    try testing.expect(ws.zw.position(ws.zids[4])[0] < -3.3);
    try testing.expectApproxEqAbs(@as(f64, 0.2), zc[0].position[1], 0.03);
    try testing.expect(zc[1].position[1] < 1);
    // 实测：560 帧里位置最多差 1.1e-5 米，地面状态每帧一样
    try testing.expect(worst_position < 1e-4);
}

fn characterVelocity(on_ground: bool, ground_velocity: [3]f32, current: [3]f32, horizontal: [3]f32, gravity: [3]f32, dt: f32) [3]f32 {
    var v: [3]f32 = if (on_ground) ground_velocity else current;
    v[0] = horizontal[0];
    v[2] = horizontal[2];
    if (!on_ground) {
        for (0..3) |k| v[k] += gravity[k] * dt;
    }
    return v;
}

/// 碰撞 / 扫掠命中的几何：穿透深度、法线、物体表面上的接触点
fn expectHitClose(c: jolt.QueryHit, z: physics.collision.CollideShapeResult) !void {
    try testing.expectApproxEqAbs(c.penetration_depth, z.penetration_depth, 1e-3);
    const n: [3]f32 = -math.normalize(z.penetration_axis);
    const p: [3]f32 = z.contact_point_on2;
    for (0..3) |k| {
        try testing.expectApproxEqAbs(c.normal[k], n[k], 1e-3);
        try testing.expectApproxEqAbs(c.point[k], p[k], 1e-3);
    }
}
