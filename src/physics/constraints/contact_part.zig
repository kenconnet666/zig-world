//! 接触约束的两种约束部件：沿一个轴的（法向不穿透、两个切向摩擦）和绕一个轴的（转动摩擦）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ConstraintPart/ContactConstraintPart.h、
//! AngularFrictionConstraintPart.h（MIT）。数学推导见上游 AxisConstraintPart / AngleConstraintPart 的注释。
//!
//! 按两个物体的运动方式在编译期特化：静态物体不存它那边的量，运动学物体只存 r×axis（算 J·v 要用），
//! 动态物体再存 I⁻¹·(r×axis)（加冲量要用）。不需要的字段类型是 void，不占空间（上游用模板特化做同样的事）。
const std = @import("std");
const math = @import("core").math;
const MotionType = @import("../body/settings.zig").MotionType;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;

fn If(comptime cond: bool, comptime T: type) type {
    return if (cond) T else void;
}

/// 存储用的三分量（12 字节；@Vector(3, f32) 占 16 字节。求解器每次迭代把所有约束读一遍，字节数直接决定速度）
pub const F3 = [3]f32;

pub inline fn vec(a: F3) Vec3 {
    return a;
}

pub inline fn f3(v: Vec3) F3 {
    return v;
}

/// 沿 world_space_axis 的约束（上游 ContactConstraintPart<Type1, Type2>）
pub fn AxisPart(comptime t1: MotionType, comptime t2: MotionType) type {
    return struct {
        const Self = @This();

        effective_mass: f32 = 0,
        total_lambda: f32 = 0,
        bias: f32 = 0,
        r1_plus_u_x_axis: If(t1 != .static, F3) = undefined,
        inv_i1_r1_plus_u_x_axis: If(t1 == .dynamic, F3) = undefined,
        r2_x_axis: If(t2 != .static, F3) = undefined,
        inv_i2_r2_x_axis: If(t2 == .dynamic, F3) = undefined,

        pub fn deactivate(p: *Self) void {
            p.effective_mass = 0;
            p.total_lambda = 0;
        }

        pub fn isActive(p: Self) bool {
            return p.effective_mass != 0;
        }

        /// 算有效质量 K⁻¹（K = J·M⁻¹·Jᵀ）；r1_plus_u 是物体 1 的质心到接触点（加上穿透向量 u），r2 是物体 2 的质心到接触点
        pub fn calculateProperties(p: *Self, inv_mass1: f32, inv_i1: Mat4, r1_plus_u: Vec3, inv_mass2: f32, inv_i2: Mat4, r2: Vec3, axis: Vec3, bias: f32) void {
            p.bias = bias;
            var inv_effective_mass: f32 = 0;
            if (t1 != .static) {
                const a = math.cross(r1_plus_u, axis);
                p.r1_plus_u_x_axis = a;
                if (t1 == .dynamic) {
                    const ia = inv_i1.mulDir(a);
                    p.inv_i1_r1_plus_u_x_axis = ia;
                    inv_effective_mass = inv_mass1 + math.dot(ia, a);
                }
            }
            if (t2 != .static) {
                const a = math.cross(r2, axis);
                p.r2_x_axis = a;
                if (t2 == .dynamic) {
                    const ia = inv_i2.mulDir(a);
                    p.inv_i2_r2_x_axis = ia;
                    inv_effective_mass += inv_mass2 + math.dot(ia, a);
                }
            }
            if (inv_effective_mass < std.math.floatMin(f32)) p.deactivate() else p.effective_mass = 1 / inv_effective_mass;
        }

        inline fn applyVelocityStep(p: *const Self, v: *Velocities, inv_mass1: f32, inv_mass2: f32, axis: Vec3, lambda: f32) bool {
            if (lambda == 0) return false;
            if (t1 == .dynamic) {
                v.linear1 -= math.scale(axis, lambda * inv_mass1);
                v.angular1 -= math.scale(vec(p.inv_i1_r1_plus_u_x_axis), lambda);
            }
            if (t2 == .dynamic) {
                v.linear2 += math.scale(axis, lambda * inv_mass2);
                v.angular2 += math.scale(vec(p.inv_i2_r2_x_axis), lambda);
            }
            return true;
        }

        /// 用上一步的冲量（乘上帧长比例）热启动
        pub inline fn warmStart(p: *Self, v: *Velocities, inv_mass1: f32, inv_mass2: f32, axis: Vec3, ratio: f32) bool {
            p.total_lambda *= ratio;
            return p.applyVelocityStep(v, inv_mass1, inv_mass2, axis, p.total_lambda);
        }

        /// 解速度约束第一步：这次迭代后的累计冲量（还没截断）
        pub inline fn totalLambda(p: *const Self, v: *const Velocities, axis: Vec3) f32 {
            var acc: Vec3 = if (t1 != .static and t2 != .static)
                axis * (v.linear1 - v.linear2)
            else if (t1 != .static)
                axis * v.linear1
            else if (t2 != .static)
                axis * -v.linear2
            else
                @compileError("static vs static");
            if (t1 != .static) acc += vec(p.r1_plus_u_x_axis) * v.angular1;
            if (t2 != .static) acc -= vec(p.r2_x_axis) * v.angular2;
            const jv = acc[0] + acc[1] + acc[2];
            // λ = -K⁻¹·(J·v + b)
            return p.total_lambda + p.effective_mass * (jv - p.bias);
        }

        /// 解速度约束第二步：按截断后的累计冲量加上差值
        pub inline fn applyLambda(p: *Self, v: *Velocities, inv_mass1: f32, inv_mass2: f32, axis: Vec3, total: f32) bool {
            const delta = total - p.total_lambda;
            p.total_lambda = total;
            return p.applyVelocityStep(v, inv_mass1, inv_mass2, axis, delta);
        }

        pub inline fn solveVelocity(p: *Self, v: *Velocities, inv_mass1: f32, inv_mass2: f32, axis: Vec3, min_lambda: f32, max_lambda: f32) bool {
            const total = std.math.clamp(p.totalLambda(v, axis), min_lambda, max_lambda);
            return p.applyLambda(v, inv_mass1, inv_mass2, axis, total);
        }

        /// 解位置约束：返回要加到两个物体上的位置和旋转步长（c 是约束误差）；c 为 0 时返回 null
        pub fn positionStep(p: Self, inv_mass1: f32, inv_mass2: f32, axis: Vec3, c: f32, baumgarte: f32) ?PositionStep {
            if (c == 0) return null;
            const lambda = -p.effective_mass * baumgarte * c;
            var s: PositionStep = .{};
            if (t1 == .dynamic) {
                s.position1 = math.scale(axis, -lambda * inv_mass1);
                s.rotation1 = math.scale(vec(p.inv_i1_r1_plus_u_x_axis), -lambda);
            }
            if (t2 == .dynamic) {
                s.position2 = math.scale(axis, lambda * inv_mass2);
                s.rotation2 = math.scale(vec(p.inv_i2_r2_x_axis), lambda);
            }
            return s;
        }
    };
}

