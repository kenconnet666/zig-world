//! 物体的存储：列存（用户定的方案 B，布局见 docs/design/physics/rigid.md "列存的布局"）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Body/Body.h / .cpp / .inl、BodyManager.h / .cpp、MotionProperties.h / .cpp / .inl（MIT）。
//!
//! - 物体列 `rows`：一行一个物体，按 `BodyId.index` 索引；空槽位 `shape == null`，串成空闲链，复用时序号加一。
//! - 运动列 `motions`：只给动态 / 运动学物体（和允许切换的静态物体）。**活动的物体排在前 `num_active` 行**：
//!   唤醒时换到分界处、入睡时和最后一个活动行交换（和上游"活动物体数组"用最后一个填洞的顺序一样，便于对照）。
//!   上游的"在活动物体数组里的下标"就是运动行号（< num_active 时）。
//! - 不加逐物体的锁（自己定的）：应用在两步之间改物体，步进里的并行任务按岛 / 按行段分数据。
//! - 并行找碰撞时唤醒的物体先不挪行（别的线程可能正在读不活动的行）：只发一个活动序号（num_active + 唤醒的先后），
//!   阶段结束时按先后挪进活动段，和当场唤醒的结果一样（`beginDeferredActivation` / `commitDeferredActivation`）。
//! - 也是宽相要的 bodies 视图：`worldBounds`、`objectLayer`、`broadPhaseLayer`、`canCollidePair`、`setInBroadPhase`。
const std = @import("std");
const math = @import("core").math;
const settings_mod = @import("settings.zig");
const shape_mod = @import("../shape/root.zig");
const layers = @import("../broadphase/layers.zig");
const CollisionGroup = @import("../collision/collision_group.zig").CollisionGroup;
const BodyId = @import("id.zig").BodyId;
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;
const Shape = shape_mod.Shape;
const MassProperties = shape_mod.MassProperties;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;
const ObjectLayer = layers.ObjectLayer;
const BroadPhaseLayer = layers.BroadPhaseLayer;
pub const CreationSettings = settings_mod.CreationSettings;
pub const MotionType = settings_mod.MotionType;
pub const MotionQuality = settings_mod.MotionQuality;
pub const AllowedDofs = settings_mod.AllowedDofs;

/// 没有（运动行、空闲链的结尾、岛编号……）
pub const none: u32 = std.math.maxInt(u32);

pub const Flags = packed struct(u8) {
    /// 传感器：收碰撞回调、不产生碰撞响应
    is_sensor: bool = false,
    collide_kinematic_vs_non_dynamic: bool = false,
    in_broad_phase: bool = false,
    /// 这个物体的碰撞缓存都作废，下一步重新算
    invalidate_contact_cache: bool = false,
    use_manifold_reduction: bool = true,
    apply_gyroscopic_force: bool = false,
    enhanced_internal_edge_removal: bool = false,
    _pad: u1 = 0,
};

/// 物体列的一行
pub const Row = struct {
    /// 质心的世界位置
    position: Vec3d = .{ 0, 0, 0 },
    rotation: Quat = .identity,
    /// 世界包围盒
    bounds: Aabb = .{ .min = @splat(0), .max = @splat(0) },
    /// 碰撞体积；空槽位是 null
    shape: ?*Shape = null,
    user_data: u64 = 0,
    collision_group: CollisionGroup = .{},
    friction: f32 = 0.2,
    restitution: f32 = 0,
    object_layer: ObjectLayer = layers.object_layer_invalid,
    broad_phase_layer: BroadPhaseLayer = layers.broad_phase_layer_invalid,
    motion_type: MotionType = .static,
    flags: Flags = .{},
    /// 槽位的序号（复用时加一，和下标一起组成 BodyId）
    sequence: u8 = 0,
    /// 运动列里的行号；没有运动数据是 none
    motion: u32 = none,
    /// 空槽位：空闲链的下一个
    next_free: u32 = none,
};

/// 睡眠检测用的球：位置相对 `sleep_test_offset`
pub const SleepSphere = struct { center: Vec3 = @splat(0), radius: f32 = 0 };

