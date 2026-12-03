//! 关节约束（接触以外的约束）：公共部分、各类型的 tagged union、约束表。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/Constraint.h、TwoBodyConstraint.h / .cpp、
//! ConstraintManager.h / .cpp（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 约束是 tagged union（各类型一个分支，`inline else` 分派），不是虚类；都是两个物体的约束（上游 TwoBodyConstraint），
//!   物体 1 可以是"固定到世界"（无效编号）。
//! - 约束表自己存约束（上游用户持有 Ref<Constraint>、表里放指针）：句柄是槽位 + 序号；另有一个按加入先后的稠密列表，
//!   约束的 `index` 是它在里面的位置（删除时最后一个填洞，和上游 mConstraintIndex 一样，同优先级时按它排求解顺序）。
//! - 不做二进制流的保存 / 恢复、调试绘制。
const std = @import("std");
const math = @import("core").math;
const body_mod = @import("../body/root.zig");
const IslandBuilder = @import("island_builder.zig").IslandBuilder;
const SolverSteps = @import("contact_manager.zig").SolverSteps;
pub const ConstraintBody = @import("parts/body.zig").ConstraintBody;
pub const fixed = @import("joints/fixed.zig");
pub const point = @import("joints/point.zig");
pub const distance = @import("joints/distance.zig");
pub const hinge = @import("joints/hinge.zig");
pub const slider = @import("joints/slider.zig");
pub const cone = @import("joints/cone.zig");
pub const swing_twist = @import("joints/swing_twist.zig");
pub const six_dof = @import("joints/six_dof.zig");
const Allocator = std.mem.Allocator;
const Bodies = body_mod.Bodies;
const BodyId = body_mod.BodyId;

/// 约束的属性在哪个空间里给（上游 EConstraintSpace）
pub const Space = enum {
    /// 物体质心本地（位置要减去形状的质心）
    local_to_body_com,
    world_space,
};

/// 各类型的设置
pub const Kind = union(enum) {
    fixed: fixed.Settings,
    point: point.Settings,
    distance: distance.Settings,
    hinge: hinge.Settings,
    slider: slider.Settings,
    cone: cone.Settings,
    swing_twist: swing_twist.Settings,
    six_dof: six_dof.Settings,
};

/// 建约束的设置（上游 ConstraintSettings + 各类型的 XxxConstraintSettings）
pub const Settings = struct {
    kind: Kind,
    enabled: bool = true,
    /// 求解优先级：大的更可能被解对（顺序不确定时给每个约束不同的优先级可以保证确定性）
    priority: u32 = 0,
    /// 活动时的速度 / 位置迭代次数覆盖，0 用 PhysicsSettings 的默认；岛里取所有接触和约束的最大
    num_velocity_steps_override: u8 = 0,
    num_position_steps_override: u8 = 0,
    user_data: u64 = 0,
};

pub const Joint = union(enum) {
    fixed: fixed.FixedConstraint,
    point: point.PointConstraint,
    distance: distance.DistanceConstraint,
    hinge: hinge.HingeConstraint,
    slider: slider.SliderConstraint,
    cone: cone.ConeConstraint,
    swing_twist: swing_twist.SwingTwistConstraint,
    six_dof: six_dof.SixDOFConstraint,
};

