//! 物理世界：物体、宽相和步进。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/PhysicsSystem.h / .cpp、Body/BodyInterface.cpp（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 三个层过滤器（对象层 → 宽相层、对象层对宽相层、对象层对）是编译期类型参数，不是虚接口（physics.md "收集器、过滤器"那行）。
//! - 没有 BodyInterface / 锁接口：物体的增删和读写直接是世界的方法，只在两步之间调（物体存储没有逐物体的锁）。
//! - 物体按列存（`body/bodies.zig`），一步里的循环直接走运动列的活动段。
//!
//! - 多线程（`pool` 不是 null 时）：各阶段之间有屏障（parallelFor 返回就是都做完了），不像上游那样按依赖建任务图。
//!   求解阶段的每个线程跑和上游一样的循环：先从拆开的大岛领批，领不到再领下一个岛。
//!   运动行按活动顺序放（入睡会挪行），所以位置阶段只记下要睡的物体，阶段结束后一起入睡
//!  （单线程时入睡的先后和上游一样，活动物体的顺序也就一样）。
//!
//! 进度：P4c 有重力、找碰撞对、窄相和接触约束、岛、速度 / 位置求解、积分、睡眠；连续碰撞检测和传感器是 P4d；
//! 大岛拆分和多线程是 P4e。
const std = @import("std");
const math = @import("math");
const body_mod = @import("body/root.zig");
const broadphase = @import("broadphase/root.zig");
const collision = @import("collision/root.zig");
const query = @import("shape/query.zig");
const manifold_mod = @import("collision/manifold.zig");
const contacts_mod = @import("constraints/contact_manager.zig");
const contact_part = @import("constraints/contact_part.zig");
const geometry = @import("geometry/root.zig");
const quick_sort = @import("quick_sort.zig");
const IslandBuilder = @import("constraints/island_builder.zig").IslandBuilder;
const splitter_mod = @import("constraints/large_island_splitter.zig");
const constraint_mod = @import("constraints/constraint.zig");
const ConstraintManager = constraint_mod.ConstraintManager;
pub const ConstraintId = constraint_mod.ConstraintId;
pub const Constraint = constraint_mod.Constraint;
pub const ConstraintSettings = constraint_mod.Settings;
const TaskPool = @import("core").TaskPool;
const Atomic = std.atomic.Value;
const PhysicsSettings = @import("settings.zig").PhysicsSettings;
const BodyId = @import("body/id.zig").BodyId;
const bodies_impl = @import("body/bodies.zig");
const ContactManager = contacts_mod.ContactManager;
const ContactManifold = contacts_mod.ContactManifold;
const ContactListener = contacts_mod.ContactListener;
const NarrowPhaseQuery = @import("narrow_phase_query.zig").NarrowPhaseQuery;
const contact_listener_mod = @import("constraints/contact_listener.zig");
const Allocator = std.mem.Allocator;
const Mat4 = math.Mat4;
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
    /// 一步里最多处理多少对物体（包围盒重叠的对，远多于真正接触的）；多出来的会穿过去
    max_body_pairs: u32 = 65536,
    /// 一步里最多多少个接触约束；多出来的会穿过去
    max_contact_constraints: u32 = 10240,
};

pub const UpdateErrors = contacts_mod.UpdateErrors;

