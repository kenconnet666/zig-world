//! 物理：Jolt 的 Zig 一侧。Zig 只经 `jolt.cpp` 的 C 接口用 Jolt（docs/design/boundaries.md）；Jolt 的源码在
//! `third_party/jolt`，编译开关只在 `third_party/jolt/build_jolt.zig` 定义。
//!
//! 生命周期（docs/design/lifecycle.md）：
//! - `init` / `deinit` 一个进程里成对调用：Jolt 的分配钩子、类型登记、任务系统是全局的。
//! - `World` 由使用方显式 `destroy`，剩下的物体一起销毁。
//! - 物体编号 `Body` 就是 Jolt 的 BodyID（下标 + 8 位代数），删了的编号查得出：`pose` 返回 null。
//! - 世界的方法只在拥有它的线程、两次 `step` 之间调用。
const std = @import("std");
const Alignment = std.mem.Alignment;

const log = std.log.scoped(.jolt);

// ─── C 接口（和 jolt.cpp 一一对应，布局由下面的测试对照 jw_sizeof） ───

const Hooks = extern struct {
    allocate: ?*const fn (usize) callconv(.c) ?*anyopaque,
    reallocate: ?*const fn (?*anyopaque, usize, usize) callconv(.c) ?*anyopaque,
    free: ?*const fn (?*anyopaque) callconv(.c) void,
    aligned_allocate: ?*const fn (usize, usize) callconv(.c) ?*anyopaque,
    aligned_free: ?*const fn (?*anyopaque) callconv(.c) void,
    log: ?*const fn (c_int, [*]const u8, usize) callconv(.c) void,
};

extern fn jw_init(hooks: *const Hooks, worker_threads: u32) bool;
extern fn jw_shutdown() void;
extern fn jw_world_create(desc: *const WorldDesc) ?*World;
extern fn jw_world_destroy(w: *World) void;
extern fn jw_world_set_gravity(w: *World, gravity: *const [3]f32) void;
extern fn jw_world_optimize_broad_phase(w: *World) void;
extern fn jw_world_step(w: *World, dt: f32, collision_steps: u32) u32;
extern fn jw_world_record_contacts(w: *World) void;
extern fn jw_character_create(w: *World, d: *const CharacterDesc, position: *const [3]f64) ?*Character;
extern fn jw_character_destroy(c: *Character) void;
extern fn jw_character_set_linear_velocity(c: *Character, v: *const [3]f32) void;
extern fn jw_character_extended_update(c: *Character, w: *World, dt: f32, gravity: *const [3]f32) void;
extern fn jw_character_get_state(c: *const Character, out: *CharacterState) void;
extern fn jw_world_cast_ray(w: *const World, origin: *const [3]f64, direction: *const [3]f32, out: *QueryHit) u32;
extern fn jw_world_cast_sphere(w: *const World, radius: f32, start: *const [3]f64, direction: *const [3]f32, out: *QueryHit) u32;
extern fn jw_world_collide_sphere(w: *const World, radius: f32, center: *const [3]f64, max_separation: f32, out: [*]QueryHit, max: u32) u32;
extern fn jw_world_take_contact_events(w: *World, out: [*]ContactEvent, max: u32) u32;
extern fn jw_world_body_count(w: *const World) u32;
extern fn jw_world_active_body_count(w: *const World) u32;
extern fn jw_world_add_bodies(w: *World, descs: [*]const BodyDesc, count: u32, out_ids: [*]Body) u32;
extern fn jw_world_remove_bodies(w: *World, ids: [*]const Body, count: u32) u32;
extern fn jw_world_get_poses(w: *const World, ids: [*]const Body, count: u32, positions: [*][3]f64, rotations: [*][4]f32, valid: ?[*]u8) u32;
extern fn jw_world_get_velocities(w: *const World, ids: [*]const Body, count: u32, linear: [*][3]f32, angular: [*][3]f32) u32;
extern fn jw_world_get_active_bodies(w: *const World, out: [*]Body, capacity: u32) u32;
extern fn jw_world_set_linear_velocities(w: *World, ids: [*]const Body, count: u32, velocities: [*]const [3]f32) void;
extern fn jw_world_add_constraint(w: *World, desc: *const ConstraintDesc, body1: Body, body2: Body) u32;
extern fn jw_sizeof(type: u32) usize;
extern fn jw_double_precision() bool;

