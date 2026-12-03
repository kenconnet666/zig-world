//! 铰链约束：两个物体在一个点上连着，只能绕一个轴转；可以有转角限位（可软）、摩擦和马达。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/HingeConstraint.h / .cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("../parts/body.zig").ConstraintBody;
const PointPart = @import("../parts/point.zig").PointPart;
const HingeRotationPart = @import("../parts/hinge_rotation.zig").HingeRotationPart;
const AnglePart = @import("../parts/angle.zig").AnglePart;
const RotationEulerPart = @import("../parts/rotation_euler.zig").RotationEulerPart;
const spring = @import("../parts/spring.zig");
const Space = @import("../constraint.zig").Space;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const pi = std.math.pi;

pub const Settings = struct {
    space: Space = .world_space,
    /// 物体 1 的参考系：铰链轴（能绕它转）和法线轴（两边的法线轴对齐时转角是 0；要和铰链轴垂直）。
    /// 世界空间、两个物体按"转角 0"摆好时，两边的轴给一样的就行
    point1: Vec3d = .{ 0, 0, 0 },
    hinge_axis1: Vec3 = .{ 0, 1, 0 },
    normal_axis1: Vec3 = .{ 1, 0, 0 },
    point2: Vec3d = .{ 0, 0, 0 },
    hinge_axis2: Vec3 = .{ 0, 1, 0 },
    normal_axis2: Vec3 = .{ 1, 0, 0 },
    /// 转角限在 [limits_min, limits_max]（弧度，min ∈ [-π, 0]、max ∈ [0, π]）
    limits_min: f32 = -pi,
    limits_max: f32 = pi,
    /// 有刚度时限位是软的
    limits_spring: spring.SpringSettings = .{},
    /// 没有马达时的摩擦力矩上限（N·m）
    max_friction_torque: f32 = 0,
    motor: spring.MotorSettings = .{},
};

