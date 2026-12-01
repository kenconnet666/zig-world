//! 约束三个平移自由度（两个点重合）的部件：C = p₂ - p₁，Jᵀ = [-E, -r₁×, E, r₂×]。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ConstraintPart/PointConstraintPart.h（MIT）；
//! 推导见 Daniel Chappuis "Constraints Derivation for Rigid Body Simulation in 3D" 2.2.1。
const std = @import("std");
const math = @import("math");
const ConstraintBody = @import("body.zig").ConstraintBody;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;

const zero_mat: Mat4 = .{ .cols = .{ @splat(0), @splat(0), @splat(0), @splat(0) } };

pub const PointPart = struct {
    r1: Vec3 = @splat(0),
    r2: Vec3 = @splat(0),
    inv_i1_r1x: Mat4 = zero_mat,
    inv_i2_r2x: Mat4 = zero_mat,
    effective_mass: Mat4 = zero_mat,
    total_lambda: Vec3 = @splat(0),

    fn applyVelocityStep(p: *const PointPart, b1: ConstraintBody, b2: ConstraintBody, lambda: Vec3) bool {
        if (@reduce(.And, lambda == @as(Vec3, @splat(0)))) return false;
        if (b1.isDynamic()) {
            b1.subLinearVelocity(math.scale(lambda, b1.invMass()));
            b1.subAngularVelocity(p.inv_i1_r1x.mul3x3Vec(lambda));
        }
        if (b2.isDynamic()) {
            b2.addLinearVelocity(math.scale(lambda, b2.invMass()));
            b2.addAngularVelocity(p.inv_i2_r2x.mul3x3Vec(lambda));
        }
        return true;
    }

    /// rotation1 / 2 是两个物体的旋转矩阵，r1 / r2 是质心到约束点（物体本地）
    pub fn calculateProperties(p: *PointPart, b1: ConstraintBody, rotation1: Mat4, r1: Vec3, b2: ConstraintBody, rotation2: Mat4, r2: Vec3) void {
        p.r1 = rotation1.mul3x3Vec(r1);
        p.r2 = rotation2.mul3x3Vec(r2);
        // K⁻¹ = (J·M⁻¹·Jᵀ)⁻¹，I⁻¹ = R·I_body⁻¹·Rᵀ
        var summed_inv_mass: f32 = 0;
        var inv_effective_mass = zero_mat;
        if (b1.isDynamic()) {
            const inv_i1 = b1.invInertia(rotation1);
            summed_inv_mass = b1.invMass();
            const r1x = Mat4.crossProduct(p.r1);
            p.inv_i1_r1x = inv_i1.mul3x3(r1x);
            inv_effective_mass = r1x.mul3x3(inv_i1).mul3x3RightTransposed(r1x);
        }
        if (b2.isDynamic()) {
            const inv_i2 = b2.invInertia(rotation2);
            summed_inv_mass += b2.invMass();
            const r2x = Mat4.crossProduct(p.r2);
            p.inv_i2_r2x = inv_i2.mul3x3(r2x);
            inv_effective_mass = inv_effective_mass.add(r2x.mul3x3(inv_i2).mul3x3RightTransposed(r2x));
        }
        inv_effective_mass = inv_effective_mass.add(Mat4.scale3x3(summed_inv_mass));
        if (inv_effective_mass.inversed3x3()) |m| p.effective_mass = m else p.deactivate();
    }

    pub fn deactivate(p: *PointPart) void {
        p.effective_mass = zero_mat;
        p.total_lambda = @splat(0);
    }

    pub fn isActive(p: PointPart) bool {
        return p.effective_mass.cols[3][3] != 0;
    }

    pub fn warmStart(p: *PointPart, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        p.total_lambda = math.scale(p.total_lambda, ratio);
        _ = p.applyVelocityStep(b1, b2, p.total_lambda);
    }

    pub fn solveVelocity(p: *PointPart, b1: ConstraintBody, b2: ConstraintBody) bool {
        // λ = -K⁻¹·(J·v + b)
        const jv = b1.linearVelocity() - math.cross(p.r1, b1.angularVelocity()) - b2.linearVelocity() + math.cross(p.r2, b2.angularVelocity());
        const lambda = p.effective_mass.mul3x3Vec(jv);
        p.total_lambda += lambda;
        return p.applyVelocityStep(b1, b2, lambda);
    }

    pub fn solvePosition(p: *const PointPart, b1: ConstraintBody, b2: ConstraintBody, baumgarte: f32) bool {
        const separation = math.cast(f32, b2.position() - b1.position()) + p.r2 - p.r1;
        if (@reduce(.And, separation == @as(Vec3, @splat(0)))) return false;
        // λ = -K⁻¹·β·C，直接积分成位置（不改速度）
        // 先缩放矩阵再乘（和上游一样的舍入）
        const lambda = p.effective_mass.scaled(-baumgarte).mul3x3Vec(separation);
        if (b1.isDynamic()) {
            b1.subPosition(math.scale(lambda, b1.invMass()));
            b1.subRotation(p.inv_i1_r1x.mul3x3Vec(lambda));
        }
        if (b2.isDynamic()) {
            b2.addPosition(math.scale(lambda, b2.invMass()));
            b2.addRotation(p.inv_i2_r2x.mul3x3Vec(lambda));
        }
        return true;
    }
};
