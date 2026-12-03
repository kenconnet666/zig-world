//! 约束两个转动自由度（只能绕一个轴转）的部件：C = [a₁·b₂, a₁·c₂]，J = [0, -b₂×a₁, 0, b₂×a₁; 0, -c₂×a₁, 0, c₂×a₁]。
//! a₁ 是物体 1 的铰链轴，b₂、c₂ 是物体 2 上和它的铰链轴垂直的两个轴。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ConstraintPart/HingeRotationConstraintPart.h（MIT）；
//! 推导见 Daniel Chappuis "Constraints Derivation for Rigid Body Simulation in 3D" 2.4.1。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("body.zig").ConstraintBody;
const mat22 = @import("mat22.zig");
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Mat22 = mat22.Mat22;
const Vec2 = mat22.Vec2;

const zero_mat: Mat4 = .{ .cols = .{ @splat(0), @splat(0), @splat(0), @splat(0) } };

pub const HingeRotationPart = struct {
    /// 物体 1 的世界铰链轴
    a1: Vec3 = @splat(0),
    /// 物体 2 上垂直于它的铰链轴的两个世界轴
    b2: Vec3 = @splat(0),
    c2: Vec3 = @splat(0),
    inv_i1: Mat4 = zero_mat,
    inv_i2: Mat4 = zero_mat,
    b2_x_a1: Vec3 = @splat(0),
    c2_x_a1: Vec3 = @splat(0),
    effective_mass: Mat22 = .zero,
    total_lambda: Vec2 = .{ 0, 0 },

    fn applyVelocityStep(p: *const HingeRotationPart, b1: ConstraintBody, b2: ConstraintBody, lambda: Vec2) bool {
        if (mat22.isZero2(lambda)) return false;
        const impulse = math.scale(p.b2_x_a1, lambda[0]) + math.scale(p.c2_x_a1, lambda[1]);
        if (b1.isDynamic()) b1.subAngularVelocity(p.inv_i1.mul3x3Vec(impulse));
        if (b2.isDynamic()) b2.addAngularVelocity(p.inv_i2.mul3x3Vec(impulse));
        return true;
    }

    /// hinge_axis1 / 2 是两个物体的世界铰链轴
    pub fn calculateProperties(p: *HingeRotationPart, b1: ConstraintBody, rotation1: Mat4, hinge_axis1: Vec3, b2: ConstraintBody, rotation2: Mat4, hinge_axis2: Vec3) void {
        std.debug.assert(math.isNormalized(hinge_axis1, 1.0e-5) and math.isNormalized(hinge_axis2, 1.0e-5));
        p.a1 = hinge_axis1;
        var a2 = hinge_axis2;
        const dot = math.dot(p.a1, a2);
        if (dot <= 1.0e-3) {
            // 两个轴差了 90° 以上：在 a1、a2 张成的平面里取一个和 a1 差不到 90° 的轴，慢慢转回来
            var perp = a2 - math.scale(p.a1, dot);
            // a1 和 a2 几乎反向：随便取一个垂直的
            if (math.lengthSq(perp) < 1.0e-6) perp = math.normalizedPerpendicular(p.a1);
            a2 = math.normalize(math.scale(math.normalize(perp), 0.99) + math.scale(p.a1, 0.01));
        }
        p.b2 = math.normalizedPerpendicular(a2);
        p.c2 = math.cross(a2, p.b2);
        p.inv_i1 = if (b1.isDynamic()) b1.invInertia(rotation1) else zero_mat;
        p.inv_i2 = if (b2.isDynamic()) b2.invInertia(rotation2) else zero_mat;
        p.b2_x_a1 = math.cross(p.b2, p.a1);
        p.c2_x_a1 = math.cross(p.c2, p.a1);
        // K⁻¹ = (J·M⁻¹·Jᵀ)⁻¹
        const sum = p.inv_i1.add(p.inv_i2);
        var k: Mat22 = .{};
        k.cols[0][0] = math.dot(p.b2_x_a1, sum.mul3x3Vec(p.b2_x_a1));
        k.cols[1][0] = math.dot(p.b2_x_a1, sum.mul3x3Vec(p.c2_x_a1));
        k.cols[0][1] = math.dot(p.c2_x_a1, sum.mul3x3Vec(p.b2_x_a1));
        k.cols[1][1] = math.dot(p.c2_x_a1, sum.mul3x3Vec(p.c2_x_a1));
        if (k.inversed()) |m| p.effective_mass = m else p.deactivate();
    }

    pub fn deactivate(p: *HingeRotationPart) void {
        p.effective_mass = .zero;
        p.total_lambda = .{ 0, 0 };
    }

    pub fn warmStart(p: *HingeRotationPart, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        p.total_lambda = .{ p.total_lambda[0] * ratio, p.total_lambda[1] * ratio };
        _ = p.applyVelocityStep(b1, b2, p.total_lambda);
    }

    pub fn solveVelocity(p: *HingeRotationPart, b1: ConstraintBody, b2: ConstraintBody) bool {
        const delta_ang = b1.angularVelocity() - b2.angularVelocity();
        const jv: Vec2 = .{ math.dot(p.b2_x_a1, delta_ang), math.dot(p.c2_x_a1, delta_ang) };
        const lambda = p.effective_mass.mulVec(jv);
        p.total_lambda = .{ p.total_lambda[0] + lambda[0], p.total_lambda[1] + lambda[1] };
        return p.applyVelocityStep(b1, b2, lambda);
    }

    /// 物体 1 的铰链轴要和物体 2 的 b、c 都垂直
    pub fn solvePosition(p: *const HingeRotationPart, b1: ConstraintBody, b2: ConstraintBody, baumgarte: f32) bool {
        const c: Vec2 = .{ math.dot(p.a1, p.b2), math.dot(p.a1, p.c2) };
        if (mat22.isZero2(c)) return false;
        // λ = -β·(K⁻¹·C)
        const kc = p.effective_mass.mulVec(c);
        const lambda: Vec2 = .{ -baumgarte * kc[0], -baumgarte * kc[1] };
        const impulse = math.scale(p.b2_x_a1, lambda[0]) + math.scale(p.c2_x_a1, lambda[1]);
        if (b1.isDynamic()) b1.subRotation(p.inv_i1.mul3x3Vec(impulse));
        if (b2.isDynamic()) b2.addRotation(p.inv_i2.mul3x3Vec(impulse));
        return true;
    }
};