/// 运动列的一行
pub const Motion = struct {
    /// 质心的世界线速度（m/s）
    linear_velocity: Vec3 = @splat(0),
    /// 世界角速度（rad/s）
    angular_velocity: Vec3 = @splat(0),
    /// 逆惯量的对角 D：本地逆惯量 = R·D·R⁻¹
    inv_inertia_diagonal: Vec3 = @splat(0),
    inertia_rotation: Quat = .identity,
    /// 累积的世界力（N）和力矩（N·m）
    force: Vec3 = @splat(0),
    torque: Vec3 = @splat(0),
    inv_mass: f32 = 0,
    linear_damping: f32 = 0.05,
    angular_damping: f32 = 0.05,
    max_linear_velocity: f32 = 500,
    max_angular_velocity: f32 = 0.25 * std.math.pi * 60,
    gravity_factor: f32 = 1,
    /// 所在岛的编号（没有更新过或不活动是 none）
    island_index: u32 = none,
    motion_quality: MotionQuality = .discrete,
    allow_sleeping: bool = true,
    allowed_dofs: AllowedDofs = .all,
    num_velocity_steps_override: u8 = 0,
    num_position_steps_override: u8 = 0,
    /// 睡眠检测：质心和包围盒最长两轴末端三个点各包一个球，球大过阈值就不睡；位置相对这个偏移（双精度世界里保持 f32 精度）
    sleep_test_offset: Vec3d = .{ 0, 0, 0 },
    sleep_test_spheres: [3]SleepSphere = @splat(.{}),
    sleep_test_timer: f32 = 0,
    /// 回指物体
    body: BodyId = .invalid,
};

/// 按允许的自由度和质量属性算逆质量、逆惯量（上游 MotionProperties::SetMassProperties）
pub fn inverseMass(allowed: AllowedDofs, mp: MassProperties) struct { inv_mass: f32, inv_inertia_diagonal: Vec3, inertia_rotation: Quat } {
    // 不能平移时逆质量是 0
    const inv_mass: f32 = if (allowed.translationMask() == 0) 0 else blk: {
        std.debug.assert(mp.mass > 0); // 网格、三角形这类形状算不出质量，要在创建设置里给定
        break :blk 1 / mp.mass;
    };
    if (allowed.rotationMask() == 0) return .{ .inv_mass = inv_mass, .inv_inertia_diagonal = @splat(0), .inertia_rotation = .identity };
    if (mp.principalMoments()) |p| {
        if (!math.isNearZero(p.diagonal, 1.0e-12)) return .{ .inv_mass = inv_mass, .inv_inertia_diagonal = @as(Vec3, @splat(1)) / p.diagonal, .inertia_rotation = p.rotation.toQuat() };
    }
    // 分解失败：退回半径 1 的球的惯量
    return .{ .inv_mass = inv_mass, .inv_inertia_diagonal = @splat(2.5 * inv_mass), .inertia_rotation = .identity };
}

pub const Error = error{ OutOfMemory, TooManyBodies };

