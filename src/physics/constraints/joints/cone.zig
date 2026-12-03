//! 锥约束：两个物体在一个点上连着，两边扭转轴的夹角不超过半锥角（t₁·t₂ ≥ cos θ；绕扭转轴自由转）。
//! C = t₁·t₂ - cos θ，J = [0, -t₂×t₁, 0, t₂×t₁]，和 AnglePart 一样（轴取 t₂×t₁）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ConeConstraint.h / .cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("../parts/body.zig").ConstraintBody;
const PointPart = @import("../parts/point.zig").PointPart;
const AnglePart = @import("../parts/angle.zig").AnglePart;
const Space = @import("../constraint.zig").Space;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Mat4 = math.Mat4;

pub const Settings = struct {
    space: Space = .world_space,
    point1: Vec3d = .{ 0, 0, 0 },
    twist_axis1: Vec3 = .{ 1, 0, 0 },
    point2: Vec3d = .{ 0, 0, 0 },
    twist_axis2: Vec3 = .{ 1, 0, 0 },
    /// 两边扭转轴的最大夹角的一半（弧度）
    half_cone_angle: f32 = 0,
};

pub const ConeConstraint = struct {
    local_position1: Vec3,
    local_position2: Vec3,
    local_twist_axis1: Vec3,
    local_twist_axis2: Vec3,
    cos_half_cone_angle: f32 = 1,
    // 运行时：转动轴（两个扭转轴几乎重合时沿用上一次的）和两轴夹角的余弦
    world_rotation_axis: Vec3,
    cos_theta: f32 = 1,
    point_part: PointPart = .{},
    angle_part: AnglePart = .{},

    pub fn init(s: Settings, b1: ConstraintBody, b2: ConstraintBody) ConeConstraint {
        var c: ConeConstraint = .{
            .local_position1 = math.cast(f32, s.point1),
            .local_position2 = math.cast(f32, s.point2),
            .local_twist_axis1 = s.twist_axis1,
            .local_twist_axis2 = s.twist_axis2,
            // 第一帧两个扭转轴重合时用一个和扭转轴垂直的轴
            .world_rotation_axis = math.normalizedPerpendicular(s.twist_axis1),
        };
        c.setHalfConeAngle(s.half_cone_angle);
        if (s.space == .world_space) {
            c.local_position1 = b1.toLocal(s.point1);
            c.local_twist_axis1 = b1.toLocalDir(s.twist_axis1);
            c.local_position2 = b2.toLocal(s.point2);
            c.local_twist_axis2 = b2.toLocalDir(s.twist_axis2);
        } else {
            // 本地空间给的：初始转动轴换到世界
            c.world_rotation_axis = b1.rotation().rotate(c.world_rotation_axis);
        }
        return c;
    }

    pub fn setHalfConeAngle(c: *ConeConstraint, angle: f32) void {
        std.debug.assert(angle >= 0 and angle <= std.math.pi);
        c.cos_half_cone_angle = math.sinCos(angle).cos;
    }

    fn calculateRotationProperties(c: *ConeConstraint, b1: ConstraintBody, b2: ConstraintBody, rotation1: Mat4, rotation2: Mat4) void {
        const twist1 = rotation1.mul3x3Vec(c.local_twist_axis1);
        const twist2 = rotation2.mul3x3Vec(c.local_twist_axis2);
        // 夹角超过半锥角才约束，转动轴是两个扭转轴的叉积
        c.cos_theta = math.dot(twist1, twist2);
        if (c.cos_theta < c.cos_half_cone_angle) {
            const rot_axis = math.cross(twist2, twist1);
            const len = math.length(rot_axis);
            if (len > 0) c.world_rotation_axis = rot_axis / @as(Vec3, @splat(len));
            c.angle_part.calculateProperties(b1, b2, c.world_rotation_axis, 0);
        } else c.angle_part.deactivate();
    }

    pub fn setupVelocity(c: *ConeConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        _ = dt;
        const r1 = b1.rotationMatrix();
        const r2 = b2.rotationMatrix();
        c.point_part.calculateProperties(b1, r1, c.local_position1, b2, r2, c.local_position2);
        c.calculateRotationProperties(b1, b2, r1, r2);
    }

    pub fn resetWarmStart(c: *ConeConstraint) void {
        c.point_part.deactivate();
        c.angle_part.deactivate();
    }

    pub fn warmStart(c: *ConeConstraint, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        c.point_part.warmStart(b1, b2, ratio);
        c.angle_part.warmStart(b1, b2, ratio);
    }

    pub fn solveVelocity(c: *ConeConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) bool {
        _ = dt;
        const pos = c.point_part.solveVelocity(b1, b2);
        var rot = false;
        if (c.angle_part.isActive()) rot = c.angle_part.solveVelocity(b1, b2, c.world_rotation_axis, 0, std.math.floatMax(f32));
        return pos or rot;
    }

    pub fn solvePosition(c: *ConeConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, baumgarte: f32) bool {
        _ = dt;
        c.point_part.calculateProperties(b1, b1.rotationMatrix(), c.local_position1, b2, b2.rotationMatrix(), c.local_position2);
        const pos = c.point_part.solvePosition(b1, b2, baumgarte);
        var rot = false;
        c.calculateRotationProperties(b1, b2, b1.rotationMatrix(), b2.rotationMatrix());
        if (c.angle_part.isActive()) rot = c.angle_part.solvePosition(b1, b2, c.cos_theta - c.cos_half_cone_angle, baumgarte);
        return pos or rot;
    }

    pub fn notifyShapeChanged(c: *ConeConstraint, which: u1, delta_com: Vec3) void {
        if (which == 0) c.local_position1 -= delta_com else c.local_position2 -= delta_com;
    }
};