pub const HingeConstraint = struct {
    local_position1: Vec3,
    local_position2: Vec3,
    local_hinge_axis1: Vec3,
    local_hinge_axis2: Vec3,
    local_normal_axis1: Vec3,
    local_normal_axis2: Vec3,
    /// 初始相对旋转的逆（定义转角 0）
    inv_initial_orientation: Quat,
    has_limits: bool = false,
    limits_min: f32 = -pi,
    limits_max: f32 = pi,
    limits_spring: spring.SpringSettings,
    max_friction_torque: f32,
    motor_settings: spring.MotorSettings,
    motor_state: spring.MotorState = .off,
    target_angular_velocity: f32 = 0,
    target_angle: f32 = 0,
    // 运行时
    theta: f32 = 0,
    a1: Vec3 = @splat(0),
    point_part: PointPart = .{},
    rotation_part: HingeRotationPart = .{},
    limits_part: AnglePart = .{},
    motor_part: AnglePart = .{},

    pub fn init(s: Settings, b1: ConstraintBody, b2: ConstraintBody) HingeConstraint {
        std.debug.assert(s.limits_min != s.limits_max or s.limits_spring.frequency_or_stiffness > 0); // 那样不如用固定约束
        var c: HingeConstraint = .{
            .local_position1 = math.cast(f32, s.point1),
            .local_position2 = math.cast(f32, s.point2),
            .local_hinge_axis1 = s.hinge_axis1,
            .local_hinge_axis2 = s.hinge_axis2,
            .local_normal_axis1 = s.normal_axis1,
            .local_normal_axis2 = s.normal_axis2,
            .inv_initial_orientation = RotationEulerPart.invInitialOrientationXZ(s.normal_axis1, s.hinge_axis1, s.normal_axis2, s.hinge_axis2),
            .limits_spring = s.limits_spring,
            .max_friction_torque = s.max_friction_torque,
            .motor_settings = s.motor,
        };
        c.setLimits(s.limits_min, s.limits_max);
        if (s.space == .world_space) {
            c.local_position1 = b1.toLocal(s.point1);
            c.local_hinge_axis1 = math.normalize(b1.toLocalDir(s.hinge_axis1));
            c.local_normal_axis1 = math.normalize(b1.toLocalDir(s.normal_axis1));
            c.local_position2 = b2.toLocal(s.point2);
            c.local_hinge_axis2 = math.normalize(b2.toLocalDir(s.hinge_axis2));
            c.local_normal_axis2 = math.normalize(b2.toLocalDir(s.normal_axis2));
            // r0⁻¹ = q20⁻¹·(c2·c1⁻¹)·q10
            c.inv_initial_orientation = b2.rotation().conjugate().mul(c.inv_initial_orientation).mul(b1.rotation());
        }
        return c;
    }

    /// 改转角限位（弧度，见 Settings）
    pub fn setLimits(c: *HingeConstraint, min: f32, max: f32) void {
        std.debug.assert(min <= 0 and min >= -pi and max >= 0 and max <= pi);
        c.limits_min = min;
        c.limits_max = max;
        c.has_limits = min > -pi or max < pi;
    }

    pub fn setMotorState(c: *HingeConstraint, state: spring.MotorState) void {
        std.debug.assert(state == .off or c.motor_settings.isValid());
        c.motor_state = state;
    }

    /// 目标转角（有限位时夹在限位里）
    pub fn setTargetAngle(c: *HingeConstraint, angle: f32) void {
        c.target_angle = if (c.has_limits) std.math.clamp(angle, c.limits_min, c.limits_max) else angle;
    }

    /// 现在的转角（从转角 0 起）
    pub fn currentAngle(c: *const HingeConstraint, b1: ConstraintBody, b2: ConstraintBody) f32 {
        const r1 = b1.rotation();
        const diff = b2.rotation().mul(c.inv_initial_orientation).mul(r1.conjugate());
        return diff.rotationAngle(r1.rotate(c.local_hinge_axis1));
    }

    fn calculateA1AndTheta(c: *HingeConstraint, b1: ConstraintBody, b2: ConstraintBody) void {
        if (!(c.has_limits or c.motor_state != .off or c.max_friction_torque > 0)) return;
        const r1 = b1.rotation();
        // 静止时 q2 = q1·r0；实际 q2 = diff·q1·r0，diff = q2·r0⁻¹·q1⁻¹（世界里的相对旋转）
        const diff = b2.rotation().mul(c.inv_initial_orientation).mul(r1.conjugate());
        c.a1 = r1.rotate(c.local_hinge_axis1);
        c.theta = diff.rotationAngle(c.a1);
    }

    fn smallestAngleToLimit(c: *const HingeConstraint) f32 {
        const to_min = math.centerAngleAroundZero(c.theta - c.limits_min);
        const to_max = math.centerAngleAroundZero(c.theta - c.limits_max);
        return if (@abs(to_min) < @abs(to_max)) to_min else to_max;
    }

    fn isMinLimitClosest(c: *const HingeConstraint) bool {
        const to_min = math.centerAngleAroundZero(c.theta - c.limits_min);
        const to_max = math.centerAngleAroundZero(c.theta - c.limits_max);
        return @abs(to_min) < @abs(to_max);
    }

    fn calculateLimitsProperties(c: *HingeConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        // 超出限位才约束
        if (c.has_limits and (c.theta <= c.limits_min or c.theta >= c.limits_max)) {
            c.limits_part.calculatePropertiesWithSettingsForLimit(dt, b1, b2, c.a1, 0, c.smallestAngleToLimit(), c.limits_spring);
        } else c.limits_part.deactivate();
    }

    fn calculateMotorProperties(c: *HingeConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        const ms = c.motor_settings.spring;
        switch (c.motor_state) {
            .off => if (c.max_friction_torque > 0) c.motor_part.calculateProperties(b1, b2, c.a1, 0) else c.motor_part.deactivate(),
            .velocity => c.motor_part.calculateProperties(b1, b2, c.a1, -c.target_angular_velocity),
            .position => if (ms.hasStiffness())
                c.motor_part.calculatePropertiesWithSettingsForMotor(dt, b1, b2, c.a1, 0, math.centerAngleAroundZero(c.theta - c.target_angle), ms)
            else
                c.motor_part.deactivate(),
            .position_and_velocity => if (ms.hasStiffnessOrDamping())
                c.motor_part.calculatePropertiesWithSettingsForMotor(dt, b1, b2, c.a1, -c.target_angular_velocity, math.centerAngleAroundZero(c.theta - c.target_angle), ms)
            else
                c.motor_part.deactivate(),
        }
    }

    pub fn setupVelocity(c: *HingeConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        const r1 = b1.rotationMatrix();
        const r2 = b2.rotationMatrix();
        c.point_part.calculateProperties(b1, r1, c.local_position1, b2, r2, c.local_position2);
        c.rotation_part.calculateProperties(b1, r1, r1.mul3x3Vec(c.local_hinge_axis1), b2, r2, r2.mul3x3Vec(c.local_hinge_axis2));
        c.calculateA1AndTheta(b1, b2);
        c.calculateLimitsProperties(b1, b2, dt);
        c.calculateMotorProperties(b1, b2, dt);
    }

    pub fn resetWarmStart(c: *HingeConstraint) void {
        c.motor_part.deactivate();
        c.point_part.deactivate();
        c.rotation_part.deactivate();
        c.limits_part.deactivate();
    }

    pub fn warmStart(c: *HingeConstraint, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        c.motor_part.warmStart(b1, b2, ratio);
        c.point_part.warmStart(b1, b2, ratio);
        c.rotation_part.warmStart(b1, b2, ratio);
        c.limits_part.warmStart(b1, b2, ratio);
    }

    pub fn solveVelocity(c: *HingeConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) bool {
        var motor = false;
        if (c.motor_part.isActive()) {
            motor = switch (c.motor_state) {
                .off => blk: {
                    const max_lambda = c.max_friction_torque * dt;
                    break :blk c.motor_part.solveVelocity(b1, b2, c.a1, -max_lambda, max_lambda);
                },
                else => c.motor_part.solveVelocity(b1, b2, c.a1, dt * c.motor_settings.min_torque_limit, dt * c.motor_settings.max_torque_limit),
            };
        }
        const pos = c.point_part.solveVelocity(b1, b2);
        const rot = c.rotation_part.solveVelocity(b1, b2);
        var limit = false;
        if (c.limits_part.isActive()) {
            const max = std.math.floatMax(f32);
            const range: [2]f32 = if (c.limits_min == c.limits_max) .{ -max, max } else if (c.isMinLimitClosest()) .{ 0, max } else .{ -max, 0 };
            limit = c.limits_part.solveVelocity(b1, b2, c.a1, range[0], range[1]);
        }
        return motor or pos or rot or limit;
    }

    pub fn solvePosition(c: *HingeConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, baumgarte: f32) bool {
        // 马达只作用在速度上
        c.point_part.calculateProperties(b1, b1.rotationMatrix(), c.local_position1, b2, b2.rotationMatrix(), c.local_position2);
        const pos = c.point_part.solvePosition(b1, b2, baumgarte);
        // 上一步挪过了，旋转要重新取
        const r1 = b1.rotationMatrix();
        const r2 = b2.rotationMatrix();
        c.rotation_part.calculateProperties(b1, r1, r1.mul3x3Vec(c.local_hinge_axis1), b2, r2, r2.mul3x3Vec(c.local_hinge_axis2));
        const rot = c.rotation_part.solvePosition(b1, b2, baumgarte);
        var limit = false;
        if (c.has_limits and c.limits_spring.frequency_or_stiffness <= 0) {
            c.calculateA1AndTheta(b1, b2);
            c.calculateLimitsProperties(b1, b2, dt);
            if (c.limits_part.isActive()) limit = c.limits_part.solvePosition(b1, b2, c.smallestAngleToLimit(), baumgarte);
        }
        return pos or rot or limit;
    }

    pub fn notifyShapeChanged(c: *HingeConstraint, which: u1, delta_com: Vec3) void {
        if (which == 0) c.local_position1 -= delta_com else c.local_position2 -= delta_com;
    }
};