pub const Bodies = struct {
    gpa: Allocator,
    rows: std.MultiArrayList(Row) = .empty,
    motions: std.MultiArrayList(Motion) = .empty,
    max_bodies: u32,
    /// 正在用的槽位数
    num_bodies: u32 = 0,
    /// 运动列的前这么多行是活动的
    num_active: u32 = 0,
    /// 活动物体里做连续碰撞检测的个数
    num_active_ccd: u32 = 0,
    free_head: u32 = none,
    deferred: Deferred,

    /// 延迟唤醒的物体（按唤醒先后）
    const Deferred = struct {
        on: bool = false,
        ids: []BodyId,
        count: Atomic(u32) = .init(0),
        /// 每个物体（按下标）的活动序号；none 是没在这里
        active_index: []Atomic(u32),
        /// 唤醒很少，用自旋锁
        lock: Atomic(bool) = .init(false),
    };

    pub fn init(gpa: Allocator, max_bodies: u32) Error!Bodies {
        std.debug.assert(max_bodies < BodyId.max_index);
        const ids = try gpa.alloc(BodyId, max_bodies);
        errdefer gpa.free(ids);
        const active_index = try gpa.alloc(Atomic(u32), max_bodies);
        errdefer gpa.free(active_index);
        @memset(active_index, .init(none));
        var b: Bodies = .{ .gpa = gpa, .max_bodies = max_bodies, .deferred = .{ .ids = ids, .active_index = active_index } };
        try b.rows.ensureTotalCapacity(gpa, max_bodies);
        return b;
    }

    /// 释放存储；还在的物体的形状引用一起放掉
    pub fn deinit(b: *Bodies) void {
        for (b.rows.items(.shape)) |s| if (s) |x| x.release();
        b.rows.deinit(b.gpa);
        b.motions.deinit(b.gpa);
        b.gpa.free(b.deferred.ids);
        b.gpa.free(b.deferred.active_index);
        b.* = undefined;
    }

    // ── 增删 ──

    /// 按设置建一个物体（还不在宽相里、不活动）。bp_interface 把对象层映射到宽相层（`broadPhaseLayer(ObjectLayer)`）
    pub fn create(b: *Bodies, s: CreationSettings, bp_interface: anytype) Error!BodyId {
        const shape = s.shape.?;
        const index: u32 = if (b.free_head != none) blk: {
            const i = b.free_head;
            b.free_head = b.rows.items(.next_free)[i];
            break :blk i;
        } else blk: {
            if (b.rows.len >= b.max_bodies) return error.TooManyBodies;
            const i: u32 = @intCast(b.rows.len);
            b.rows.appendAssumeCapacity(.{});
            break :blk i;
        };
        errdefer b.freeSlot(index);
        const sequence = b.rows.items(.sequence)[index] +% 1;
        const id = BodyId.init(index, sequence);

        var row: Row = .{
            .rotation = s.rotation,
            .shape = shape.acquire(),
            .user_data = s.user_data,
            .collision_group = s.collision_group,
            .friction = s.friction,
            .restitution = s.restitution,
            .object_layer = s.object_layer,
            .broad_phase_layer = bp_interface.broadPhaseLayer(s.object_layer),
            .motion_type = s.motion_type,
            .flags = .{
                .is_sensor = s.is_sensor,
                .collide_kinematic_vs_non_dynamic = s.collide_kinematic_vs_non_dynamic,
                .use_manifold_reduction = s.use_manifold_reduction,
                .apply_gyroscopic_force = s.apply_gyroscopic_force,
                .enhanced_internal_edge_removal = s.enhanced_internal_edge_removal,
            },
            .sequence = sequence,
        };
        // 物体位置给的是物体原点，存的是质心
        row.position = s.position + math.cast(f64, s.rotation.rotate(shape.centerOfMass()));
        row.bounds = boundsOf(shape, row.position, row.rotation);

        if (s.hasMassProperties()) {
            const mass = inverseMass(s.allowed_dofs, s.massProperties());
            var m: Motion = .{
                .inv_inertia_diagonal = mass.inv_inertia_diagonal,
                .inertia_rotation = mass.inertia_rotation,
                .inv_mass = mass.inv_mass,
                .linear_damping = s.linear_damping,
                .angular_damping = s.angular_damping,
                .max_linear_velocity = s.max_linear_velocity,
                .max_angular_velocity = s.max_angular_velocity,
                .gravity_factor = s.gravity_factor,
                .motion_quality = s.motion_quality,
                .allow_sleeping = s.allow_sleeping,
                .allowed_dofs = s.allowed_dofs,
                .num_velocity_steps_override = s.num_velocity_steps_override,
                .num_position_steps_override = s.num_position_steps_override,
                .body = id,
            };
            // 静态物体没有速度（允许切换的静态物体也带运动数据）
            if (s.motion_type != .static) {
                m.linear_velocity = lockTranslation(clampLength(s.linear_velocity, s.max_linear_velocity), s.allowed_dofs);
                m.angular_velocity = lockRotation(clampLength(s.angular_velocity, s.max_angular_velocity), s.allowed_dofs);
            }
            resetSleepSpheres(&m, sleepTestPoints(shape, row.position, row.rotation));
            row.motion = @intCast(b.motions.len);
            try b.motions.append(b.gpa, m);
        }
        b.rows.set(index, row);
        b.num_bodies += 1;
        return id;
    }

    /// 销毁物体（要先从宽相拿掉、不活动）；放掉形状的引用，槽位进空闲链
    pub fn destroy(b: *Bodies, id: BodyId) void {
        std.debug.assert(b.isValid(id));
        const i = id.index;
        std.debug.assert(!b.rows.items(.flags)[i].in_broad_phase); // 先从宽相拿掉
        std.debug.assert(!b.isActive(i));
        const m = b.rows.items(.motion)[i];
        if (m != none) b.removeMotionRow(m);
        b.rows.items(.shape)[i].?.release();
        b.freeSlot(i);
        b.num_bodies -= 1;
    }

    fn freeSlot(b: *Bodies, i: u32) void {
        const seq = b.rows.items(.sequence)[i];
        b.rows.set(i, .{ .sequence = seq, .next_free = b.free_head });
        b.free_head = i;
    }

    /// 拿掉一个不活动的运动行：用最后一行填洞
    fn removeMotionRow(b: *Bodies, m: u32) void {
        std.debug.assert(m >= b.num_active);
        const last: u32 = @intCast(b.motions.len - 1);
        if (m != last) b.moveMotionRow(last, m);
        _ = b.motions.pop();
    }

    /// 把运动行 from 抄到 to，更新它回指的物体的行号
    fn moveMotionRow(b: *Bodies, from: u32, to: u32) void {
        const row = b.motions.get(from);
        b.motions.set(to, row);
        b.rows.items(.motion)[row.body.index] = to;
    }

    fn swapMotionRows(b: *Bodies, x: u32, y: u32) void {
        if (x == y) return;
        const rx = b.motions.get(x);
        const ry = b.motions.get(y);
        b.motions.set(x, ry);
        b.motions.set(y, rx);
        b.rows.items(.motion)[ry.body.index] = x;
        b.rows.items(.motion)[rx.body.index] = y;
    }

    // ── 查询 ──

    /// 编号还指着同一个物体（下标在范围里、槽位在用、序号对得上）
    pub fn isValid(b: *const Bodies, id: BodyId) bool {
        if (id.isInvalid() or id.index >= b.rows.len) return false;
        return b.rows.items(.shape)[id.index] != null and b.rows.items(.sequence)[id.index] == id.sequence;
    }

    pub fn idOf(b: *const Bodies, index: u32) BodyId {
        return .init(index, b.rows.items(.sequence)[index]);
    }

    /// 物体是不是活动的（运动行在活动段里，或者刚延迟唤醒）
    pub fn isActive(b: *const Bodies, index: u32) bool {
        return b.activeIndex(index) != none;
    }

    /// 在活动物体里的序号（上游 GetIndexInActiveBodies）；不活动是 none
    pub fn activeIndex(b: *const Bodies, index: u32) u32 {
        const m = b.rows.items(.motion)[index];
        if (m == none or b.rows.items(.motion_type)[index] == .static) return none;
        if (m < b.num_active) return m;
        return if (b.deferred.on) b.deferred.active_index[index].load(.acquire) else none;
    }

    /// 活动物体的编号（按活动顺序；不含延迟唤醒的）
    pub fn activeBodies(b: *const Bodies) []const BodyId {
        return b.motions.items(.body)[0..b.num_active];
    }

    /// 活动物体数，含延迟唤醒的
    pub fn activeCount(b: *const Bodies) u32 {
        return b.num_active + if (b.deferred.on) b.deferred.count.load(.acquire) else 0;
    }

    /// 第 k 个活动物体（k < activeCount()）
    pub fn activeBodyAt(b: *const Bodies, k: u32) BodyId {
        if (k < b.num_active) return b.motions.items(.body)[k];
        return b.deferred.ids[k - b.num_active];
    }

    /// 槽位数（含空槽位）；配合 `view` 遍历全部物体
    pub fn slotCount(b: *const Bodies) u32 {
        return @intCast(b.rows.len);
    }

    /// 一个物体对外看得见的东西（只读；导航从物理世界取几何、编辑器列物体用）
    pub const View = struct {
        id: BodyId,
        shape: *const Shape,
        motion_type: MotionType,
        object_layer: ObjectLayer,
        /// 质心的世界位置和旋转（形状的三角形、包围盒都相对它）
        position_com: Vec3d,
        rotation: Quat,
    };

    /// 槽位 index 上在世界里（加进了宽相）的物体；空槽位、建了还没加的是 null
    pub fn view(b: *const Bodies, index: u32) ?View {
        const shape = b.rows.items(.shape)[index] orelse return null;
        if (!b.rows.items(.flags)[index].in_broad_phase) return null;
        return .{
            .id = b.idOf(index),
            .shape = shape,
            .motion_type = b.rows.items(.motion_type)[index],
            .object_layer = b.rows.items(.object_layer)[index],
            .position_com = b.rows.items(.position)[index],
            .rotation = b.rows.items(.rotation)[index],
        };
    }

    /// 物体原点（不是质心）的世界位置
    pub fn position(b: *const Bodies, index: u32) Vec3d {
        const r = b.rows.items(.rotation)[index];
        return b.rows.items(.position)[index] - math.cast(f64, r.rotate(b.rows.items(.shape)[index].?.centerOfMass()));
    }

    // ── 激活和入睡 ──

    /// 唤醒（要已经在宽相里）：静态物体忽略；重置睡眠检测；新活动的排在活动段末尾。
    /// 延迟唤醒期间（多个线程可以同时调）已经活动的不管，不活动的只发活动序号
    pub fn activate(b: *Bodies, ids: []const BodyId) void {
        if (b.deferred.on) return b.activateDeferred(ids);
        for (ids) |id| {
            if (id.isInvalid()) continue;
            std.debug.assert(b.isValid(id));
            const i = id.index;
            std.debug.assert(b.rows.items(.flags)[i].in_broad_phase); // 先加进宽相
            if (b.rows.items(.motion_type)[i] == .static) continue;
            const m = b.rows.items(.motion)[i];
            b.resetSleepTimer(i);
            if (m >= b.num_active) {
                b.swapMotionRows(m, b.num_active);
                b.num_active += 1;
                if (b.motions.items(.motion_quality)[b.num_active - 1] == .linear_cast) b.num_active_ccd += 1;
            }
        }
    }

    fn activateDeferred(b: *Bodies, ids: []const BodyId) void {
        const d = &b.deferred;
        for (ids) |id| {
            if (id.isInvalid()) continue;
            const i = id.index;
            if (b.rows.items(.motion_type)[i] == .static or b.isActive(i)) continue;
            while (d.lock.swap(true, .acquire)) std.atomic.spinLoopHint();
            defer d.lock.store(false, .release);
            // 别的线程刚唤醒了它
            if (d.active_index[i].load(.monotonic) != none) continue;
            // 先写好编号再加计数：看到计数的线程一定读得到编号
            const k = d.count.load(.monotonic);
            d.ids[k] = id;
            d.active_index[i].store(b.num_active + k, .release);
            d.count.store(k + 1, .release);
        }
    }

    /// 开始延迟唤醒（并行找碰撞之前）
    pub fn beginDeferredActivation(b: *Bodies) void {
        std.debug.assert(!b.deferred.on and b.deferred.count.load(.monotonic) == 0);
        b.deferred.on = true;
    }

    /// 结束延迟唤醒：这期间唤醒的按先后挪进活动段（活动序号和发出去的一样）
    pub fn commitDeferredActivation(b: *Bodies) void {
        const d = &b.deferred;
        d.on = false;
        const n = d.count.load(.monotonic);
        for (d.ids[0..n]) |id| d.active_index[id.index].store(none, .monotonic);
        d.count.store(0, .monotonic);
        b.activate(d.ids[0..n]);
    }

    /// 入睡：用最后一个活动的填洞，速度清零，岛编号清掉
    pub fn deactivate(b: *Bodies, ids: []const BodyId) void {
        for (ids) |id| {
            if (id.isInvalid()) continue;
            std.debug.assert(b.isValid(id));
            const i = id.index;
            std.debug.assert(b.rows.items(.flags)[i].in_broad_phase);
            if (!b.isActive(i)) continue;
            const m = b.rows.items(.motion)[i];
            if (b.motions.items(.motion_quality)[m] == .linear_cast) b.num_active_ccd -= 1;
            const last = b.num_active - 1;
            b.swapMotionRows(m, last);
            b.num_active -= 1;
            const s = b.motions.slice();
            s.items(.island_index)[last] = none;
            s.items(.linear_velocity)[last] = @splat(0);
            s.items(.angular_velocity)[last] = @splat(0);
        }
    }

    pub fn setMotionQuality(b: *Bodies, index: u32, quality: MotionQuality) void {
        const m = b.rows.items(.motion)[index];
        if (m == none) return;
        const q = &b.motions.items(.motion_quality)[m];
        if (q.* == quality) return;
        const active = b.isActive(index);
        if (active and q.* == .linear_cast) b.num_active_ccd -= 1;
        q.* = quality;
        if (active and quality == .linear_cast) b.num_active_ccd += 1;
    }

    /// 按当前位置和旋转重算世界包围盒（上游 CalculateWorldSpaceBoundsInternal）
    pub fn updateBounds(b: *Bodies, index: u32) void {
        const s = b.rows.slice();
        s.items(.bounds)[index] = boundsOf(s.items(.shape)[index].?, s.items(.position)[index], s.items(.rotation)[index]);
    }

    /// 更新睡眠检测：三个点各扩进自己的球，有一个球大过 max_movement 就重新开始；否则累计时间，够了返回能睡
    ///（上游 Body::UpdateSleepStateInternal）
    pub fn updateSleepState(b: *Bodies, index: u32, dt: f32, max_movement: f32, time_before_sleep: f32) bool {
        const rows = b.rows.slice();
        const m = rows.items(.motion)[index];
        const ms = b.motions.slice();
        // 传感器不睡（睡了就查不到和睡着的物体的碰撞）
        if (!ms.items(.allow_sleeping)[m] or rows.items(.flags)[index].is_sensor) return false;
        const points = sleepTestPoints(rows.items(.shape)[index].?, rows.items(.position)[index], rows.items(.rotation)[index]);
        const offset = ms.items(.sleep_test_offset)[m];
        const spheres = &ms.items(.sleep_test_spheres)[m];
        for (spheres, points) |*sphere, p| {
            encapsulate(sphere, math.cast(f32, p - offset));
            if (sphere.radius > max_movement) {
                resetSleepColumns(ms, m, points);
                return false;
            }
        }
        const timer = &ms.items(.sleep_test_timer)[m];
        timer.* += dt;
        return timer.* >= time_before_sleep;
    }

    /// 重置睡眠检测（不唤醒）
    pub fn resetSleepTimer(b: *Bodies, index: u32) void {
        const m = b.rows.items(.motion)[index];
        resetSleepColumns(b.motions.slice(), m, sleepTestPoints(b.rows.items(.shape)[index].?, b.rows.items(.position)[index], b.rows.items(.rotation)[index]));
    }

    // ── 宽相要的 bodies 视图 ──

    pub fn worldBounds(b: *const Bodies, index: u32) Aabb {
        return b.rows.items(.bounds)[index];
    }
    pub fn objectLayer(b: *const Bodies, index: u32) ObjectLayer {
        return b.rows.items(.object_layer)[index];
    }
    pub fn broadPhaseLayer(b: *const Bodies, index: u32) BroadPhaseLayer {
        return b.rows.items(.broad_phase_layer)[index];
    }
    pub fn setInBroadPhase(b: *Bodies, index: u32, in: bool) void {
        b.rows.items(.flags)[index].in_broad_phase = in;
    }

    /// 宽相找碰撞对时：first 是活动物体，second 是它包围盒碰到的物体（上游 Body::sFindCollidingPairsCanCollide）
    pub fn canCollidePair(b: *const Bodies, first: u32, second: u32) bool {
        const types = b.rows.items(.motion_type);
        const flags = b.rows.items(.flags);
        const t1 = types[first];
        const t2 = types[second];
        // 至少一个是动态的；或者开了运动学对非动态；或者运动学碰传感器
        if (!flags[first].collide_kinematic_vs_non_dynamic and !flags[second].collide_kinematic_vs_non_dynamic and
            t1 != .dynamic and t2 != .dynamic and
            !(t1 == .kinematic and flags[second].is_sensor) and !(t2 == .kinematic and flags[first].is_sensor)) return false;
        // 同一对只处理一次：first 一定活动；second 不活动（序号是 none，最大）时总处理，都活动时按活动序号小的处理
        const a1 = b.activeIndex(first);
        std.debug.assert(a1 != none);
        if (a1 >= b.activeIndex(second)) return false;
        const groups = b.rows.items(.collision_group);
        return groups[first].canCollide(groups[second]);
    }
};