// ─── 对外的类型 ───

/// 物体编号（Jolt 的 BodyID）。
pub const Body = enum(u32) { invalid = 0xffff_ffff, _ };

/// grid_mesh：y = 0 的平面网格，size[0] 半边长、size[1] 每边格数
pub const Shape = enum(u8) { box, sphere, capsule, cylinder, grid_mesh };
pub const Motion = enum(u8) { static, kinematic, dynamic };

/// 默认的两个物体层（`WorldDesc` 的默认值按它们配：静止的只和运动的碰，运动的和全部碰）。
pub const Layer = struct {
    pub const static: u16 = 0;
    pub const moving: u16 = 1;
};

pub const max_layers = 32;

pub const WorldDesc = extern struct {
    max_bodies: u32 = 65536,
    max_body_pairs: u32 = 65536,
    max_contact_constraints: u32 = 16384,
    /// 每步的临时内存（预先分配一块）。Jolt 每步按 `max_contact_constraints` 预留约束缓冲，放大上限时一起放大，
    /// 不够时 Jolt 直接终止进程
    temp_allocator_bytes: u32 = 16 << 20,
    layer_count: u32 = 2,
    /// 宽相层数（1..8），每层一棵树；至少把静止和运动的分开
    broad_phase_layer_count: u32 = 2,
    /// `collision_masks[a]` 的第 b 位：层 a 和层 b 碰撞（两边任一边设了就算）
    collision_masks: [max_layers]u32 = .{ 0b10, 0b11 } ++ @as([max_layers - 2]u32, @splat(0)),
    /// 每个物体层归哪个宽相层
    broad_phase_of_layer: [max_layers]u8 = .{ 0, 1 } ++ @as([max_layers - 2]u8, @splat(0)),
    gravity: [3]f32 = .{ 0, -9.81, 0 },
};

pub const BodyDesc = extern struct {
    position: [3]f64 = .{ 0, 0, 0 },
    /// xyzw
    rotation: [4]f32 = .{ 0, 0, 0, 1 },
    linear_velocity: [3]f32 = .{ 0, 0, 0 },
    angular_velocity: [3]f32 = .{ 0, 0, 0 },
    /// 盒子：半边长；球：[0] 半径；胶囊、圆柱（沿本地 Y）：[0] 半高（不含球头）、[1] 半径
    size: [3]f32 = .{ 0.5, 0.5, 0.5 },
    shape: Shape = .box,
    motion: Motion = .dynamic,
    layer: u16 = Layer.moving,
    friction: f32 = 0.2,
    restitution: f32 = 0,
    /// > 0 时覆盖按形状和密度算出的质量（转动惯量按比例缩放）
    mass: f32 = 0,
    /// 线性扫掠（连续碰撞检测）
    linear_cast: bool = false,
    /// 传感器（只报接触，不产生碰撞响应）
    is_sensor: bool = false,
    enhanced_internal_edge_removal: bool = false,
};

pub const Pose = struct { position: [3]f64, rotation: [4]f32 };

/// 接触事件（和 jolt.cpp 的 jw_contact_event 一致；kind：0 添加、1 持续、2 移除）
pub const ContactEvent = extern struct {
    kind: u32,
    body1: u32,
    sub1: u32,
    body2: u32,
    sub2: u32,
    normal: [3]f32,
    penetration_depth: f32,
    is_sensor: u32,
};

/// 世界查询的一个命中（和 jolt.cpp 的 jw_query_hit 一致）
pub const QueryHit = extern struct {
    body: u32,
    sub_shape: u32,
    fraction: f32,
    penetration_depth: f32,
    normal: [3]f32,
    point: [3]f32,
};