/// 绕 world_space_axis 的转动约束（上游 AngularFrictionConstraintPart<Type1, Type2>）
pub fn AngularPart(comptime t1: MotionType, comptime t2: MotionType) type {
    return struct {
        const Self = @This();

        effective_mass: f32 = 0,
        total_lambda: f32 = 0,
        bias: f32 = 0,
        inv_i1_axis: If(t1 == .dynamic, F3) = undefined,
        inv_i2_axis: If(t2 == .dynamic, F3) = undefined,

        pub fn deactivate(p: *Self) void {
            p.effective_mass = 0;
            p.total_lambda = 0;
        }

        pub fn isActive(p: Self) bool {
            return p.effective_mass != 0;
        }

        pub fn calculateProperties(p: *Self, inv_i1: Mat4, inv_i2: Mat4, axis: Vec3, bias: f32) void {
            p.bias = bias;
            const ia1: Vec3 = if (t1 == .dynamic) inv_i1.mulDir(axis) else @splat(0);
            const ia2: Vec3 = if (t2 == .dynamic) inv_i2.mulDir(axis) else @splat(0);
            if (t1 == .dynamic) p.inv_i1_axis = ia1;
            if (t2 == .dynamic) p.inv_i2_axis = ia2;
            const inv_effective_mass: f32 = if (t1 == .dynamic and t2 == .dynamic)
                math.dot(axis, ia1 + ia2)
            else if (t1 == .dynamic)
                math.dot(axis, ia1)
            else if (t2 == .dynamic)
                math.dot(axis, ia2)
            else
                @compileError("static vs static");
            if (inv_effective_mass < std.math.floatMin(f32)) p.deactivate() else p.effective_mass = 1 / inv_effective_mass;
        }

        inline fn applyVelocityStep(p: *const Self, v: *Velocities, lambda: f32) bool {
            if (lambda == 0) return false;
            if (t1 == .dynamic) v.angular1 -= math.scale(vec(p.inv_i1_axis), lambda);
            if (t2 == .dynamic) v.angular2 += math.scale(vec(p.inv_i2_axis), lambda);
            return true;
        }

        pub inline fn warmStart(p: *Self, v: *Velocities, ratio: f32) bool {
            p.total_lambda *= ratio;
            return p.applyVelocityStep(v, p.total_lambda);
        }

        pub inline fn solveVelocity(p: *Self, v: *Velocities, axis: Vec3, min_lambda: f32, max_lambda: f32) bool {
            const jv: f32 = if (t1 != .static and t2 != .static)
                math.dot(axis, v.angular1 - v.angular2)
            else if (t1 != .static)
                math.dot(axis, v.angular1)
            else if (t2 != .static)
                -math.dot(axis, v.angular2)
            else
                @compileError("static vs static");
            const lambda = p.effective_mass * (jv - p.bias);
            const new_lambda = std.math.clamp(p.total_lambda + lambda, min_lambda, max_lambda);
            const delta = new_lambda - p.total_lambda;
            p.total_lambda = new_lambda;
            return p.applyVelocityStep(v, delta);
        }
    };
}