/// 质心在 position、旋转 rotation 时形状的世界包围盒（双精度平移，结果向外取整）
pub fn boundsOf(shape: *const Shape, position: Vec3d, rotation: Quat) Aabb {
    return shape.worldBounds(Mat4.fromQuat(rotation), @splat(1)).translatedDouble(position);
}

/// 睡眠检测的三个点：质心，质心加包围盒最长的两个半轴
fn sleepTestPoints(shape: *const Shape, position: Vec3d, rotation: Quat) [3]Vec3d {
    const lb = shape.localBounds();
    const half = (lb.max - lb.min) * @as(Vec3, @splat(0.5));
    const extent: [3]f32 = half;
    const m = Mat4.fromQuat(rotation);
    // 最短的轴不要；相等时的取法要和上游一样（球三轴相等，上游丢掉的是 y）
    const axes: [2]usize = switch (math.minComponentIndex(half)) {
        0 => .{ 1, 2 },
        1 => .{ 0, 2 },
        else => .{ 0, 1 },
    };
    var out: [3]Vec3d = .{ position, undefined, undefined };
    inline for (0..2) |k| {
        const col = switch (axes[k]) {
            0 => m.column3(0),
            1 => m.column3(1),
            else => m.column3(2),
        };
        out[k + 1] = position + math.cast(f64, math.scale(col, extent[axes[k]]));
    }
    return out;
}

