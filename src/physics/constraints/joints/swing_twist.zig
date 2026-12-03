//! 摆动-扭转约束：给人形布娃娃用的，点连着，转动限在扭转区间和摆动锥里；可以有摩擦和摆动 / 扭转马达。
//! 约束空间：x 是扭转轴，z 是平面轴（plane axis），y = z × x。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/SwingTwistConstraint.h / .cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("../parts/body.zig").ConstraintBody;
const PointPart = @import("../parts/point.zig").PointPart;
const AnglePart = @import("../parts/angle.zig").AnglePart;
const swing_twist = @import("../parts/swing_twist.zig");
const spring = @import("../parts/spring.zig");
const Space = @import("../constraint.zig").Space;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const Mat4 = math.Mat4;

pub const SwingType = swing_twist.SwingType;

pub const Settings = struct {
    space: Space = .world_space,
    position1: Vec3d = .{ 0, 0, 0 },
    twist_axis1: Vec3 = .{ 1, 0, 0 },
    plane_axis1: Vec3 = .{ 0, 1, 0 },
    position2: Vec3d = .{ 0, 0, 0 },
    twist_axis2: Vec3 = .{ 1, 0, 0 },
    plane_axis2: Vec3 = .{ 0, 1, 0 },
    swing_type: SwingType = .cone,
    /// 摆动限位（弧度）：绕法线方向和平面方向的半锥角
    normal_half_cone_angle: f32 = 0,
    plane_half_cone_angle: f32 = 0,
    /// 扭转限位（弧度，在 [-π, π]）
    twist_min_angle: f32 = 0,
    twist_max_angle: f32 = 0,
    /// 没有马达时的摩擦力矩（N·m）
    max_friction_torque: f32 = 0,
    swing_motor: spring.MotorSettings = .{},
    twist_motor: spring.MotorSettings = .{},
};

/// 约束空间的轴（x 扭转、z 平面、y = z × x）到物体空间的旋转
fn constraintToBody(twist: Vec3, plane: Vec3) Quat {
    const normal = math.cross(plane, twist);
    const m: Mat4 = .{ .cols = .{ math.extend(twist, 0), math.extend(normal, 0), math.extend(plane, 0), .{ 0, 0, 0, 1 } } };
    return m.toQuat();
}

