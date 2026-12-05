//! 多体动力学：最大坐标 + 半隐式积分 + 约束投影（用户 2026-12-05 定的路线，同 Adams、OndselSolver）。每一步：
//! 1. 外力（重力、陀螺力矩 -ω × Iω）先给出不受约束的速度 v* = v + h M⁻¹ F；
//! 2. 速度层的约束 J v⁺ = b（关节、关系的 b = -β Φ / h 只纠一点漂移；驱动的 b = -Φ(t+h) / h，下一时刻正好到驱动给的位置），
//!    拉格朗日乘子从 (J M⁻¹ Jᵀ) λ = b - J v* 解（最小范数：冗余的约束也行），v⁺ = v* + M⁻¹ Jᵀ λ；
//! 3. 按 v⁺ 积分位置（姿态左乘 exp(hω)），再把位置投回约束上（牛顿最小范数步），速度投回 J v = -∂Φ/∂t；
//! 4. λ / h 是约束力：驱动那一行就是驱动需要的力 / 力矩（运动驱动反算力矩），关节那几行是关节的反力。
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("core").math.solve;
const pose = @import("pose.zig");
const system = @import("system.zig");
const System = system.System;
const Vec3 = pose.Vec3;

pub const Options = struct {
    /// 关节、关系的漂移纠正系数（速度层里纠多少位置误差；位置投影会纠剩下的）
    beta: f64 = 0.2,
    /// 每步之后把位置投回约束
    project: bool = true,
};

pub const Step = struct {
    /// 每个驱动需要的力（位移驱动）或力矩（转角驱动），沿关节坐标的正向
    efforts: []f64,
    /// 投影前的约束误差（最大的残差）
    drift: f64,

    pub fn deinit(s: *Step, gpa: Allocator) void {
        gpa.free(s.efforts);
    }
};

/// 从 t 走一步到 t + h（各刚体的位置、速度原地更新；调用前要 s.begin()）
pub fn step(s: *System, t: f64, h: f64, o: Options) !Step {
    const gpa = s.gpa;
    const nb = s.bodies.items.len;
    const n = 6 * nb;
    const m = s.rowCount();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // M⁻¹ 的块和外力
    const inv_inertia = try a.alloc([3][3]f64, nb);
    const v = try a.alloc(f64, n);
    for (s.bodies.items, 0..) |b, i| {
        const iw = pose.worldInertia(b.q, b.inertia);
        inv_inertia[i] = pose.inverse3(iw);
        const f = s.gravity * pose.splat(b.mass);
        const tau = -pose.cross(b.w, pose.mat3Mul(iw, b.w));
        const lin = b.v + f * pose.splat(h / b.mass);
        const ang = b.w + pose.mat3Mul(inv_inertia[i], tau) * pose.splat(h);
        v[6 * i ..][0..6].* = .{ lin[0], lin[1], lin[2], ang[0], ang[1], ang[2] };
    }
    const efforts = try gpa.alloc(f64, s.drivers.items.len);
    errdefer gpa.free(efforts);
    @memset(efforts, 0);
    var drift: f64 = 0;
    if (m > 0) {
        var jac = try nl.Matrix.init(a, m, n);
        const phi = try a.alloc(f64, m);
        s.eval(t + h, phi, &jac, null);
        const b = try a.alloc(f64, m);
        const first_driver = s.driverRow();
        for (b, phi, 0..) |*x, p, k| x.* = -(if (k >= first_driver) 1 else o.beta) * p / h;
        const lambda = try a.alloc(f64, m);
        try solveImpulse(a, s, &jac, inv_inertia, v, b, lambda);
        for (efforts, lambda[first_driver..]) |*e, l| e.* = l / h;
    }
    // 积分位置
    s.apply(v, h);
    for (s.bodies.items, 0..) |*body, i| {
        body.v = .{ v[6 * i], v[6 * i + 1], v[6 * i + 2] };
        body.w = .{ v[6 * i + 3], v[6 * i + 4], v[6 * i + 5] };
    }
    s.updateAngles();
    if (m > 0 and o.project) {
        const phi = try a.alloc(f64, m);
        s.eval(t + h, phi, null, null);
        drift = nl.normInf(phi);
        _ = try s.assemble(t + h);
        try projectVelocity(a, s, t + h, inv_inertia);
    }
    return .{ .efforts = efforts, .drift = drift };
}

/// (J M⁻¹ Jᵀ) λ = b - J v；v += M⁻¹ Jᵀ λ（λ 是冲量）
fn solveImpulse(a: Allocator, s: *const System, jac: *const nl.Matrix, inv_inertia: []const [3][3]f64, v: []f64, b: []const f64, lambda: []f64) !void {
    const m = jac.rows;
    const n = jac.cols;
    // M⁻¹ Jᵀ（n × m）
    var minv_jt = try nl.Matrix.init(a, n, m);
    for (0..m) |r| for (s.bodies.items, 0..) |body, i| {
        const row = jac.row(r)[6 * i ..][0..6];
        // 向量的下标要编译期已知：转成数组再按运行时下标取
        const lin: [3]f64 = Vec3{ row[0], row[1], row[2] } / pose.splat(body.mass);
        const ang: [3]f64 = pose.mat3Mul(inv_inertia[i], .{ row[3], row[4], row[5] });
        for (0..3) |k| {
            minv_jt.ptr(6 * i + k, r).* = lin[k];
            minv_jt.ptr(6 * i + 3 + k, r).* = ang[k];
        }
    };
    var lhs = try nl.Matrix.init(a, m, m);
    for (0..m) |r| for (0..m) |c| {
        var sum: f64 = 0;
        for (0..n) |k| sum += jac.at(r, k) * minv_jt.at(k, c);
        lhs.ptr(r, c).* = sum;
    };
    const jv = try a.alloc(f64, m);
    jac.mulVec(v, jv);
    const rhs = try a.alloc(f64, m);
    for (rhs, b, jv) |*x, bb, j| x.* = bb - j;
    var mn = try nl.MinNorm.init(a, lhs, 1e-12);
    mn.solve(rhs, lambda);
    const dv = try a.alloc(f64, n);
    minv_jt.mulVec(lambda, dv);
    for (v, dv) |*x, d| x.* += d;
}