/// 胶囊虚拟角色的设置（和 jolt.cpp 的 jw_character_desc 一致）
pub const CharacterDesc = extern struct {
    capsule_half_height: f32 = 0.5,
    capsule_radius: f32 = 0.3,
    shape_offset: [3]f32 = .{ 0, 0.8, 0 },
    max_slope_angle: f32 = 50.0 * std.math.pi / 180.0,
    mass: f32 = 70,
    max_strength: f32 = 100,
    character_padding: f32 = 0.02,
    layer: u32 = 1,
};

pub const CharacterState = extern struct {
    position: [3]f64,
    linear_velocity: [3]f32,
    ground_velocity: [3]f32,
    ground_normal: [3]f32,
    /// 0 在地上、1 陡坡、2 不支撑、3 空中
    ground_state: u32,
    ground_body: u32,
};

/// C++ 版的虚拟角色（ExtendedUpdate 用默认设置）
pub const Character = opaque {
    pub fn create(w: *World, d: CharacterDesc, position: [3]f64) ?*Character {
        return jw_character_create(w, &d, &position);
    }
    pub fn destroy(c: *Character) void {
        jw_character_destroy(c);
    }
    pub fn setLinearVelocity(c: *Character, v: [3]f32) void {
        jw_character_set_linear_velocity(c, &v);
    }
    pub fn extendedUpdate(c: *Character, w: *World, dt: f32, gravity: [3]f32) void {
        jw_character_extended_update(c, w, dt, &gravity);
    }
    pub fn state(c: *const Character) CharacterState {
        var s: CharacterState = undefined;
        jw_character_get_state(c, &s);
        return s;
    }
};

pub const ConstraintType = enum(u32) { fixed, point, distance, hinge, slider, cone, swing_twist, six_dof };

/// 弹簧（mode 是 Jolt 的 ESpringMode：0 频率和阻尼、1 刚度和阻尼、2 按质量归一的刚度和阻尼）
pub const Spring = extern struct {
    frequency_or_stiffness: f32 = 0,
    damping: f32 = 0,
    mode: u8 = 0,
    pad: [3]u8 = .{ 0, 0, 0 },
};

/// 平铺的约束设置（各类型只用自己的字段；和 jolt.cpp 的 jw_constraint_desc 一致）
pub const ConstraintDesc = extern struct {
    point1: [3]f64 = .{ 0, 0, 0 },
    point2: [3]f64 = .{ 0, 0, 0 },
    axis_x1: [3]f32 = .{ 1, 0, 0 },
    axis_y1: [3]f32 = .{ 0, 1, 0 },
    axis_x2: [3]f32 = .{ 1, 0, 0 },
    axis_y2: [3]f32 = .{ 0, 1, 0 },
    /// 距离：最小 / 最大距离；铰链：转角限位；滑动：位移限位（铰链、滑动要显式给）
    limit_min: f32 = -1,
    limit_max: f32 = -1,
    limits_spring: Spring = .{},
    /// 铰链：摩擦力矩；滑动：摩擦力
    max_friction: f32 = 0,
    motor_spring: Spring = .{ .frequency_or_stiffness = 2, .damping = 1 },
    motor_min_force: f32 = -std.math.floatMax(f32),
    motor_max_force: f32 = std.math.floatMax(f32),
    motor_min_torque: f32 = -std.math.floatMax(f32),
    motor_max_torque: f32 = std.math.floatMax(f32),
    /// 建好后设的马达状态和目标（铰链：角速度 / 转角；滑动：速度 / 位移）
    target_velocity: f32 = 0,
    target_position: f32 = 0,
    /// 0 关、1 速度、2 位置、3 位置和速度（摆动-扭转：摆动马达）
    motor_state: u8 = 0,
    /// 摆动-扭转的扭转马达（设置和摆动马达一样）
    twist_motor_state: u8 = 0,
    /// 0 锥、1 金字塔
    swing_type: u8 = 0,
    pad2: u8 = 0,
    /// 锥：half_cone_angle；摆动-扭转：法线 / 平面半锥角、扭转限位
    half_cone_angle: f32 = 0,
    plane_half_cone_angle: f32 = 0,
    twist_min: f32 = 0,
    twist_max: f32 = 0,
    /// 摆动-扭转马达的目标：约束空间的角速度和朝向（xyzw）
    target_angular_velocity: [3]f32 = .{ 0, 0, 0 },
    target_orientation: [4]f32 = .{ 0, 0, 0, 1 },
    /// 六自由度：每个轴的限位、摩擦、马达状态，平移马达的目标（转动目标用上面两个；限位弹簧、马达设置所有轴共用）
    dof_limit_min: [6]f32 = @splat(-std.math.floatMax(f32)),
    dof_limit_max: [6]f32 = @splat(std.math.floatMax(f32)),
    dof_max_friction: [6]f32 = @splat(0),
    dof_target_velocity: [3]f32 = @splat(0),
    dof_target_position: [3]f32 = @splat(0),
    dof_motor_state: [6]u8 = @splat(0),
    pad3: [2]u8 = @splat(0),
    type: ConstraintType,
    priority: u32 = 0,
    world_space: bool = true,
    auto_detect_point: bool = false,
    num_velocity_steps: u8 = 0,
    num_position_steps: u8 = 0,
};