/// 物理世界。BpInterface：`broadPhaseLayer(ObjectLayer) BroadPhaseLayer`；
/// ObjectVsBp：`shouldCollide(ObjectLayer, BroadPhaseLayer) bool`；PairFilter：`shouldCollide(ObjectLayer, ObjectLayer) bool`
///（都可以是指针类型，比如 `*const layers.ObjectLayerPairFilterTable`）。
pub fn World(comptime BpInterface: type, comptime ObjectVsBp: type, comptime PairFilter: type) type {
    return struct {
        const Self = @This();
        const LayerBpFilter = LayerBpFilterOf(ObjectVsBp);
        const LayerObjectFilter = LayerObjectFilterOf(PairFilter);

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
        /// 这一步热启动的冲量比例
        warm_start_impulse_ratio: f32 = 0,
        /// 这一步子步的时长
        step_dt: f32 = 0,
        contacts: ContactManager,
        islands: IslandBuilder,
        splitter: splitter_mod.LargeIslandSplitter = .{},
        /// 关节约束
        constraints: ConstraintManager = .{},
        /// 这一个子步活动的关节约束（约束表的槽位，子步开始时取；岛和拆分里的约束下标指向它）
        active_constraints: []u32 = &.{},
        /// 任务池（应用全程序一个）；null 时单线程。结果和线程数无关
        pool: ?*TaskPool = null,
        /// 求解阶段下一个没人领的岛
        next_island: Atomic(u32) align(std.atomic.cache_line) = .init(0),
        /// 位置阶段要睡的物体（阶段结束后一起入睡）：拆开的大岛的、其余的岛的
        split_sleep: SleepList = .{},
        island_sleep: SleepList = .{},
        /// 分块更新大岛时：到现在为止的物体都能睡
        all_can_sleep: Atomic(bool) align(std.atomic.cache_line) = .init(true),
        /// 每步的临时内存（岛的数组等），每步开始时整体重置
        step_arena: std.heap.ArenaAllocator,
        /// 找碰撞：每个任务一个物体对队列（找到、还没做窄相的），每个 pairs_per_queue 个，都在 pair_buffer 里
        pair_queues: []PairQueue = &.{},
        pair_buffer: []broadphase.BodyPair = &.{},
        pairs_per_queue: u32 = 0,
        /// 找碰撞：下一个没人领的活动物体
        next_active: Atomic(u32) align(std.atomic.cache_line) = .init(0),
        /// 找碰撞阶段里顺便做的宽相更新准备的结果
        bp_update: broadphase.BroadPhase.UpdateState = .{},
        bp_error: ?Allocator.Error = null,
        /// 上一次 step 里出的问题（缓存或约束满了，多出来的接触被丢掉）
        last_errors: UpdateErrors = .{},
        /// 各阶段累计的耗时（基准和以后的性能面板用；调用方自己清零）
        timings: StepTimings = .{},

        /// 原地初始化（宽相里有指回自己的指针）
        pub fn init(w: *Self, gpa: Allocator, io: std.Io, s: WorldSettings, bp_interface: BpInterface, ovb_filter: ObjectVsBp, pair_filter: PairFilter) !void {
            var bodies = try Bodies.init(gpa, s.max_bodies);
            errdefer bodies.deinit();
            var contacts = try ContactManager.init(gpa, s.max_body_pairs, s.max_contact_constraints);
            errdefer contacts.deinit();
            var islands = try IslandBuilder.init(gpa, s.max_bodies);
            errdefer islands.deinit();
            w.* = .{
                .gpa = gpa,
                .bodies = bodies,
                .broad_phase = undefined,
                .bp_interface = bp_interface,
                .ovb_filter = ovb_filter,
                .pair_filter = pair_filter,
                .contacts = contacts,
                .islands = islands,
                .step_arena = .init(gpa),
            };
            errdefer w.step_arena.deinit();
            try w.broad_phase.init(gpa, io, s.max_bodies, s.num_broad_phase_layers);
        }

        /// 连同剩下的物体一起释放
        pub fn deinit(w: *Self) void {
            w.broad_phase.deinit();
            w.bodies.deinit();
            w.contacts.deinit();
            w.islands.deinit();
            w.step_arena.deinit();
            w.constraints.deinit(w.gpa);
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

        /// 在质心上加冲量（立刻改速度，按自由度屏蔽、按上限截断）并唤醒；只对动态物体（上游 BodyInterface::AddImpulse）
        pub fn addImpulse(w: *Self, id: BodyId, impulse: Vec3) void {
            const m = w.dynamicRow(id) orelse return;
            const ms = w.bodies.motions.slice();
            setVelocityClamped(&w.bodies, id.index, ms.items(.linear_velocity)[m] + math.scale(impulse, ms.items(.inv_mass)[m]), ms.items(.angular_velocity)[m]);
            w.wake(id);
        }

        /// 在世界点 point 上加冲量（也改角速度）并唤醒；只对动态物体
        pub fn addImpulseAt(w: *Self, id: BodyId, impulse: Vec3, point: Vec3d) void {
            const m = w.dynamicRow(id) orelse return;
            const rows = w.bodies.rows.slice();
            const ms = w.bodies.motions.slice();
            const r = math.cast(f32, point - rows.items(.position)[id.index]);
            const dw = bodies_impl.worldInverseInertiaTimes(rows.items(.rotation)[id.index], ms.items(.inertia_rotation)[m], ms.items(.inv_inertia_diagonal)[m], ms.items(.allowed_dofs)[m], math.cross(r, impulse));
            setVelocityClamped(&w.bodies, id.index, ms.items(.linear_velocity)[m] + math.scale(impulse, ms.items(.inv_mass)[m]), ms.items(.angular_velocity)[m] + dw);
            w.wake(id);
        }

        /// 移动物体（原点的世界位置和旋转），更新包围盒和宽相；按要求唤醒非静态物体（上游 BodyInterface::SetPositionAndRotation）
        pub fn setPositionAndRotation(w: *Self, id: BodyId, pos: Vec3d, rot: Quat, activation: Activation) void {
            std.debug.assert(w.bodies.isValid(id));
            const i = id.index;
            const rows = w.bodies.rows.slice();
            rows.items(.rotation)[i] = rot;
            rows.items(.position)[i] = pos + math.cast(f64, rot.rotate(rows.items(.shape)[i].?.centerOfMass()));
            w.bodies.updateBounds(i);
            if (rows.items(.flags)[i].in_broad_phase) {
                var one = [_]BodyId{id};
                w.broad_phase.notifyBodiesAabbChanged(&w.bodies, &one, true);
                if (activation == .activate and rows.items(.motion_type)[i] != .static) w.wake(id);
            }
        }

        // ── 关节约束 ──

        /// 建约束：body1 是父（无效编号表示固定到世界）、body2 是子；属性在世界空间时按两个物体现在的位姿换到本地。
        /// 不唤醒物体（和上游 AddConstraint 一样）
        pub fn addConstraint(w: *Self, s: ConstraintSettings, body1: BodyId, body2: BodyId) Allocator.Error!ConstraintId {
            std.debug.assert(body1.isInvalid() or w.bodies.isValid(body1));
            std.debug.assert(w.bodies.isValid(body2));
            return w.constraints.add(w.gpa, &w.bodies, s, body1, body2);
        }

        /// 删约束（删物体之前要先删连着它的约束）
        pub fn removeConstraint(w: *Self, id: ConstraintId) void {
            w.constraints.remove(id);
        }

        /// 句柄还有效时的约束（改开关、马达、限位等；指针在下一次 addConstraint 前有效）
        pub fn constraint(w: *Self, id: ConstraintId) ?*Constraint {
            return w.constraints.get(id);
        }

        // ── 查询 ──

        /// 世界查询（射线、点、形状碰撞、形状扫掠）；在两步之间用
        pub fn narrowPhaseQuery(w: *const Self) NarrowPhaseQuery {
            return .{ .broad_phase = &w.broad_phase, .bodies = &w.bodies };
        }

        /// 对象层 layer 能碰的宽相层（上游 DefaultBroadPhaseLayerFilter）
        pub fn broadPhaseLayerFilter(w: *const Self, layer: broadphase.ObjectLayer) LayerBpFilter {
            return .{ .ovb = w.ovb_filter, .layer = layer };
        }

        /// 对象层 layer 能碰的对象层（上游 DefaultObjectLayerFilter）
        pub fn objectLayerFilter(w: *const Self, layer: broadphase.ObjectLayer) LayerObjectFilter {
            return .{ .pair = w.pair_filter, .layer = layer };
        }

        // ── 接触事件 ──

        /// 设接触监听器（null 去掉；两步之间设）。回调在找碰撞的工作线程上来，见 ContactListener
        pub fn setContactListener(w: *Self, listener: ?ContactListener) void {
            w.contacts.listener = listener;
        }

        /// 上一步这两个物体有没有接触（上游 WereBodiesInContact）
        pub fn wereBodiesInContact(w: *const Self, a: BodyId, b: BodyId) bool {
            return w.contacts.wereBodiesInContact(a, b);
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
            w.last_errors = .{};
            // 没有活动物体或者时间没走：只整理宽相；时间走了的话上一步的接触都算没了
            if (w.bodies.num_active == 0 or dt <= 0) {
                try w.updateBroadPhase();
                if (dt > 0) w.contacts.finalizeContactCache();
                return;
            }
            const step_dt = dt / @as(f32, @floatFromInt(collision_steps));
            // 和上一步子步时长的比例给热启动用；限到 4 倍以内，防止帧长突变时冲量过大
            w.warm_start_impulse_ratio = if (w.previous_step_delta_time > 0) @min(step_dt / w.previous_step_delta_time, 4) else 0;
            w.previous_step_delta_time = step_dt;
            w.step_dt = step_dt;
            _ = w.step_arena.reset(.retain_capacity);
            const arena = w.step_arena.allocator();
            w.contacts.errors = .{};
            defer w.last_errors = w.contacts.errors;
            defer w.resetSubStep();
            for (0..collision_steps) |i| {
                if (i > 0) w.resetSubStep();
                try w.islands.prepareContactConstraints(arena, w.contacts.maxConstraints());
                w.contacts.prepareStep();
                // 子步开始时活动的关节约束（步进中唤醒的物体会让更多约束变成活动的，不算）
                w.active_constraints = try w.constraints.activeConstraints(arena, &w.bodies);
                try w.islands.prepareNonContactConstraints(arena, @intCast(w.active_constraints.len));
                const ctx: contacts_mod.StepContext = .{ .bodies = &w.bodies, .islands = &w.islands, .settings = &w.settings, .dt = step_dt, .gravity = w.gravity };

                var lap: Lap = .start(w.broad_phase.io);
                w.broad_phase.lockModifications();
                // 这一步开始时活动的物体才受重力（这一步里被唤醒的不受）；重力在找碰撞之前（弹性要用新速度）
                w.parallelRange(f32, step_dt, w.bodies.num_active, 256, applyGravityRange);
                w.timings.gravity += lap.next();
                // 关节约束：算速度约束的属性；建岛时唤醒睡着的物体（在找碰撞之前，新唤醒的也要找碰撞对；
                // 在重力之后，它们这一步不受重力，和上游一样）
                w.parallelRange(f32, step_dt, w.active_constraints.len, 16, setupConstraintsRange);
                for (w.active_constraints, 0..) |slot, k| w.constraints.at(slot).buildIslands(@intCast(k), &w.islands, &w.bodies);
                w.timings.constraints += lap.next();
                // 宽相的更新准备（建新树）在找碰撞阶段里由一个任务顺便做，找碰撞对还在旧树上找，之后再换树
                w.bp_update = .{};
                w.bp_error = null;
                w.findCollisions(arena, ctx) catch |e| {
                    w.broad_phase.unlockModifications();
                    return e;
                };
                if (w.bp_error) |e| {
                    w.broad_phase.unlockModifications();
                    return e;
                }
                w.timings.collisions += lap.next();
                w.broad_phase.updateFinalize(w.bp_update);
                w.broad_phase.unlockModifications();
                w.timings.broad_phase_update += lap.next();

                try w.islands.finalize(arena, w.bodies.activeBodies(), w.contacts.numConstraints());
                if (w.settings.use_large_island_splitter) try w.splitter.prepare(arena, &w.islands, w.bodies.num_active);
                w.setIslandIndices();
                w.timings.islands += lap.next();
                // 热启动比例只在第一个子步补帧长变化
                const ratio: f32 = if (!w.settings.constraint_warm_start) 0 else if (i == 0) w.warm_start_impulse_ratio else 1;
                w.next_island.store(0, .monotonic);
                w.runJobs(f32, ratio, solveVelocityJob);
                w.timings.solve_velocity += lap.next();
                // 做连续碰撞检测的物体先不移动，扫掠找到最早的碰撞后再移
                const ccd = try CcdStep.init(arena, w.bodies.num_active_ccd, w.bodies.num_active);
                w.parallelRange(IntegrateArgs, .{ .dt = step_dt, .ccd = ccd }, w.bodies.num_active, 256, integrateVelocityRange);
                w.timings.integrate += lap.next();
                w.findCcdContacts(ctx, ccd);
                try w.resolveCcdContacts(arena, ccd);
                w.contacts.finalizeContactCache();
                w.timings.ccd_and_cache += lap.next();
                try w.split_sleep.reset(arena, w.bodies.num_active);
                try w.island_sleep.reset(arena, w.bodies.num_active);
                w.next_island.store(0, .monotonic);
                w.splitter.prepareForSolvePositions();
                const pa: PositionArgs = .{ .dt = step_dt, .is_last = i == collision_steps - 1 };
                w.runJobs(PositionArgs, pa, solvePositionJob);
                w.updateSplitIslands(pa);
                // 一起入睡（会挪运动行）：拆开的大岛在前，单线程时先后和上游一样
                //（上游先做完拆开的岛再做小岛；小岛都不到 128 个物体，只走缓冲，所以接在后面和上游一个缓冲的先后一样）
                w.bodies.deactivate(w.split_sleep.items());
                w.bodies.deactivate(w.island_sleep.items());
                w.timings.solve_position += lap.next();
            }
            w.timings.steps += 1;
        }

        /// 找碰撞（上游 JobFindCollisions）：每个任务领 16 个一批的活动物体到宽相里找物体对，放进自己的队列；
        /// 活动物体都领完了再从各队列一对一对拿来做窄相（先拿下一个任务的）；窄相唤醒了物体时先去找新活动的物体的对。
        /// 唤醒延迟到阶段结束才挪行（见 Bodies）。单线程时是一个任务，顺序和上游单线程一样
        fn findCollisions(w: *Self, arena: Allocator, ctx: contacts_mod.StepContext) Allocator.Error!void {
            const jobs: u32 = if (w.pool) |p| p.threads() else 1;
            w.pair_queues = try arena.alloc(PairQueue, jobs);
            for (w.pair_queues) |*q| q.* = .{};
            w.pairs_per_queue = w.settings.max_in_flight_body_pairs / jobs;
            w.pair_buffer = try arena.alloc(broadphase.BodyPair, @as(usize, w.pairs_per_queue) * jobs);
            w.next_active.store(0, .monotonic);
            w.bodies.beginDeferredActivation();
            w.runJobs(contacts_mod.StepContext, ctx, findCollisionsJob);
            w.bodies.commitDeferredActivation();
        }

        fn findCollisionsJob(w: *Self, step_ctx: contacts_mod.StepContext, job: u32) void {
            const batch_size = 16;
            var batch: [batch_size]BodyId = undefined;
            var cache_alloc: contacts_mod.CacheAllocator = .{};
            var ctx = step_ctx;
            ctx.cache_alloc = &cache_alloc;
            var collector: PairCollector = .{ .w = w, .ctx = ctx, .queue = job };
            const num_queues: u32 = @intCast(w.pair_queues.len);
            // 最后一个任务先做宽相更新准备（建新树，不碰旧树，和找对可以同时做；上游是单独的任务）
            if (job == num_queues - 1) {
                var lap: Lap = .start(w.broad_phase.io);
                if (w.broad_phase.updatePrepare(&w.bodies)) |s| w.bp_update = s else |e| w.bp_error = e;
                w.timings.broad_phase_update += lap.next();
            }
            var read_queue = (job + 1) % num_queues;
            while (true) {
                const begin = w.next_active.load(.monotonic);
                const count = w.bodies.activeCount();
                if (begin < count) {
                    const end = @min(count, begin + batch_size);
                    if (w.next_active.cmpxchgWeak(begin, end, .monotonic, .monotonic) != null) continue;
                    // 宽相会按层重排传进去的数组，先抄一份
                    const ids = batch[0 .. end - begin];
                    for (ids, begin..) |*id, k| id.* = w.bodies.activeBodyAt(@intCast(k));
                    w.broad_phase.findCollidingPairs(&w.bodies, ids, w.settings.speculative_contact_distance, w.ovb_filter, w.pair_filter, &collector);
                    continue;
                }
                // 从各队列拿一对；都空了就结束
                const first = read_queue;
                while (true) {
                    const q = &w.pair_queues[read_queue];
                    const r = q.read.load(.monotonic);
                    if (r >= q.write.load(.acquire)) {
                        read_queue = (read_queue + 1) % num_queues;
                        if (read_queue == first) return;
                        continue;
                    }
                    // 先拷出来再抢：抢到了说明拷的时候写的人还没绕回来覆盖它（上游一样）
                    const pair = w.pair_buffer[read_queue * w.pairs_per_queue + r % w.pairs_per_queue];
                    if (q.read.cmpxchgStrong(r, r + 1, .monotonic, .monotonic) == null) {
                        w.processBodyPair(ctx, pair);
                        break;
                    }
                }
            }
        }

        /// 宽相找到的对放进自己的队列；队列满了就当场做窄相（上游 MyBodyPairCallback）
        const PairCollector = struct {
            w: *Self,
            ctx: contacts_mod.StepContext,
            queue: u32,

            pub fn addHit(c: *PairCollector, pair: broadphase.BodyPair) void {
                const w = c.w;
                const q = &w.pair_queues[c.queue];
                // 只有自己写
                const wr = q.write.load(.monotonic);
                if (wr - q.read.load(.monotonic) >= w.pairs_per_queue) {
                    w.processBodyPair(c.ctx, pair);
                    return;
                }
                w.pair_buffer[c.queue * w.pairs_per_queue + wr % w.pairs_per_queue] = pair;
                q.write.store(wr + 1, .release);
            }
        };

        /// 一对物体的窄相（上游 ProcessBodyPair）：缓存还能用就直接用，否则形状对形状碰撞、合并流形、加接触约束
        fn processBodyPair(w: *Self, ctx: contacts_mod.StepContext, pair: broadphase.BodyPair) void {
            const b = &w.bodies;
            var b1: u32 = pair.a.index;
            var b2: u32 = pair.b.index;
            std.debug.assert(b.isActive(b1));
            const rows = b.rows.slice();
            const types = rows.items(.motion_type);
            // 运动方式高的做物体 1（在运动物体的坐标里算，避免大静态物体对小动态物体的精度问题）；一样时编号小的做物体 1
            if (@intFromEnum(types[b1]) < @intFromEnum(types[b2]) or (types[b1] == types[b2] and pair.b.raw() < pair.a.raw())) std.mem.swap(u32, &b1, &b2);
            const flags = rows.items(.flags);
            if (w.settings.use_body_pair_contact_cache and !(flags[b1].invalidate_contact_cache or flags[b2].invalidate_contact_cache)) {
                if (w.contacts.getContactsFromCache(ctx, b1, b2)) return;
            }
            // 没碰到也要记一条（下一步知道这对没有接触）
            const body_pair = w.contacts.addBodyPair(ctx, b1, b2) orelse return;
            const is_sensor = flags[b1].is_sensor or flags[b2].is_sensor;
            var settings: collision.CollideShapeSettings = .{
                .collect_faces_mode = .collect_faces,
                .active_edge_mode = if (w.settings.check_active_edges) .collide_only_with_active else .collide_with_all,
                .max_separation_distance = if (is_sensor) 0 else w.settings.speculative_contact_distance,
                .active_edge_movement_direction = velocityOf(b, b1) - velocityOf(b, b2),
                .internal_edge_removal_vertex_tolerance_sq = w.settings.internal_edge_removal_vertex_tolerance_sq,
            };
            // 相对物体 1 的质心算
            const offset = rows.items(.position)[b1];
            const transform1 = Mat4.fromQuat(rows.items(.rotation)[b1]);
            var transform2 = Mat4.fromQuat(rows.items(.rotation)[b2]);
            const t2 = math.cast(f32, rows.items(.position)[b2] - offset);
            transform2.cols[3] = .{ t2[0], t2[1], t2[2], 1 };
            const shape1 = rows.items(.shape)[b1].?;
            const shape2 = rows.items(.shape)[b2].?;
            const one: Vec3 = @splat(1);
            // 强化的去内部边：要和所有边碰撞，内部边由收集器去掉
            const enhanced = flags[b1].enhanced_internal_edge_removal or flags[b2].enhanced_internal_edge_removal;
            if (enhanced) settings.active_edge_mode = .collide_with_all;
            var link_and_activate = true;
            const validator: PairValidator = .init(&w.contacts, b, b1, b2, offset);
            if (w.settings.use_manifold_reduction and flags[b1].use_manifold_reduction and flags[b2].use_manifold_reduction) {
                var collector: ReductionCollector = .{ .settings = &w.settings, .base = offset, .body2 = b.idOf(b2), .validator = validator };
                if (enhanced)
                    collision.internal_edge_removal.collideShapeVsShape(shape1, shape2, one, one, transform1, transform2, .{}, .{}, settings, &collector, allow_all_shapes)
                else
                    collision.collideShapeVsShape(shape1, shape2, one, one, transform1, transform2, .{}, .{}, settings, &collector, allow_all_shapes);
                for (collector.manifolds[0..collector.count]) |*m| {
                    // 合并过的法线是几个法线之和
                    m.manifold.world_space_normal = math.normalize(m.manifold.world_space_normal);
                    if (m.manifold.points_on1.len > 4) manifold_mod.prune(m.manifold.world_space_normal, &m.manifold.points_on1, &m.manifold.points_on2);
                    w.contacts.addContactConstraint(ctx, &link_and_activate, body_pair, b1, b2, &m.manifold);
                }
            } else {
                var collector: DirectCollector = .{ .w = w, .ctx = ctx, .base = offset, .body_pair = body_pair, .b1 = b1, .b2 = b2, .link_and_activate = &link_and_activate, .validator = validator };
                if (enhanced)
                    collision.internal_edge_removal.collideShapeVsShape(shape1, shape2, one, one, transform1, transform2, .{}, .{}, settings, &collector, allow_all_shapes)
                else
                    collision.collideShapeVsShape(shape1, shape2, one, one, transform1, transform2, .{}, .{}, settings, &collector, allow_all_shapes);
            }
        }

        /// 不合并流形：每个碰撞结果各是一个流形，当场加约束
        const DirectCollector = struct {
            w: *Self,
            ctx: contacts_mod.StepContext,
            base: Vec3d,
            body_pair: u32,
            b1: u32,
            b2: u32,
            link_and_activate: *bool,
            validator: PairValidator,

            pub fn addHit(c: *DirectCollector, r: collision.CollideShapeResult) void {
                if (!c.validator.accept(&r)) return;
                const s = &c.w.settings;
                var m: ContactManifold = .{
                    .base_offset = c.base,
                    .world_space_normal = math.normalize(r.penetration_axis),
                    .penetration_depth = r.penetration_depth,
                    .sub_shape_id1 = r.sub_shape_id1,
                    .sub_shape_id2 = r.sub_shape_id2,
                };
                manifold_mod.betweenTwoFaces(r.contact_point_on1, r.contact_point_on2, r.penetration_axis, s.speculative_contact_distance + s.manifold_tolerance, &r.shape1_face, &r.shape2_face, &m.points_on1, &m.points_on2);
                if (m.points_on1.len > 4) manifold_mod.prune(m.world_space_normal, &m.points_on1, &m.points_on2);
                c.w.contacts.addContactConstraint(c.ctx, c.link_and_activate, c.body_pair, c.b1, c.b2, &m);
            }
            pub fn earlyOutFraction(c: *const DirectCollector) f32 {
                return c.validator.earlyOutFraction();
            }
            pub fn shouldEarlyOut(c: *const DirectCollector) bool {
                return c.validator.reject_all;
            }
            pub fn bodyId(c: *const DirectCollector) BodyId {
                return c.w.bodies.idOf(c.b2);
            }
        };

        fn updateBroadPhase(w: *Self) !void {
            w.broad_phase.lockModifications();
            defer w.broad_phase.unlockModifications();
            const state = try w.broad_phase.updatePrepare(&w.bodies);
            w.broad_phase.updateFinalize(state);
        }

        /// 给岛里的物体记下岛号（上游 JobBodySetIslandIndex）
        fn setIslandIndices(w: *Self) void {
            const motion = w.bodies.rows.items(.motion);
            const island_index = w.bodies.motions.items(.island_index);
            var island: u32 = 0;
            while (island < w.islands.num_islands) : (island += 1) {
                for (w.islands.bodiesInIsland(island)) |id| island_index[motion[id.index]] = island;
            }
        }

        /// 一个子步结束（或出错退出）：清掉岛和拆分的每步数据（内存在每步 arena 里）
        fn resetSubStep(w: *Self) void {
            w.islands.resetIslands();
            w.splitter.reset();
        }

        /// 在任务池的每个线程上跑一个任务循环（各自领活，领不到就退出），任务号 0..threads()；没有池时在这个线程上跑一个
        fn runJobs(w: *Self, comptime A: type, args: A, comptime job: fn (*Self, A, u32) void) void {
            const pool = w.pool orelse return job(w, args, 0);
            const Ctx = struct {
                w: *Self,
                args: A,
                fn run(c: @This(), index: usize, _: usize, _: u32) void {
                    job(c.w, c.args, @intCast(index));
                }
            };
            pool.parallelFor(pool.threads(), 1, Ctx{ .w = w, .args = args }, Ctx.run);
        }

        /// 解速度约束的任务循环（上游 JobSolveVelocityConstraints）：先从拆开的大岛领批（第 0 次迭代热启动，
        /// 最后一次迭代存冲量）；领不到就领下一个岛：接触按键排序，大岛拆开，小岛当场热启动、迭代、存冲量
        fn solveVelocityJob(w: *Self, ratio: f32, _: u32) void {
            const use_splitter = w.settings.use_large_island_splitter;
            var check_islands = true;
            var check_split = use_splitter;
            while (true) {
                if (check_split) switch (w.splitter.fetchNextBatch()) {
                    .batch => |batch| {
                        if (batch.first_iteration) {
                            w.warmStartConstraints(batch.constraints, ratio, null);
                            w.contacts.warmStart(&w.bodies, batch.contacts, ratio, null);
                        } else {
                            _ = w.solveConstraintsVelocity(batch.constraints, w.step_dt);
                            _ = w.contacts.solveVelocity(&w.bodies, batch.contacts);
                        }
                        if (w.splitter.markBatchProcessed(batch).last_iteration) w.contacts.storeAppliedImpulses(batch.contacts);
                        continue;
                    },
                    .waiting => {},
                    .done => check_split = false,
                };
                if (check_islands) {
                    const island = w.next_island.fetchAdd(1, .monotonic);
                    // 岛按约束数从多到少排：遇到第一个没有的，后面都没有
                    const has_island = island < w.islands.num_islands;
                    const cons: []u32 = if (has_island) w.islands.constraintsInIsland(island) else &.{};
                    const items: []u32 = if (has_island) w.islands.contactsInIsland(island) else &.{};
                    if (items.len == 0 and cons.len == 0) {
                        check_islands = false;
                        continue;
                    }
                    // 排序让求解顺序确定
                    w.constraints.sortConstraints(w.active_constraints, cons);
                    w.contacts.sortContacts(&w.bodies, items);
                    var steps: contacts_mod.SolverSteps = .{ .settings = &w.settings };
                    if (use_splitter and w.splitter.splitIsland(island, &w.islands, &w.bodies, &w.contacts, &w.constraints, w.active_constraints, &steps)) {
                        // 位置阶段看它判断这个岛走不走拆分的批
                        w.islands.setNumPositionSteps(island, steps.num_position_steps);
                        continue;
                    }
                    w.warmStartConstraints(cons, ratio, &steps);
                    w.contacts.warmStart(&w.bodies, items, ratio, &steps);
                    steps.finalize();
                    w.islands.setNumPositionSteps(island, steps.num_position_steps);
                    for (0..steps.num_velocity_steps) |_| {
                        const a = w.solveConstraintsVelocity(cons, w.step_dt);
                        const b = w.contacts.solveVelocity(&w.bodies, items);
                        if (!a and !b) break;
                    }
                    w.contacts.storeAppliedImpulses(items);
                } else if (check_split) {
                    // 大岛还有活但这会儿领不到（别的线程在做这组最后几批）
                    std.Thread.yield() catch {};
                } else break;
            }
        }

        // ── 关节约束在步进里的部分（items 是活动约束的下标）──

        fn setupConstraintsRange(w: *Self, dt: f32, begin: usize, end: usize) void {
            for (w.active_constraints[begin..end]) |slot| w.constraints.at(slot).setupVelocity(&w.bodies, dt);
        }

        /// 热启动；steps 收集约束的迭代次数覆盖（上游 sWarmStartVelocityConstraints）
        fn warmStartConstraints(w: *Self, items: []const u32, ratio: f32, steps: ?*contacts_mod.SolverSteps) void {
            for (items) |ci| {
                const c = w.constraints.at(w.active_constraints[ci]);
                if (steps) |s| c.addSteps(s);
                c.warmStart(&w.bodies, ratio);
            }
        }

        fn solveConstraintsVelocity(w: *Self, items: []const u32, dt: f32) bool {
            var any = false;
            for (items) |ci| {
                if (w.constraints.at(w.active_constraints[ci]).solveVelocity(&w.bodies, dt)) any = true;
            }
            return any;
        }

        fn solveConstraintsPosition(w: *Self, items: []const u32, dt: f32) bool {
            var any = false;
            for (items) |ci| {
                if (w.constraints.at(w.active_constraints[ci]).solvePosition(&w.bodies, dt, w.settings.baumgarte)) any = true;
            }
            return any;
        }

        /// 把 0..count 切成 grain 大的块并行调 f（没有池时一次调完）
        fn parallelRange(w: *Self, comptime A: type, args: A, count: usize, grain: usize, comptime f: fn (*Self, A, usize, usize) void) void {
            const pool = w.pool orelse return f(w, args, 0, count);
            const Ctx = struct {
                w: *Self,
                args: A,
                fn run(c: @This(), begin: usize, end: usize, _: u32) void {
                    f(c.w, c.args, begin, end);
                }
            };
            pool.parallelFor(count, grain, Ctx{ .w = w, .args = args }, Ctx.run);
        }

        /// 重力、累积的力和力矩、阻尼、陀螺力（上游 JobApplyGravity / MotionProperties::ApplyForceTorqueAndDragInternal）：活动行 begin..end
        fn applyGravityRange(w: *Self, dt: f32, begin: usize, end: usize) void {
            const rows = w.bodies.rows.slice();
            const ms = w.bodies.motions.slice();
            const types = rows.items(.motion_type);
            const rotations = rows.items(.rotation);
            const flags = rows.items(.flags);
            for (ms.items(.body)[begin..end], begin..) |id, m| {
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

        /// 辛欧拉：先转（角速度拆成轴和角），再按新速度平移（上游 JobIntegrateVelocity）。
        /// 线性扫掠的物体一步移动超过内切半径的一定比例时先不平移，记为连续碰撞检测的物体
        ///（先转再扫：细长的物体碰到远离质心的地方时能转开，不会像被粘住一样停在斜着的姿势）
        const IntegrateArgs = struct { dt: f32, ccd: CcdStep };

        fn integrateVelocityRange(w: *Self, a: IntegrateArgs, begin: usize, end: usize) void {
            const dt = a.dt;
            const ccd = a.ccd;
            const rows = w.bodies.rows.slice();
            const ms = w.bodies.motions.slice();
            const types = rows.items(.motion_type);
            for (ms.items(.body)[begin..end], begin..) |id, m| {
                const i = id.index;
                const lv = &ms.items(.linear_velocity)[m];
                const av = &ms.items(.angular_velocity)[m];
                // 运动学物体不限速
                if (types[i] == .dynamic) {
                    lv.* = bodies_impl.clampLength(lv.*, ms.items(.max_linear_velocity)[m]);
                    av.* = bodies_impl.clampLength(av.*, ms.items(.max_angular_velocity)[m]);
                }
                const rot = &rows.items(.rotation)[i];
                rot.* = bodies_impl.addRotationStep(rot.*, math.scale(av.*, dt));
                const delta = math.scale(lv.*, dt);
                ccd.active_to_ccd[m] = -1;
                // 运动学物体停不下来、传感器不做连续碰撞检测
                if (ms.items(.motion_quality)[m] == .linear_cast and types[i] == .dynamic and !rows.items(.flags)[i].is_sensor) {
                    const inner = rows.items(.shape)[i].?.innerRadius();
                    std.debug.assert(inner > 0); // 没有内切半径的形状不能做线性扫掠
                    const threshold = w.settings.linear_cast_threshold * inner;
                    if (math.lengthSq(delta) > threshold * threshold) {
                        // 顺序和线程有关：处理时按碰撞时刻和编号排序
                        const k = ccd.len.fetchAdd(1, .monotonic);
                        ccd.active_to_ccd[m] = @intCast(k);
                        ccd.list[k] = .{
                            .body1 = id,
                            .delta_position = delta,
                            .linear_cast_threshold_sq = threshold * threshold,
                            .max_penetration = @min(w.settings.penetration_slop, w.settings.linear_cast_max_penetration * inner),
                        };
                        continue;
                    }
                }
                rows.items(.position)[i] += math.cast(f64, bodies_impl.lockTranslation(delta, ms.items(.allowed_dofs)[m]));
            }
        }

        /// 做连续碰撞检测的物体：按这一步的移动扫掠，找最早的碰撞（上游 JobFindCCDContacts）
        fn findCcdContacts(w: *Self, ctx: contacts_mod.StepContext, ccd: CcdStep) void {
            const b = &w.bodies;
            const settings: collision.ShapeCastSettings = .{
                .use_shrunken_shape_and_convex_radius = true,
                .back_face_mode_triangles = .ignore_back_faces,
                .back_face_mode_convex = .ignore_back_faces,
                .return_deepest_point = true,
                .collect_faces_mode = .collect_faces,
                .active_edge_mode = if (w.settings.check_active_edges) .collide_only_with_active else .collide_with_all,
            };
            // 监听器的添加 / 持续要在接触缓存里记一条
            var cache_alloc: contacts_mod.CacheAllocator = .{};
            for (ccd.items()) |*cb| {
                const i = cb.body1.index;
                const rows = b.rows.slice();
                const shape = rows.items(.shape)[i].?;
                const start = rows.items(.position)[i];
                const rot = rows.items(.rotation)[i];
                const cast: collision.ShapeCastD = .{ .shape = shape, .position_com = start, .rotation = rot, .direction = cb.delta_position };
                var result: collision.ShapeCastResult = undefined;
                var np: CcdNarrowCollector = .{ .w = w, .ccd = ccd, .cb = cb, .result = &result, .dt = ctx.dt };
                const world_bounds = bodies_impl.boundsOf(shape, start, rot);
                var bp: CcdBroadCollector = .{ .w = w, .ccd = ccd, .cb = cb, .cast = cast, .world_bounds = world_bounds, .settings = settings, .np = &np, .dt = ctx.dt };
                const layer = rows.items(.object_layer)[i];
                w.broad_phase.castAabbNoLock(.{ .box = world_bounds, .direction = cb.delta_position }, &bp, LayerBpFilter{ .ovb = w.ovb_filter, .layer = layer }, LayerObjectFilter{ .pair = w.pair_filter, .layer = layer });
                if (cb.fraction_plus_slop >= 1) continue;
                // 有碰撞：算接触流形，取接触点的平均（加在平均点上的冲量和加在所有点上一样）
                const c = result.contact;
                var m: ContactManifold = .{ .base_offset = start, .world_space_normal = cb.contact_normal, .penetration_depth = c.penetration_depth, .sub_shape_id1 = c.sub_shape_id1, .sub_shape_id2 = c.sub_shape_id2 };
                manifold_mod.betweenTwoFaces(c.contact_point_on1, c.contact_point_on2, c.penetration_axis, w.settings.manifold_tolerance, &c.shape1_face, &c.shape2_face, &m.points_on1, &m.points_on2);
                cb.contact_settings = w.contacts.onCcdContactAdded(b, &cache_alloc, i, cb.body2.index, &m);
                const on2 = m.points_on2.items();
                if (on2.len > 1) {
                    var sum: Vec3 = @splat(0);
                    for (on2) |p| sum += p;
                    cb.contact_point_on2 = start + math.cast(f64, math.scale(sum, 1 / @as(f32, @floatFromInt(on2.len))));
                } else cb.contact_point_on2 = start + math.cast(f64, c.contact_point_on2);
            }
        }

        /// 按碰撞时刻从早到晚处理：解一次接触（法向 + 摩擦）、移到碰撞位置（上游 JobResolveCCDContacts）
        fn resolveCcdContacts(w: *Self, arena: Allocator, ccd: CcdStep) Allocator.Error!void {
            const list = ccd.items();
            if (list.len == 0) return;
            const b = &w.bodies;
            // 先处理早的碰撞（确定性；并且更早的碰撞能取消另一个物体更晚的碰撞）
            const order = try arena.alloc(u32, list.len);
            for (order, 0..) |*o, k| o.* = @intCast(k);
            quick_sort.quickSort(u32, order, list, struct {
                fn lt(l: []const CcdBody, x: u32, y: u32) bool {
                    if (l[x].fraction_plus_slop != l[y].fraction_plus_slop) return l[x].fraction_plus_slop < l[y].fraction_plus_slop;
                    return l[x].body1.raw() < l[y].body1.raw();
                }
            }.lt);
            // 撞到的睡着的物体攒起来一起唤醒（每 64 个一批）
            var to_activate: [64]BodyId = undefined;
            var num_to_activate: usize = 0;
            for (order) |k| {
                const cb = &list[k];
                const i: u32 = cb.body1.index;
                if (!cb.body2.isInvalid()) {
                    const b2: u32 = cb.body2.index;
                    const cb2 = ccd.bodyOf(b, b2);
                    // 对方也在扫掠且它的碰撞更晚：取消它的碰撞，它只走到我们碰上的时刻（碰撞响应我们做）
                    if (cb2) |o| {
                        if (o.fraction > cb.fraction) {
                            o.body2 = .invalid;
                            o.fraction_plus_slop = cb.fraction;
                        }
                    }
                    // 对方先撞上别的了：只移到碰撞位置，不做碰撞响应
                    if (cb2 == null or cb2.?.fraction >= cb.fraction) {
                        const s = cb.contact_settings;
                        const rows = b.rows.slice();
                        const r1_plus_u = math.cast(f32, cb.contact_point_on2 - (rows.items(.position)[i] + math.cast(f64, math.scale(cb.delta_position, cb.fraction))));
                        const motion1 = BodyMotionView.of(b, i);
                        const v1 = motion1.pointVelocity(r1_plus_u);
                        const inv_m1 = s.inv_mass_scale1 * motion1.inv_mass;
                        const inv_i1 = scaled(motion1.inverseInertia(rows.items(.rotation)[i]), s.inv_inertia_scale1);
                        const r2 = math.cast(f32, cb.contact_point_on2 - rows.items(.position)[b2]);
                        const motion2 = BodyMotionView.of(b, b2);
                        const v2 = motion2.pointVelocity(r2);
                        const relative = v2 - v1;
                        const normal_velocity = math.dot(relative, cb.contact_normal);
                        const bias: f32 = if (s.combined_restitution > 0 and normal_velocity < -w.settings.min_velocity_for_restitution) s.combined_restitution * normal_velocity else 0;
                        const friction_dir = relative - math.scale(cb.contact_normal, normal_velocity);
                        solveCcdContact(b, i, inv_m1, inv_i1, r1_plus_u, b2, r2, cb.contact_normal, bias, friction_dir, s);
                    }
                    // 撞到的动态物体没醒就唤醒
                    if (b.rows.items(.motion_type)[b2] == .dynamic and !b.isActive(b2)) {
                        to_activate[num_to_activate] = cb.body2;
                        num_to_activate += 1;
                        if (num_to_activate == to_activate.len) {
                            b.activate(&to_activate);
                            num_to_activate = 0;
                        }
                    }
                }
                // 移到碰撞位置（加上允许的穿透）
                const m = b.rows.items(.motion)[i];
                b.rows.items(.position)[i] += math.cast(f64, bodies_impl.lockTranslation(math.scale(cb.delta_position, cb.fraction_plus_slop), b.motions.items(.allowed_dofs)[m]));
            }
            if (num_to_activate > 0) b.activate(to_activate[0..num_to_activate]);
        }

        /// 宽相扫掠找到的物体：筛掉自己、重复的对、碰撞组、传感器、相对移动太小的，再做窄相扫掠（上游 CCDBroadPhaseCollector）
        const CcdBroadCollector = struct {
            w: *Self,
            ccd: CcdStep,
            cb: *CcdBody,
            cast: collision.ShapeCastD,
            world_bounds: math.Aabb,
            settings: collision.ShapeCastSettings,
            np: *CcdNarrowCollector,
            dt: f32,
            early_out: f32 = broadphase.ShapeCastBodyResult.initial_early_out,

            pub fn addHit(c: *CcdBroadCollector, hit: broadphase.ShapeCastBodyResult) void {
                const b = &c.w.bodies;
                if (hit.body.eql(c.cb.body1)) return;
                const b2: u32 = hit.body.index;
                // 两个都在扫掠时只由编号小的处理
                if (c.ccd.bodyOf(b, b2)) |o| {
                    if (c.cb.body1.raw() > o.body1.raw()) return;
                }
                const groups = b.rows.items(.collision_group);
                if (!groups[c.cb.body1.index].canCollide(groups[b2])) return;
                // 暂时忽略传感器（和上游一样）
                if (b.rows.items(.flags)[b2].is_sensor) return;
                const direction = c.cast.direction - bodyMotion(b, b2, c.dt);
                if (math.lengthSq(direction) < c.cb.linear_cast_threshold_sq) return;
                // 物体 2 的包围盒按物体 1 的半长放大，射线先测一下会不会比当前的更早
                const extent = c.world_bounds.halfExtents();
                var bounds = b.worldBounds(b2);
                bounds.min -= extent;
                bounds.max += extent;
                const t = geometry.ray.rayAabb(c.world_bounds.center(), .init(direction), bounds.min, bounds.max);
                if (t > collision.positiveEarlyOut(c)) return;
                // 新的一对：重置窄相收集器
                c.np.early_out = c.early_out;
                c.np.validate_pair = true;
                c.np.reject_all = false;
                var settings = c.settings;
                settings.active_edge_movement_direction = direction;
                var relative = c.cast;
                relative.direction = direction;
                const rows = b.rows.slice();
                const ts: collision.TransformedShape = .{ .position_com = rows.items(.position)[b2], .rotation = rows.items(.rotation)[b2], .shape = rows.items(.shape)[b2].?, .body = hit.body };
                ts.castShape(relative, settings, c.cast.position_com, c.np, allow_all_shapes);
                if (!c.np.reject_all) c.early_out = @min(c.early_out, c.np.early_out);
            }
            pub fn earlyOutFraction(c: *const CcdBroadCollector) f32 {
                return c.early_out;
            }
            pub fn shouldEarlyOut(c: *const CcdBroadCollector) bool {
                return c.early_out <= broadphase.ShapeCastBodyResult.should_early_out;
            }
            pub fn bodyId(_: *const CcdBroadCollector) BodyId {
                return .invalid;
            }
        };

        /// 窄相扫掠的结果：留下允许穿透后最早的那个（上游 CCDNarrowPhaseCollector）
        const CcdNarrowCollector = struct {
            w: *Self,
            ccd: CcdStep,
            cb: *CcdBody,
            result: *collision.ShapeCastResult,
            dt: f32,
            early_out: f32 = collision.ShapeCastResult.initial_early_out,
            /// 这对物体还要问监听器 / 已经全部拒绝
            validate_pair: bool = true,
            reject_all: bool = false,
            body: BodyId = .invalid,

            pub fn addHit(c: *CcdNarrowCollector, hit: collision.ShapeCastResult) void {
                const fraction = hit.fraction;
                if (fraction >= c.cb.fraction_plus_slop) return;
                const normal = math.normalize(hit.contact.penetration_axis);
                // 还能往里走多少才穿透 max_penetration：沿移动方向的距离 = max_penetration / cos夹角，换成比例是 max_penetration / (normal·delta)
                const denominator = math.dot(normal, c.cb.delta_position);
                // 防止除以零；多出来的比例大于 1 时也没必要继续
                if (denominator <= c.cb.max_penetration) return;
                const fraction_plus_slop = fraction + c.cb.max_penetration / denominator;
                // 同一时刻撞到两个物体时取编号小的（宽相返回的顺序取决于树怎么建的）
                const body2 = hit.contact.body2;
                if (!(fraction_plus_slop < c.cb.fraction_plus_slop or (fraction_plus_slop == c.cb.fraction_plus_slop and !c.cb.body2.isInvalid() and body2.raw() < c.cb.body2.raw()))) return;
                // 问监听器（基准点是物体 1 扫掠起点的质心）
                if (c.validate_pair) {
                    const b = &c.w.bodies;
                    const b1 = c.cb.body1.index;
                    switch (c.w.contacts.validate(b, b1, body2.index, b.rows.items(.position)[b1], &hit.contact)) {
                        .accept_contact => {},
                        .accept_all_contacts_for_this_body_pair => c.validate_pair = false,
                        .reject_contact => return,
                        .reject_all_contacts_for_this_body_pair => {
                            c.reject_all = true;
                            c.early_out = -std.math.floatMax(f32);
                            return;
                        },
                    }
                }
                c.cb.contact_normal = normal;
                c.cb.body2 = body2;
                c.cb.sub_shape_id2 = hit.contact.sub_shape_id2;
                c.cb.fraction = fraction;
                c.cb.fraction_plus_slop = fraction_plus_slop;
                c.result.* = hit;
                // 扫掠假定物体 2 不动，它在动的话把结果挪过去
                const movement2 = math.scale(bodyMotion(&c.w.bodies, body2.index, c.dt), fraction);
                if (!math.isNearZero(movement2, near_zero)) {
                    const r = &c.result.contact;
                    r.contact_point_on1 += movement2;
                    r.contact_point_on2 += movement2;
                    for (r.shape1_face.items()) |*v| v.* += movement2;
                    for (r.shape2_face.items()) |*v| v.* += movement2;
                }
                c.early_out = fraction_plus_slop;
            }
            pub fn earlyOutFraction(c: *const CcdNarrowCollector) f32 {
                return c.early_out;
            }
            pub fn shouldEarlyOut(c: *const CcdNarrowCollector) bool {
                return c.early_out <= -std.math.floatMax(f32);
            }
            pub fn bodyId(c: *const CcdNarrowCollector) BodyId {
                return c.body;
            }
        };

        const PositionArgs = struct { dt: f32, is_last: bool };

        /// 解位置约束、更新包围盒和睡眠的任务循环（上游 JobSolvePositionConstraints）：拆开的大岛按批解（包围盒和睡眠
        /// 之后在 updateSplitIslands 里分块并行更新；上游是做最后一批的线程整个岛更新），其余的岛整个领
        fn solvePositionJob(w: *Self, a: PositionArgs, _: u32) void {
            var sleeper: Sleeper = .{ .list = &w.island_sleep };
            defer sleeper.flush();
            const use_splitter = w.settings.use_large_island_splitter;
            var check_islands = true;
            var check_split = use_splitter;
            while (true) {
                if (check_split) switch (w.splitter.fetchNextBatch()) {
                    .batch => |batch| {
                        _ = w.solveConstraintsPosition(batch.constraints, a.dt);
                        _ = w.contacts.solvePosition(&w.bodies, &w.settings, batch.contacts);
                        _ = w.splitter.markBatchProcessed(batch);
                        continue;
                    },
                    .waiting => {},
                    .done => check_split = false,
                };
                if (check_islands) {
                    const island = w.next_island.fetchAdd(1, .monotonic);
                    if (island >= w.islands.num_islands) {
                        check_islands = false;
                        continue;
                    }
                    const cons = w.islands.constraintsInIsland(island);
                    const items = w.islands.contactsInIsland(island);
                    const num_items = cons.len + items.len;
                    const steps = if (num_items > 0) w.islands.numPositionSteps(island) else 0;
                    // 拆开的大岛走上面领批；位置迭代数是 0 的没有批，在这里更新
                    if (use_splitter and num_items >= splitter_mod.large_island_threshold and steps > 0) continue;
                    for (0..steps) |_| {
                        const ca = w.solveConstraintsPosition(cons, a.dt);
                        const cb = w.contacts.solvePosition(&w.bodies, &w.settings, items);
                        if (!ca and !cb) break;
                    }
                    w.checkSleepAndUpdateBounds(island, a.dt, a.is_last, &sleeper);
                } else if (check_split) {
                    std.Thread.yield() catch {};
                } else break;
            }
        }

        /// 更新岛里物体的包围盒；最后一个子步再检测睡眠、清掉累积的力，整岛都能睡就放进入睡列表
        ///（上游 CheckSleepAndUpdateBounds）
        fn checkSleepAndUpdateBounds(w: *Self, island: u32, dt: f32, is_last: bool, sleeper: *Sleeper) void {
            const ids = w.islands.bodiesInIsland(island);
            if (w.updateBoundsAndSleep(ids, dt, is_last) and w.settings.allow_sleeping) sleeper.put(ids);
            // 通知宽相包围盒变了（会打乱数组，所以在放进入睡列表之后）
            w.broad_phase.notifyBodiesAabbChanged(&w.bodies, ids, false);
        }

        /// 更新物体的包围盒；最后一个子步再更新睡眠检测、清掉累积的力。返回是不是都能睡（不是最后一个子步时是 false）
        fn updateBoundsAndSleep(w: *Self, ids: []const BodyId, dt: f32, is_last: bool) bool {
            if (!is_last) {
                for (ids) |id| w.bodies.updateBounds(id.index);
                return false;
            }
            var all_can_sleep = true;
            const max_movement = w.settings.point_velocity_sleep_threshold * w.settings.time_before_sleep;
            const motion = w.bodies.rows.items(.motion);
            const ms = w.bodies.motions.slice();
            for (ids) |id| {
                w.bodies.updateBounds(id.index);
                if (!w.bodies.updateSleepState(id.index, dt, max_movement, w.settings.time_before_sleep)) all_can_sleep = false;
                const m = motion[id.index];
                ms.items(.force)[m] = @splat(0);
                ms.items(.torque)[m] = @splat(0);
            }
            return all_can_sleep;
        }

        const BoundsArgs = struct { ids: []const BodyId, dt: f32, is_last: bool };

        /// 拆开的大岛：位置约束解完了，各线程分块更新包围盒和睡眠，整岛都能睡就放进入睡列表（按拆的先后）
        fn updateSplitIslands(w: *Self, a: PositionArgs) void {
            var sleeper: Sleeper = .{ .list = &w.split_sleep };
            for (0..w.splitter.islands.len) |s| {
                const island = w.splitter.islandIndex(@intCast(s));
                // 位置迭代数是 0 的在岛循环里更新过了
                if (w.islands.numPositionSteps(island) == 0) continue;
                const ids = w.islands.bodiesInIsland(island);
                w.all_can_sleep.store(true, .monotonic);
                w.parallelRange(BoundsArgs, .{ .ids = ids, .dt = a.dt, .is_last = a.is_last }, ids.len, 64, updateBoundsRange);
                if (a.is_last and w.settings.allow_sleeping and w.all_can_sleep.load(.monotonic)) sleeper.put(ids);
            }
            sleeper.flush();
        }

        fn updateBoundsRange(w: *Self, a: BoundsArgs, begin: usize, end: usize) void {
            var start = begin;
            while (start < end) {
                const n = @min(end - start, 64);
                // 通知宽相会打乱数组：用一份拷贝（岛里的顺序还要用来入睡）
                var copy: [64]BodyId = undefined;
                @memcpy(copy[0..n], a.ids[start..][0..n]);
                if (!w.updateBoundsAndSleep(copy[0..n], a.dt, a.is_last)) w.all_can_sleep.store(false, .monotonic);
                w.broad_phase.notifyBodiesAabbChanged(&w.bodies, copy[0..n], false);
                start += n;
            }
        }
    };
}

/// 和上游 Vec3::IsNearZero 的默认阈值一样
const near_zero: f32 = 1.0e-12;

/// 一个阶段里各线程放进来的要睡的物体（阶段结束后一起入睡）
const SleepList = struct {
    ids: []BodyId = &.{},
    count: Atomic(u32) align(std.atomic.cache_line) = .init(0),

    fn reset(l: *SleepList, arena: Allocator, capacity: u32) Allocator.Error!void {
        l.ids = try arena.alloc(BodyId, capacity);
        l.count.store(0, .monotonic);
    }

    fn push(l: *SleepList, ids: []const BodyId) void {
        const at = l.count.fetchAdd(@intCast(ids.len), .monotonic);
        @memcpy(l.ids[at..][0..ids.len], ids);
    }

    fn items(l: *const SleepList) []const BodyId {
        return l.ids[0..l.count.load(.monotonic)];
    }
};

/// 要睡的岛先攒在每个线程自己的缓冲里，满了再放进共用的入睡列表（上游 BodiesToSleep：
/// 大于 128 个物体的岛直接放，小岛攒起来、放不下 512 个就先放一批；单线程时入睡先后和上游一样）
const Sleeper = struct {
    list: *SleepList,
    buffer: [512]BodyId = undefined,
    len: usize = 0,

    fn put(s: *Sleeper, ids: []const BodyId) void {
        if (ids.len > 128) return s.list.push(ids);
        if (s.len + ids.len > s.buffer.len) s.flush();
        @memcpy(s.buffer[s.len..][0..ids.len], ids);
        s.len += ids.len;
    }

    fn flush(s: *Sleeper) void {
        if (s.len > 0) s.list.push(s.buffer[0..s.len]);
        s.len = 0;
    }
};

/// 一个找碰撞任务的物体对队列（上游 PhysicsUpdateContext::Step::BodyPairQueue）：只有任务自己写，谁都可以拿走；
/// 在 pair_buffer 里是环形的（下标取余）
const PairQueue = struct {
    write: Atomic(u32) align(std.atomic.cache_line) = .init(0),
    read: Atomic(u32) align(std.atomic.cache_line) = .init(0),
};

/// 一步里各阶段累计的耗时（纳秒）
pub const StepTimings = struct {
    /// 宽相树的增量重建和换树
    broad_phase_update: u64 = 0,
    gravity: u64 = 0,
    /// 关节约束的准备和建岛（含唤醒）
    constraints: u64 = 0,
    /// 找碰撞对 + 窄相 + 建接触约束
    collisions: u64 = 0,
    islands: u64 = 0,
    solve_velocity: u64 = 0,
    integrate: u64 = 0,
    /// 连续碰撞检测和接触缓存轮换
    ccd_and_cache: u64 = 0,
    /// 位置求解、包围盒、睡眠
    solve_position: u64 = 0,
    steps: u32 = 0,
};

/// 分段计时
const Lap = struct {
    io: std.Io,
    last: std.Io.Timestamp,

    fn start(io: std.Io) Lap {
        return .{ .io = io, .last = std.Io.Clock.awake.now(io) };
    }

    /// 上次到现在的纳秒数
    fn next(l: *Lap) u64 {
        const now = std.Io.Clock.awake.now(l.io);
        const ns = l.last.durationTo(now).nanoseconds;
        l.last = now;
        return @intCast(@max(ns, 0));
    }
};

/// 一个做连续碰撞检测的物体（上游 PhysicsUpdateContext::Step::CCDBody）
const CcdBody = struct {
    body1: BodyId,
    /// 这一步要走的位移
    delta_position: Vec3,
    linear_cast_threshold_sq: f32,
    /// 允许的穿透深度
    max_penetration: f32,
    /// 碰撞点的法线（指向物体 2）
    contact_normal: Vec3 = @splat(0),
    contact_point_on2: Vec3d = .{ 0, 0, 0 },
    body2: BodyId = .invalid,
    sub_shape_id2: query.SubShapeId = .empty,
    /// 碰上的时刻（0～1）
    fraction: f32 = 1,
    /// 加上允许穿透后实际走到的时刻
    fraction_plus_slop: f32 = 1,
    contact_settings: contacts_mod.ContactSettings = .{ .combined_friction = 0, .combined_restitution = 0, .is_sensor = false },
};

/// 一个子步的连续碰撞检测数据（每步 arena 分配）
const CcdStep = struct {
    /// 容量是活动的线性扫掠物体数，前 len 个在用（积分时各线程原子地领下标）
    list: []CcdBody,
    len: *Atomic(u32),
    /// 活动序号 → CcdBody 下标（-1 是没有）；只覆盖积分时的活动物体
    active_to_ccd: []i32,

    fn init(arena: Allocator, max_ccd: u32, num_active: u32) Allocator.Error!CcdStep {
        const len = try arena.create(Atomic(u32));
        len.* = .init(0);
        return .{ .list = try arena.alloc(CcdBody, max_ccd), .len = len, .active_to_ccd = try arena.alloc(i32, num_active) };
    }

    fn items(s: CcdStep) []CcdBody {
        return s.list[0..s.len.load(.monotonic)];
    }

    /// 物体的 CcdBody（不活动、积分后才唤醒的、没做扫掠的是 null）（上游 sGetCCDBody）
    fn bodyOf(s: CcdStep, b: *const Bodies, index: u32) ?*CcdBody {
        const active = b.activeIndex(index);
        if (active == body_mod.none or active >= s.active_to_ccd.len) return null;
        const k = s.active_to_ccd[active];
        return if (k < 0) null else &s.list[@intCast(k)];
    }
};

/// 物体这一步还没走的位移：线性扫掠的动态物体还没移动（上游 sCalculateBodyMotion）
fn bodyMotion(b: *const Bodies, index: u32, dt: f32) Vec3 {
    if (b.rows.items(.motion_type)[index] != .dynamic) return @splat(0);
    const m = b.rows.items(.motion)[index];
    if (b.motions.items(.motion_quality)[m] != .linear_cast) return @splat(0);
    return math.scale(b.motions.items(.linear_velocity)[m], dt);
}

/// 物体的运动数据（静态物体全是 0）
const BodyMotionView = struct {
    linear_velocity: Vec3 = @splat(0),
    angular_velocity: Vec3 = @splat(0),
    inv_mass: f32 = 0,
    inertia_rotation: Quat = .identity,
    inv_inertia_diagonal: Vec3 = @splat(0),
    dofs: body_mod.AllowedDofs = .all,

    fn of(b: *const Bodies, index: u32) BodyMotionView {
        const m = b.rows.items(.motion)[index];
        if (m == body_mod.none or b.rows.items(.motion_type)[index] == .static) return .{};
        const s = b.motions.slice();
        return .{
            .linear_velocity = s.items(.linear_velocity)[m],
            .angular_velocity = s.items(.angular_velocity)[m],
            .inv_mass = s.items(.inv_mass)[m],
            .inertia_rotation = s.items(.inertia_rotation)[m],
            .inv_inertia_diagonal = s.items(.inv_inertia_diagonal)[m],
            .dofs = s.items(.allowed_dofs)[m],
        };
    }
    fn pointVelocity(v: BodyMotionView, r: Vec3) Vec3 {
        return v.linear_velocity + math.cross(v.angular_velocity, r);
    }
    fn inverseInertia(v: BodyMotionView, rotation: Quat) Mat4 {
        return bodies_impl.worldInverseInertia(rotation, v.inertia_rotation, v.inv_inertia_diagonal, v.dofs);
    }
};

fn scaled(m: Mat4, k: f32) Mat4 {
    var out = m;
    inline for (0..4) |c| out.cols[c] = math.scale(m.cols[c], k);
    return out;
}

/// 解一次连续碰撞的接触：法向约束（不截断）、摩擦，写回速度（按自由度屏蔽、限速）（上游 sSolveCCDContact）
fn solveCcdContact(b: *Bodies, b1: u32, inv_m1: f32, inv_i1: Mat4, r1_plus_u: Vec3, b2: u32, r2: Vec3, normal: Vec3, bias: f32, friction_dir: Vec3, s: contacts_mod.ContactSettings) void {
    const type2 = b.rows.items(.motion_type)[b2];
    const motion2 = BodyMotionView.of(b, b2);
    const inv_m2: f32 = if (type2 == .dynamic) s.inv_mass_scale2 * motion2.inv_mass else 0;
    const inv_i2: Mat4 = if (type2 == .dynamic) scaled(motion2.inverseInertia(b.rows.items(.rotation)[b2]), s.inv_inertia_scale2) else .{ .cols = @splat(@splat(0)) };
    const motion1 = BodyMotionView.of(b, b1);
    var v: contact_part.Velocities = .{ .linear1 = motion1.linear_velocity, .angular1 = motion1.angular_velocity, .linear2 = motion2.linear_velocity, .angular2 = motion2.angular_velocity };
    var contact: contact_part.AxisPart(.dynamic, .dynamic) = .{};
    contact.calculateProperties(inv_m1, inv_i1, r1_plus_u, inv_m2, inv_i2, r2, normal, bias);
    _ = contact.solveVelocity(&v, inv_m1, inv_m2, normal, -std.math.floatMax(f32), std.math.floatMax(f32));
    if (s.combined_friction > 0) {
        const len_sq = math.lengthSq(friction_dir);
        if (len_sq > 1.0e-12) {
            const dir = math.scale(friction_dir, 1 / @sqrt(len_sq));
            const max_lambda = s.combined_friction * contact.total_lambda;
            var friction: contact_part.AxisPart(.dynamic, .dynamic) = .{};
            friction.calculateProperties(inv_m1, inv_i1, r1_plus_u, inv_m2, inv_i2, r2, dir, 0);
            _ = friction.solveVelocity(&v, inv_m1, inv_m2, dir, -max_lambda, max_lambda);
        }
    }
    setVelocityClamped(b, b1, v.linear1, v.angular1);
    if (type2 != .static) setVelocityClamped(b, b2, v.linear2, v.angular2);
}

/// 写速度：按自由度屏蔽、按上限截断（上游 SetLinearVelocityClamped / SetAngularVelocityClamped）
fn setVelocityClamped(b: *Bodies, index: u32, linear: Vec3, angular: Vec3) void {
    const m = b.rows.items(.motion)[index];
    const s = b.motions.slice();
    const dofs = s.items(.allowed_dofs)[m];
    s.items(.linear_velocity)[m] = bodies_impl.clampLength(bodies_impl.lockTranslation(linear, dofs), s.items(.max_linear_velocity)[m]);
    s.items(.angular_velocity)[m] = bodies_impl.clampLength(bodies_impl.lockRotation(angular, dofs), s.items(.max_angular_velocity)[m]);
}

/// 对象层对宽相层的过滤器，固定一个对象层（上游 DefaultBroadPhaseLayerFilter）
fn LayerBpFilterOf(comptime Ovb: type) type {
    return struct {
        ovb: Ovb,
        layer: broadphase.ObjectLayer,
        pub fn shouldCollide(f: @This(), bp: broadphase.BroadPhaseLayer) bool {
            return f.ovb.shouldCollide(f.layer, bp);
        }
    };
}

/// 对象层对的过滤器，固定一个对象层（上游 DefaultObjectLayerFilter）
fn LayerObjectFilterOf(comptime Pair: type) type {
    return struct {
        pair: Pair,
        layer: broadphase.ObjectLayer,
        pub fn shouldCollide(f: @This(), other: broadphase.ObjectLayer) bool {
            return f.pair.shouldCollide(f.layer, other);
        }
    };
}

/// 物体的线速度（静态物体是 0）
fn velocityOf(b: *const Bodies, index: u32) Vec3 {
    const m = b.rows.items(.motion)[index];
    if (m == body_mod.none or b.rows.items(.motion_type)[index] == .static) return @splat(0);
    return b.motions.items(.linear_velocity)[m];
}

/// 子形状不过滤
const allow_all_shapes = @import("shape/root.zig").no_filter;

/// 窄相里逐个碰撞结果问监听器（上游 ProcessBodyPair 里收集器的 mValidateBodyPair 那段）
const PairValidator = struct {
    contacts: *const contacts_mod.ContactManager,
    bodies: *const Bodies,
    b1: u32,
    b2: u32,
    base: Vec3d,
    /// 还要问（没有验证回调、或者回调说过这对全部接受时不问）
    pending: bool,
    /// 这对物体的结果全部拒绝（收集器提前结束）
    reject_all: bool = false,

    fn init(contacts: *const contacts_mod.ContactManager, bodies: *const Bodies, b1: u32, b2: u32, base: Vec3d) PairValidator {
        const pending = if (contacts.listener) |l| l.vtable.validate != null else false;
        return .{ .contacts = contacts, .bodies = bodies, .b1 = b1, .b2 = b2, .base = base, .pending = pending };
    }

    fn accept(v: *PairValidator, r: *const collision.CollideShapeResult) bool {
        if (!v.pending) return true;
        switch (v.contacts.validate(v.bodies, v.b1, v.b2, v.base, r)) {
            .accept_contact => return true,
            .accept_all_contacts_for_this_body_pair => {
                v.pending = false;
                return true;
            },
            .reject_contact => return false,
            .reject_all_contacts_for_this_body_pair => {
                v.reject_all = true;
                return false;
            },
        }
    }

    fn earlyOutFraction(v: *const PairValidator) f32 {
        return if (v.reject_all) -std.math.floatMax(f32) else std.math.floatMax(f32);
    }
};

/// 合并流形的收集器（上游 ReductionCollideShapeCollector）：法线夹角小于阈值的碰撞结果合进同一个流形，最多 32 个流形
const ReductionCollector = struct {
    const Entry = struct {
        manifold: ContactManifold,
        first_normal: Vec3,
    };
    settings: *const PhysicsSettings,
    base: Vec3d,
    body2: BodyId,
    validator: PairValidator,
    manifolds: [32]Entry = undefined,
    count: usize = 0,

    pub fn addHit(c: *ReductionCollector, r: collision.CollideShapeResult) void {
        if (!c.validator.accept(&r)) return;
        const normal = math.normalize(r.penetration_axis);
        const cos_max = c.settings.contact_normal_cos_max_delta_rotation;
        const entry: *Entry = for (c.manifolds[0..c.count]) |*m| {
            if (math.dot(normal, m.first_normal) >= cos_max) {
                m.manifold.world_space_normal += normal;
                m.manifold.penetration_depth = @max(m.manifold.penetration_depth, r.penetration_depth);
                break m;
            }
        } else blk: {
            const slot: *Entry = if (c.count == c.manifolds.len) full: {
                // 满了：替换穿透最浅的；这个结果更浅就不要
                var shallowest = &c.manifolds[0];
                for (c.manifolds[1..]) |*m| {
                    if (m.manifold.penetration_depth < shallowest.manifold.penetration_depth) shallowest = m;
                }
                if (r.penetration_depth < shallowest.manifold.penetration_depth) return;
                break :full shallowest;
            } else new: {
                c.count += 1;
                break :new &c.manifolds[c.count - 1];
            };
            // 就地写小字段（整个 Entry 带两个 64 点的数组，赋值会复制 2 KB 多）
            slot.first_normal = normal;
            const m = &slot.manifold;
            m.base_offset = c.base;
            m.world_space_normal = normal;
            m.penetration_depth = r.penetration_depth;
            m.sub_shape_id1 = r.sub_shape_id1;
            m.sub_shape_id2 = r.sub_shape_id2;
            m.points_on1.clear();
            m.points_on2.clear();
            break :blk slot;
        };
        const s = c.settings;
        manifold_mod.betweenTwoFaces(r.contact_point_on1, r.contact_point_on2, r.penetration_axis, s.speculative_contact_distance + s.manifold_tolerance, &r.shape1_face, &r.shape2_face, &entry.manifold.points_on1, &entry.manifold.points_on2);
        // 多于 32 个点先精简（下一次可能放不下）
        if (entry.manifold.points_on1.len > 32) manifold_mod.prune(entry.first_normal, &entry.manifold.points_on1, &entry.manifold.points_on2);
    }
    pub fn earlyOutFraction(c: *const ReductionCollector) f32 {
        return c.validator.earlyOutFraction();
    }
    pub fn shouldEarlyOut(c: *const ReductionCollector) bool {
        return c.validator.reject_all;
    }
    pub fn bodyId(c: *const ReductionCollector) BodyId {
        return c.body2;
    }
};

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

// ─── 测试（自己和解析解比；和 C++ 版的逐步对照结论见 docs/design/physics.md） ───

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

    // 删掉时先入睡
    var ids = [_]BodyId{ spin, rest };
    w.removeBodies(&ids);
    try testing.expectEqual(@as(u32, 0), w.bodies.num_active);
    w.destroyBody(spin);
    w.destroyBody(rest);
}

test "世界：球和盒子落到静态地面上停稳（穿透不超过允许值）、入睡；四个盒子叠起来不散" {
    const ground_shape = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = .{ 50, 1, 50 } } });
    defer ground_shape.release();
    const ball_shape = try Shape.create(testing.allocator, .{ .sphere = .{ .radius = 0.5 } });
    defer ball_shape.release();
    const box_shape = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = @splat(0.5) } });
    defer box_shape.release();
    var w: TestWorld = undefined;
    try initWorld(&w, 16);
    defer w.deinit();

    _ = try w.createAndAddBody(.{ .shape = ground_shape, .position = .{ 0, -1, 0 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    const ball = try w.createAndAddBody(.{ .shape = ball_shape, .position = .{ -5, 3, 0 }, .object_layer = 1 }, .activate);
    const box = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ 5, 2, 0 }, .object_layer = 1 }, .activate);
    var stack: [4]BodyId = undefined;
    for (&stack, 0..) |*id, i| id.* = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ 0, 0.5 + @as(f64, @floatFromInt(i)) * 1.05, 0 }, .object_layer = 1 }, .activate);

    for (0..300) |_| try w.step(1.0 / 60.0, 1); // 5 秒
    try testing.expect(!w.last_errors.any());
    // 允许 0.02 米穿透（penetration_slop）
    const ball_y = w.position(ball)[1];
    try testing.expect(ball_y > 0.47 and ball_y < 0.505);
    const box_y = w.position(box)[1];
    try testing.expect(box_y > 0.47 and box_y < 0.505);
    try testing.expect(!w.isActive(ball) and !w.isActive(box));
    // 叠起来的盒子：每层在下一层上面约 1 米，水平没散开
    for (stack, 0..) |id, i| {
        const p = w.position(id);
        try testing.expectApproxEqAbs(@as(f64, 0.5) + @as(f64, @floatFromInt(i)), p[1], 0.05);
        try testing.expect(@abs(p[0]) < 0.05 and @abs(p[2]) < 0.05);
    }
    try testing.expectEqual(@as(u32, 0), w.bodies.num_active);
}