/// 重置睡眠检测：只写这几列（整行 get / set 要把二十多列都读写一遍，运动中的物体几乎每步都重置）
fn resetSleepColumns(ms: std.MultiArrayList(Motion).Slice, m: u32, points: [3]Vec3d) void {
    ms.items(.sleep_test_offset)[m] = points[0];
    const spheres = &ms.items(.sleep_test_spheres)[m];
    spheres[0] = .{};
    for (1..3) |i| spheres[i] = .{ .center = math.cast(f32, points[i] - points[0]), .radius = 0 };
    ms.items(.sleep_test_timer)[m] = 0;
}

fn resetSleepSpheres(m: *Motion, points: [3]Vec3d) void {
    m.sleep_test_offset = points[0];
    m.sleep_test_spheres[0] = .{};
    for (1..3) |i| m.sleep_test_spheres[i] = .{ .center = math.cast(f32, points[i] - points[0]), .radius = 0 };
    m.sleep_test_timer = 0;
}

/// 把点包进球里：在球外时把球扩到刚好包住原来的球和这个点（上游 Sphere::EncapsulatePoint）
fn encapsulate(s: *SleepSphere, p: Vec3) void {
    const d = p - s.center;
    const dist_sq = math.dot(d, d);
    if (dist_sq > s.radius * s.radius) {
        const dist = @sqrt(dist_sq);
        const new_radius = 0.5 * (s.radius + dist);
        s.center += math.scale(d, (new_radius - s.radius) / dist);
        s.radius = new_radius;
    }
}

