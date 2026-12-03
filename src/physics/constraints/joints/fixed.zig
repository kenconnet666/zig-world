//! 固定约束：把两个物体焊在一起，去掉全部六个自由度（转动用欧拉角形式的部件）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/FixedConstraint.h / .cpp（MIT）。
const math = @import("core").math;
const ConstraintBody = @import("../parts/body.zig").ConstraintBody;
const PointPart = @import("../parts/point.zig").PointPart;
const RotationEulerPart = @import("../parts/rotation_euler.zig").RotationEulerPart;
const Space = @import("../constraint.zig").Space;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;

pub const Settings = struct {
    space: Space = .world_space,
    /// 世界空间时：按两个物体现在的相对位置固定，锚点自动取（偏向轻的物体），不用给 point1 / point2
    auto_detect_point: bool = false,
    /// 物体 1 的约束参考系
    point1: Vec3d = .{ 0, 0, 0 },
    axis_x1: Vec3 = .{ 1, 0, 0 },
    axis_y1: Vec3 = .{ 0, 1, 0 },
    /// 物体 2 的约束参考系
    point2: Vec3d = .{ 0, 0, 0 },
    axis_x2: Vec3 = .{ 1, 0, 0 },
    axis_y2: Vec3 = .{ 0, 1, 0 },
};

pub const FixedConstraint = struct {
    /// 约束点（质心本地）
    local_position1: Vec3,
    local_position2: Vec3,
    /// 初始时物体 1 到 2 的旋转（物体 1 空间）的逆
    inv_initial_orientation: Quat,
    rotation_part: RotationEulerPart = .{},
    point_part: PointPart = .{},

    pub fn init(s: Settings, b1: ConstraintBody, b2: ConstraintBody) FixedConstraint {
        var inv = RotationEulerPart.invInitialOrientationXY(s.axis_x1, s.axis_y1, s.axis_x2, s.axis_y2);
        if (s.space == .local_to_body_com) return .{ .local_position1 = math.cast(f32, s.point1), .local_position2 = math.cast(f32, s.point2), .inv_initial_orientation = inv };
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
                break :blk if (total != 0) (math.scale(b1.position(), m1) + math.scale(b2.position(), m2)) / @as(Vec3d, @splat(m1 + m2)) else b1.position();
            };
            p1 = anchor;
            p2 = anchor;
        }
        // 参考系是世界空间：c1 换成 q10⁻¹·c1、c2 换成 q20⁻¹·c2，r0⁻¹ = q20⁻¹·(c2·c1⁻¹)·q10
        inv = b2.rotation().conjugate().mul(inv).mul(b1.rotation());
        return .{ .local_position1 = b1.toLocal(p1), .local_position2 = b2.toLocal(p2), .inv_initial_orientation = inv };
    }

    pub fn setupVelocity(c: *FixedConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        _ = dt;
        const r1 = b1.rotationMatrix();
        const r2 = b2.rotationMatrix();
        c.rotation_part.calculateProperties(b1, r1, b2, r2);
        c.point_part.calculateProperties(b1, r1, c.local_position1, b2, r2, c.local_position2);
    }

    pub fn resetWarmStart(c: *FixedConstraint) void {
        c.rotation_part.deactivate();
        c.point_part.deactivate();
    }

    pub fn warmStart(c: *FixedConstraint, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        c.rotation_part.warmStart(b1, b2, ratio);
        c.point_part.warmStart(b1, b2, ratio);
    }

    pub fn solveVelocity(c: *FixedConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) bool {
        _ = dt;
        const rot = c.rotation_part.solveVelocity(b1, b2);
        const pos = c.point_part.solveVelocity(b1, b2);
        return rot or pos;
    }

    pub fn solvePosition(c: *FixedConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, baumgarte: f32) bool {
        _ = dt;
        // 物体动过了：先转动后平移，各自按当前位姿重算
        c.rotation_part.calculateProperties(b1, b1.rotationMatrix(), b2, b2.rotationMatrix());
        const rot = c.rotation_part.solvePosition(b1, b2, c.inv_initial_orientation, baumgarte);
        c.point_part.calculateProperties(b1, b1.rotationMatrix(), c.local_position1, b2, b2.rotationMatrix(), c.local_position2);
        const pos = c.point_part.solvePosition(b1, b2, baumgarte);
        return rot or pos;
    }

    /// 物体的形状换了、质心挪了 delta_com（上游 NotifyShapeChanged）
    pub fn notifyShapeChanged(c: *FixedConstraint, which: u1, delta_com: Vec3) void {
        if (which == 0) c.local_position1 -= delta_com else c.local_position2 -= delta_com;
    }
};