test "世界：高速小球撞薄板，离散的穿过去、线性扫掠的挡住；传感器不挡东西" {
    const plate_shape = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = .{ 5, 0.05, 5 }, .convex_radius = 0.01 } });
    defer plate_shape.release();
    const ball_shape = try Shape.create(testing.allocator, .{ .sphere = .{ .radius = 0.1 } });
    defer ball_shape.release();
    var w: TestWorld = undefined;
    try initWorld(&w, 16);
    defer w.deinit();
    w.gravity = @splat(0);

    _ = try w.createAndAddBody(.{ .shape = plate_shape, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    // 一步走 3.3 米，远大于板厚 0.1 米
    const fast: Vec3 = .{ 0, -200, 0 };
    const discrete = try w.createAndAddBody(.{ .shape = ball_shape, .position = .{ -2, 5, 0 }, .linear_velocity = fast, .linear_damping = 0, .object_layer = 1 }, .activate);
    const cast = try w.createAndAddBody(.{ .shape = ball_shape, .position = .{ 2, 5, 0 }, .linear_velocity = fast, .linear_damping = 0, .motion_quality = .linear_cast, .object_layer = 1 }, .activate);
    // 传感器板（在实心板的范围外）：球从它里面过去
    const sensor_ball = try w.createAndAddBody(.{ .shape = ball_shape, .position = .{ 0, 5, 12 }, .linear_velocity = .{ 0, -10, 0 }, .linear_damping = 0, .object_layer = 1 }, .activate);
    _ = try w.createAndAddBody(.{ .shape = plate_shape, .position = .{ 0, 3, 12 }, .motion_type = .static, .is_sensor = true, .object_layer = 0 }, .dont_activate);

    for (0..60) |_| try w.step(1.0 / 60.0, 1);
    try testing.expect(w.position(discrete)[1] < -10);
    // 挡在板上面（允许穿透一点），法向速度没了
    const y = w.position(cast)[1];
    try testing.expect(y > 0.05 and y < 0.2);
    try testing.expect(@abs(w.linearVelocity(cast)[1]) < 1);
    // 穿过传感器板（在 y = 3）继续往下，没减速
    try testing.expect(w.position(sensor_ball)[1] < 0);
    try testing.expectApproxEqAbs(@as(f32, -10), w.linearVelocity(sensor_ball)[1], 1e-4);
}

test "世界：点约束的摆长不变、固定约束挂着不动、距离约束只限最大距离" {
    const ball_shape = try Shape.create(testing.allocator, .{ .sphere = .{ .radius = 0.1 } });
    defer ball_shape.release();
    const box_shape = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = @splat(0.25) } });
    defer box_shape.release();
    var w: TestWorld = undefined;
    try initWorld(&w, 16);
    defer w.deinit();
    w.gravity = .{ 0, -10, 0 };

    // 摆：支点 (0, 5, 0)，球从水平方向放下
    const pivot: Vec3d = .{ 0, 5, 0 };
    const ball = try w.createAndAddBody(.{ .shape = ball_shape, .position = .{ 1, 5, 0 }, .object_layer = 1, .linear_damping = 0, .angular_damping = 0 }, .activate);
    _ = try w.addConstraint(.{ .kind = .{ .point = .{ .point1 = pivot, .point2 = pivot } } }, .invalid, ball);
    // 焦接在世界上的盒子
    const welded = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ 5, 3, 0 }, .object_layer = 1 }, .activate);
    _ = try w.addConstraint(.{ .kind = .{ .fixed = .{ .auto_detect_point = true } } }, .invalid, welded);
    // 绳子：最长 2，最短 0.5，盒子从支点下方 1 米处落下，要停在 2 米
    const anchor: Vec3d = .{ -5, 5, 0 };
    const hanging = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ -5, 4, 0 }, .object_layer = 1 }, .activate);
    _ = try w.addConstraint(.{ .kind = .{ .distance = .{ .point1 = anchor, .point2 = .{ -5, 4, 0 }, .min_distance = 0.5, .max_distance = 2 } } }, .invalid, hanging);

    var lowest: f64 = 5;
    for (0..120) |_| {
        try w.step(1.0 / 60.0, 1);
        const p = w.position(ball);
        // 60 Hz、两次位置迭代时摆长会漂千分之几（和 C++ 版对照里一样）
        try testing.expectApproxEqAbs(@as(f64, 1), math.length(math.cast(f32, p - pivot)), 5e-3);
        lowest = @min(lowest, p[1]);
    }
    // 摆到过最低点
    try testing.expect(lowest < 4.05);
    // 焦接的盒子只在重力下略有下沉（位置修正的残差）
    try testing.expect(math.length(math.cast(f32, w.position(welded) - Vec3d{ 5, 3, 0 })) < 1e-3);
    // 绳子拉直在 2 米
    try testing.expectApproxEqAbs(@as(f64, 2), math.length(math.cast(f32, w.position(hanging) - anchor)), 5e-3);
}