/// 接触和碰撞计算要的一个物体的运动数据（静态物体、没有运动行的全是 0）
pub const MotionView = struct {
    linear_velocity: Vec3 = @splat(0),
    angular_velocity: Vec3 = @splat(0),
    force: Vec3 = @splat(0),
    inv_mass: f32 = 0,
    gravity_factor: f32 = 0,
    inertia_rotation: Quat = .identity,
    inv_inertia_diagonal: Vec3 = @splat(0),
    dofs: AllowedDofs = .all,

    pub fn of(b: *const Bodies, index: u32) MotionView {
        const m = b.rows.items(.motion)[index];
        if (m == none or b.rows.items(.motion_type)[index] == .static) return .{};
        const s = b.motions.slice();
        return .{
            .linear_velocity = s.items(.linear_velocity)[m],
            .angular_velocity = s.items(.angular_velocity)[m],
            .force = s.items(.force)[m],
            .inv_mass = s.items(.inv_mass)[m],
            .gravity_factor = s.items(.gravity_factor)[m],
            .inertia_rotation = s.items(.inertia_rotation)[m],
            .inv_inertia_diagonal = s.items(.inv_inertia_diagonal)[m],
            .dofs = s.items(.allowed_dofs)[m],
        };
    }

    pub fn inverseInertia(v: MotionView, rotation: Quat) Mat4 {
        return worldInverseInertia(rotation, v.inertia_rotation, v.inv_inertia_diagonal, v.dofs);
    }

    pub fn pointVelocity(v: MotionView, r: Vec3) Vec3 {
        return v.linear_velocity + math.cross(v.angular_velocity, r);
    }
};

