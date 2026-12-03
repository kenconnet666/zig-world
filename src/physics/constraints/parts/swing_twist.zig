//! 摆动-扭转限位部件（四元数）：约束空间里的旋转分解成 q = q_swing·q_twist（q_swing.x = 0，q_twist 只绕 x），
//! 扭转限在 [twist_min, twist_max]，摆动限在四元数空间的椭圆（锥形，(y / sin(半角y/2))² + (z / sin(半角z/2))² ≤ 1）
//! 或金字塔里。一个轴上下限都接近 0 时锁住，都接近 ±180° 时放开。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ConstraintPart/SwingTwistConstraintPart.h、Jolt/Geometry/Ellipse.h（MIT）；
//! 椭圆最近点见 Gino van den Bergen "Rotation Joint Limits in Quaternion Space"（Game Engine Gems 3, 10.1）。
const std = @import("std");
const math = @import("core").math;
const ConstraintBody = @import("body.zig").ConstraintBody;
const AnglePart = @import("angle.zig").AnglePart;
const RotationEulerPart = @import("rotation_euler.zig").RotationEulerPart;
const Vec3 = math.Vec3;
const Quat = math.Quat;
const max_float = std.math.floatMax(f32);

/// 摆动限位的形状（上游 ESwingType）
pub const SwingType = enum(u8) {
    /// 锥形（角度大了会变形；只支持关于 0 对称的限位）
    cone,
    /// 金字塔形（角度大了也会变形）
    pyramid,
};

/// 被夹住的方向（ClampSwingTwist 的输出）
pub const clamped_twist_min: u32 = 1 << 0;
pub const clamped_twist_max: u32 = 1 << 1;
pub const clamped_swing_y_min: u32 = 1 << 2;
pub const clamped_swing_y_max: u32 = 1 << 3;
pub const clamped_swing_z_min: u32 = 1 << 4;
pub const clamped_swing_z_max: u32 = 1 << 5;
const clamped_swing_any = clamped_swing_y_min | clamped_swing_y_max | clamped_swing_z_min | clamped_swing_z_max;

const Flags = packed struct(u8) {
    twist_x_locked: bool = false,
    swing_y_locked: bool = false,
    swing_z_locked: bool = false,
    twist_x_free: bool = false,
    swing_y_free: bool = false,
    swing_z_free: bool = false,
    _pad: u2 = 0,
};

/// 原点处的椭圆，x 方向半径 a、y 方向半径 b（上游 Ellipse）
const Ellipse = struct {
    a: f32,
    b: f32,

    fn isInside(e: Ellipse, x: f32, y: f32) bool {
        const u = x / e.a;
        const v = y / e.b;
        return u * u + v * v <= 1;
    }

    /// 椭圆上离 (x, y) 最近的点（点要在椭圆外）：牛顿迭代解 g(t) = (a·x / (t + a²))² + (b·y / (t + b²))² - 1 = 0
    fn closestPoint(e: Ellipse, x: f32, y: f32) [2]f32 {
        const a_sq = e.a * e.a;
        const b_sq = e.b * e.b;
        var t: f32 = 0;
        while (true) {
            const ta = t + a_sq;
            const tb = t + b_sq;
            const gu = e.a * x / ta;
            const gv = e.b * y / tb;
            const gt = gu * gu + gv * gv - 1;
            if (@abs(gt) < 1.0e-6) return .{ a_sq * x / ta, b_sq * y / tb };
            // g'(t) = -2·(a²x² / (t + a²)³ + b²y² / (t + b²)³)
            const g_accent = -2 * (a_sq * (x * x) / (ta * ta * ta) + b_sq * (y * y) / (tb * tb * tb));
            t = t - gt / g_accent;
        }
    }
};

