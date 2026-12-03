//! 约束沿两个轴平移的部件：C = [(p₂ - p₁)·n₁, (p₂ - p₁)·n₂]，Jᵀ 的两列是 [-n, -(r₁ + u)×n, n, r₂×n]。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ConstraintPart/DualAxisConstraintPart.h（MIT）；
//! 推导见 Daniel Chappuis "Constraints Derivation for Rigid Body Simulation in 3D" 2.3.1。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("body.zig").ConstraintBody;
const mat22 = @import("mat22.zig");
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Mat22 = mat22.Mat22;
const Vec2 = mat22.Vec2;

pub const DualAxisPart = struct {
    r1_plus_u_x_n1: Vec3 = @splat(0),
    r1_plus_u_x_n2: Vec3 = @splat(0),
    r2_x_n1: Vec3 = @splat(0),
    r2_x_n2: Vec3 = @splat(0),
    inv_i1_r1_plus_u_x_n1: Vec3 = @splat(0),
    inv_i1_r1_plus_u_x_n2: Vec3 = @splat(0),
    inv_i2_r2_x_n1: Vec3 = @splat(0),
    inv_i2_r2_x_n2: Vec3 = @splat(0),
    effective_mass: Mat22 = .zero,
    total_lambda: Vec2 = .{ 0, 0 },

    fn applyVelocityStep(p: *const DualAxisPart, b1: ConstraintBody, b2: ConstraintBody, n1: Vec3, n2: Vec3, lambda: Vec2) bool {
        if (mat22.isZero2(lambda)) return false;
        const impulse = math.scale(n1, lambda[0]) + math.scale(n2, lambda[1]);
        if (b1.isDynamic()) {
            b1.subLinearVelocity(math.scale(impulse, b1.invMass()));
            b1.subAngularVelocity(math.scale(p.inv_i1_r1_plus_u_x_n1, lambda[0]) + math.scale(p.inv_i1_r1_plus_u_x_n2, lambda[1]));
        }
        if (b2.isDynamic()) {
            b2.addLinearVelocity(math.scale(impulse, b2.invMass()));
            b2.addAngularVelocity(math.scale(p.inv_i2_r2_x_n1, lambda[0]) + math.scale(p.inv_i2_r2_x_n2, lambda[1]));
        }
        return true;
    }

    /// 都是世界空间：r1_plus_u = r₁ + u，n1 / n2 是两个约束轴（单位长）
    pub fn calculateProperties(p: *DualAxisPart, b1: ConstraintBody, rotation1: Mat4, r1_plus_u: Vec3, b2: ConstraintBody, rotation2: Mat4, r2: Vec3, n1: Vec3, n2: Vec3) void {
        std.debug.assert(math.isNormalized(n1, 1.0e-5) and math.isNormalized(n2, 1.0e-5));
        p.r1_plus_u_x_n1 = math.cross(r1_plus_u, n1);
        p.r1_plus_u_x_n2 = math.cross(r1_plus_u, n2);
        p.r2_x_n1 = math.cross(r2, n1);
        p.r2_x_n2 = math.cross(r2, n2);
        // K⁻¹ = (J·M⁻¹·Jᵀ)⁻¹（式 59）
        var k: Mat22 = .{};
        if (b1.isDynamic()) {
            const inv_i1 = b1.invInertia(rotation1);
            p.inv_i1_r1_plus_u_x_n1 = inv_i1.mul3x3Vec(p.r1_plus_u_x_n1);
            p.inv_i1_r1_plus_u_x_n2 = inv_i1.mul3x3Vec(p.r1_plus_u_x_n2);
            const inv_m1 = b1.invMass();
            k.cols[0][0] = inv_m1 + math.dot(p.r1_plus_u_x_n1, p.inv_i1_r1_plus_u_x_n1);
            k.cols[1][0] = math.dot(p.r1_plus_u_x_n1, p.inv_i1_r1_plus_u_x_n2);
            k.cols[0][1] = math.dot(p.r1_plus_u_x_n2, p.inv_i1_r1_plus_u_x_n1);
            k.cols[1][1] = inv_m1 + math.dot(p.r1_plus_u_x_n2, p.inv_i1_r1_plus_u_x_n2);
        }
        if (b2.isDynamic()) {
            const inv_i2 = b2.invInertia(rotation2);
            p.inv_i2_r2_x_n1 = inv_i2.mul3x3Vec(p.r2_x_n1);
            p.inv_i2_r2_x_n2 = inv_i2.mul3x3Vec(p.r2_x_n2);
            const inv_m2 = b2.invMass();
            k.cols[0][0] += inv_m2 + math.dot(p.r2_x_n1, p.inv_i2_r2_x_n1);
            k.cols[1][0] += math.dot(p.r2_x_n1, p.inv_i2_r2_x_n2);
            k.cols[0][1] += math.dot(p.r2_x_n2, p.inv_i2_r2_x_n1);
            k.cols[1][1] += inv_m2 + math.dot(p.r2_x_n2, p.inv_i2_r2_x_n2);
        }
        if (k.inversed()) |m| p.effective_mass = m else p.deactivate();
    }

    pub fn deactivate(p: *DualAxisPart) void {
        p.effective_mass = .zero;
        p.total_lambda = .{ 0, 0 };
    }

    pub fn isActive(p: DualAxisPart) bool {
        return !p.effective_mass.isZero();
    }

    pub fn warmStart(p: *DualAxisPart, b1: ConstraintBody, b2: ConstraintBody, n1: Vec3, n2: Vec3, ratio: f32) void {
        p.total_lambda = .{ p.total_lambda[0] * ratio, p.total_lambda[1] * ratio };
        _ = p.applyVelocityStep(b1, b2, n1, n2, p.total_lambda);
    }

    pub fn solveVelocity(p: *DualAxisPart, b1: ConstraintBody, b2: ConstraintBody, n1: Vec3, n2: Vec3) bool {
        // λ = -K⁻¹·(J·v + b)
        const delta_lin = b1.linearVelocity() - b2.linearVelocity();
        const w1 = b1.angularVelocity();
        const w2 = b2.angularVelocity();
        const jv: Vec2 = .{
            math.dot(n1, delta_lin) + math.dot(p.r1_plus_u_x_n1, w1) - math.dot(p.r2_x_n1, w2),
            math.dot(n2, delta_lin) + math.dot(p.r1_plus_u_x_n2, w1) - math.dot(p.r2_x_n2, w2),
        };
        const lambda = p.effective_mass.mulVec(jv);
        p.total_lambda = .{ p.total_lambda[0] + lambda[0], p.total_lambda[1] + lambda[1] };
        return p.applyVelocityStep(b1, b2, n1, n2, lambda);
    }

    /// u = x₂ + r₂ - x₁ - r₁（世界）
    pub fn solvePosition(p: *const DualAxisPart, b1: ConstraintBody, b2: ConstraintBody, u: Vec3, n1: Vec3, n2: Vec3, baumgarte: f32) bool {
        const c: Vec2 = .{ math.dot(u, n1), math.dot(u, n2) };
        if (mat22.isZero2(c)) return false;
        const kc = p.effective_mass.mulVec(c);
        const lambda: Vec2 = .{ -baumgarte * kc[0], -baumgarte * kc[1] };
        const impulse = math.scale(n1, lambda[0]) + math.scale(n2, lambda[1]);
        if (b1.isDynamic()) {
            b1.subPosition(math.scale(impulse, b1.invMass()));
            b1.subRotation(math.scale(p.inv_i1_r1_plus_u_x_n1, lambda[0]) + math.scale(p.inv_i1_r1_plus_u_x_n2, lambda[1]));
        }
        if (b2.isDynamic()) {
            b2.addPosition(math.scale(impulse, b2.invMass()));
            b2.addRotation(math.scale(p.inv_i2_r2_x_n1, lambda[0]) + math.scale(p.inv_i2_r2_x_n2, lambda[1]));
        }
        return true;
    }
};