/// 速度投回 J v = -∂Φ/∂t（按质量加权：改动的动能最小）
fn projectVelocity(a: Allocator, s: *System, t: f64, inv_inertia: []const [3][3]f64) !void {
    const m = s.rowCount();
    const n = s.dofs();
    var jac = try nl.Matrix.init(a, m, n);
    const phi = try a.alloc(f64, 2 * m);
    s.eval(t, phi[0..m], &jac, phi[m..]);
    const b = phi[m..];
    for (b) |*x| x.* = -x.*;
    const v = try a.alloc(f64, n);
    for (s.bodies.items, 0..) |body, i| v[6 * i ..][0..6].* = .{ body.v[0], body.v[1], body.v[2], body.w[0], body.w[1], body.w[2] };
    const lambda = try a.alloc(f64, m);
    try solveImpulse(a, s, &jac, inv_inertia, v, b, lambda);
    for (s.bodies.items, 0..) |*body, i| {
        body.v = .{ v[6 * i], v[6 * i + 1], v[6 * i + 2] };
        body.w = .{ v[6 * i + 3], v[6 * i + 4], v[6 * i + 5] };
    }
}

// ─── 测试 ───

const testing = std.testing;

test "动力学：单摆（细杆末端的质点）小角度周期和 2π√(L/g) 一致，能量守恒，约束不漂移" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const l = 1.0;
    const theta0 = std.math.degreesToRadians(5.0);
    // 摆锤（质量 1、惯量很小）挂在原点下方 l 处，偏开 theta0；绕 y 轴的转动关节
    const bob = try s.addBody(.{ .mass = 1, .inertia = .{ .{ 1e-6, 0, 0 }, .{ 0, 1e-6, 0 }, .{ 0, 0, 1e-6 } }, .p = .{ l * @sin(theta0), 0, -l * @cos(theta0) } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = bob, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 1, 0 }), .frame_b = .at(.{ -l * @sin(theta0), 0, l * @cos(theta0) }, .{ 0, 1, 0 }) });
    try s.begin();
    const e0 = s.energy();
    const h = 1e-3;
    var t: f64 = 0;
    var crossings: [3]f64 = undefined;
    var nc: usize = 0;
    var prev_x = s.bodies.items[0].p[0];
    var max_drift: f64 = 0;
    while (t < 5 and nc < 3) : (t += h) {
        var st = try step(&s, t, h, .{});
        defer st.deinit(testing.allocator);
        max_drift = @max(max_drift, st.drift);
        const x = s.bodies.items[0].p[0];
        // 过最低点（x 变号）的时刻（线性插值）
        if ((prev_x > 0) != (x > 0)) {
            crossings[nc] = t + h * prev_x / (prev_x - x);
            nc += 1;
        }
        prev_x = x;
    }
    try testing.expectEqual(@as(usize, 3), nc);
    const period = crossings[2] - crossings[0];
    try testing.expectApproxEqRel(std.math.tau * @sqrt(l / 9.81), period, 5e-3);
    try testing.expectApproxEqRel(e0, s.energy(), 1e-2);
    try testing.expect(max_drift < 1e-4);
}

test "动力学：电机按恒定转速转一根水平伸出的杆，需要的力矩和重力矩 m g (L/2) cosθ 一致" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const l = 2.0;
    const mass = 3.0;
    // 均匀细杆，质心在 (l/2, 0, 0)，绕 y 轴的转动关节在原点
    const rod = try s.addBody(.{ .mass = mass, .inertia = .{ .{ 1e-3, 0, 0 }, .{ 0, mass * l * l / 12.0, 0 }, .{ 0, 0, mass * l * l / 12.0 } }, .p = .{ l / 2, 0, 0 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = rod, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 1, 0 }), .frame_b = .at(.{ -l / 2, 0, 0 }, .{ 0, 1, 0 }) });
    // 慢慢转（0.1 rad/s，惯性力可忽略）
    try s.addDriver(.{ .joint = 0, .motion = .{ .rate = 0.1 } });
    try s.begin();
    const h = 1e-3;
    var t: f64 = 0;
    while (t < 2) : (t += h) {
        var st = try step(&s, t, h, .{});
        defer st.deinit(testing.allocator);
        // 关节轴是 +y：杆绕 +y 转 θ 后质心在 (cosθ, 0, -sinθ)·l/2，重力矩绕 +y 是 +m g (l/2) cosθ（往 +θ 拉），驱动要给反向的
        const theta = s.jointCoordinates(0).angle - s.angle0.items[0];
        if (t > 0.1) try testing.expectApproxEqRel(-mass * 9.81 * (l / 2) * @cos(theta), st.efforts[0], 2e-2);
    }
}
