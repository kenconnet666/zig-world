//! 绕一个轴的转动约束部件：C = θ(t) - θmin，J = [0, -aᵀ, 0, aᵀ]（铰链的限位和马达用）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ConstraintPart/AngleConstraintPart.h（MIT）；
//! 推导见 Daniel Chappuis "Constraints Derivation for Rigid Body Simulation in 3D" 2.4.5。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("body.zig").ConstraintBody;
const spring = @import("spring.zig");
const Vec3 = math.Vec3;

pub const AnglePart = struct {
    inv_i1_axis: Vec3 = @splat(0),
    inv_i2_axis: Vec3 = @splat(0),
    effective_mass: f32 = 0,
    spring_part: spring.SpringPart = .{},
    total_lambda: f32 = 0,

    fn applyVelocityStep(p: *const AnglePart, b1: ConstraintBody, b2: ConstraintBody, lambda: f32) bool {
        if (lambda == 0) return false;
        if (b1.isDynamic()) b1.subAngularVelocity(math.scale(p.inv_i1_axis, lambda));
        if (b2.isDynamic()) b2.addAngularVelocity(math.scale(p.inv_i2_axis, lambda));
        return true;
    }

    fn inverseEffectiveMass(p: *AnglePart, b1: ConstraintBody, b2: ConstraintBody, axis: Vec3) f32 {
        std.debug.assert(math.isNormalized(axis, 1.0e-4));
        p.inv_i1_axis = if (b1.isDynamic()) b1.invInertiaTimes(axis) else @splat(0);
        p.inv_i2_axis = if (b2.isDynamic()) b2.invInertiaTimes(axis) else @splat(0);
        return math.dot(axis, p.inv_i1_axis + p.inv_i2_axis);
    }

    /// 不带弹簧（bias 是 λ = J·v + b 里的 b）
    pub fn calculateProperties(p: *AnglePart, b1: ConstraintBody, b2: ConstraintBody, axis: Vec3, bias: f32) void {
        const k = p.inverseEffectiveMass(b1, b2, axis);
        if (k < std.math.floatMin(f32)) return p.deactivate();
        p.effective_mass = 1 / k;
        p.spring_part.setBias(bias);
    }

    /// 限位用：弹簧没有刚度时是硬限位
    pub fn calculatePropertiesWithSettingsForLimit(p: *AnglePart, dt: f32, b1: ConstraintBody, b2: ConstraintBody, axis: Vec3, bias: f32, c: f32, s: spring.SpringSettings) void {
        const k = p.inverseEffectiveMass(b1, b2, axis);
        if (k < std.math.floatMin(f32)) return p.deactivate();
        if (!s.hasStiffness()) {
            p.effective_mass = 1 / k;
            p.spring_part.setBias(bias);
        } else p.effective_mass = p.spring_part.withSettings(dt, k, bias, c, s);
    }

    /// 马达用：弹簧要有刚度或阻尼
    pub fn calculatePropertiesWithSettingsForMotor(p: *AnglePart, dt: f32, b1: ConstraintBody, b2: ConstraintBody, axis: Vec3, bias: f32, c: f32, s: spring.SpringSettings) void {
        std.debug.assert(s.hasStiffnessOrDamping());
        const k = p.inverseEffectiveMass(b1, b2, axis);
        if (k < std.math.floatMin(f32)) return p.deactivate();
        p.effective_mass = p.spring_part.withSettings(dt, k, bias, c, s);
    }

    pub fn deactivate(p: *AnglePart) void {
        p.effective_mass = 0;
        p.total_lambda = 0;
    }

    pub fn isActive(p: AnglePart) bool {
        return p.effective_mass != 0;
    }

    pub fn warmStart(p: *AnglePart, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        p.total_lambda *= ratio;
        _ = p.applyVelocityStep(b1, b2, p.total_lambda);
    }

    /// 一次速度迭代，累计冲量夹在 [min_lambda, max_lambda]（角冲量 N·m·s）
    pub fn solveVelocity(p: *AnglePart, b1: ConstraintBody, b2: ConstraintBody, axis: Vec3, min_lambda: f32, max_lambda: f32) bool {
        const lambda = p.effective_mass * (math.dot(axis, b1.angularVelocity() - b2.angularVelocity()) - p.spring_part.totalBias(p.total_lambda));
        const new_lambda = std.math.clamp(p.total_lambda + lambda, min_lambda, max_lambda);
        const delta = new_lambda - p.total_lambda;
        p.total_lambda = new_lambda;
        return p.applyVelocityStep(b1, b2, delta);
    }

    /// 一次位置迭代（只在硬约束时）
    pub fn solvePosition(p: *const AnglePart, b1: ConstraintBody, b2: ConstraintBody, c: f32, baumgarte: f32) bool {
        if (c == 0 or p.spring_part.isActive()) return false;
        const lambda = -p.effective_mass * baumgarte * c;
        if (b1.isDynamic()) b1.subRotation(math.scale(p.inv_i1_axis, lambda));
        if (b2.isDynamic()) b2.addRotation(math.scale(p.inv_i2_axis, lambda));
        return true;
    }
};
