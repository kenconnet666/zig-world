//! 滑动约束（棱柱副）：只能沿一个轴平移、不能转；可以有位移限位（可软）、摩擦和马达。
//! 转动约束从物体 1 解：两个物体质量 / 惯量差得多时（运动学物体是无穷大），物体 1 应该是重的那个。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/SliderConstraint.h / .cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("../parts/body.zig").ConstraintBody;
const DualAxisPart = @import("../parts/dual_axis.zig").DualAxisPart;
const RotationEulerPart = @import("../parts/rotation_euler.zig").RotationEulerPart;
const AxisPart = @import("../parts/axis.zig").AxisPart;
const spring = @import("../parts/spring.zig");
const Space = @import("../constraint.zig").Space;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const Mat4 = math.Mat4;
const max_float = std.math.floatMax(f32);

pub const Settings = struct {
    space: Space = .world_space,
    /// 世界空间时：按两个物体现在的相对位置定位移 0，不用给 point1 / point2
    auto_detect_point: bool = false,
    /// 物体 1 的参考系：滑动轴（能沿它移动）和与它垂直的法线轴
    point1: Vec3d = .{ 0, 0, 0 },
    slider_axis1: Vec3 = .{ 1, 0, 0 },
    normal_axis1: Vec3 = .{ 0, 1, 0 },
    point2: Vec3d = .{ 0, 0, 0 },
    slider_axis2: Vec3 = .{ 1, 0, 0 },
    normal_axis2: Vec3 = .{ 0, 1, 0 },
    /// point1 和 point2 重合时位移是 0；位移限在 [limits_min, limits_max]（min ≤ 0 ≤ max）
    limits_min: f32 = -max_float,
    limits_max: f32 = max_float,
    limits_spring: spring.SpringSettings = .{},
    /// 没有马达时的摩擦力上限（N）
    max_friction_force: f32 = 0,
    motor: spring.MotorSettings = .{},

    /// 世界空间里设滑动轴（物体已经按要的朝向摆好）
    pub fn setSliderAxis(s: *Settings, axis: Vec3) void {
        std.debug.assert(s.space == .world_space);
        s.slider_axis1 = axis;
        s.slider_axis2 = axis;
        s.normal_axis1 = math.normalizedPerpendicular(axis);
        s.normal_axis2 = s.normal_axis1;
    }
};