/// v 乘世界逆惯量（R·D·R⁻¹，R = 物体旋转·惯量旋转），不允许的转动自由度的行和列都屏蔽掉
///（上游 MotionProperties::MultiplyWorldSpaceInverseInertiaByVector）
pub fn worldInverseInertiaTimes(rotation: Quat, inertia_rotation: Quat, inv_inertia_diagonal: Vec3, dofs: AllowedDofs, v: Vec3) Vec3 {
    const r = rotation.mul(inertia_rotation);
    const local = r.conjugate().rotate(lockRotation(v, dofs));
    return lockRotation(r.rotate(inv_inertia_diagonal * local), dofs);
}

/// 世界逆惯量矩阵 R·D·Rᵀ（R = 物体旋转·惯量旋转），不允许的转动自由度的行和列置零；只用左上 3×3
///（上游 MotionProperties::GetInverseInertiaForRotation）
pub fn worldInverseInertia(rotation: Quat, inertia_rotation: Quat, inv_inertia_diagonal: Vec3, dofs: AllowedDofs) Mat4 {
    const r = Mat4.fromQuat(rotation.mul(inertia_rotation));
    const mask: [3]f32 = .{ @floatFromInt(@intFromBool(dofs.rotation_x)), @floatFromInt(@intFromBool(dofs.rotation_y)), @floatFromInt(@intFromBool(dofs.rotation_z)) };
    const d: [3]f32 = inv_inertia_diagonal;
    var out: Mat4 = .{ .cols = .{ @splat(0), @splat(0), @splat(0), .{ 0, 0, 0, 1 } } };
    // out = Σₖ dₖ·rₖ·rₖᵀ（rₖ 是 R 的第 k 列）
    inline for (0..3) |k| {
        const rk = r.cols[k];
        inline for (0..3) |c| out.cols[c] += math.scale(rk, d[k] * rk[c]);
    }
    inline for (0..3) |c| {
        out.cols[c] *= @Vector(4, f32){ mask[0], mask[1], mask[2], 0 };
        out.cols[c] = math.scale(out.cols[c], mask[c]);
    }
    return out;
}