test "世界：接触事件（落地报添加、之后持续、弹开报移除；传感器也报），监听器拒绝接触和改弹性" {
    const ground_shape = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = .{ 20, 1, 20 } } });
    defer ground_shape.release();
    const ball_shape = try Shape.create(testing.allocator, .{ .sphere = .{ .radius = 0.5 } });
    defer ball_shape.release();
    const box_shape = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = @splat(1) } });
    defer box_shape.release();
    var w: TestWorld = undefined;
    try initWorld(&w, 16);
    defer w.deinit();
    w.gravity = .{ 0, -10, 0 };
    const ground = try w.createAndAddBody(.{ .shape = ground_shape, .position = .{ 0, -1, 0 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    const ball = try w.createAndAddBody(.{ .shape = ball_shape, .position = .{ 0, 1, 0 }, .object_layer = 1 }, .activate);
    // 穿过传感器落到地上的球
    const sensor = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ 5, 4, 0 }, .motion_type = .static, .is_sensor = true, .object_layer = 0 }, .dont_activate);
    const faller = try w.createAndAddBody(.{ .shape = ball_shape, .position = .{ 5, 6, 0 }, .object_layer = 1 }, .activate);

    var events = try contact_listener_mod.ContactEvents.init(testing.allocator, 256);
    defer events.deinit(testing.allocator);
    w.setContactListener(events.listener());

    const Pair = struct {
        fn of(e: contact_listener_mod.ContactEvent, a: BodyId, b: BodyId) bool {
            return (e.pair.body1 == a.raw() and e.pair.body2 == b.raw()) or (e.pair.body1 == b.raw() and e.pair.body2 == a.raw());
        }
    };
    var ball_added: u32 = 0;
    var ball_persisted: u32 = 0;
    var ball_slept: u32 = 0;
    var sensor_added: u32 = 0;
    var sensor_removed: u32 = 0;
    for (0..90) |_| {
        try w.step(1.0 / 60.0, 1);
        for (events.drain()) |e| {
            if (Pair.of(e, ball, ground)) switch (e.kind) {
                .added => {
                    // 物体 1 的编号小：地面先建，法线把球（物体 2）推上去
                    try testing.expectEqual(ground.raw(), e.pair.body1);
                    try testing.expect(e.normal[1] > 0.99);
                    ball_added += 1;
                },
                .persisted => ball_persisted += 1,
                // 和上游一样：物体睡了，它的接触报移除
                .removed => {
                    try testing.expect(!w.isActive(ball));
                    ball_slept += 1;
                },
            };
            if (Pair.of(e, faller, sensor)) switch (e.kind) {
                .added => {
                    try testing.expect(e.is_sensor);
                    sensor_added += 1;
                },
                .persisted => try testing.expect(e.is_sensor),
                .removed => sensor_removed += 1,
            };
        }
        events.clear();
    }
    try testing.expectEqual(@as(u32, 1), ball_added);
    try testing.expect(ball_persisted > 20);
    try testing.expectEqual(@as(u32, 1), ball_slept);
    try testing.expectEqual(@as(u32, 1), sensor_added);
    try testing.expectEqual(@as(u32, 1), sensor_removed);
    // 传感器没挡住球
    try testing.expect(w.position(faller)[1] < 1);

    // 叫醒球：又碰上地面（上一步的接触查得到），弹起来之后报移除
    w.wake(ball);
    try w.step(1.0 / 60.0, 1);
    events.clear();
    try testing.expect(w.wereBodiesInContact(ball, ground));
    w.setLinearVelocity(ball, .{ 0, 10, 0 });
    var ball_removed = false;
    for (0..3) |_| {
        try w.step(1.0 / 60.0, 1);
        for (events.drain()) |e| {
            if (Pair.of(e, ball, ground) and e.kind == .removed) ball_removed = true;
        }
        events.clear();
    }
    try testing.expect(ball_removed);
    try testing.expect(!w.wereBodiesInContact(ball, ground));

    // 自己的监听器：拒绝一个球和地面的接触（它掉下去），另一个球弹性改成 1（弹回原来的高度）
    const ghost = try w.createAndAddBody(.{ .shape = ball_shape, .position = .{ -5, 3, 0 }, .object_layer = 1 }, .activate);
    const bouncy = try w.createAndAddBody(.{ .shape = ball_shape, .position = .{ -8, 3, 0 }, .object_layer = 1, .linear_damping = 0 }, .activate);
    const Custom = struct {
        ghost: BodyId,
        bouncy: BodyId,
        pub fn validate(c: *@This(), _: *const Bodies, b1: BodyId, b2: BodyId, _: Vec3d, _: *const collision.CollideShapeResult) contact_listener_mod.ValidateResult {
            return if (b1.eql(c.ghost) or b2.eql(c.ghost)) .reject_all_contacts_for_this_body_pair else .accept_all_contacts_for_this_body_pair;
        }
        pub fn added(c: *@This(), _: *const Bodies, b1: BodyId, b2: BodyId, _: *const ContactManifold, s: *contacts_mod.ContactSettings) void {
            if (b1.eql(c.bouncy) or b2.eql(c.bouncy)) s.combined_restitution = 1;
        }
        pub fn persisted(c: *@This(), b: *const Bodies, b1: BodyId, b2: BodyId, m: *const ContactManifold, s: *contacts_mod.ContactSettings) void {
            c.added(b, b1, b2, m, s);
        }
    };
    var custom: Custom = .{ .ghost = ghost, .bouncy = bouncy };
    w.setContactListener(.of(Custom, &custom));
    var bouncy_top: f64 = 0;
    var bounced = false;
    for (0..120) |_| {
        try w.step(1.0 / 60.0, 1);
        if (w.linearVelocity(bouncy)[1] > 0) bounced = true;
        if (bounced) bouncy_top = @max(bouncy_top, w.position(bouncy)[1]);
    }
    try testing.expect(w.position(ghost)[1] < -2);
    try testing.expect(bounced and bouncy_top > 2.7);
}

