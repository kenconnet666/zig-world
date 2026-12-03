//! 沿一个轴的约束部件：C = (p₂ - p₁)·n，J = [-nᵀ, -((r₁ + u) × n)ᵀ, nᵀ, (r₂ × n)ᵀ]。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ConstraintPart/AxisConstraintPart.h（MIT）；
//! 推导见 Daniel Chappuis "Constraints Derivation for Rigid Body Simulation in 3D" 2.1.1（不用式 27 的近似，按式 55 加上 u）。
//! n 是约束轴（单位长，从物体 1 指向 2），r₁ = p₁ - x₁，r₂ = p₂ - x₂，u = p₂ - p₁。
//! 物体的运动方式在运行时判断（关节约束不多，接触约束是编译期特化的另一份，见 contact_part.zig）。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("body.zig").ConstraintBody;
const spring = @import("spring.zig");
const Vec3 = math.Vec3;

pub const AxisPart = struct {
    r1_plus_u_x_axis: Vec3 = @splat(0),
    r2_x_axis: Vec3 = @splat(0),
    inv_i1_r1_plus_u_x_axis: Vec3 = @splat(0),
    inv_i2_r2_x_axis: Vec3 = @splat(0),
    effective_mass: f32 = 0,
    spring_part: spring.SpringPart = .{},
    total_lambda: f32 = 0,

    fn applyVelocityStep(p: *const AxisPart, b1: ConstraintBody, b2: ConstraintBody, axis: Vec3, lambda: f32) bool {
        if (lambda == 0) return false;
        // P = Jᵀ·λ，v' = v + M⁻¹·P
        const impulse = math.scale(axis, lambda);
        if (b1.isDynamic()) {
            b1.subLinearVelocity(math.scale(impulse, b1.invMass()));
            b1.subAngularVelocity(math.scale(p.inv_i1_r1_plus_u_x_axis, lambda));
        }
        if (b2.isDynamic()) {
            b2.addLinearVelocity(math.scale(impulse, b2.invMass()));
            b2.addAngularVelocity(math.scale(p.inv_i2_r2_x_axis, lambda));
        }
        return true;
    }

    /// K = J·M⁻¹·Jᵀ
    fn inverseEffectiveMass(p: *AxisPart, b1: ConstraintBody, r1_plus_u: Vec3, b2: ConstraintBody, r2: Vec3, axis: Vec3) f32 {
        std.debug.assert(math.isNormalized(axis, 1.0e-5));
        var inv_effective_mass: f32 = 0;
        if (!b1.isStatic()) {
            p.r1_plus_u_x_axis = math.cross(r1_plus_u, axis);
            if (b1.isDynamic()) {
                p.inv_i1_r1_plus_u_x_axis = b1.invInertiaTimes(p.r1_plus_u_x_axis);
                inv_effective_mass = b1.invMass() + math.dot(p.inv_i1_r1_plus_u_x_axis, p.r1_plus_u_x_axis);
            }
        }
        if (!b2.isStatic()) {
            p.r2_x_axis = math.cross(r2, axis);
            if (b2.isDynamic()) {
                p.inv_i2_r2_x_axis = b2.invInertiaTimes(p.r2_x_axis);
                inv_effective_mass += b2.invMass() + math.dot(p.inv_i2_r2_x_axis, p.r2_x_axis);
            }
        }
        return inv_effective_mass;
    }

    /// 不带弹簧（bias 是 λ = J·v + b 里的 b）
    pub fn calculateProperties(p: *AxisPart, b1: ConstraintBody, r1_plus_u: Vec3, b2: ConstraintBody, r2: Vec3, axis: Vec3, bias: f32) void {
        const k = p.inverseEffectiveMass(b1, r1_plus_u, b2, r2, axis);
        if (k < std.math.floatMin(f32)) return p.deactivate();
        p.effective_mass = 1 / k;
        p.spring_part.setBias(bias);
    }

    /// 频率 ≤ 0 时不带弹簧（c 是约束方程的值）
    pub fn calculatePropertiesWithFrequencyAndDamping(p: *AxisPart, dt: f32, b1: ConstraintBody, r1_plus_u: Vec3, b2: ConstraintBody, r2: Vec3, axis: Vec3, bias: f32, c: f32, frequency: f32, damping: f32) void {
        const k = p.inverseEffectiveMass(b1, r1_plus_u, b2, r2, axis);
        if (k < std.math.floatMin(f32)) return p.deactivate();
        if (frequency > 0) {
            p.effective_mass = p.spring_part.frequencyAndDamping(dt, k, bias, c, frequency, damping);
        } else {
            p.effective_mass = 1 / k;
            p.spring_part.setBias(bias);
        }
    }

    /// 刚度和阻尼都是 0 时不带弹簧
    pub fn calculatePropertiesWithStiffnessAndDamping(p: *AxisPart, dt: f32, b1: ConstraintBody, r1_plus_u: Vec3, b2: ConstraintBody, r2: Vec3, axis: Vec3, bias: f32, c: f32, stiffness: f32, damping: f32) void {
        const k = p.inverseEffectiveMass(b1, r1_plus_u, b2, r2, axis);
        if (k < std.math.floatMin(f32)) return p.deactivate();
        if (stiffness > 0 or damping > 0) {
            p.effective_mass = p.spring_part.stiffnessAndDamping(dt, k, bias, c, stiffness, damping);
        } else {
            p.effective_mass = 1 / k;
            p.spring_part.setBias(bias);
        }
    }

    /// 限位用：弹簧没有刚度时是硬限位
    pub fn calculatePropertiesWithSettingsForLimit(p: *AxisPart, dt: f32, b1: ConstraintBody, r1_plus_u: Vec3, b2: ConstraintBody, r2: Vec3, axis: Vec3, bias: f32, c: f32, s: spring.SpringSettings) void {
        const k = p.inverseEffectiveMass(b1, r1_plus_u, b2, r2, axis);
        if (k < std.math.floatMin(f32)) return p.deactivate();
        if (!s.hasStiffness()) {
            p.effective_mass = 1 / k;
            p.spring_part.setBias(bias);
        } else p.effective_mass = p.spring_part.withSettings(dt, k, bias, c, s);
    }

    /// 马达用：弹簧要有刚度或阻尼
    pub fn calculatePropertiesWithSettingsForMotor(p: *AxisPart, dt: f32, b1: ConstraintBody, r1_plus_u: Vec3, b2: ConstraintBody, r2: Vec3, axis: Vec3, bias: f32, c: f32, s: spring.SpringSettings) void {
        std.debug.assert(s.hasStiffnessOrDamping());
        const k = p.inverseEffectiveMass(b1, r1_plus_u, b2, r2, axis);
        if (k < std.math.floatMin(f32)) return p.deactivate();
        p.effective_mass = p.spring_part.withSettings(dt, k, bias, c, s);
    }

    pub fn deactivate(p: *AxisPart) void {
        p.effective_mass = 0;
        p.total_lambda = 0;
    }

    pub fn isActive(p: AxisPart) bool {
        return p.effective_mass != 0;
    }

    /// 用上一步的冲量（乘帧长比例）热启动
    pub fn warmStart(p: *AxisPart, b1: ConstraintBody, b2: ConstraintBody, axis: Vec3, ratio: f32) void {
        p.total_lambda *= ratio;
        _ = p.applyVelocityStep(b1, b2, axis, p.total_lambda);
    }

    /// 一次速度迭代，累计冲量夹在 [min_lambda, max_lambda]
    pub fn solveVelocity(p: *AxisPart, b1: ConstraintBody, b2: ConstraintBody, axis: Vec3, min_lambda: f32, max_lambda: f32) bool {
        var acc: Vec3 = undefined;
        if (!b1.isStatic()) {
            if (!b2.isStatic()) {
                acc = axis * (b1.linearVelocity() - b2.linearVelocity());
                acc -= p.r2_x_axis * b2.angularVelocity();
            } else acc = axis * b1.linearVelocity();
            acc += p.r1_plus_u_x_axis * b1.angularVelocity();
        } else {
            std.debug.assert(!b2.isStatic());
            acc = axis * -b2.linearVelocity();
            acc -= p.r2_x_axis * b2.angularVelocity();
        }
        const jv = acc[0] + acc[1] + acc[2];
        // λ = -K⁻¹·(J·v + b)
        const lambda = p.effective_mass * (jv - p.spring_part.totalBias(p.total_lambda));
        const new_lambda = std.math.clamp(p.total_lambda + lambda, min_lambda, max_lambda);
        const delta = new_lambda - p.total_lambda;
        p.total_lambda = new_lambda;
        return p.applyVelocityStep(b1, b2, axis, delta);
    }

    /// 一次位置迭代（只在硬约束时；软的由速度偏置修正）：λ = -K⁻¹·β·C，直接积分成位置，不改速度
    pub fn solvePosition(p: *const AxisPart, b1: ConstraintBody, b2: ConstraintBody, axis: Vec3, c: f32, baumgarte: f32) bool {
        if (c == 0 or p.spring_part.isActive()) return false;
        const lambda = -p.effective_mass * baumgarte * c;
        const impulse = math.scale(axis, lambda);
        if (b1.isDynamic()) {
            b1.subPosition(math.scale(impulse, b1.invMass()));
            b1.subRotation(math.scale(p.inv_i1_r1_plus_u_x_axis, lambda));
        }
        if (b2.isDynamic()) {
            b2.addPosition(math.scale(impulse, b2.invMass()));
            b2.addRotation(math.scale(p.inv_i2_r2_x_axis, lambda));
        }
        return true;
    }
};