/// 给定旋转矩阵时的世界逆惯量（上游 MotionProperties::GetInverseInertiaForRotation，运算顺序一样；关节约束用）
pub fn inverseInertiaForRotation(rotation: Mat4, inertia_rotation: Quat, inv_inertia_diagonal: Vec3, dofs: AllowedDofs) Mat4 {
    const r = rotation.mul3x3(Mat4.fromQuat(inertia_rotation));
    const scaled_cols: Mat4 = .{ .cols = .{ math.scale(r.cols[0], inv_inertia_diagonal[0]), math.scale(r.cols[1], inv_inertia_diagonal[1]), math.scale(r.cols[2], inv_inertia_diagonal[2]), .{ 0, 0, 0, 1 } } };
    var out = r.mul3x3RightTransposed(scaled_cols);
    // 不允许的转动自由度的行和列都置零（上游按位与，得到 +0）
    const allowed = [3]bool{ dofs.rotation_x, dofs.rotation_y, dofs.rotation_z };
    const row_mask: @Vector(4, bool) = .{ allowed[0], allowed[1], allowed[2], false };
    inline for (0..3) |c| out.cols[c] = if (allowed[c]) @select(f32, row_mask, out.cols[c], @as(@Vector(4, f32), @splat(0))) else @splat(0);
    return out;
}

/// 旋转一小步：角速度乘时长拆成轴和角，做一个四元数乘上去再单位化（上游 Body::AddRotationStep）
pub fn addRotationStep(q: Quat, w_dt: Vec3) Quat {
    const len = math.length(w_dt);
    if (len <= 1.0e-6) return q;
    return Quat.fromAxisAngle(math.scale(w_dt, 1 / len), len).mul(q).normalize();
}

pub fn clampLength(v: Vec3, max: f32) Vec3 {
    const len_sq = math.dot(v, v);
    if (len_sq > max * max) return math.scale(v, max / @sqrt(len_sq));
    return v;
}

pub fn lockTranslation(v: Vec3, d: AllowedDofs) Vec3 {
    return .{ if (d.translation_x) v[0] else 0, if (d.translation_y) v[1] else 0, if (d.translation_z) v[2] else 0 };
}

pub fn lockRotation(v: Vec3, d: AllowedDofs) Vec3 {
    return .{ if (d.rotation_x) v[0] else 0, if (d.rotation_y) v[1] else 0, if (d.rotation_z) v[2] else 0 };
}
