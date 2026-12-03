//! 距离约束：两个物体上各一个点之间的距离保持在 [min, max]（相等时是一根硬杆；限位可以是软的）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/DistanceConstraint.h / .cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("../parts/body.zig").ConstraintBody;
const AxisPart = @import("../parts/axis.zig").AxisPart;
const SpringSettings = @import("../parts/spring.zig").SpringSettings;
const Space = @import("../constraint.zig").Space;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;

pub const Settings = struct {
    space: Space = .world_space,
    /// 两个物体上要保持距离的点（point1 = point2 时相当于便宜的点约束，但只去掉一个自由度）
    point1: Vec3d = .{ 0, 0, 0 },
    point2: Vec3d = .{ 0, 0, 0 },
    /// 距离范围；负数时用两点现在的距离（只在世界空间时有意义）
    min_distance: f32 = -1,
    max_distance: f32 = -1,
    /// 有刚度时限位是软的（超出后被弹簧拉回）
    limits_spring: SpringSettings = .{},
};

pub const DistanceConstraint = struct {
    local_position1: Vec3,
    local_position2: Vec3,
    min_distance: f32,
    max_distance: f32,
    limits_spring: SpringSettings,
    // 运行时（上一次算约束属性时的）
    world_position1: Vec3d,
    world_position2: Vec3d,
    world_normal: Vec3 = .{ 0, 1, 0 },
    min_lambda: f32 = 0,
    max_lambda: f32 = 0,
    axis_part: AxisPart = .{},

    pub fn init(s: Settings, b1: ConstraintBody, b2: ConstraintBody) DistanceConstraint {
        var c: DistanceConstraint = if (s.space == .world_space) .{
            .local_position1 = b1.toLocal(s.point1),
            .local_position2 = b2.toLocal(s.point2),
            .world_position1 = s.point1,
            .world_position2 = s.point2,
            .min_distance = 0,
            .max_distance = 0,
            .limits_spring = s.limits_spring,
        } else .{
            .local_position1 = math.cast(f32, s.point1),
            .local_position2 = math.cast(f32, s.point2),
            .world_position1 = b1.toWorld(math.cast(f32, s.point1)),
            .world_position2 = b2.toWorld(math.cast(f32, s.point2)),
            .min_distance = 0,
            .max_distance = 0,
            .limits_spring = s.limits_spring,
        };
        const distance = math.length(math.cast(f32, c.world_position2 - c.world_position1));
        if (s.min_distance < 0 and s.max_distance < 0) {
            c.min_distance = distance;
            c.max_distance = distance;
        } else {
            c.min_distance = if (s.min_distance < 0) @min(distance, s.max_distance) else s.min_distance;
            c.max_distance = if (s.max_distance < 0) @max(distance, s.min_distance) else s.max_distance;
        }
        c.setDistance(c.min_distance, c.max_distance);
        return c;
    }

    pub fn setDistance(c: *DistanceConstraint, min_distance: f32, max_distance: f32) void {
        std.debug.assert(min_distance <= max_distance);
        c.min_distance = min_distance;
        c.max_distance = max_distance;
    }

    fn calculateProperties(c: *DistanceConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        // 物体可能动过了
        c.world_position1 = b1.toWorld(c.local_position1);
        c.world_position2 = b2.toWorld(c.local_position2);
        const delta = math.cast(f32, c.world_position2 - c.world_position1);
        const delta_len = math.length(delta);
        if (delta_len > 0) c.world_normal = delta / @as(Vec3, @splat(delta_len));
        // r₁ + u = (p₁ - x₁) + (p₂ - p₁) = p₂ - x₁
        const r1_plus_u = math.cast(f32, c.world_position2 - b1.position());
        const r2 = math.cast(f32, c.world_position2 - b2.position());
        if (c.min_distance == c.max_distance) {
            // 一个距离：两个方向都能推
            c.axis_part.calculatePropertiesWithSettingsForLimit(dt, b1, r1_plus_u, b2, r2, c.world_normal, 0, delta_len - c.min_distance, c.limits_spring);
            c.min_lambda = -std.math.floatMax(f32);
            c.max_lambda = std.math.floatMax(f32);
        } else if (delta_len <= c.min_distance) {
            // 只能推开
            c.axis_part.calculatePropertiesWithSettingsForLimit(dt, b1, r1_plus_u, b2, r2, c.world_normal, 0, delta_len - c.min_distance, c.limits_spring);
            c.min_lambda = 0;
            c.max_lambda = std.math.floatMax(f32);
        } else if (delta_len >= c.max_distance) {
            // 只能拉近
            c.axis_part.calculatePropertiesWithSettingsForLimit(dt, b1, r1_plus_u, b2, r2, c.world_normal, 0, delta_len - c.max_distance, c.limits_spring);
            c.min_lambda = -std.math.floatMax(f32);
            c.max_lambda = 0;
        } else c.axis_part.deactivate();
    }

    pub fn setupVelocity(c: *DistanceConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        c.calculateProperties(b1, b2, dt);
    }

    pub fn resetWarmStart(c: *DistanceConstraint) void {
        c.axis_part.deactivate();
    }

    pub fn warmStart(c: *DistanceConstraint, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        c.axis_part.warmStart(b1, b2, c.world_normal, ratio);
    }

    pub fn solveVelocity(c: *DistanceConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) bool {
        _ = dt;
        if (!c.axis_part.isActive()) return false;
        return c.axis_part.solveVelocity(b1, b2, c.world_normal, c.min_lambda, c.max_lambda);
    }

    pub fn solvePosition(c: *DistanceConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, baumgarte: f32) bool {
        // 弹簧起作用时不解位置（由速度偏置修正）
        if (c.limits_spring.frequency_or_stiffness > 0) return false;
        // 和上游一样用上一次算属性时的世界点
        const distance = math.dot(math.cast(f32, c.world_position2 - c.world_position1), c.world_normal);
        var position_error: f32 = 0;
        if (distance < c.min_distance) {
            position_error = distance - c.min_distance;
        } else if (distance > c.max_distance) position_error = distance - c.max_distance;
        if (position_error == 0) return false;
        c.calculateProperties(b1, b2, dt);
        return c.axis_part.solvePosition(b1, b2, c.world_normal, position_error, baumgarte);
    }

    pub fn notifyShapeChanged(c: *DistanceConstraint, which: u1, delta_com: Vec3) void {
        if (which == 0) c.local_position1 -= delta_com else c.local_position2 -= delta_com;
    }
};