pub const Constraint = struct {
    /// 物体 1（父）；无效编号是固定到世界
    body1: BodyId,
    /// 物体 2（子）
    body2: BodyId,
    enabled: bool,
    priority: u32,
    num_velocity_steps_override: u8,
    num_position_steps_override: u8,
    user_data: u64,
    /// 在约束表的稠密列表里的位置
    index: u32 = 0,
    joint: Joint,

    fn bodies2(c: *const Constraint, b: *Bodies) [2]ConstraintBody {
        return .{ ConstraintBody.of(b, c.body1), ConstraintBody.of(b, c.body2) };
    }

    /// 要不要参与这一步：开着、有一个物体活动、有一个物体是动态的（上游 TwoBodyConstraint::IsActive）
    pub fn isActive(c: *const Constraint, b: *Bodies) bool {
        if (!c.enabled) return false;
        const bs = c.bodies2(b);
        return (bs[0].isActive() or bs[1].isActive()) and (bs[0].isDynamic() or bs[1].isDynamic());
    }

    pub fn setupVelocity(c: *Constraint, b: *Bodies, dt: f32) void {
        const bs = c.bodies2(b);
        switch (c.joint) {
            inline else => |*j| j.setupVelocity(bs[0], bs[1], dt),
        }
    }

    pub fn warmStart(c: *Constraint, b: *Bodies, ratio: f32) void {
        const bs = c.bodies2(b);
        switch (c.joint) {
            inline else => |*j| j.warmStart(bs[0], bs[1], ratio),
        }
    }

    pub fn solveVelocity(c: *Constraint, b: *Bodies, dt: f32) bool {
        const bs = c.bodies2(b);
        return switch (c.joint) {
            inline else => |*j| j.solveVelocity(bs[0], bs[1], dt),
        };
    }

    pub fn solvePosition(c: *Constraint, b: *Bodies, dt: f32, baumgarte: f32) bool {
        const bs = c.bodies2(b);
        return switch (c.joint) {
            inline else => |*j| j.solvePosition(bs[0], bs[1], dt, baumgarte),
        };
    }

    /// 下一步不用这一步的冲量热启动（比如把布娃娃整个摆到新姿势之后）
    pub fn resetWarmStart(c: *Constraint) void {
        switch (c.joint) {
            inline else => |*j| j.resetWarmStart(),
        }
    }

    /// 物体换了形状、质心挪了 delta_com（物体不知道连着哪些约束，由调用方通知）
    pub fn notifyShapeChanged(c: *Constraint, body: BodyId, delta_com: math.Vec3) void {
        const which: u1 = if (c.body1.eql(body)) 0 else if (c.body2.eql(body)) 1 else return;
        switch (c.joint) {
            inline else => |*j| j.notifyShapeChanged(which, delta_com),
        }
    }

    /// 唤醒睡着的动态物体；两个都动态时连进同一个岛，约束挂到第一个动态物体的岛（上游 TwoBodyConstraint::BuildIslands）
    pub fn buildIslands(c: *const Constraint, active_index: u32, islands: *IslandBuilder, b: *Bodies) void {
        const bs = c.bodies2(b);
        const dynamic1 = bs[0].isDynamic();
        const dynamic2 = bs[1].isDynamic();
        var ids: [2]BodyId = undefined;
        var n: usize = 0;
        if (dynamic1 and !bs[0].isActive()) {
            ids[n] = c.body1;
            n += 1;
        }
        if (dynamic2 and !bs[1].isActive()) {
            ids[n] = c.body2;
            n += 1;
        }
        if (n > 0) b.activate(ids[0..n]);
        // 一边是静态 / 运动学时不用进同一个岛：约束改变不了运动学物体的速度
        if (dynamic1 and dynamic2) islands.linkBodies(b.activeIndex(c.body1.index), b.activeIndex(c.body2.index));
        islands.linkConstraint(active_index, b.activeIndex(if (dynamic1) c.body1.index else c.body2.index));
    }

    /// 岛的迭代次数里算上这个约束的覆盖值
    pub fn addSteps(c: *const Constraint, steps: *SolverSteps) void {
        steps.addOverrides(c.num_velocity_steps_override, c.num_position_steps_override);
    }
};

/// 约束的句柄
pub const ConstraintId = struct {
    slot: u32,
    sequence: u32,
};