pub const SwingTwistPart = struct {
    flags: Flags = .{},
    swing_type: SwingType = .cone,
    sin_twist_half_min: f32 = 0,
    sin_twist_half_max: f32 = 0,
    cos_twist_half_min: f32 = 1,
    cos_twist_half_max: f32 = 1,
    swing_y_half_min: f32 = 0,
    swing_y_half_max: f32 = 0,
    swing_z_half_min: f32 = 0,
    swing_z_half_max: f32 = 0,
    sin_swing_y_half_min: f32 = 0,
    sin_swing_y_half_max: f32 = 0,
    sin_swing_z_half_min: f32 = 0,
    sin_swing_z_half_max: f32 = 0,
    cos_swing_y_half_min: f32 = 1,
    cos_swing_y_half_max: f32 = 1,
    cos_swing_z_half_min: f32 = 1,
    cos_swing_z_half_max: f32 = 1,
    // 运行时：三个限位部件的世界转动轴
    swing_y_axis: Vec3 = @splat(0),
    swing_z_axis: Vec3 = @splat(0),
    twist_axis: Vec3 = @splat(0),
    swing_y_part: AnglePart = .{},
    swing_z_part: AnglePart = .{},
    twist_part: AnglePart = .{},

    /// 一个轴的限位：上下限都在 ±0.5° 以内时锁住，都超过 ±179.5° 时放开；否则存半角的正弦 / 余弦
    const AxisLimit = struct { locked: bool, free: bool, sin_min: f32, sin_max: f32, cos_min: f32, cos_max: f32 };

    fn axisLimit(min: f32, max: f32) AxisLimit {
        const deg: f32 = @as(f32, std.math.pi) / @as(f32, 180);
        const locked_angle = 0.5 * deg;
        const free_angle = 179.5 * deg;
        if (min > -locked_angle and max < locked_angle) return .{ .locked = true, .free = false, .sin_min = 0, .sin_max = 0, .cos_min = 1, .cos_max = 1 };
        if (min < -free_angle and max > free_angle) return .{ .locked = false, .free = true, .sin_min = -1, .sin_max = 1, .cos_min = 0, .cos_max = 0 };
        const lo = math.sinCos(0.5 * min);
        const hi = math.sinCos(0.5 * max);
        return .{ .locked = false, .free = false, .sin_min = lo.sin, .sin_max = hi.sin, .cos_min = lo.cos, .cos_max = hi.cos };
    }

    /// 设限位（弧度；摆动角在 [-π, π]）
    pub fn setLimits(p: *SwingTwistPart, twist_min: f32, twist_max: f32, swing_y_min: f32, swing_y_max: f32, swing_z_min: f32, swing_z_max: f32) void {
        std.debug.assert(twist_min <= twist_max and swing_y_min <= swing_y_max and swing_z_min <= swing_z_max);
        std.debug.assert(swing_y_min >= -std.math.pi and swing_y_max <= std.math.pi and swing_z_min >= -std.math.pi and swing_z_max <= std.math.pi);
        // 金字塔限位用半角
        p.swing_y_half_min = 0.5 * swing_y_min;
        p.swing_y_half_max = 0.5 * swing_y_max;
        p.swing_z_half_min = 0.5 * swing_z_min;
        p.swing_z_half_max = 0.5 * swing_z_max;
        const t = axisLimit(twist_min, twist_max);
        const y = axisLimit(swing_y_min, swing_y_max);
        const z = axisLimit(swing_z_min, swing_z_max);
        p.flags = .{ .twist_x_locked = t.locked, .twist_x_free = t.free, .swing_y_locked = y.locked, .swing_y_free = y.free, .swing_z_locked = z.locked, .swing_z_free = z.free };
        p.sin_twist_half_min = t.sin_min;
        p.sin_twist_half_max = t.sin_max;
        p.cos_twist_half_min = t.cos_min;
        p.cos_twist_half_max = t.cos_max;
        p.sin_swing_y_half_min = y.sin_min;
        p.sin_swing_y_half_max = y.sin_max;
        p.cos_swing_y_half_min = y.cos_min;
        p.cos_swing_y_half_max = y.cos_max;
        p.sin_swing_z_half_min = z.sin_min;
        p.sin_swing_z_half_max = z.sin_max;
        p.cos_swing_z_half_min = z.cos_min;
        p.cos_swing_z_half_max = z.cos_max;
        std.debug.assert(p.sin_swing_y_half_min <= p.sin_swing_y_half_max and p.sin_swing_z_half_min <= p.sin_swing_z_half_max);
    }

    /// 超出限位时夹在最小还是最大那边：sin(角/2) 差 1 以上时反方向更近（差值很大时是近似的）
    fn distanceToMinShorter(delta_min_in: f32, delta_max_in: f32) bool {
        var delta_min = @abs(delta_min_in);
        if (delta_min > 1) delta_min = 2 - delta_min;
        var delta_max = @abs(delta_max_in);
        if (delta_max > 1) delta_max = 2 - delta_max;
        return delta_min < delta_max;
    }

    /// 按限位夹住摆动和扭转（都在约束空间），返回夹住了哪些方向
    pub fn clampSwingTwist(p: *const SwingTwistPart, swing: *Quat, twist: *Quat) u32 {
        var clamped: u32 = 0;
        std.debug.assert(swing.v[0] == 0 and twist.v[1] == 0 and twist.v[2] == 0);
        // 先让 w > 0
        const negate_swing = swing.v[3] < 0;
        if (negate_swing) swing.v = -swing.v;
        const negate_twist = twist.v[3] < 0;
        if (negate_twist) twist.v = -twist.v;

        if (p.flags.twist_x_locked) {
            // 锁住：不是单位就夹
            if (twist.v[0] != 0) clamped |= clamped_twist_min | clamped_twist_max;
            twist.* = .identity;
        } else if (!p.flags.twist_x_free) {
            const delta_min = p.sin_twist_half_min - twist.v[0];
            const delta_max = twist.v[0] - p.sin_twist_half_max;
            if (delta_min > 0 or delta_max > 0) {
                if (distanceToMinShorter(delta_min, delta_max)) {
                    twist.* = .{ .v = .{ p.sin_twist_half_min, 0, 0, p.cos_twist_half_min } };
                    clamped |= clamped_twist_min;
                } else {
                    twist.* = .{ .v = .{ p.sin_twist_half_max, 0, 0, p.cos_twist_half_max } };
                    clamped |= clamped_twist_max;
                }
            }
        }

        if (p.flags.swing_y_locked) {
            if (p.flags.swing_z_locked) {
                // y、z 都锁：摆动没有自由度
                if (swing.v[1] != 0) clamped |= clamped_swing_y_min | clamped_swing_y_max;
                if (swing.v[2] != 0) clamped |= clamped_swing_z_min | clamped_swing_z_max;
                swing.* = .identity;
            } else {
                // 只能绕 z 摆
                if (swing.v[1] != 0) clamped |= clamped_swing_y_min | clamped_swing_y_max;
                const delta_min = p.sin_swing_z_half_min - swing.v[2];
                const delta_max = swing.v[2] - p.sin_swing_z_half_max;
                if (delta_min > 0 or delta_max > 0) {
                    if (distanceToMinShorter(delta_min, delta_max)) {
                        swing.* = .{ .v = .{ 0, 0, p.sin_swing_z_half_min, p.cos_swing_z_half_min } };
                        clamped |= clamped_swing_z_min;
                    } else {
                        swing.* = .{ .v = .{ 0, 0, p.sin_swing_z_half_max, p.cos_swing_z_half_max } };
                        clamped |= clamped_swing_z_max;
                    }
                } else if (clamped & clamped_swing_y_min != 0) {
                    const z = swing.v[2];
                    swing.* = .{ .v = .{ 0, 0, z, @sqrt(1 - z * z) } };
                }
            }
        } else if (p.flags.swing_z_locked) {
            // 只能绕 y 摆
            if (swing.v[2] != 0) clamped |= clamped_swing_z_min | clamped_swing_z_max;
            const delta_min = p.sin_swing_y_half_min - swing.v[1];
            const delta_max = swing.v[1] - p.sin_swing_y_half_max;
            if (delta_min > 0 or delta_max > 0) {
                if (distanceToMinShorter(delta_min, delta_max)) {
                    swing.* = .{ .v = .{ 0, p.sin_swing_y_half_min, 0, p.cos_swing_y_half_min } };
                    clamped |= clamped_swing_y_min;
                } else {
                    swing.* = .{ .v = .{ 0, p.sin_swing_y_half_max, 0, p.cos_swing_y_half_max } };
                    clamped |= clamped_swing_y_max;
                }
            } else if (clamped & clamped_swing_z_min != 0) {
                const y = swing.v[1];
                swing.* = .{ .v = .{ 0, y, 0, @sqrt(1 - y * y) } };
            }
        } else if (p.swing_type == .cone) {
            // 两个自由度，锥形：夹到椭圆上
            const ellipse: Ellipse = .{ .a = p.sin_swing_y_half_max, .b = p.sin_swing_z_half_max };
            if (!ellipse.isInside(swing.v[1], swing.v[2])) {
                const c = ellipse.closestPoint(swing.v[1], swing.v[2]);
                swing.* = .{ .v = .{ 0, c[0], c[1], @sqrt(@max(0, 1 - c[0] * c[0] - c[1] * c[1])) } };
                clamped |= clamped_swing_any; // 不区分夹在哪边
            }
        } else {
            // 金字塔：先绕 y 转 y 再绕 z 转 z 的四元数是 [-sin(y/2)·sin(z/2), sin(y/2)·cos(z/2), cos(y/2)·sin(z/2), cos(y/2)·cos(z/2)]，
            // 所以 y/2 = atan2(q.y, q.w)、z/2 = atan2(q.z, q.w)
            const half_y = math.atan2(swing.v[1], swing.v[3]);
            const half_z = math.atan2(swing.v[2], swing.v[3]);
            const cy = @min(@max(half_y, p.swing_y_half_min), p.swing_y_half_max);
            const cz = @min(@max(half_z, p.swing_z_half_min), p.swing_z_half_max);
            if (cy != half_y or cz != half_z) {
                // 按上面的公式重新算，不要 x 分量（不引入扭转）
                const sy = math.sinCos(cy);
                const sz = math.sinCos(cz);
                swing.* = (Quat{ .v = .{ 0, sy.sin * sz.cos, sy.cos * sz.sin, sy.cos * sz.cos } }).normalize();
                clamped |= clamped_swing_any;
            }
        }

        // 符号翻回来
        if (negate_swing) swing.v = -swing.v;
        if (negate_twist) twist.v = -twist.v;
        return clamped;
    }

    /// rotation 是约束空间里现在的旋转，to_world 把约束空间转到世界
    pub fn calculateProperties(p: *SwingTwistPart, b1: ConstraintBody, b2: ConstraintBody, rotation: Quat, to_world: Quat) void {
        const st = rotation.swingTwist();
        var clamped_swing = st.swing;
        var clamped_twist = st.twist;
        const clamped = p.clampSwingTwist(&clamped_swing, &clamped_twist);

        if (p.flags.swing_y_locked or p.flags.swing_z_locked) {
            const twist_to_world = to_world.mul(st.swing);
            p.swing_y_axis = twist_to_world.rotateAxisY();
            p.swing_z_axis = twist_to_world.rotateAxisZ();
            if (p.flags.swing_y_locked) {
                p.swing_y_part.calculateProperties(b1, b2, p.swing_y_axis, 0);
                if (p.flags.swing_z_locked) {
                    // 摆动全锁
                    p.swing_z_part.calculateProperties(b1, b2, p.swing_z_axis, 0);
                } else if (clamped & (clamped_swing_z_min | clamped_swing_z_max) != 0) {
                    // 夹在最小那边时轴反过来（冲量范围是 [-∞, 0]）
                    if (clamped & clamped_swing_z_min != 0) p.swing_z_axis = -p.swing_z_axis;
                    p.swing_z_part.calculateProperties(b1, b2, p.swing_z_axis, 0);
                } else p.swing_z_part.deactivate();
            } else {
                // 只锁 z
                if (clamped & (clamped_swing_y_min | clamped_swing_y_max) != 0) {
                    if (clamped & clamped_swing_y_min != 0) p.swing_y_axis = -p.swing_y_axis;
                    p.swing_y_part.calculateProperties(b1, b2, p.swing_y_axis, 0);
                } else p.swing_y_part.deactivate();
                p.swing_z_part.calculateProperties(b1, b2, p.swing_z_axis, 0);
            }
        } else if (!(p.flags.swing_y_free and p.flags.swing_z_free)) {
            // y、z 都有限位：转动轴是从夹住的摆动到现在的摆动
            if (clamped & clamped_swing_any != 0) {
                const current = to_world.mul(st.swing).rotateAxisX();
                const desired = to_world.mul(clamped_swing).rotateAxisX();
                p.swing_y_axis = math.cross(desired, current);
                const len = math.length(p.swing_y_axis);
                if (len != 0) {
                    p.swing_y_axis /= @as(Vec3, @splat(len));
                    p.swing_y_part.calculateProperties(b1, b2, p.swing_y_axis, 0);
                } else p.swing_y_part.deactivate();
            } else p.swing_y_part.deactivate();
            p.swing_z_part.deactivate();
        } else {
            p.swing_y_part.deactivate();
            p.swing_z_part.deactivate();
        }

        if (p.flags.twist_x_locked) {
            // 扭转锁住：总是约束
            p.twist_axis = to_world.mul(st.swing).rotateAxisX();
            p.twist_part.calculateProperties(b1, b2, p.twist_axis, 0);
        } else if (!p.flags.twist_x_free) {
            if (clamped & (clamped_twist_min | clamped_twist_max) != 0) {
                p.twist_axis = to_world.mul(st.swing).rotateAxisX();
                if (clamped & clamped_twist_min != 0) p.twist_axis = -p.twist_axis;
                p.twist_part.calculateProperties(b1, b2, p.twist_axis, 0);
            } else p.twist_part.deactivate();
        } else p.twist_part.deactivate();
    }

    pub fn deactivate(p: *SwingTwistPart) void {
        p.swing_y_part.deactivate();
        p.swing_z_part.deactivate();
        p.twist_part.deactivate();
    }

    pub fn isActive(p: SwingTwistPart) bool {
        return p.swing_y_part.isActive() or p.swing_z_part.isActive() or p.twist_part.isActive();
    }

    pub fn warmStart(p: *SwingTwistPart, b1: ConstraintBody, b2: ConstraintBody, ratio: f32) void {
        p.swing_y_part.warmStart(b1, b2, ratio);
        p.swing_z_part.warmStart(b1, b2, ratio);
        p.twist_part.warmStart(b1, b2, ratio);
    }

    pub fn solveVelocity(p: *SwingTwistPart, b1: ConstraintBody, b2: ConstraintBody) bool {
        var impulse = false;
        if (p.swing_y_part.isActive() and p.swing_y_part.solveVelocity(b1, b2, p.swing_y_axis, -max_float, if (p.sin_swing_y_half_min == p.sin_swing_y_half_max) max_float else 0)) impulse = true;
        if (p.swing_z_part.isActive() and p.swing_z_part.solveVelocity(b1, b2, p.swing_z_axis, -max_float, if (p.sin_swing_z_half_min == p.sin_swing_z_half_max) max_float else 0)) impulse = true;
        if (p.twist_part.isActive() and p.twist_part.solveVelocity(b1, b2, p.twist_axis, -max_float, if (p.sin_twist_half_min == p.sin_twist_half_max) max_float else 0)) impulse = true;
        return impulse;
    }

    /// 超出限位时用一个临时的欧拉转动部件把旋转推回夹住后的旋转
    pub fn solvePosition(p: *const SwingTwistPart, b1: ConstraintBody, b2: ConstraintBody, rotation: Quat, constraint_to_body1: Quat, constraint_to_body2: Quat, baumgarte: f32) bool {
        const st = rotation.swingTwist();
        var swing = st.swing;
        var twist = st.twist;
        if (p.clampSwingTwist(&swing, &twist) == 0) return false;
        var part: RotationEulerPart = .{};
        const inv_initial_orientation = constraint_to_body2.mul(constraint_to_body1.mul(swing).mul(twist).conjugate());
        part.calculateProperties(b1, b1.rotationMatrix(), b2, b2.rotationMatrix());
        return part.solvePosition(b1, b2, inv_initial_orientation, baumgarte);
    }
};
