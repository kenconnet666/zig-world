//! 点约束：两个物体上各一个点重合（去掉三个平移自由度，转动自由）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/PointConstraint.h / .cpp（MIT）。
const math = @import("core").math;
const ConstraintBody = @import("../parts/body.zig").ConstraintBody;
const PointPart = @import("../parts/point.zig").PointPart;
const Space = @import("../constraint.zig").Space;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;

pub const Settings = struct {
    space: Space = .world_space,
    /// 物体 1 上的约束点
    point1: Vec3d = .{ 0, 0, 0 },
    /// 物体 2 上的约束点（世界空间、物体已经摆好时一般和 point1 一样）
    point2: Vec3d = .{ 0, 0, 0 },
};

pub const PointConstraint = struct {
    local_position1: Vec3,
    local_position2: Vec3,
    point_part: PointPart = .{},

    pub fn init(s: Settings, b1: ConstraintBody, b2: ConstraintBody) PointConstraint {
        if (s.space == .world_space) return .{ .local_position1 = b1.toLocal(s.point1), .local_position2 = b2.toLocal(s.point2) };
        return .{ .local_position1 = math.cast(f32, s.point1), .local_position2 = math.cast(f32, s.point2) };
    }

    /// 改物体 1 的约束点
    pub fn setPoint1(c: *PointConstraint, b1: ConstraintBody, space: Space, p: Vec3d) void {
        c.local_position1 = if (space == .world_space) b1.toLocal(p) else math.cast(f32, p);
    }

    /// 改物体 2 的约束点
    pub fn setPoint2(c: *PointConstraint, b2: ConstraintBody, space: Space, p: Vec3d) void {
        c.local_position2 = if (space == .world_space) b2.toLocal(p) else math.cast(f32, p);
    }

    fn calculateProperties(c: *PointConstraint, b1: ConstraintBody, b2: ConstraintBody) void {
        c.point_part.calculateProperties(b1, b1.rotationMatrix(), c.local_position1, b2, b2.rotationMatrix(), c.local_position2);
    }

    pub fn setupVelocity(c: *PointConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) void {
        _ = dt;
        c.calculateProperties(b1, b2);
    }

    pub fn resetWarmStart(c: *PointConstraint) void {
        c.point_part.deactivate();
    }

    pub fn warmStart(c: *PointConstraint, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        c.point_part.warmStart(b1, b2, ratio);
    }

    pub fn solveVelocity(c: *PointConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32) bool {
        _ = dt;
        return c.point_part.solveVelocity(b1, b2);
    }

    pub fn solvePosition(c: *PointConstraint, b1: ConstraintBody, b2: ConstraintBody, dt: f32, baumgarte: f32) bool {
        _ = dt;
        // 物体动过了，按当前位姿重算
        c.calculateProperties(b1, b2);
        return c.point_part.solvePosition(b1, b2, baumgarte);
    }

    pub fn notifyShapeChanged(c: *PointConstraint, which: u1, delta_com: Vec3) void {
        if (which == 0) c.local_position1 -= delta_com else c.local_position2 -= delta_com;
    }
};