pub const InitOptions = struct {
    /// Jolt 的全部分配转给它（要线程安全）；为空时用 Jolt 默认的 malloc。测试里传调试分配器就能查泄漏。
    allocator: ?std.mem.Allocator = null,
    /// 任务系统的工作线程数（调用线程也干活）。为空时按物理核数减一（碰撞和求解卡在计算，超线程帮不上）。
    worker_threads: ?u32 = null,
};

pub const Error = error{ JoltInitFailed, InvalidWorldDesc, OutOfBodies, StepFailed };

/// 启动 Jolt。和 `deinit` 成对，进程里同时只能有一份。
pub fn init(options: InitOptions) Error!void {
    var hooks: Hooks = .{ .allocate = null, .reallocate = null, .free = null, .aligned_allocate = null, .aligned_free = null, .log = logMessage };
    if (options.allocator) |a| {
        bridge = a;
        hooks.allocate = allocate;
        hooks.reallocate = reallocate;
        hooks.free = free;
        hooks.aligned_allocate = alignedAllocate;
        hooks.aligned_free = free;
    }
    const threads = options.worker_threads orelse defaultWorkerThreads();
    if (!jw_init(&hooks, threads)) return error.JoltInitFailed;
}

pub fn deinit() void {
    jw_shutdown();
}

/// 库是不是双精度编的（`-Djolt-double`）。
pub fn doublePrecision() bool {
    return jw_double_precision();
}

fn defaultWorkerThreads() u32 {
    const logical = std.Thread.getCpuCount() catch 2;
    // 本机开着超线程，物理核数是逻辑核数的一半；以后由平台层报物理核数
    return @intCast(@max(logical / 2, 1) - 1);
}