/// 约束表（上游 ConstraintManager）
pub const ConstraintManager = struct {
    const Slot = struct {
        constraint: Constraint = undefined,
        sequence: u32 = 0,
        used: bool = false,
        next_free: u32 = none,
    };
    const none = std.math.maxInt(u32);

    slots: std.ArrayList(Slot) = .empty,
    free_head: u32 = none,
    /// 按加入先后的槽位（删除时最后一个填洞）
    order: std.ArrayList(u32) = .empty,

    pub fn deinit(m: *ConstraintManager, gpa: Allocator) void {
        m.slots.deinit(gpa);
        m.order.deinit(gpa);
        m.* = undefined;
    }

    pub fn count(m: *const ConstraintManager) u32 {
        return @intCast(m.order.items.len);
    }

    /// 按设置建约束（属性在世界空间时按两个物体现在的位姿换到本地）
    pub fn add(m: *ConstraintManager, gpa: Allocator, b: *Bodies, s: Settings, body1: BodyId, body2: BodyId) Allocator.Error!ConstraintId {
        try m.order.ensureUnusedCapacity(gpa, 1);
        const slot: u32 = if (m.free_head != none) blk: {
            const i = m.free_head;
            m.free_head = m.slots.items[i].next_free;
            break :blk i;
        } else blk: {
            try m.slots.append(gpa, .{});
            break :blk @intCast(m.slots.items.len - 1);
        };
        const b1 = ConstraintBody.of(b, body1);
        const b2 = ConstraintBody.of(b, body2);
        const joint: Joint = switch (s.kind) {
            inline else => |ks, tag| @unionInit(Joint, @tagName(tag), @FieldType(Joint, @tagName(tag)).init(ks, b1, b2)),
        };
        const e = &m.slots.items[slot];
        e.used = true;
        e.constraint = .{
            .body1 = body1,
            .body2 = body2,
            .enabled = s.enabled,
            .priority = s.priority,
            .num_velocity_steps_override = s.num_velocity_steps_override,
            .num_position_steps_override = s.num_position_steps_override,
            .user_data = s.user_data,
            .index = @intCast(m.order.items.len),
            .joint = joint,
        };
        m.order.appendAssumeCapacity(slot);
        return .{ .slot = slot, .sequence = e.sequence };
    }

    pub fn remove(m: *ConstraintManager, id: ConstraintId) void {
        const c = m.get(id) orelse return;
        const index = c.index;
        const last = m.order.items[m.order.items.len - 1];
        if (index != m.order.items.len - 1) {
            m.order.items[index] = last;
            m.slots.items[last].constraint.index = index;
        }
        _ = m.order.pop();
        const e = &m.slots.items[id.slot];
        e.used = false;
        e.sequence +%= 1;
        e.next_free = m.free_head;
        m.free_head = id.slot;
    }

    /// 句柄还有效时的约束（指针在下一次 add 之前有效）
    pub fn get(m: *ConstraintManager, id: ConstraintId) ?*Constraint {
        if (id.slot >= m.slots.items.len) return null;
        const e = &m.slots.items[id.slot];
        return if (e.used and e.sequence == id.sequence) &e.constraint else null;
    }

    /// 稠密列表里第 i 个（槽位号）的约束
    pub fn at(m: *ConstraintManager, slot: u32) *Constraint {
        return &m.slots.items[slot].constraint;
    }

    /// 这一步活动的约束（槽位号，按稠密列表的顺序；上游 GetActiveConstraints）。要在这一步开始时取：
    /// 步进中被唤醒的物体会让更多约束变成活动的
    pub fn activeConstraints(m: *ConstraintManager, arena: Allocator, b: *Bodies) Allocator.Error![]u32 {
        const out = try arena.alloc(u32, m.order.items.len);
        var n: usize = 0;
        for (m.order.items) |slot| {
            if (m.at(slot).isActive(b)) {
                out[n] = slot;
                n += 1;
            }
        }
        return out[0..n];
    }

    /// 按优先级、再按稠密列表的位置排岛里的约束（下标指向 active），求解顺序确定（上游 sSortConstraints）
    pub fn sortConstraints(m: *ConstraintManager, active: []const u32, items: []u32) void {
        const Ctx = struct { m: *ConstraintManager, active: []const u32 };
        @import("../quick_sort.zig").quickSort(u32, items, Ctx{ .m = m, .active = active }, struct {
            fn lt(c: Ctx, x: u32, y: u32) bool {
                const l = c.m.at(c.active[x]);
                const r = c.m.at(c.active[y]);
                if (l.priority != r.priority) return l.priority < r.priority;
                return l.index < r.index;
            }
        }.lt);
    }
};
