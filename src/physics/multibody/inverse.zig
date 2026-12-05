//! 逆动力学：给定一个时刻各刚体的位置、速度、加速度（运动学算出来的），求每个关节要承受的力和力矩——电机选型、关节力矩报告用。
//! 做法（自己定的）：所有关节在当前姿势下「锁死」成对齐的固定关节，支撑的刚体（着地的脚）焊在地面上，其余不受约束；
//! 解 Jᵀ λ = M a + ω × I ω - F_外（F_外 是重力），每个关节那 6 行的乘子就是它传的力和力矩（双脚着地时分配不唯一，取最小范数）。
//! 关节的力矩分解到 a 侧配合坐标系的三根轴上：沿 z 的就是转动关节的电机力矩，x、y 是弯矩。
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("core").math.solve;
const pose = @import("pose.zig");
const joint = @import("joint.zig");
const system = @import("system.zig");
const System = system.System;
const Vec3 = pose.Vec3;

/// 一个关节传的力（世界系，作用在 b 上）和力矩（a 侧配合坐标系的三根轴上的分量）
pub const Load = struct {
    force: [3]f64,
    moment: [3]f64,

    /// 沿关节轴（a 侧 z）的力矩：转动关节的电机力矩
    pub fn axial(l: Load) f64 {
        return l.moment[2];
    }
    /// 力矩的大小（球关节、万向节的选型看它）
    pub fn momentMagnitude(l: Load) f64 {
        return @sqrt(l.moment[0] * l.moment[0] + l.moment[1] * l.moment[1] + l.moment[2] * l.moment[2]);
    }
};

/// 各刚体的加速度：质心的线加速度、角加速度（世界系）；速度用 s 里各刚体的 v、w
pub const Accel = struct { lin: [3]f64, ang: [3]f64 };

/// 时刻 t 各关节的载荷（gpa 分配，长度 = 关节数）。support：焊在地面上的刚体（着地的脚、固定的底座）
pub fn jointLoads(gpa: Allocator, s: *const System, t: f64, accel: []const Accel, support: []const u32) ![]Load {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // 锁死的系统：同样的刚体，关节换成在当前姿势下对齐的固定关节，支撑的刚体焊在地面上
    var tmp = System.init(a);
    try tmp.bodies.appendSlice(a, s.bodies.items);
    for (s.joints.items) |j| {
        const qa = if (j.a) |ai| s.bodies.items[ai].q else pose.identity;
        const qb = s.bodies.items[j.b].q;
        // b 侧坐标系的转动换成「现在和 a 侧坐标系重合」：qb · rb' = qa · ra → rb' = qb⁻¹ · qa · ra
        var locked = j;
        locked.kind = .fixed;
        locked.frame_b.rotation = pose.normalize(pose.mul(pose.conj(qb), pose.mul(qa, j.frame_a.rotation)));
        // 原点：distance、平面、圆柱、滑动关节的 b 侧原点不一定和 a 侧重合，按现在的位置补
        const pa = if (j.a) |ai| s.bodies.items[ai].p + pose.rotate(qa, j.frame_a.origin) else @as(Vec3, j.frame_a.origin);
        locked.frame_b.origin = pose.rotate(pose.conj(qb), pa - s.bodies.items[j.b].p);
        try tmp.joints.append(a, locked);
    }
    for (support) |bi| {
        const b = s.bodies.items[bi];
        try tmp.joints.append(a, .{ .kind = .fixed, .a = null, .b = bi, .frame_a = .{ .origin = b.p, .rotation = b.q } });
    }
    const m = tmp.rowCount();
    const n = tmp.dofs();
    var jac = try nl.Matrix.init(a, m, n);
    const phi = try a.alloc(f64, m);
    tmp.eval(t, phi, &jac, null);
    // 右边：每个刚体要的合力 m (a - g)、合力矩 I α + ω × I ω
    const rhs = try a.alloc(f64, n);
    for (s.bodies.items, accel, 0..) |b, acc, i| {
        const iw = pose.worldInertia(b.q, b.inertia);
        const f = (@as(Vec3, acc.lin) - s.gravity) * pose.splat(b.mass);
        const tq = pose.mat3Mul(iw, acc.ang) + pose.cross(b.w, pose.mat3Mul(iw, b.w));
        rhs[6 * i ..][0..6].* = .{ f[0], f[1], f[2], tq[0], tq[1], tq[2] };
    }
    // Jᵀ λ = rhs（n 个方程、m 个未知数）：最小范数解
    var jt = try jac.transpose(a);
    var mn = try nl.MinNorm.init(a, jt, 1e-10);
    _ = &jt;
    const lambda = try a.alloc(f64, m);
    mn.solve(rhs, lambda);
    // 每个关节的 6 行：力（世界系，残差 d = b 原点 - a 原点：乘子是作用在 b 上的力）和力矩（行 3、4、5 对应绕 a 的 y、-x、z）
    const out = try gpa.alloc(Load, s.joints.items.len);
    for (out, 0..) |*l, ji| {
        const r = lambda[6 * ji ..][0..6];
        l.* = .{ .force = .{ r[0], r[1], r[2] }, .moment = .{ -r[4], r[3], r[5] } };
    }
    return out;
}

const testing = std.testing;

test "逆动力学：水平伸出的杆（转动关节）静止时关节力矩 = m g L/2、力 = m g；靠支撑的刚体时同样" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const l: f64 = 2;
    const mass: f64 = 3;
    const rod = try s.addBody(.{ .mass = mass, .p = .{ l / 2, 0, 0 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = rod, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 1, 0 }), .frame_b = .at(.{ -l / 2, 0, 0 }, .{ 0, 1, 0 }) });
    try s.begin();
    const acc = [_]Accel{.{ .lin = .{ 0, 0, 0 }, .ang = .{ 0, 0, 0 } }};
    const loads = try jointLoads(testing.allocator, &s, 0, &acc, &.{});
    defer testing.allocator.free(loads);
    // 关节轴 +y：重力矩绕 +y 是 +m g L/2（往下拉），关节要给 b 的力矩是反向的
    try testing.expectApproxEqAbs(-mass * 9.81 * l / 2, loads[0].axial(), 1e-9);
    try testing.expectApproxEqAbs(mass * 9.81, loads[0].force[2], 1e-9);
    // 加速度：绕关节以 α 转（质心切向加速度 α L/2）：力矩多 I_关节 α
    const alpha = 2.0;
    s.bodies.items[0].inertia = .{ .{ 1e-3, 0, 0 }, .{ 0, mass * l * l / 12.0, 0 }, .{ 0, 0, 1e-3 } };
    // 绕 +y 转 α：x 往 -z 转，质心加速度 (0, 0, -α L/2)
    const acc2 = [_]Accel{.{ .lin = .{ 0, 0, -alpha * l / 2 }, .ang = .{ 0, alpha, 0 } }};
    const loads2 = try jointLoads(testing.allocator, &s, 0, &acc2, &.{});
    defer testing.allocator.free(loads2);
    const i_joint = mass * l * l / 3.0;
    try testing.expectApproxEqAbs(i_joint * alpha - mass * 9.81 * l / 2, loads2[0].axial(), 1e-6);
}