/// 一个物理世界。
pub const World = opaque {
    pub fn create(desc: WorldDesc) Error!*World {
        return jw_world_create(&desc) orelse error.InvalidWorldDesc;
    }

    /// 连同剩下的物体一起销毁。
    pub fn destroy(w: *World) void {
        jw_world_destroy(w);
    }

    pub fn setGravity(w: *World, gravity: [3]f32) void {
        jw_world_set_gravity(w, &gravity);
    }

    /// 大量加了静态物体后调一次（重建宽相的树），不要每帧调。
    pub fn optimizeBroadPhase(w: *World) void {
        jw_world_optimize_broad_phase(w);
    }

    /// 最近的射线命中
    pub fn castRay(w: *const World, origin: [3]f64, direction: [3]f32) ?QueryHit {
        var hit: QueryHit = undefined;
        return if (jw_world_cast_ray(w, &origin, &direction, &hit) != 0) hit else null;
    }

    /// 球扫过世界的最近命中（接触点相对 start）
    pub fn castSphere(w: *const World, radius: f32, start: [3]f64, direction: [3]f32) ?QueryHit {
        var hit: QueryHit = undefined;
        return if (jw_world_cast_sphere(w, radius, &start, &direction, &hit) != 0) hit else null;
    }

    /// 球和世界碰撞的全部命中（按物体、子形状排好，接触点相对 center）；返回总数
    pub fn collideSphere(w: *const World, radius: f32, center: [3]f64, max_separation: f32, out: []QueryHit) usize {
        return jw_world_collide_sphere(w, radius, &center, max_separation, out.ptr, @intCast(out.len));
    }

    /// 开始记接触回调（对照移植版的接触事件）
    pub fn recordContacts(w: *World) void {
        jw_world_record_contacts(w);
    }

    /// 取记下的接触事件（按回调顺序），取完清空；返回总数（可能大于 out.len）
    pub fn takeContactEvents(w: *World, out: []ContactEvent) usize {
        return jw_world_take_contact_events(w, out.ptr, @intCast(out.len));
    }

    /// 前进 `dt` 秒，分 `collision_steps` 个子步（帧长超过 1/60 秒时加）。
    pub fn step(w: *World, dt: f32, collision_steps: u32) Error!void {
        const errors = jw_world_step(w, dt, collision_steps);
        if (errors != 0) {
            // 位的含义见 Jolt 的 EPhysicsUpdateError：物体对、接触约束或临时内存不够
            log.err("step failed, EPhysicsUpdateError = 0x{x}", .{errors});
            return error.StepFailed;
        }
    }

    pub fn bodyCount(w: *const World) u32 {
        return jw_world_body_count(w);
    }

    /// 醒着的物体数（停稳的物体会睡眠，不再参与模拟）。
    pub fn activeBodyCount(w: *const World) u32 {
        return jw_world_active_body_count(w);
    }

    /// 一次加入多个物体（Jolt 成批插进宽相）。`out` 和 `descs` 等长，建不了的位置是 `.invalid`。返回建成的个数。
    pub fn addBodies(w: *World, descs: []const BodyDesc, out: []Body) usize {
        std.debug.assert(out.len == descs.len);
        return jw_world_add_bodies(w, descs.ptr, @intCast(descs.len), out.ptr);
    }

    pub fn addBody(w: *World, desc: BodyDesc) Error!Body {
        var id: Body = .invalid;
        if (jw_world_add_bodies(w, (&desc)[0..1], 1, (&id)[0..1]) == 0) return error.OutOfBodies;
        return id;
    }

    /// 移除并销毁物体；过期的编号忽略。返回实际删掉的个数。
    pub fn removeBodies(w: *World, bodies: []const Body) usize {
        return jw_world_remove_bodies(w, bodies.ptr, @intCast(bodies.len));
    }

    /// 一个物体的位姿；编号过期时为 null。
    pub fn pose(w: *const World, body: Body) ?Pose {
        var position: [1][3]f64 = undefined;
        var rotation: [1][4]f32 = undefined;
        var valid: [1]u8 = .{0};
        _ = jw_world_get_poses(w, &.{body}, 1, &position, &rotation, &valid);
        return if (valid[0] != 0) .{ .position = position[0], .rotation = rotation[0] } else null;
    }

    /// 批量读位姿（列存，给变换系统直接写）。过期的编号不写。返回有效的个数。
    pub fn poses(w: *const World, bodies: []const Body, positions: [][3]f64, rotations: [][4]f32) usize {
        std.debug.assert(positions.len == bodies.len and rotations.len == bodies.len);
        return jw_world_get_poses(w, bodies.ptr, @intCast(bodies.len), positions.ptr, rotations.ptr, null);
    }

    /// 批量读线速度、角速度。过期的编号不写。返回有效的个数。
    pub fn velocities(w: *const World, bodies: []const Body, linear: [][3]f32, angular: [][3]f32) usize {
        std.debug.assert(linear.len == bodies.len and angular.len == bodies.len);
        return jw_world_get_velocities(w, bodies.ptr, @intCast(bodies.len), linear.ptr, angular.ptr);
    }

    /// 活动物体（按 Jolt 内部活动数组的顺序）写进 out，返回总数（可能大于 out.len）。
    pub fn activeBodies(w: *const World, out: []Body) usize {
        return jw_world_get_active_bodies(w, out.ptr, @intCast(out.len));
    }

    /// 设线速度并唤醒；过期的编号、静态物体忽略。
    pub fn setLinearVelocities(w: *World, bodies: []const Body, linear: []const [3]f32) void {
        std.debug.assert(linear.len == bodies.len);
        jw_world_set_linear_velocities(w, bodies.ptr, @intCast(bodies.len), linear.ptr);
    }

    /// 加一个约束（body1 是 .invalid 时固定到世界），返回它在世界里的序号
    pub fn addConstraint(w: *World, desc: ConstraintDesc, body1: Body, body2: Body) error{InvalidConstraint}!u32 {
        const r = jw_world_add_constraint(w, &desc, body1, body2);
        return if (r == 0xffff_ffff) error.InvalidConstraint else r;
    }
};

