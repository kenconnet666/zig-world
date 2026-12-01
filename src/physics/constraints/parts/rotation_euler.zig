//! 约束三个转动自由度（只能平移）的部件：C = [Δθx, Δθy, Δθz]，J = [0, -E, 0, E]。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ConstraintPart/RotationEulerConstraintPart.h（MIT）；
//! 推导见 Daniel Chappuis "Constraints Derivation for Rigid Body Simulation in 3D" 2.5.1。
const std = @import("std");
const math = @import("math");
const ConstraintBody = @import("body.zig").ConstraintBody;
const Vec3 = math.Vec3;
const Vec4 = math.Vec4;
const Mat4 = math.Mat4;
const Quat = math.Quat;

const zero_mat: Mat4 = .{ .cols = .{ @splat(0), @splat(0), @splat(0), @splat(0) } };

pub const RotationEulerPart = struct {
    inv_i1: Mat4 = zero_mat,
    inv_i2: Mat4 = zero_mat,
    effective_mass: Mat4 = zero_mat,
    total_lambda: Vec3 = @splat(0),

    fn applyVelocityStep(p: *const RotationEulerPart, b1: ConstraintBody, b2: ConstraintBody, lambda: Vec3) bool {
        if (@reduce(.And, lambda == @as(Vec3, @splat(0)))) return false;
        if (b1.isDynamic()) b1.subAngularVelocity(p.inv_i1.mul3x3Vec(lambda));
        if (b2.isDynamic()) b2.addAngularVelocity(p.inv_i2.mul3x3Vec(lambda));
        return true;
    }

    /// 初始时物体 1 到 2 的旋转（物体 1 空间）的逆：r0⁻¹ = q20⁻¹·q10
    pub fn invInitialOrientation(b1: ConstraintBody, b2: ConstraintBody) Quat {
        return b2.rotation().conjugate().mul(b1.rotation());
    }

    /// 按两个物体的约束参考系（x、y 轴）算初始旋转的逆：r0⁻¹ = c2·c1⁻¹（c 是质心到约束空间的旋转）
    pub fn invInitialOrientationXY(x1: Vec3, y1: Vec3, x2: Vec3, y2: Vec3) Quat {
        if (@reduce(.And, x1 == x2) and @reduce(.And, y1 == y2)) return .identity;
        const c1: Mat4 = .{ .cols = .{ math.extend(x1, 0), math.extend(y1, 0), math.extend(math.cross(x1, y1), 0), .{ 0, 0, 0, 1 } } };
        const c2: Mat4 = .{ .cols = .{ math.extend(x2, 0), math.extend(y2, 0), math.extend(math.cross(x2, y2), 0), .{ 0, 0, 0, 1 } } };
        return c2.toQuat().mul(c1.toQuat().conjugate());
    }

    /// 同上，参考系给 x、z 轴
    pub fn invInitialOrientationXZ(x1: Vec3, z1: Vec3, x2: Vec3, z2: Vec3) Quat {
        if (@reduce(.And, x1 == x2) and @reduce(.And, z1 == z2)) return .identity;
        const c1: Mat4 = .{ .cols = .{ math.extend(x1, 0), math.extend(math.cross(z1, x1), 0), math.extend(z1, 0), .{ 0, 0, 0, 1 } } };
        const c2: Mat4 = .{ .cols = .{ math.extend(x2, 0), math.extend(math.cross(z2, x2), 0), math.extend(z2, 0), .{ 0, 0, 0, 1 } } };
        return c2.toQuat().mul(c1.toQuat().conjugate());
    }

    pub fn calculateProperties(p: *RotationEulerPart, b1: ConstraintBody, rotation1: Mat4, b2: ConstraintBody, rotation2: Mat4) void {
        p.inv_i1 = if (b1.isDynamic()) b1.invInertia(rotation1) else zero_mat;
        p.inv_i2 = if (b2.isDynamic()) b2.invInertia(rotation2) else zero_mat;
        // K⁻¹ = (I₁⁻¹ + I₂⁻¹)⁻¹
        var sum = p.inv_i1.add(p.inv_i2);
        if (sum.inversed3x3()) |m| {
            p.effective_mass = m;
            return;
        }
        // 有一列是 0：那个轴锁住了，换成单位列（冲量总要乘 I⁻¹，锁住的分量还是 0）
        const zero: Vec4 = @splat(0);
        inline for (0..3) |c| {
            if (@reduce(.And, sum.cols[c] == zero)) {
                var unit: Vec4 = zero;
                unit[c] = 1;
                sum.cols[c] = unit;
            }
        }
        if (sum.inversed3x3()) |m| p.effective_mass = m else p.deactivate();
    }

    pub fn deactivate(p: *RotationEulerPart) void {
        p.effective_mass = zero_mat;
        p.total_lambda = @splat(0);
    }

    pub fn isActive(p: RotationEulerPart) bool {
        return p.effective_mass.cols[3][3] != 0;
    }

    pub fn warmStart(p: *RotationEulerPart, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        p.total_lambda = math.scale(p.total_lambda, ratio);
        _ = p.applyVelocityStep(b1, b2, p.total_lambda);
    }

    pub fn solveVelocity(p: *RotationEulerPart, b1: ConstraintBody, b2: ConstraintBody) bool {
        const lambda = p.effective_mass.mul3x3Vec(b1.angularVelocity() - b2.angularVelocity());
        p.total_lambda += lambda;
        return p.applyVelocityStep(b1, b2, lambda);
    }

    /// 旋转应该是 q2 = q1·r0，漂移后 q2 = diff·q1·r0，diff = q2·r0⁻¹·q1⁻¹；误差角小时 ≈ 2·diff.xyz
    pub fn solvePosition(p: *const RotationEulerPart, b1: ConstraintBody, b2: ConstraintBody, inv_initial_orientation: Quat, baumgarte: f32) bool {
        const diff = b2.rotation().mul(inv_initial_orientation).mul(b1.rotation().conjugate());
        const err = math.scale(diff.ensureWPositive().xyz(), 2);
        if (@reduce(.And, err == @as(Vec3, @splat(0)))) return false;
        // λ = -K⁻¹·β·C（先缩放矩阵再乘，和上游一样的舍入）
        const lambda = p.effective_mass.scaled(-baumgarte).mul3x3Vec(err);
        if (b1.isDynamic()) b1.subRotation(p.inv_i1.mul3x3Vec(lambda));
        if (b2.isDynamic()) b2.addRotation(p.inv_i2.mul3x3Vec(lambda));
        return true;
    }
};