test "世界：查询（射线最近 / 全部、点、形状碰撞、形状扫掠、按层和物体过滤）" {
    const npq = @import("narrow_phase_query.zig");
    const shape_mod = @import("shape/root.zig");
    const box_shape = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = @splat(0.5) } });
    defer box_shape.release();
    var w: TestWorld = undefined;
    try initWorld(&w, 16);
    defer w.deinit();
    // x 轴上一排盒子：静态层 0 在 x = 2，动态层 1 在 x = 4、6
    const a = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ 2, 0, 0 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    const b = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ 4, 0, 0 }, .object_layer = 1 }, .dont_activate);
    const c = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ 6, 0, 0 }, .object_layer = 1 }, .dont_activate);
    const q = w.narrowPhaseQuery();
    const ray: collision.RayCastD = .{ .origin = .{ 0, 0, 0 }, .direction = .{ 10, 0, 0 } };

    // 最近的是 a，进入点 x = 1.5
    var hit: query.RayCastResult = .{};
    try testing.expect(q.castRay(ray, &hit, npq.all_broad_phase_layers, npq.all_object_layers, npq.all_bodies));
    try testing.expect(hit.body.eql(a));
    try testing.expectApproxEqAbs(@as(f32, 0.15), hit.fraction, 1e-6);
    // 只要层 1：是 b；再忽略 b：是 c
    const only_moving = struct {
        pub fn shouldCollide(_: @This(), layer: broadphase.ObjectLayer) bool {
            return layer == 1;
        }
    }{};
    hit = .{};
    _ = q.castRay(ray, &hit, npq.all_broad_phase_layers, only_moving, npq.all_bodies);
    try testing.expect(hit.body.eql(b));
    hit = .{};
    _ = q.castRay(ray, &hit, npq.all_broad_phase_layers, only_moving, npq.IgnoreSingleBody{ .body = b });
    try testing.expect(hit.body.eql(c));

    // 全部命中：三个
    var all: query.AllHits(query.RayCastResult) = .init(testing.allocator);
    defer all.deinit();
    q.castRayAll(ray, .{}, &all, npq.all_broad_phase_layers, npq.all_object_layers, npq.all_bodies, shape_mod.no_filter);
    try testing.expectEqual(@as(usize, 3), all.hits.items.len);

    // 点在 b 里
    var points: query.AllHits(query.CollidePointResult) = .init(testing.allocator);
    defer points.deinit();
    q.collidePoint(.{ 4.2, 0.1, 0 }, &points, npq.all_broad_phase_layers, npq.all_object_layers, npq.all_bodies, shape_mod.no_filter);
    try testing.expectEqual(@as(usize, 1), points.hits.items.len);
    try testing.expect(points.hits.items[0].body.eql(b));

    // 半径 1.2 的球放在 x = 3：碰到 a、b，穿透 0.7
    const sphere = try Shape.create(testing.allocator, .{ .sphere = .{ .radius = 1.2 } });
    defer sphere.release();
    var overlaps: query.AllHits(collision.CollideShapeResult) = .init(testing.allocator);
    defer overlaps.deinit();
    q.collideShape(sphere, @splat(1), .{ 3, 0, 0 }, .identity, .{}, .{ 3, 0, 0 }, &overlaps, npq.all_broad_phase_layers, npq.all_object_layers, npq.all_bodies, shape_mod.no_filter);
    try testing.expectEqual(@as(usize, 2), overlaps.hits.items.len);
    for (overlaps.hits.items) |r| try testing.expectApproxEqAbs(@as(f32, 0.7), r.penetration_depth, 1e-4);

    // 半径 0.25 的球从原点扫向 +x：在 x = 1.25 碰到 a
    const small = try Shape.create(testing.allocator, .{ .sphere = .{ .radius = 0.25 } });
    defer small.release();
    var first: query.ClosestHit(collision.ShapeCastResult) = .{};
    q.castShape(.{ .shape = small, .position_com = .{ 0, 0, 0 }, .direction = .{ 10, 0, 0 } }, .{}, .{ 0, 0, 0 }, &first, npq.all_broad_phase_layers, npq.all_object_layers, npq.all_bodies, shape_mod.no_filter);
    try testing.expect(first.hit.?.contact.body2.eql(a));
    try testing.expectApproxEqAbs(@as(f32, 0.125), first.hit.?.fraction, 1e-4);
}