// ─── 分配桥：Jolt 的 free 不带大小，Zig 的分配器要，所以在块前面记一个头 ───

/// Jolt 的钩子没有用户数据指针，只能放全局（和 Jolt 一样一个进程一份）。
var bridge: std.mem.Allocator = undefined;

const Header = extern struct { size: usize, alignment: usize };
/// Jolt 要求普通分配 16 字节对齐；头也是 16 字节，对齐 ≥ 16 时块前留一个对齐单位放头
const min_alignment = 16;

fn alignedAllocate(size: usize, alignment: usize) callconv(.c) ?*anyopaque {
    const a = @max(alignment, min_alignment);
    const base = bridge.rawAlloc(a + size, Alignment.fromByteUnits(a), @returnAddress()) orelse return null;
    const user = base + a;
    // 安全：user 按 a（≥ 16）对齐，前面留了 a ≥ @sizeOf(Header) 字节，头放在紧挨着的 16 字节里
    const header: *Header = @ptrCast(@alignCast(user - @sizeOf(Header)));
    header.* = .{ .size = size, .alignment = a };
    return user;
}

fn allocate(size: usize) callconv(.c) ?*anyopaque {
    return alignedAllocate(size, min_alignment);
}

fn free(block: ?*anyopaque) callconv(.c) void {
    // 安全：Jolt 只会把 alignedAllocate / allocate 返回过的指针交回来，块前一定有头
    const user: [*]u8 = @ptrCast(block orelse return);
    const header: *const Header = @ptrCast(@alignCast(user - @sizeOf(Header)));
    const a = header.alignment;
    bridge.rawFree((user - a)[0 .. a + header.size], Alignment.fromByteUnits(a), @returnAddress());
}

fn reallocate(block: ?*anyopaque, old_size: usize, new_size: usize) callconv(.c) ?*anyopaque {
    const fresh = allocate(new_size) orelse return null;
    if (block) |old| {
        const n = @min(old_size, new_size);
        // 安全：旧块至少 old_size 字节（Jolt 传的是当初申请的大小），新块至少 new_size
        @memcpy(@as([*]u8, @ptrCast(fresh))[0..n], @as([*]const u8, @ptrCast(old))[0..n]);
        free(old);
    }
    return fresh;
}

fn logMessage(level: c_int, message: [*]const u8, len: usize) callconv(.c) void {
    switch (level) {
        0 => log.info("{s}", .{message[0..len]}),
        else => log.err("assert: {s}", .{message[0..len]}),
    }
}

// ─── 测试 ───

const testing = std.testing;

test "C 接口的结构体布局和 jolt.cpp 一致" {
    try testing.expectEqual(@sizeOf(Hooks), jw_sizeof(0));
    try testing.expectEqual(@sizeOf(WorldDesc), jw_sizeof(1));
    try testing.expectEqual(@sizeOf(BodyDesc), jw_sizeof(2));
    try testing.expectEqual(@sizeOf(ConstraintDesc), jw_sizeof(3));
}

/// 一块静态地面（顶面在 y = 0）。
const ground: BodyDesc = .{ .position = .{ 0, -1, 0 }, .size = .{ 50, 1, 50 }, .motion = .static, .layer = Layer.static };