pub const SwingTwistConstraint = struct {
    local_position1: Vec3,
    local_position2: Vec3,
    constraint_to_body1: Quat,
    constraint_to_body2: Quat,
    normal_half_cone_angle: f32,
    plane_half_cone_angle: f32,
    twist_min_angle: f32,
    twist_max_angle: f32,
    max_friction_torque: f32,
    swing_motor_settings: spring.MotorSettings,
    twist_motor_settings: spring.MotorSettings,
    swing_motor_state: spring.MotorState = .off,
    twist_motor_state: spring.MotorState = .off,
    /// 物体 2 的约束空间里的目标角速度
    target_angular_velocity: Vec3 = @splat(0),
    /// 约束空间里的目标朝向
    target_orientation: Quat = .identity,
    // 运行时：三个马达部件的世界轴
    motor_axis: [3]Vec3 = @splat(@splat(0)),
    point_part: PointPart = .{},
    swing_twist_part: swing_twist.SwingTwistPart = .{},
    motor_part: [3]AnglePart = @splat(.{}),

    pub fn init(s: Settings, b1: ConstraintBody, b2: ConstraintBody) SwingTwistConstraint {
        var c: SwingTwistConstraint = .{
            .local_position1 = math.cast(f32, s.position1),
            .local_position2 = math.cast(f32, s.position2),
            .constraint_to_body1 = constraintToBody(s.twist_axis1, s.plane_axis1),
            .constraint_to_body2 = constraintToBody(s.twist_axis2, s.plane_axis2),
            .normal_half_cone_angle = s.normal_half_cone_angle,
            .plane_half_cone_angle = s.plane_half_cone_angle,
            .twist_min_angle = s.twist_min_angle,
            .twist_max_angle = s.twist_max_angle,
            .max_friction_torque = s.max_friction_torque,
            .swing_motor_settings = s.swing_motor,
            .twist_motor_settings = s.twist_motor,
        };
        c.swing_twist_part.swing_type = s.swing_type;
        if (s.space == .world_space) {
            c.local_position1 = b1.toLocal(s.position1);
            c.constraint_to_body1 = b1.rotation().conjugate().mul(c.constraint_to_body1);
            c.local_position2 = b2.toLocal(s.position2);
            c.constraint_to_body2 = b2.rotation().conjugate().mul(c.constraint_to_body2);
        }
        c.updateLimits();
        return c;
    }

    /// 改了限位角之后调
    pub fn updateLimits(c: *SwingTwistConstraint) void {
        // 锥形限位关于 0 对称：y、z 的最小值是最大值取反
        c.swing_twist_part.setLimits(c.twist_min_angle, c.twist_max_angle, -c.plane_half_cone_angle, c.plane_half_cone_angle, -c.normal_half_cone_angle, c.normal_half_cone_angle);
    }

    pub fn setSwingMotorState(c: *SwingTwistConstraint, state: spring.MotorState) void {
        std.debug.assert(state == .off or c.swing_motor_settings.isValid());
        if (c.swing_motor_state == state) return;
        c.swing_motor_state = state;
        // 马达部件在不同状态下用途不同，下一帧不能热启动
        for (&c.motor_part) |*m| m.deactivate();
    }

    pub fn setTwistMotorState(c: *SwingTwistConstraint, state: spring.MotorState) void {
        std.debug.assert(state == .off or c.twist_motor_settings.isValid());
        if (c.twist_motor_state == state) return;
        c.twist_motor_state = state;
        c.motor_part[0].deactivate();
    }

    /// 约束空间里的目标朝向（超出限位时夹到限位里）
    pub fn setTargetOrientationCS(c: *SwingTwistConstraint, orientation: Quat) void {
        const st = orientation.swingTwist();
        var swing = st.swing;
        var twist = st.twist;
        c.target_orientation = if (c.swing_twist_part.clampSwingTwist(&swing, &twist) != 0) swing.mul(twist) else orientation;
    }

    /// 物体空间里的目标朝向（R2 = R1·orientation）
    pub fn setTargetOrientationBS(c: *SwingTwistConstraint, orientation: Quat) void {
        c.setTargetOrientationCS(c.constraint_to_body1.conjugate().mul(orientation).mul(c.constraint_to_body2));
    }

    /// 约束空间里现在的旋转：q = (q1·c1)⁻¹·(q2·c2)
    pub fn rotationInConstraintSpace(c: *const SwingTwistConstraint, b1: ConstraintBody, b2: ConstraintBody) Quat {
        return b1.rotation().mul(c.constraint_to_body1).conjugate().mul(b2.rotation().mul(c.constraint_to_body2));
    }

    fn isPositionMotor(s: spring.MotorState) bool {
        return s == .position or s == .position_and_velocity;
    }

    /// 一组马达部件按状态算属性（摆动用 1、2，扭转用 0）
    fn setupMotors(c: *SwingTwistConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, state: spring.MotorState, settings: spring.MotorSettings, first: usize, last: usize, rotation_error: Vec3) void {
        const err: [3]f32 = rotation_error;
        const target: [3]f32 = c.target_angular_velocity;
        for (first..last) |i| {
            const part = &c.motor_part[i];
            switch (state) {
                .off => if (c.max_friction_torque > 0) part.calculateProperties(b1, b2, c.motor_axis[i], 0) else part.deactivate(),
                .velocity => part.calculateProperties(b1, b2, c.motor_axis[i], -target[i]),
                .position => if (settings.spring.hasStiffness())
                    part.calculatePropertiesWithSettingsForMotor(dt, b1, b2, c.motor_axis[i], 0, err[i], settings.spring)
                else
                    part.deactivate(),
                .position_and_velocity => if (settings.spring.hasStiffnessOrDamping())
                    part.calculatePropertiesWithSettingsForMotor(dt, b1, b2, c.motor_axis[i], -target[i], err[i], settings.spring)
                else
                    part.deactivate(),
            }
        }
    }

    pub fn setupVelocity(c: *SwingTwistConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        c.point_part.calculateProperties(b1, b1.rotationMatrix(), c.local_position1, b2, b2.rotationMatrix(), c.local_position2);
        const c1_to_world = b1.rotation().mul(c.constraint_to_body1);
        const c2_to_world = b2.rotation().mul(c.constraint_to_body2);
        const q = c1_to_world.conjugate().mul(c2_to_world);
        c.swing_twist_part.calculateProperties(b1, b2, q, c1_to_world);

        if (c.swing_motor_state == .off and c.twist_motor_state == .off and c.max_friction_torque <= 0) {
            for (&c.motor_part) |*m| m.deactivate();
            return;
        }
        const ws_axis = Mat4.fromQuat(c2_to_world);
        inline for (0..3) |i| c.motor_axis[i] = ws_axis.column3(i);
        var rotation_error: Vec3 = @splat(0);
        if (isPositionMotor(c.swing_motor_state) or isPositionMotor(c.twist_motor_state)) {
            // 从 q 走最短路径到目标；差 diff = q*·target（物体 2 的约束空间里），小角度时误差角 ≈ 2·diff.xyz
            const target: Quat = if (math.dot(q.v, c.target_orientation.v) > 0) c.target_orientation else .{ .v = -c.target_orientation.v };
            const diff = q.conjugate().mul(target);
            rotation_error = math.scale(diff.xyz(), -2);
        }
        if (c.swing_motor_state == .off and c.max_friction_torque <= 0) {
            for (&c.motor_part) |*m| m.deactivate();
        } else c.setupMotors(b1, b2, dt, c.swing_motor_state, c.swing_motor_settings, 1, 3, rotation_error);
        c.setupMotors(b1, b2, dt, c.twist_motor_state, c.twist_motor_settings, 0, 1, rotation_error);
    }

    pub fn resetWarmStart(c: *SwingTwistConstraint) void {
        for (&c.motor_part) |*m| m.deactivate();
        c.swing_twist_part.deactivate();
        c.point_part.deactivate();
    }

    pub fn warmStart(c: *SwingTwistConstraint, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        for (&c.motor_part) |*m| m.warmStart(b1, b2, ratio);
        c.swing_twist_part.warmStart(b1, b2, ratio);
        c.point_part.warmStart(b1, b2, ratio);
    }

    pub fn solveVelocity(c: *SwingTwistConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) bool {
        var impulse = false;
        if (c.motor_part[0].isActive()) {
            const range: [2]f32 = if (c.twist_motor_state == .off)
                .{ -dt * c.max_friction_torque, dt * c.max_friction_torque }
            else
                .{ dt * c.twist_motor_settings.min_torque_limit, dt * c.twist_motor_settings.max_torque_limit };
            if (c.motor_part[0].solveVelocity(b1, b2, c.motor_axis[0], range[0], range[1])) impulse = true;
        }
        if (c.motor_part[1].isActive()) {
            // 两个摆动部件一起开关
            std.debug.assert(c.motor_part[2].isActive());
            const range: [2]f32 = if (c.swing_motor_state == .off)
                .{ -dt * c.max_friction_torque, dt * c.max_friction_torque }
            else
                .{ dt * c.swing_motor_settings.min_torque_limit, dt * c.swing_motor_settings.max_torque_limit };
            for (1..3) |i| {
                if (c.motor_part[i].solveVelocity(b1, b2, c.motor_axis[i], range[0], range[1])) impulse = true;
            }
        } else std.debug.assert(!c.motor_part[2].isActive());
        if (c.swing_twist_part.solveVelocity(b1, b2)) impulse = true;
        if (c.point_part.solveVelocity(b1, b2)) impulse = true;
        return impulse;
    }

    pub fn solvePosition(c: *SwingTwistConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, baumgarte: f32) bool {
        _ = dt;
        var impulse = false;
        const q = c.rotationInConstraintSpace(b1, b2);
        if (c.swing_twist_part.solvePosition(b1, b2, q, c.constraint_to_body1, c.constraint_to_body2, baumgarte)) impulse = true;
        c.point_part.calculateProperties(b1, b1.rotationMatrix(), c.local_position1, b2, b2.rotationMatrix(), c.local_position2);
        if (c.point_part.solvePosition(b1, b2, baumgarte)) impulse = true;
        return impulse;
    }

    pub fn notifyShapeChanged(c: *SwingTwistConstraint, which: u1, delta_com: Vec3) void {
        if (which == 0) c.local_position1 -= delta_com else c.local_position2 -= delta_com;
    }
};