/// 两个物体的线速度和角速度（解约束时读出来、改完写回去）
pub const Velocities = struct {
    linear1: Vec3 = @splat(0),
    angular1: Vec3 = @splat(0),
    linear2: Vec3 = @splat(0),
    angular2: Vec3 = @splat(0),
};

/// 解位置约束时两个物体要走的一步（位置加 position、旋转按 rotation 转）
pub const PositionStep = struct {
    position1: Vec3 = @splat(0),
    rotation1: Vec3 = @splat(0),
    position2: Vec3 = @splat(0),
    rotation2: Vec3 = @splat(0),
};

test "接触约束部件：两个单位质量的球沿法线相撞，一次迭代后法向相对速度为零，冲量守恒" {
    const I: Mat4 = .identity;
    var p: AxisPart(.dynamic, .dynamic) = .{};
    const n: Vec3 = .{ 0, 1, 0 };
    // 接触点在两个质心的连线上，没有转动
    p.calculateProperties(1, I, .{ 0, 0.5, 0 }, 1, I, .{ 0, -0.5, 0 }, n, 0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), p.effective_mass, 1e-6);
    var v: Velocities = .{ .linear1 = .{ 0, 1, 0 }, .linear2 = .{ 0, -1, 0 } };
    _ = p.solveVelocity(&v, 1, 1, n, 0, std.math.floatMax(f32));
    try std.testing.expectApproxEqAbs(@as(f32, 0), v.linear1[1] - v.linear2[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0), v.linear1[1] + v.linear2[1], 1e-6);
    try std.testing.expect(v.angular1[0] == 0 and v.angular2[2] == 0);

    // 静态对动态：静态那边的字段不占空间
    try std.testing.expect(@sizeOf(AxisPart(.static, .dynamic)) < @sizeOf(AxisPart(.dynamic, .dynamic)));
    var q: AngularPart(.static, .dynamic) = .{};
    q.calculateProperties(I, I, n, 0);
    var w: Velocities = .{ .angular2 = .{ 0, 2, 0 } };
    _ = q.solveVelocity(&w, n, -1, 1);
    // 转动摩擦冲量被限在 1 以内：角速度从 2 降到 1
    try std.testing.expectApproxEqAbs(@as(f32, 1), w.angular2[1], 1e-6);
}