test "世界：六自由度约束当滑动（只放开 x 平移、限在 ±0.5）和当带速度马达的铰链（只放开绕 x 转）" {
    const box_shape = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = @splat(0.25) } });
    defer box_shape.release();
    var w: TestWorld = undefined;
    try initWorld(&w, 16);
    defer w.deinit();
    w.gravity = .{ 0, -10, 0 };

    // 滑块：初速度斜着，只能沿 x 在 [-0.5, 0.5] 里动
    var slide: constraint_mod.six_dof.Settings = .{ .position1 = .{ 0, 5, 0 }, .position2 = .{ 0, 5, 0 } };
    for (0..6) |i| slide.makeFixedAxis(@enumFromInt(i));
    slide.setLimitedAxis(.translation_x, -0.5, 0.5);
    const slider = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ 0, 5, 0 }, .object_layer = 1, .linear_velocity = .{ 3, 2, -1 }, .angular_velocity = .{ 1, 2, 3 } }, .activate);
    _ = try w.addConstraint(.{ .kind = .{ .six_dof = slide } }, .invalid, slider);

    // 轮子：只能绕 x 转，速度马达 2 rad/s
    var wheel: constraint_mod.six_dof.Settings = .{ .position1 = .{ 3, 5, 0 }, .position2 = .{ 3, 5, 0 } };
    for (0..6) |i| wheel.makeFixedAxis(@enumFromInt(i));
    wheel.makeFreeAxis(.rotation_x);
    const wheel_body = try w.createAndAddBody(.{ .shape = box_shape, .position = .{ 3, 5, 0 }, .object_layer = 1, .angular_damping = 0 }, .activate);
    const wheel_id = try w.addConstraint(.{ .kind = .{ .six_dof = wheel } }, .invalid, wheel_body);
    const joint = &w.constraint(wheel_id).?.joint.six_dof;
    joint.target_angular_velocity = .{ 2, 0, 0 };
    joint.setMotorState(.rotation_x, .velocity);

    var max_x: f32 = 0;
    for (0..120) |_| {
        try w.step(1.0 / 60.0, 1);
        const d = math.cast(f32, w.position(slider) - Vec3d{ 0, 5, 0 });
        max_x = @max(max_x, @abs(d[0]));
        // 限位越过了才起作用（和上游一样），撞上那一步会冲过一步的位移（3 m/s × 1/60 s）
        try testing.expect(@abs(d[0]) < 0.5 + 5e-2 and @abs(d[1]) < 2e-2 and @abs(d[2]) < 2e-2);
        try testing.expect(w.rotation(slider).approxEq(.identity, 2e-2));
    }
    // 撞到过限位
    try testing.expect(max_x > 0.45);
    // 轮子在原地绕 x 以 2 rad/s 转
    const av = w.angularVelocity(wheel_body);
    try testing.expectApproxEqAbs(@as(f32, 2), av[0], 1e-3);
    try testing.expect(@abs(av[1]) < 1e-3 and @abs(av[2]) < 1e-3);
    try testing.expect(math.length(math.cast(f32, w.position(wheel_body) - Vec3d{ 3, 5, 0 })) < 1e-3);
}