pub const SliderConstraint = struct {
    local_position1: Vec3,
    local_position2: Vec3,
    local_slider_axis1: Vec3,
    /// 两个和滑动轴垂直的法线（物体 1 空间）
    local_normal1: Vec3,
    local_normal2: Vec3,
    inv_initial_orientation: Quat,
    has_limits: bool = false,
    limits_min: f32 = -max_float,
    limits_max: f32 = max_float,
    limits_spring: spring.SpringSettings,
    max_friction_force: f32,
    motor_settings: spring.MotorSettings,
    motor_state: spring.MotorState = .off,
    target_velocity: f32 = 0,
    target_position: f32 = 0,
    // 运行时
    r1: Vec3 = @splat(0),
    r2: Vec3 = @splat(0),
    /// x₂ + r₂ - x₁ - r₁
    u: Vec3 = @splat(0),
    world_slider_axis: Vec3 = @splat(0),
    n1: Vec3 = @splat(0),
    n2: Vec3 = @splat(0),
    /// 沿滑动轴的位移
    d: f32 = 0,
    position_part: DualAxisPart = .{},
    rotation_part: RotationEulerPart = .{},
    limits_part: AxisPart = .{},
    motor_part: AxisPart = .{},

    pub fn init(s: Settings, b1: ConstraintBody, b2: ConstraintBody) SliderConstraint {
        std.debug.assert(s.limits_min != s.limits_max or s.limits_spring.frequency_or_stiffness > 0); // 那样不如用固定约束
        var c: SliderConstraint = .{
            .local_position1 = math.cast(f32, s.point1),
            .local_position2 = math.cast(f32, s.point2),
            .local_slider_axis1 = s.slider_axis1,
            .local_normal1 = s.normal_axis1,
            .local_normal2 = undefined,
            .inv_initial_orientation = RotationEulerPart.invInitialOrientationXY(s.slider_axis1, s.normal_axis1, s.slider_axis2, s.normal_axis2),
            .limits_spring = s.limits_spring,
            .max_friction_force = s.max_friction_force,
            .motor_settings = s.motor,
        };
        if (s.space == .world_space) {
            var p1 = s.point1;
            var p2 = s.point2;
            if (s.auto_detect_point) {
                // 有一个永远动不了就用另一个的质心；否则按逆质量加权，偏向轻的
                const anchor: Vec3d = if (!b1.canBeKinematicOrDynamic())
                    b2.position()
                else if (!b2.canBeKinematicOrDynamic())
                    b1.position()
                else blk: {
                    const m1: f64 = b1.invMass();
                    const m2: f64 = b2.invMass();
                    const total = m1 + m2;
                    break :blk if (total != 0) (math.scale(b1.position(), m1) + math.scale(b2.position(), m2)) / @as(Vec3d, @splat(total)) else b1.position();
                };
                p1 = anchor;
                p2 = anchor;
            }
            c.local_position1 = b1.toLocal(p1);
            c.local_position2 = b2.toLocal(p2);
            c.local_slider_axis1 = math.normalize(b1.toLocalDir(s.slider_axis1));
            c.local_normal1 = math.normalize(b1.toLocalDir(s.normal_axis1));
            // r0⁻¹ = q20⁻¹·(c2·c1⁻¹)·q10
            c.inv_initial_orientation = b2.rotation().conjugate().mul(c.inv_initial_orientation).mul(b1.rotation());
        }
        c.local_normal2 = math.cross(c.local_slider_axis1, c.local_normal1);
        c.setLimits(s.limits_min, s.limits_max);
        return c;
    }

    pub fn setLimits(c: *SliderConstraint, min: f32, max: f32) void {
        std.debug.assert(min <= 0 and max >= 0);
        c.limits_min = min;
        c.limits_max = max;
        c.has_limits = min != -max_float or max != max_float;
    }

    pub fn setMotorState(c: *SliderConstraint, state: spring.MotorState) void {
        std.debug.assert(state == .off or c.motor_settings.isValid());
        c.motor_state = state;
    }

    /// 目标位移（有限位时夹在限位里）
    pub fn setTargetPosition(c: *SliderConstraint, position: f32) void {
        c.target_position = if (c.has_limits) std.math.clamp(position, c.limits_min, c.limits_max) else position;
    }

    /// 现在的位移
    pub fn currentPosition(c: *const SliderConstraint, b1: ConstraintBody, b2: ConstraintBody) f32 {
        const r1 = b1.rotation().rotate(c.local_position1);
        const r2 = b2.rotation().rotate(c.local_position2);
        const u = math.cast(f32, b2.position() - b1.position()) + r2 - r1;
        return math.dot(u, b1.rotation().rotate(c.local_slider_axis1));
    }

    fn calculateR1R2U(c: *SliderConstraint, b1: ConstraintBody, b2: ConstraintBody, rotation1: Mat4, rotation2: Mat4) void {
        c.r1 = rotation1.mul3x3Vec(c.local_position1);
        c.r2 = rotation2.mul3x3Vec(c.local_position2);
        c.u = math.cast(f32, b2.position() - b1.position()) + c.r2 - c.r1;
    }

    fn calculatePositionProperties(c: *SliderConstraint, b1: ConstraintBody, b2: ConstraintBody, rotation1: Mat4, rotation2: Mat4) void {
        c.n1 = rotation1.mul3x3Vec(c.local_normal1);
        c.n2 = rotation1.mul3x3Vec(c.local_normal2);
        c.position_part.calculateProperties(b1, rotation1, c.r1 + c.u, b2, rotation2, c.r2, c.n1, c.n2);
    }

    fn calculateSlidingAxisAndPosition(c: *SliderConstraint, rotation1: Mat4) void {
        if (!(c.has_limits or c.motor_state != .off or c.max_friction_force > 0)) return;
        c.world_slider_axis = rotation1.mul3x3Vec(c.local_slider_axis1);
        c.d = math.dot(c.u, c.world_slider_axis);
    }

    fn calculateLimitsProperties(c: *SliderConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        const below_min = c.d <= c.limits_min;
        if (c.has_limits and (below_min or c.d >= c.limits_max)) {
            c.limits_part.calculatePropertiesWithSettingsForLimit(dt, b1, c.r1 + c.u, b2, c.r2, c.world_slider_axis, 0, c.d - (if (below_min) c.limits_min else c.limits_max), c.limits_spring);
        } else c.limits_part.deactivate();
    }

    fn calculateMotorProperties(c: *SliderConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        const ms = c.motor_settings.spring;
        const r1u = c.r1 + c.u;
        switch (c.motor_state) {
            .off => if (c.max_friction_force > 0) c.motor_part.calculateProperties(b1, r1u, b2, c.r2, c.world_slider_axis, 0) else c.motor_part.deactivate(),
            .velocity => c.motor_part.calculateProperties(b1, r1u, b2, c.r2, c.world_slider_axis, -c.target_velocity),
            .position => if (ms.hasStiffness())
                c.motor_part.calculatePropertiesWithSettingsForMotor(dt, b1, r1u, b2, c.r2, c.world_slider_axis, 0, c.d - c.target_position, ms)
            else
                c.motor_part.deactivate(),
            .position_and_velocity => if (ms.hasStiffnessOrDamping())
                c.motor_part.calculatePropertiesWithSettingsForMotor(dt, b1, r1u, b2, c.r2, c.world_slider_axis, -c.target_velocity, c.d - c.target_position, ms)
            else
                c.motor_part.deactivate(),
        }
    }

    pub fn setupVelocity(c: *SliderConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        const r1 = b1.rotationMatrix();
        const r2 = b2.rotationMatrix();
        c.calculateR1R2U(b1, b2, r1, r2);
        c.calculatePositionProperties(b1, b2, r1, r2);
        c.rotation_part.calculateProperties(b1, r1, b2, r2);
        c.calculateSlidingAxisAndPosition(r1);
        c.calculateLimitsProperties(b1, b2, dt);
        c.calculateMotorProperties(b1, b2, dt);
    }

    pub fn resetWarmStart(c: *SliderConstraint) void {
        c.motor_part.deactivate();
        c.position_part.deactivate();
        c.rotation_part.deactivate();
        c.limits_part.deactivate();
    }

    pub fn warmStart(c: *SliderConstraint, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        c.motor_part.warmStart(b1, b2, c.world_slider_axis, ratio);
        c.position_part.warmStart(b1, b2, c.n1, c.n2, ratio);
        c.rotation_part.warmStart(b1, b2, ratio);
        c.limits_part.warmStart(b1, b2, c.world_slider_axis, ratio);
    }

    pub fn solveVelocity(c: *SliderConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) bool {
        var motor = false;
        if (c.motor_part.isActive()) {
            motor = switch (c.motor_state) {
                .off => blk: {
                    const max_lambda = c.max_friction_force * dt;
                    break :blk c.motor_part.solveVelocity(b1, b2, c.world_slider_axis, -max_lambda, max_lambda);
                },
                else => c.motor_part.solveVelocity(b1, b2, c.world_slider_axis, dt * c.motor_settings.min_force_limit, dt * c.motor_settings.max_force_limit),
            };
        }
        const pos = c.position_part.solveVelocity(b1, b2, c.n1, c.n2);
        const rot = c.rotation_part.solveVelocity(b1, b2);
        var limit = false;
        if (c.limits_part.isActive()) {
            const range: [2]f32 = if (c.limits_min == c.limits_max) .{ -max_float, max_float } else if (c.d <= c.limits_min) .{ 0, max_float } else .{ -max_float, 0 };
            limit = c.limits_part.solveVelocity(b1, b2, c.world_slider_axis, range[0], range[1]);
        }
        return motor or pos or rot or limit;
    }

    pub fn solvePosition(c: *SliderConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, baumgarte: f32) bool {
        // 马达只作用在速度上
        var r1 = b1.rotationMatrix();
        var r2 = b2.rotationMatrix();
        c.calculateR1R2U(b1, b2, r1, r2);
        c.calculatePositionProperties(b1, b2, r1, r2);
        const pos = c.position_part.solvePosition(b1, b2, c.u, c.n1, c.n2, baumgarte);
        c.rotation_part.calculateProperties(b1, b1.rotationMatrix(), b2, b2.rotationMatrix());
        const rot = c.rotation_part.solvePosition(b1, b2, c.inv_initial_orientation, baumgarte);
        var limit = false;
        if (c.has_limits and c.limits_spring.frequency_or_stiffness <= 0) {
            r1 = b1.rotationMatrix();
            r2 = b2.rotationMatrix();
            c.calculateR1R2U(b1, b2, r1, r2);
            c.calculateSlidingAxisAndPosition(r1);
            c.calculateLimitsProperties(b1, b2, dt);
            if (c.limits_part.isActive()) {
                const err = if (c.d <= c.limits_min) c.d - c.limits_min else c.d - c.limits_max;
                limit = c.limits_part.solvePosition(b1, b2, c.world_slider_axis, err, baumgarte);
            }
        }
        return pos or rot or limit;
    }

    pub fn notifyShapeChanged(c: *SliderConstraint, which: u1, delta_com: Vec3) void {
        if (which == 0) c.local_position1 -= delta_com else c.local_position2 -= delta_com;
    }
};
