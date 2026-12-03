//! 约束求解时看到的一个物体（上游约束部件直接拿 `Body &`）：每次调用时按物体编号现查运动行
//!（唤醒 / 入睡会挪运动行），静态物体和"固定到世界"（编号无效）的速度是 0、不会被推动。
//! 自己定的："固定到世界"不建真的物体（上游 Body::sFixedToWorld 是一个原点处的静态物体），用无效编号表示，
//! 位置是原点、旋转是单位，这样物体下标和上游一一对应（对照测试按编号比）。
const std = @import("std");
const math = @import("core").math;
const body_mod = @import("../../body/root.zig");
const bodies_impl = @import("../../body/bodies.zig");
const Bodies = body_mod.Bodies;
const BodyId = body_mod.BodyId;
const MotionType = body_mod.MotionType;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const Mat4 = math.Mat4;

pub const ConstraintBody = struct {
    b: *Bodies,
    /// 物体下标；固定到世界时是 none
    index: u32,
    /// 运动行；静态物体和固定到世界是 none
    m: u32,
    motion_type: MotionType,

    const none = body_mod.none;

    pub fn of(b: *Bodies, body: BodyId) ConstraintBody {
        if (body.isInvalid()) return .{ .b = b, .index = none, .m = none, .motion_type = .static };
        const t = b.rows.items(.motion_type)[body.index];
        return .{ .b = b, .index = body.index, .m = if (t == .static) none else b.rows.items(.motion)[body.index], .motion_type = t };
    }

    pub fn isDynamic(s: ConstraintBody) bool {
        return s.motion_type == .dynamic;
    }

    pub fn isStatic(s: ConstraintBody) bool {
        return s.motion_type == .static;
    }

    /// 能被激活（动态或运动学；上游 CanBeKinematicOrDynamic）
    pub fn canBeKinematicOrDynamic(s: ConstraintBody) bool {
        return s.index != none and s.b.rows.items(.motion)[s.index] != none;
    }

    pub fn isActive(s: ConstraintBody) bool {
        return s.index != none and s.b.isActive(s.index);
    }

    pub fn id(s: ConstraintBody) BodyId {
        return if (s.index == none) .invalid else s.b.idOf(s.index);
    }

    /// 质心的世界位置
    pub fn position(s: ConstraintBody) Vec3d {
        return if (s.index == none) .{ 0, 0, 0 } else s.b.rows.items(.position)[s.index];
    }

    pub fn rotation(s: ConstraintBody) Quat {
        return if (s.index == none) .identity else s.b.rows.items(.rotation)[s.index];
    }

    pub fn rotationMatrix(s: ConstraintBody) Mat4 {
        return Mat4.fromQuat(s.rotation());
    }

    /// 世界点到质心本地（上游 GetInverseCenterOfMassTransform() * p：单精度的逆旋转矩阵，平移和乘加在双精度里算）
    pub fn toLocal(s: ConstraintBody, p: Vec3d) Vec3 {
        const m = Mat4.fromQuat(s.rotation().conjugate());
        const c0 = math.cast(f64, m.column3(0));
        const c1 = math.cast(f64, m.column3(1));
        const c2 = math.cast(f64, m.column3(2));
        const mul = struct {
            fn f(a: Vec3d, b: Vec3d, c: Vec3d, v: Vec3d) Vec3d {
                return math.scale(a, v[0]) + math.scale(b, v[1]) + math.scale(c, v[2]);
            }
        }.f;
        const t = -mul(c0, c1, c2, s.position());
        return math.cast(f32, mul(c0, c1, c2, p) + t);
    }

    /// 世界方向到本地（上游 GetInverseCenterOfMassTransform().Multiply3x3(d)，没有单位化）
    pub fn toLocalDir(s: ConstraintBody, d: Vec3) Vec3 {
        return Mat4.fromQuat(s.rotation().conjugate()).mul3x3Vec(d);
    }

    /// 质心本地点到世界（上游 GetCenterOfMassTransform() * p：单精度旋转后加双精度的平移）
    pub fn toWorld(s: ConstraintBody, p: Vec3) Vec3d {
        return math.cast(f64, s.rotationMatrix().mul3x3Vec(p)) + s.position();
    }

    /// 逆质量（只对动态物体有意义；上游 GetInverseMassUnchecked）
    pub fn invMass(s: ConstraintBody) f32 {
        return if (s.m == none) 0 else s.b.motions.items(.inv_mass)[s.m];
    }

    /// 旋转是 r 时的世界逆惯量（上游 GetInverseInertiaForRotation）；要是动态物体
    pub fn invInertia(s: ConstraintBody, r: Mat4) Mat4 {
        std.debug.assert(s.isDynamic());
        const ms = s.b.motions.slice();
        return bodies_impl.inverseInertiaForRotation(r, ms.items(.inertia_rotation)[s.m], ms.items(.inv_inertia_diagonal)[s.m], ms.items(.allowed_dofs)[s.m]);
    }

    /// v 乘当前旋转下的世界逆惯量（上游 MultiplyWorldSpaceInverseInertiaByVector）
    pub fn invInertiaTimes(s: ConstraintBody, v: Vec3) Vec3 {
        const ms = s.b.motions.slice();
        return bodies_impl.worldInverseInertiaTimes(s.rotation(), ms.items(.inertia_rotation)[s.m], ms.items(.inv_inertia_diagonal)[s.m], ms.items(.allowed_dofs)[s.m], v);
    }

    pub fn linearVelocity(s: ConstraintBody) Vec3 {
        return if (s.m == none) @splat(0) else s.b.motions.items(.linear_velocity)[s.m];
    }

    pub fn angularVelocity(s: ConstraintBody) Vec3 {
        return if (s.m == none) @splat(0) else s.b.motions.items(.angular_velocity)[s.m];
    }

    /// 加线速度（按平移自由度屏蔽；上游 AddLinearVelocityStep）
    pub fn addLinearVelocity(s: ConstraintBody, dv: Vec3) void {
        const ms = s.b.motions.slice();
        const v = &ms.items(.linear_velocity)[s.m];
        v.* = bodies_impl.lockTranslation(v.* + dv, ms.items(.allowed_dofs)[s.m]);
    }

    pub fn subLinearVelocity(s: ConstraintBody, dv: Vec3) void {
        const ms = s.b.motions.slice();
        const v = &ms.items(.linear_velocity)[s.m];
        v.* = bodies_impl.lockTranslation(v.* - dv, ms.items(.allowed_dofs)[s.m]);
    }

    pub fn addAngularVelocity(s: ConstraintBody, dw: Vec3) void {
        s.b.motions.items(.angular_velocity)[s.m] += dw;
    }

    pub fn subAngularVelocity(s: ConstraintBody, dw: Vec3) void {
        s.b.motions.items(.angular_velocity)[s.m] -= dw;
    }

    /// 挪位置（按平移自由度屏蔽；上游 AddPositionStep / SubPositionStep）
    pub fn addPosition(s: ConstraintBody, dp: Vec3) void {
        s.b.rows.items(.position)[s.index] += math.cast(f64, bodies_impl.lockTranslation(dp, s.b.motions.items(.allowed_dofs)[s.m]));
    }

    pub fn subPosition(s: ConstraintBody, dp: Vec3) void {
        s.b.rows.items(.position)[s.index] -= math.cast(f64, bodies_impl.lockTranslation(dp, s.b.motions.items(.allowed_dofs)[s.m]));
    }

    /// 转一小步（上游 AddRotationStep / SubRotationStep）
    pub fn addRotation(s: ConstraintBody, dr: Vec3) void {
        const r = &s.b.rows.items(.rotation)[s.index];
        r.* = bodies_impl.addRotationStep(r.*, dr);
    }

    pub fn subRotation(s: ConstraintBody, dr: Vec3) void {
        const r = &s.b.rows.items(.rotation)[s.index];
        r.* = bodies_impl.addRotationStep(r.*, -dr);
    }
};