/// 一大堆（会拆分的大岛）加几小堆方块和几个球，跑 steps 步，写出每个物体的位姿和速度（按创建顺序）；
/// 返回每步接触事件（排好序的种类和子形状对）的哈希
fn runPileScene(pool: ?*TaskPool, out: []f64) !u64 {
    const ground_shape = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = .{ 50, 1, 50 } } });
    defer ground_shape.release();
    const box = try Shape.create(testing.allocator, .{ .box = .{ .half_extent = @splat(0.5) } });
    defer box.release();
    const ball = try Shape.create(testing.allocator, .{ .sphere = .{ .radius = 0.4 } });
    defer ball.release();
    var w: TestWorld = undefined;
    try initWorld(&w, 512);
    defer w.deinit();
    w.pool = pool;
    _ = try w.createAndAddBody(.{ .shape = ground_shape, .position = .{ 0, -1, 0 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    var prng: std.Random.DefaultPrng = .init(11);
    const rnd = prng.random();
    var ids: [300]BodyId = undefined;
    for (ids[0 .. 256 + 32], 0..) |*id, i| {
        const pos: Vec3d = if (i < 256)
            .{ @as(f64, @floatFromInt(i % 8)) * 1.01 - 4 + rnd.float(f64) * 0.008, 0.52 + @as(f64, @floatFromInt(i / 64)) * 1.02, @as(f64, @floatFromInt((i / 8) % 8)) * 1.01 - 4 + rnd.float(f64) * 0.008 }
        else
            .{ 10 + @as(f64, @floatFromInt(i % 4)) * 3 + rnd.float(f64), 0.6 + @as(f64, @floatFromInt((i - 256) / 4)) * 1.1, 10 + rnd.float(f64) };
        const shape = if (i >= 256 and i % 5 == 0) ball else box;
        id.* = try w.createAndAddBody(.{ .shape = shape, .position = pos, .object_layer = 1, .angular_velocity = .{ 0, rnd.float(f32), 0 } }, .activate);
    }
    // 一条点约束连起来的链子从高处摆下来砸到堆上（链子和堆连成一个岛时约束也进拆分）
    var prev: BodyId = .invalid;
    for (ids[256 + 32 ..], 0..) |*id, k| {
        const x: f64 = -4 + @as(f64, @floatFromInt(k)) * 0.6;
        id.* = try w.createAndAddBody(.{ .shape = box, .position = .{ x, 8, -2 }, .object_layer = 1 }, .activate);
        _ = try w.addConstraint(.{ .kind = .{ .point = .{ .point1 = .{ x - 0.3, 8, -2 }, .point2 = .{ x - 0.3, 8, -2 } } } }, prev, id.*);
        prev = id.*;
    }
    var events = try contact_listener_mod.ContactEvents.init(testing.allocator, 8192);
    defer events.deinit(testing.allocator);
    w.setContactListener(events.listener());
    var hash = std.hash.Wyhash.init(0);
    for (0..90) |_| {
        try w.step(1.0 / 60.0, 1);
        try testing.expectEqual(@as(u32, 0), events.dropped.load(.monotonic));
        for (events.drain()) |e| {
            hash.update(std.mem.asBytes(&e.kind));
            hash.update(std.mem.asBytes(&e.pair));
        }
        events.clear();
    }
    for (ids, 0..) |id, i| {
        const p: [3]f64 = w.position(id);
        const q: [4]f32 = w.rotation(id).v;
        const lv: [3]f32 = w.linearVelocity(id);
        const av: [3]f32 = w.angularVelocity(id);
        for (0..3) |k| {
            out[i * 13 + k] = p[k];
            out[i * 13 + 7 + k] = lv[k];
            out[i * 13 + 10 + k] = av[k];
        }
        for (0..4) |k| out[i * 13 + 3 + k] = q[k];
    }
    return hash.final();
}

test "世界：多线程和单线程结果逐位相同（大岛拆分 + 小岛）" {
    const single = try testing.allocator.alloc(f64, 300 * 13);
    defer testing.allocator.free(single);
    const multi = try testing.allocator.alloc(f64, 300 * 13);
    defer testing.allocator.free(multi);
    const single_events = try runPileScene(null, single);
    const pool = try TaskPool.create(testing.allocator, testing.io, .{ .workers = 7 });
    defer pool.destroy();
    // 多跑几次：线程怎么抢活都一样（接触事件也一样）
    for (0..3) |_| {
        const multi_events = try runPileScene(pool, multi);
        try testing.expectEqualSlices(f64, single, multi);
        try testing.expectEqual(single_events, multi_events);
    }
}
