//! 六自由度约束：三个平移、三个转动轴各自可以固定、放开或限位，各自可以有摩擦和马达。
//! 约束空间由每个物体的 x、y 轴给出（z = x × y）。平移限位和平移马达在物体 1 的约束空间里，
//! 转动马达在物体 2 的约束空间里；转动限位：绕 x 是扭转，绕 y、z 是摆动（锥形或金字塔，见 SwingTwistPart）。
//! 三个平移都固定（且限位不软）时合成一个 PointPart，三个转动都固定时合成一个 RotationEulerPart。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/SixDOFConstraint.h / .cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("../parts/body.zig").ConstraintBody;
const PointPart = @import("../parts/point.zig").PointPart;
const AxisPart = @import("../parts/axis.zig").AxisPart;
const AnglePart = @import("../parts/angle.zig").AnglePart;
const RotationEulerPart = @import("../parts/rotation_euler.zig").RotationEulerPart;
const swing_twist = @import("../parts/swing_twist.zig");
const spring = @import("../parts/spring.zig");
const Space = @import("../constraint.zig").Space;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const Mat4 = math.Mat4;
const max_float = std.math.floatMax(f32);

pub const SwingType = swing_twist.SwingType;

/// 自由度（上游 EAxis）
pub const Axis = enum(u3) {
    translation_x,
    translation_y,
    translation_z,
    rotation_x,
    rotation_y,
    rotation_z,
};

pub const Settings = struct {
    space: Space = .world_space,
    /// 物体 1 的约束坐标系
    position1: Vec3d = .{ 0, 0, 0 },
    axis_x1: Vec3 = .{ 1, 0, 0 },
    axis_y1: Vec3 = .{ 0, 1, 0 },
    /// 物体 2 的约束坐标系
    position2: Vec3d = .{ 0, 0, 0 },
    axis_x2: Vec3 = .{ 1, 0, 0 },
    axis_y2: Vec3 = .{ 0, 1, 0 },
    /// 没有马达时的摩擦：平移是最大力（N），转动是最大力矩（N·m），0 没有摩擦
    max_friction: [6]f32 = @splat(0),
    swing_type: SwingType = .cone,
    /// 限位：平移是米，转动是弧度（0 是两个约束坐标系重合）。
    /// min = floatMax、max = -floatMax 固定（驱动到 0），min = -floatMax、max = floatMax 放开。
    /// 绕 x 限位在 [-π, π]，可以不对称；绕 y、z：金字塔在 [-π, π]，锥形在 [0, π] 且关于 0 对称（min 取 -max）
    limit_min: [6]f32 = @splat(-max_float),
    limit_max: [6]f32 = @splat(max_float),
    /// 平移限位的弹簧（软限位；转动限位不支持软的）
    limits_spring: [3]spring.SpringSettings = @splat(.{}),
    motor: [6]spring.MotorSettings = @splat(.{}),

    pub fn makeFreeAxis(s: *Settings, axis: Axis) void {
        s.limit_min[@intFromEnum(axis)] = -max_float;
        s.limit_max[@intFromEnum(axis)] = max_float;
    }

    pub fn makeFixedAxis(s: *Settings, axis: Axis) void {
        s.limit_min[@intFromEnum(axis)] = max_float;
        s.limit_max[@intFromEnum(axis)] = -max_float;
    }

    /// 限在 [min, max]（max < min 时固定）
    pub fn setLimitedAxis(s: *Settings, axis: Axis, min: f32, max: f32) void {
        s.limit_min[@intFromEnum(axis)] = min;
        s.limit_max[@intFromEnum(axis)] = max;
    }
};

/// 约束空间的 x、y 轴（z = x × y）到物体空间的旋转
fn constraintToBody(x: Vec3, y: Vec3) Quat {
    const m: Mat4 = .{ .cols = .{ math.extend(x, 0), math.extend(y, 0), math.extend(math.cross(x, y), 0), .{ 0, 0, 0, 1 } } };
    return m.toQuat();
}