test "球落在地面上停稳并睡眠，关闭后没有泄漏" {
    try init(.{ .allocator = testing.allocator, .worker_threads = 2 });
    defer deinit();
    const world = try World.create(.{ .max_bodies = 64 });
    defer world.destroy();

    _ = try world.addBody(ground);
    const ball = try world.addBody(.{ .position = .{ 0, 5, 0 }, .shape = .sphere, .size = .{ 0.5, 0, 0 } });
    try testing.expectEqual(2, world.bodyCount());

    for (0..300) |_| try world.step(1.0 / 60.0, 1); // 5 秒
    const p = world.pose(ball).?;
    // Jolt 允许 0.02 米的穿透（PhysicsSettings::mPenetrationSlop），静止时球心在 0.48～0.5
    try testing.expect(p.position[1] > 0.47 and p.position[1] < 0.505);
    try testing.expectApproxEqAbs(0, p.position[0], 1e-6);
    try testing.expectEqual(0, world.activeBodyCount());
}

test "删掉的编号查得出，下标复用时代数不同" {
    try init(.{ .allocator = testing.allocator, .worker_threads = 0 });
    defer deinit();
    const world = try World.create(.{ .max_bodies = 4 });
    defer world.destroy();

    const a = try world.addBody(.{});
    try testing.expectEqual(1, world.removeBodies(&.{ a, a, .invalid }));
    try testing.expectEqual(null, world.pose(a));
    try testing.expectEqual(0, world.removeBodies(&.{a}));
    const b = try world.addBody(.{});
    try testing.expect(a != b);
    try testing.expectEqual(@intFromEnum(a) & 0x7f_ffff, @intFromEnum(b) & 0x7f_ffff); // 同一个下标
    try testing.expectEqual(null, world.pose(a));
    try testing.expect(world.pose(b) != null);
}

test "物体数到上限、形状不合法时建不了，不崩" {
    try init(.{ .allocator = testing.allocator, .worker_threads = 0 });
    defer deinit();
    try testing.expectError(error.InvalidWorldDesc, World.create(.{ .layer_count = 0 }));
    const world = try World.create(.{ .max_bodies = 2 });
    defer world.destroy();

    var ids: [3]Body = undefined;
    try testing.expectEqual(2, world.addBodies(&.{ .{}, .{}, .{} }, &ids));
    try testing.expectEqual(Body.invalid, ids[2]);
    try testing.expectError(error.OutOfBodies, world.addBody(.{}));
    _ = world.removeBodies(ids[0..1]);
    try testing.expectError(error.OutOfBodies, world.addBody(.{ .size = .{ -1, 1, 1 } }));
    try testing.expectError(error.OutOfBodies, world.addBody(.{ .layer = 7 }));
}

/// 一堆方块从空中落下堆在一起；返回最后的位姿。
fn simulatePile(gpa: std.mem.Allocator, count: usize, steps: usize) ![]Pose {
    const world = try World.create(.{ .max_bodies = @intCast(count + 1) });
    defer world.destroy();
    _ = try world.addBody(ground);

    var prng: std.Random.DefaultPrng = .init(42);
    const rnd = prng.random();
    const descs = try gpa.alloc(BodyDesc, count);
    defer gpa.free(descs);
    for (descs, 0..) |*d, i| d.* = .{
        .position = .{ rnd.float(f64) * 4 - 2, 1 + @as(f64, @floatFromInt(i)) * 0.6, rnd.float(f64) * 4 - 2 },
        .rotation = .{ 0, @sin(rnd.float(f32)), 0, @cos(rnd.float(f32)) },
        .size = .{ 0.25, 0.25, 0.25 },
    };
    const ids = try gpa.alloc(Body, count);
    defer gpa.free(ids);
    try testing.expectEqual(count, world.addBodies(descs, ids));

    for (0..steps) |_| try world.step(1.0 / 60.0, 1);
    const out = try gpa.alloc(Pose, count);
    for (ids, out) |id, *p| p.* = world.pose(id).?;
    return out;
}

test "同样的输入多线程跑两遍，结果逐位相同" {
    try init(.{ .allocator = testing.allocator, .worker_threads = 4 });
    defer deinit();
    const first = try simulatePile(testing.allocator, 200, 120);
    defer testing.allocator.free(first);
    const second = try simulatePile(testing.allocator, 200, 120);
    defer testing.allocator.free(second);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(first), std.mem.sliceAsBytes(second));
}

test "双精度开关和库一致" {
    const options = @import("jolt_options");
    try testing.expectEqual(options.double_precision, doublePrecision());
}