fn isPositionMotor(s: spring.MotorState) bool {
    return s == .position or s == .position_and_velocity;
}

pub const SixDOFConstraint = struct {
    local_position1: Vec3,
    local_position2: Vec3,
    constraint_to_body1: Quat,
    constraint_to_body2: Quat,
    /// 放开 / 固定的轴（位 0 是 translation_x）
    free_axis: u8 = 0,
    fixed_axis: u8 = 0,
    /// 有平移 / 转动的摩擦或马达
    translation_motor_active: bool = false,
    rotation_motor_active: bool = false,
    /// 开了位置马达的转动轴（位 0 是 rotation_x）
    rotation_position_motor_active: u8 = 0,
    /// 有平移限位弹簧
    has_spring_limits: bool = false,
    limit_min: [6]f32,
    limit_max: [6]f32,
    limits_spring: [3]spring.SpringSettings,
    motor_settings: [6]spring.MotorSettings,
    max_friction: [6]f32,
    motor_state: [6]spring.MotorState = @splat(.off),
    /// 物体 1 约束空间里的目标速度、目标位置
    target_velocity: Vec3 = @splat(0),
    target_position: Vec3 = @splat(0),
    /// 物体 2 约束空间里的目标角速度
    target_angular_velocity: Vec3 = @splat(0),
    /// 物体 1 约束空间里的目标朝向
    target_orientation: Quat = .identity,
    // 运行时：约束空间的轴（世界）、各平移轴上的位移（有限位时用）
    translation_axis: [3]Vec3 = @splat(@splat(0)),
    rotation_axis: [3]Vec3 = @splat(@splat(0)),
    displacement: [3]f32 = @splat(0),
    translation_part: [3]AxisPart = @splat(.{}),
    point_part: PointPart = .{},
    swing_twist_part: swing_twist.SwingTwistPart = .{},
    rotation_part: RotationEulerPart = .{},
    motor_translation_part: [3]AxisPart = @splat(.{}),
    motor_rotation_part: [3]AnglePart = @splat(.{}),

    pub fn init(s: Settings, b1: ConstraintBody, b2: ConstraintBody) SixDOFConstraint {
        var c: SixDOFConstraint = .{
            .local_position1 = math.cast(f32, s.position1),
            .local_position2 = math.cast(f32, s.position2),
            .constraint_to_body1 = constraintToBody(s.axis_x1, s.axis_y1),
            .constraint_to_body2 = constraintToBody(s.axis_x2, s.axis_y2),
            .limit_min = s.limit_min,
            .limit_max = s.limit_max,
            .limits_spring = s.limits_spring,
            .motor_settings = s.motor,
            .max_friction = s.max_friction,
        };
        c.swing_twist_part.swing_type = s.swing_type;
        if (s.space == .world_space) {
            c.local_position1 = b1.toLocal(s.position1);
            c.constraint_to_body1 = b1.rotation().conjugate().mul(c.constraint_to_body1);
            c.local_position2 = b2.toLocal(s.position2);
            c.constraint_to_body2 = b2.rotation().conjugate().mul(c.constraint_to_body2);
        }
        c.updateTranslationLimits();
        c.updateRotationLimits();
        c.updateFixedFreeAxis();
        c.cacheHasSpringLimits();
        // 马达一开始是关的，但可能有摩擦
        c.cacheTranslationMotorActive();
        c.cacheRotationMotorActive();
        return c;
    }

    pub fn isFixedAxis(c: *const SixDOFConstraint, axis: usize) bool {
        return c.fixed_axis & (@as(u8, 1) << @intCast(axis)) != 0;
    }

    pub fn isFreeAxis(c: *const SixDOFConstraint, axis: usize) bool {
        return c.free_axis & (@as(u8, 1) << @intCast(axis)) != 0;
    }

    fn isTranslationConstrained(c: *const SixDOFConstraint) bool {
        return c.free_axis & 0b111 != 0b111;
    }

    fn isTranslationFullyConstrained(c: *const SixDOFConstraint) bool {
        return c.fixed_axis & 0b111 == 0b111 and !c.has_spring_limits;
    }

    fn isRotationConstrained(c: *const SixDOFConstraint) bool {
        return c.free_axis & 0b111000 != 0b111000;
    }

    fn isRotationFullyConstrained(c: *const SixDOFConstraint) bool {
        return c.fixed_axis & 0b111000 == 0b111000;
    }

    fn hasFriction(c: *const SixDOFConstraint, axis: usize) bool {
        return !c.isFixedAxis(axis) and c.max_friction[axis] > 0;
    }

    /// 平移限位反了（min > max）时都设成 0
    fn updateTranslationLimits(c: *SixDOFConstraint) void {
        for (0..3) |i| {
            if (c.limit_min[i] > c.limit_max[i]) {
                c.limit_min[i] = 0;
                c.limit_max[i] = 0;
            }
        }
    }

    fn updateRotationLimits(c: *SixDOFConstraint) void {
        if (c.swing_twist_part.swing_type == .cone) {
            // 锥形的摆动上限要非负，且只支持对称的区间
            inline for (.{ 4, 5 }) |i| {
                c.limit_max[i] = @max(0, c.limit_max[i]);
                c.limit_min[i] = -c.limit_max[i];
            }
        }
        for (3..6) |i| {
            c.limit_min[i] = std.math.clamp(c.limit_min[i], -std.math.pi, std.math.pi);
            c.limit_max[i] = std.math.clamp(c.limit_max[i], -std.math.pi, std.math.pi);
            if (c.limit_min[i] > c.limit_max[i]) {
                c.limit_min[i] = 0;
                c.limit_max[i] = 0;
            }
        }
        c.swing_twist_part.setLimits(c.limit_min[3], c.limit_max[3], c.limit_min[4], c.limit_max[4], c.limit_min[5], c.limit_max[5]);
    }

    /// 缓存哪些轴固定、哪些放开；有变化时停掉所有部件（不用旧冲量热启动）
    fn updateFixedFreeAxis(c: *SixDOFConstraint) void {
        const old_free = c.free_axis;
        const old_fixed = c.fixed_axis;
        c.free_axis = 0;
        c.fixed_axis = 0;
        for (0..6) |a| {
            const limit: f32 = if (a >= 3) std.math.pi else max_float;
            const bit = @as(u8, 1) << @intCast(a);
            if (c.limit_min[a] >= c.limit_max[a])
                c.fixed_axis |= bit
            else if (c.limit_min[a] <= -limit and c.limit_max[a] >= limit)
                c.free_axis |= bit;
        }
        if (old_free != c.free_axis or old_fixed != c.fixed_axis) c.resetWarmStart();
    }

    fn cacheTranslationMotorActive(c: *SixDOFConstraint) void {
        c.translation_motor_active = false;
        for (0..3) |i| {
            if (c.motor_state[i] != .off or c.hasFriction(i)) c.translation_motor_active = true;
        }
    }

    fn cacheRotationMotorActive(c: *SixDOFConstraint) void {
        c.rotation_motor_active = false;
        for (3..6) |i| {
            if (c.motor_state[i] != .off or c.hasFriction(i)) c.rotation_motor_active = true;
        }
    }

    fn cacheRotationPositionMotorActive(c: *SixDOFConstraint) void {
        c.rotation_position_motor_active = 0;
        for (0..3) |i| {
            if (isPositionMotor(c.motor_state[3 + i])) c.rotation_position_motor_active |= @as(u8, 1) << @intCast(i);
        }
    }

    fn cacheHasSpringLimits(c: *SixDOFConstraint) void {
        c.has_spring_limits = false;
        for (c.limits_spring) |s| {
            if (s.frequency_or_stiffness > 0) c.has_spring_limits = true;
        }
    }

    pub fn setTranslationLimits(c: *SixDOFConstraint, min: Vec3, max: Vec3) void {
        inline for (0..3) |i| {
            c.limit_min[i] = min[i];
            c.limit_max[i] = max[i];
        }
        c.updateTranslationLimits();
        c.updateFixedFreeAxis();
    }

    pub fn setRotationLimits(c: *SixDOFConstraint, min: Vec3, max: Vec3) void {
        inline for (0..3) |i| {
            c.limit_min[3 + i] = min[i];
            c.limit_max[3 + i] = max[i];
        }
        c.updateRotationLimits();
        c.updateFixedFreeAxis();
    }

    pub fn setLimitsSpringSettings(c: *SixDOFConstraint, axis: Axis, s: spring.SpringSettings) void {
        c.limits_spring[@intFromEnum(axis)] = s;
        c.cacheHasSpringLimits();
    }

    pub fn setMaxFriction(c: *SixDOFConstraint, axis: Axis, friction: f32) void {
        const a = @intFromEnum(axis);
        c.max_friction[a] = friction;
        if (a < 3) c.cacheTranslationMotorActive() else c.cacheRotationMotorActive();
    }

    pub fn setMotorState(c: *SixDOFConstraint, axis: Axis, state: spring.MotorState) void {
        const a: usize = @intFromEnum(axis);
        std.debug.assert(state == .off or c.motor_settings[a].isValid());
        if (c.motor_state[a] == state) return;
        c.motor_state[a] = state;
        // 马达部件在不同状态下用途不同，下一帧不能热启动
        if (a < 3) {
            c.motor_translation_part[a].deactivate();
            c.cacheTranslationMotorActive();
        } else {
            c.motor_rotation_part[a - 3].deactivate();
            c.cacheRotationMotorActive();
            c.cacheRotationPositionMotorActive();
        }
    }

    /// 物体 1 约束空间里的目标朝向（超出转动限位时夹到限位里）
    pub fn setTargetOrientationCS(c: *SixDOFConstraint, orientation: Quat) void {
        const st = orientation.swingTwist();
        var swing = st.swing;
        var twist = st.twist;
        c.target_orientation = if (c.swing_twist_part.clampSwingTwist(&swing, &twist) != 0) swing.mul(twist) else orientation;
    }

    /// 物体空间里的目标朝向（R2 = R1·orientation）
    pub fn setTargetOrientationBS(c: *SixDOFConstraint, orientation: Quat) void {
        c.setTargetOrientationCS(c.constraint_to_body1.conjugate().mul(orientation).mul(c.constraint_to_body2));
    }

    /// 约束空间里现在的旋转：q = (q1·c1)⁻¹·(q2·c2)
    pub fn rotationInConstraintSpace(c: *const SixDOFConstraint, b1: ConstraintBody, b2: ConstraintBody) Quat {
        return b1.rotation().mul(c.constraint_to_body1).conjugate().mul(b2.rotation()).mul(c.constraint_to_body2);
    }

    /// r₁ + u = p₂ - x₁、r₂ = p₂ - x₂、u = p₂ - p₁（物体可能动过了，每次重算）
    fn positionProperties(c: *const SixDOFConstraint, b1: ConstraintBody, b2: ConstraintBody) struct { r1_plus_u: Vec3, r2: Vec3, u: Vec3 } {
        const p1 = b1.toWorld(c.local_position1);
        const p2 = b2.toWorld(c.local_position2);
        return .{
            .r1_plus_u = math.cast(f32, p2 - b1.position()),
            .r2 = math.cast(f32, p2 - b2.position()),
            .u = math.cast(f32, p2 - p1),
        };
    }

    /// 一个平移轴的限位误差（不越限是 0）；返回 null 表示这个轴没有限位
    fn translationLimitError(c: *const SixDOFConstraint, i: usize, d: f32) ?f32 {
        if (c.isFixedAxis(i)) return d - c.limit_min[i];
        if (c.isFreeAxis(i)) return null;
        if (d <= c.limit_min[i]) return d - c.limit_min[i];
        if (d >= c.limit_max[i]) return d - c.limit_max[i];
        return null;
    }

    pub fn setupVelocity(c: *SixDOFConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        const rotation1 = b1.rotation();
        const rotation2 = b2.rotation();
        const c1_to_world = rotation1.mul(c.constraint_to_body1);
        const axis_mat = Mat4.fromQuat(c1_to_world);
        inline for (0..3) |i| c.translation_axis[i] = axis_mat.column3(i);

        if (c.isTranslationFullyConstrained()) {
            c.point_part.calculateProperties(b1, Mat4.fromQuat(rotation1), c.local_position1, b2, Mat4.fromQuat(rotation2), c.local_position2);
        } else if (c.isTranslationConstrained() or c.translation_motor_active) {
            const pp = c.positionProperties(b1, b2);
            const target_velocity: [3]f32 = c.target_velocity;
            const target_position: [3]f32 = c.target_position;
            for (0..3) |i| {
                const axis = c.translation_axis[i];
                const d = math.dot(axis, pp.u);
                c.displacement[i] = d;
                // 限位：固定时一直起作用，限位时越限才起作用
                if (c.translationLimitError(i, d)) |err|
                    c.translation_part[i].calculatePropertiesWithSettingsForLimit(dt, b1, pp.r1_plus_u, b2, pp.r2, axis, 0, err, c.limits_spring[i])
                else
                    c.translation_part[i].deactivate();
                // 马达
                const part = &c.motor_translation_part[i];
                const s = c.motor_settings[i].spring;
                switch (c.motor_state[i]) {
                    .off => if (c.hasFriction(i)) part.calculateProperties(b1, pp.r1_plus_u, b2, pp.r2, axis, 0) else part.deactivate(),
                    .velocity => part.calculateProperties(b1, pp.r1_plus_u, b2, pp.r2, axis, -target_velocity[i]),
                    .position => if (s.hasStiffness())
                        part.calculatePropertiesWithSettingsForMotor(dt, b1, pp.r1_plus_u, b2, pp.r2, axis, 0, math.dot(axis, pp.u) - target_position[i], s)
                    else
                        part.deactivate(),
                    .position_and_velocity => if (s.hasStiffnessOrDamping())
                        part.calculatePropertiesWithSettingsForMotor(dt, b1, pp.r1_plus_u, b2, pp.r2, axis, -target_velocity[i], math.dot(axis, pp.u) - target_position[i], s)
                    else
                        part.deactivate(),
                }
            }
        }

        if (c.isRotationFullyConstrained()) {
            c.rotation_part.calculateProperties(b1, Mat4.fromQuat(rotation1), b2, Mat4.fromQuat(rotation2));
        } else if (c.isRotationConstrained() or c.rotation_motor_active) {
            const c2_to_world = rotation2.mul(c.constraint_to_body2);
            const q = c1_to_world.conjugate().mul(c2_to_world);
            if (c.isRotationConstrained())
                c.swing_twist_part.calculateProperties(b1, b2, q, c1_to_world)
            else
                c.swing_twist_part.deactivate();
            if (c.rotation_motor_active) c.setupRotationMotors(b1, b2, dt, q, c2_to_world);
        }
    }

    fn setupRotationMotors(c: *SixDOFConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, q: Quat, c2_to_world: Quat) void {
        const ws_axis = Mat4.fromQuat(c2_to_world);
        inline for (0..3) |i| c.rotation_axis[i] = ws_axis.column3(i);
        // 从 q 走最短路径到目标；R2·c2 = R1·c1·q，到达目标时 R1·c1·target = R1·c1·q·diff，所以 diff = q*·target（物体 2 的约束空间里）
        const target: Quat = if (math.dot(q.v, c.target_orientation.v) > 0) c.target_orientation else .{ .v = -c.target_orientation.v };
        const diff = q.conjugate().mul(target);
        // 只留开了位置马达的轴上的转动（q = swing·twist，去掉 twist 就是 swing）；都没开时结果不用
        const projected: Quat = switch (c.rotation_position_motor_active) {
            0b001 => diff.twist(.{ 1, 0, 0 }),
            0b010 => diff.twist(.{ 0, 1, 0 }),
            0b100 => diff.twist(.{ 0, 0, 1 }),
            0b011 => diff.mul(diff.twist(.{ 0, 0, 1 }).conjugate()),
            0b101 => diff.mul(diff.twist(.{ 0, 1, 0 }).conjugate()),
            0b110 => diff.mul(diff.twist(.{ 1, 0, 0 }).conjugate()),
            else => diff,
        };
        // 虚部是 axis·sin(θ/2)，小角度时误差角 ≈ 2·虚部（角度大时至少方向是对的）
        const rotation_error: [3]f32 = math.scale(projected.xyz(), -2);
        const target_w: [3]f32 = c.target_angular_velocity;
        for (0..3) |i| {
            const a = 3 + i;
            const axis = c.rotation_axis[i];
            const part = &c.motor_rotation_part[i];
            const s = c.motor_settings[a].spring;
            switch (c.motor_state[a]) {
                .off => if (c.hasFriction(a)) part.calculateProperties(b1, b2, axis, 0) else part.deactivate(),
                .velocity => part.calculateProperties(b1, b2, axis, -target_w[i]),
                .position => if (s.hasStiffness())
                    part.calculatePropertiesWithSettingsForMotor(dt, b1, b2, axis, 0, rotation_error[i], s)
                else
                    part.deactivate(),
                .position_and_velocity => if (s.hasStiffnessOrDamping())
                    part.calculatePropertiesWithSettingsForMotor(dt, b1, b2, axis, -target_w[i], rotation_error[i], s)
                else
                    part.deactivate(),
            }
        }
    }

    pub fn resetWarmStart(c: *SixDOFConstraint) void {
        for (&c.motor_translation_part) |*p| p.deactivate();
        for (&c.motor_rotation_part) |*p| p.deactivate();
        c.rotation_part.deactivate();
        c.swing_twist_part.deactivate();
        c.point_part.deactivate();
        for (&c.translation_part) |*p| p.deactivate();
    }

    pub fn warmStart(c: *SixDOFConstraint, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        if (c.translation_motor_active) {
            for (&c.motor_translation_part, c.translation_axis) |*p, axis| {
                if (p.isActive()) p.warmStart(b1, b2, axis, ratio);
            }
        }
        if (c.rotation_motor_active) {
            for (&c.motor_rotation_part) |*p| {
                if (p.isActive()) p.warmStart(b1, b2, ratio);
            }
        }
        if (c.isRotationFullyConstrained())
            c.rotation_part.warmStart(b1, b2, ratio)
        else if (c.isRotationConstrained())
            c.swing_twist_part.warmStart(b1, b2, ratio);
        if (c.isTranslationFullyConstrained()) {
            c.point_part.warmStart(b1, b2, ratio);
        } else if (c.isTranslationConstrained()) {
            for (&c.translation_part, c.translation_axis) |*p, axis| {
                if (p.isActive()) p.warmStart(b1, b2, axis, ratio);
            }
        }
    }

    pub fn solveVelocity(c: *SixDOFConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) bool {
        var impulse = false;
        if (c.translation_motor_active) {
            for (0..3) |i| {
                const p = &c.motor_translation_part[i];
                if (!p.isActive()) continue;
                // 关着时只有摩擦，开着时按马达的力限
                const range: [2]f32 = if (c.motor_state[i] == .off)
                    .{ -c.max_friction[i] * dt, c.max_friction[i] * dt }
                else
                    .{ dt * c.motor_settings[i].min_force_limit, dt * c.motor_settings[i].max_force_limit };
                if (p.solveVelocity(b1, b2, c.translation_axis[i], range[0], range[1])) impulse = true;
            }
        }
        if (c.rotation_motor_active) {
            for (0..3) |i| {
                const a = 3 + i;
                const p = &c.motor_rotation_part[i];
                if (!p.isActive()) continue;
                const range: [2]f32 = if (c.motor_state[a] == .off)
                    .{ -c.max_friction[a] * dt, c.max_friction[a] * dt }
                else
                    .{ dt * c.motor_settings[a].min_torque_limit, dt * c.motor_settings[a].max_torque_limit };
                if (p.solveVelocity(b1, b2, c.rotation_axis[i], range[0], range[1])) impulse = true;
            }
        }
        if (c.isRotationFullyConstrained()) {
            if (c.rotation_part.solveVelocity(b1, b2)) impulse = true;
        } else if (c.isRotationConstrained()) {
            if (c.swing_twist_part.solveVelocity(b1, b2)) impulse = true;
        }
        if (c.isTranslationFullyConstrained()) {
            if (c.point_part.solveVelocity(b1, b2)) impulse = true;
        } else if (c.isTranslationConstrained()) {
            for (0..3) |i| {
                const p = &c.translation_part[i];
                if (!p.isActive()) continue;
                // 不是固定的就一定是限位的（不然部件不会开）：按越的是哪一边限制冲量方向
                var min_lambda: f32 = -max_float;
                var max_lambda: f32 = max_float;
                if (!c.isFixedAxis(i)) {
                    std.debug.assert(!c.isFreeAxis(i));
                    if (c.displacement[i] <= c.limit_min[i])
                        min_lambda = 0
                    else if (c.displacement[i] >= c.limit_max[i])
                        max_lambda = 0;
                }
                if (p.solveVelocity(b1, b2, c.translation_axis[i], min_lambda, max_lambda)) impulse = true;
            }
        }
        return impulse;
    }

    pub fn solvePosition(c: *SixDOFConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, baumgarte: f32) bool {
        _ = dt;
        var impulse = false;
        if (c.isRotationFullyConstrained()) {
            // 初始旋转 r0：q2 = q1·c1·c2⁻¹（c1 带上转动限位的下限），所以 r0⁻¹ = c2·c1⁻¹
            const c1 = c.constraint_to_body1.mul(Quat.fromEulerAngles(.{ c.limit_min[3], c.limit_min[4], c.limit_min[5] }));
            const inv_initial_orientation = c.constraint_to_body2.mul(c1.conjugate());
            c.rotation_part.calculateProperties(b1, b1.rotationMatrix(), b2, b2.rotationMatrix());
            if (c.rotation_part.solvePosition(b1, b2, inv_initial_orientation, baumgarte)) impulse = true;
        } else if (c.isRotationConstrained()) {
            const q = c.rotationInConstraintSpace(b1, b2);
            if (c.swing_twist_part.solvePosition(b1, b2, q, c.constraint_to_body1, c.constraint_to_body2, baumgarte)) impulse = true;
        }

        if (c.isTranslationFullyConstrained()) {
            const local1 = c.local_position1 + c.constraint_to_body1.rotate(.{ c.limit_min[0], c.limit_min[1], c.limit_min[2] });
            c.point_part.calculateProperties(b1, b1.rotationMatrix(), local1, b2, b2.rotationMatrix(), c.local_position2);
            if (c.point_part.solvePosition(b1, b2, baumgarte)) impulse = true;
        } else if (c.isTranslationConstrained()) {
            for (0..3) |i| {
                // 软限位不在位置阶段解
                if (c.limits_spring[i].frequency_or_stiffness > 0) continue;
                // 前一个轴解完物体动了，每个轴重算
                const pp = c.positionProperties(b1, b2);
                const c1_to_world = b1.rotation().mul(c.constraint_to_body1);
                const axis = switch (i) {
                    0 => c1_to_world.rotateAxisX(),
                    1 => c1_to_world.rotateAxisY(),
                    else => c1_to_world.rotateAxisZ(),
                };
                const err = c.translationLimitError(i, math.dot(pp.u, axis)) orelse 0;
                if (err != 0) {
                    c.translation_part[i].calculateProperties(b1, pp.r1_plus_u, b2, pp.r2, axis, 0);
                    if (c.translation_part[i].solvePosition(b1, b2, axis, err, baumgarte)) impulse = true;
                }
            }
        }
        return impulse;
    }

    pub fn notifyShapeChanged(c: *SixDOFConstraint, which: u1, delta_com: Vec3) void {
        if (which == 0) c.local_position1 -= delta_com else c.local_position2 -= delta_com;
    }
};
