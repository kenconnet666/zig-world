//! 多体的姿态数学：位置（f64 向量）+ 四元数（w, x, y, z），和对偶数版本（约束残差对刚体运动量求导用）。
//! 刚体的微小运动用世界系的运动量 (δp, δθ)：p' = p + δp，q' = exp(δθ) ⊗ q（转动在左边乘：世界系的角速度）。
const std = @import("std");
const dual = @import("core").math.dual;

pub const Vec3 = @Vector(3, f64);
/// 四元数 (w, x, y, z)
pub const Quat = [4]f64;
pub const identity: Quat = .{ 1, 0, 0, 0 };

pub fn dot(a: Vec3, b: Vec3) f64 {
    return @reduce(.Add, a * b);
}

pub fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

pub fn len(a: Vec3) f64 {
    return @sqrt(dot(a, a));
}

pub fn splat(k: f64) Vec3 {
    return @splat(k);
}

pub fn mul(a: Quat, b: Quat) Quat {
    return .{
        a[0] * b[0] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3],
        a[0] * b[1] + a[1] * b[0] + a[2] * b[3] - a[3] * b[2],
        a[0] * b[2] - a[1] * b[3] + a[2] * b[0] + a[3] * b[1],
        a[0] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[0],
    };
}

pub fn conj(q: Quat) Quat {
    return .{ q[0], -q[1], -q[2], -q[3] };
}

pub fn normalize(q: Quat) Quat {
    const n = @sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    return .{ q[0] / n, q[1] / n, q[2] / n, q[3] / n };
}

/// 用四元数转一个向量：v + 2w (u × v) + 2 u × (u × v)
pub fn rotate(q: Quat, v: Vec3) Vec3 {
    const u: Vec3 = .{ q[1], q[2], q[3] };
    const t = cross(u, v) * splat(2);
    return v + t * splat(q[0]) + cross(u, t);
}

/// 转动向量（轴 × 角）的四元数
pub fn exp(w: Vec3) Quat {
    const a = len(w);
    if (a < 1e-12) return normalize(.{ 1, w[0] / 2, w[1] / 2, w[2] / 2 });
    const s = @sin(a / 2) / a;
    return .{ @cos(a / 2), w[0] * s, w[1] * s, w[2] * s };
}

/// exp 的逆：四元数的转动向量（取短的那一边，角度在 [0, π]）
pub fn log(q0: Quat) Vec3 {
    const q = if (q0[0] < 0) Quat{ -q0[0], -q0[1], -q0[2], -q0[3] } else q0;
    const u: Vec3 = .{ q[1], q[2], q[3] };
    const s = len(u);
    if (s < 1e-12) return u * splat(2);
    return u * splat(2 * std.math.atan2(s, q[0]) / s);
}

/// 绕轴（单位向量）转 angle 弧度
pub fn axisAngle(axis: Vec3, angle: f64) Quat {
    const s = @sin(angle / 2);
    return .{ @cos(angle / 2), axis[0] * s, axis[1] * s, axis[2] * s };
}

/// 把 from 转到 to 的最小转动（都是单位向量）
pub fn fromTo(from: Vec3, to: Vec3) Quat {
    const d = dot(from, to);
    if (d > 1 - 1e-12) return identity;
    if (d < -1 + 1e-12) {
        // 反向：绕任意一个和 from 垂直的轴转半圈
        var axis = cross(from, .{ 1, 0, 0 });
        if (len(axis) < 1e-6) axis = cross(from, .{ 0, 1, 0 });
        axis = axis / splat(len(axis));
        return .{ 0, axis[0], axis[1], axis[2] };
    }
    const c = cross(from, to);
    return normalize(.{ 1 + d, c[0], c[1], c[2] });
}

/// 三根单位正交轴（转动后的 x、y、z，右手）对应的转动（Shepperd：按迹和对角线最大的那项开方，数值稳）
pub fn fromAxes(x: Vec3, y: Vec3, z: Vec3) Quat {
    // 矩阵的列是 x、y、z：m[r][c]
    const m00 = x[0];
    const m11 = y[1];
    const m22 = z[2];
    const tr = m00 + m11 + m22;
    if (tr > 0) {
        const s = @sqrt(tr + 1) * 2;
        return normalize(.{ s / 4, (y[2] - z[1]) / s, (z[0] - x[2]) / s, (x[1] - y[0]) / s });
    }
    if (m00 > m11 and m00 > m22) {
        const s = @sqrt(1 + m00 - m11 - m22) * 2;
        return normalize(.{ (y[2] - z[1]) / s, s / 4, (y[0] + x[1]) / s, (z[0] + x[2]) / s });
    }
    if (m11 > m22) {
        const s = @sqrt(1 + m11 - m00 - m22) * 2;
        return normalize(.{ (z[0] - x[2]) / s, (y[0] + x[1]) / s, s / 4, (z[1] + y[2]) / s });
    }
    const s = @sqrt(1 + m22 - m00 - m11) * 2;
    return normalize(.{ (x[1] - y[0]) / s, (z[0] + x[2]) / s, (z[1] + y[2]) / s, s / 4 });
}

test "转动：三根轴换回四元数（迹为正、各条对角线最大的四种情况）" {
    const cases = [_]Quat{ identity, axisAngle(.{ 1, 0, 0 }, 3), axisAngle(.{ 0, 1, 0 }, 3), axisAngle(.{ 0, 0, 1 }, 3), normalize(.{ 0.3, -0.5, 0.7, 0.2 }) };
    for (cases) |q| {
        const r = fromAxes(rotate(q, .{ 1, 0, 0 }), rotate(q, .{ 0, 1, 0 }), rotate(q, .{ 0, 0, 1 }));
        const v: Vec3 = .{ 0.3, -1.2, 2.5 };
        const d = rotate(r, v) - rotate(q, v);
        try std.testing.expect(len(d) < 1e-12);
    }
}

/// 3×3 矩阵（行主序）乘向量
pub fn mat3Mul(m: [3][3]f64, v: Vec3) Vec3 {
    return .{ dot(m[0], v), dot(m[1], v), dot(m[2], v) };
}

/// 四元数的旋转矩阵
pub fn matrix(q: Quat) [3][3]f64 {
    const x = rotate(q, .{ 1, 0, 0 });
    const y = rotate(q, .{ 0, 1, 0 });
    const z = rotate(q, .{ 0, 0, 1 });
    return .{ .{ x[0], y[0], z[0] }, .{ x[1], y[1], z[1] }, .{ x[2], y[2], z[2] } };
}

/// 本体系的惯量转到世界系：R I Rᵀ
pub fn worldInertia(q: Quat, local: [3][3]f64) [3][3]f64 {
    const r = matrix(q);
    var out: [3][3]f64 = undefined;
    for (0..3) |i| for (0..3) |j| {
        var s: f64 = 0;
        for (0..3) |k| for (0..3) |l| {
            s += r[i][k] * local[k][l] * r[j][l];
        };
        out[i][j] = s;
    };
    return out;
}

/// 3×3 矩阵求逆（对称正定的惯量；奇异时返回零矩阵）
pub fn inverse3(m: [3][3]f64) [3][3]f64 {
    const det = m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
    if (@abs(det) < 1e-300) return .{ .{ 0, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 0 } };
    const k = 1 / det;
    return .{
        .{ (m[1][1] * m[2][2] - m[1][2] * m[2][1]) * k, (m[0][2] * m[2][1] - m[0][1] * m[2][2]) * k, (m[0][1] * m[1][2] - m[0][2] * m[1][1]) * k },
        .{ (m[1][2] * m[2][0] - m[1][0] * m[2][2]) * k, (m[0][0] * m[2][2] - m[0][2] * m[2][0]) * k, (m[0][2] * m[1][0] - m[0][0] * m[1][2]) * k },
        .{ (m[1][0] * m[2][1] - m[1][1] * m[2][0]) * k, (m[0][1] * m[2][0] - m[0][0] * m[2][1]) * k, (m[0][0] * m[1][1] - m[0][1] * m[1][0]) * k },
    };
}

/// 约束残差用的对偶数：两个刚体各 6 个运动量
pub const D = dual.Dual(12);
pub const V = dual.V3(D);
pub const DQuat = [4]D;

pub fn dquat(q: Quat) DQuat {
    return .{ .c(q[0]), .c(q[1]), .c(q[2]), .c(q[3]) };
}

pub fn dmul(a: DQuat, b: DQuat) DQuat {
    return .{
        a[0].mul(b[0]).sub(a[1].mul(b[1])).sub(a[2].mul(b[2])).sub(a[3].mul(b[3])),
        a[0].mul(b[1]).add(a[1].mul(b[0])).add(a[2].mul(b[3])).sub(a[3].mul(b[2])),
        a[0].mul(b[2]).sub(a[1].mul(b[3])).add(a[2].mul(b[0])).add(a[3].mul(b[1])),
        a[0].mul(b[3]).add(a[1].mul(b[2])).sub(a[2].mul(b[1])).add(a[3].mul(b[0])),
    };
}

pub fn drotate(q: DQuat, v: V) V {
    const u: V = .{ .x = q[1], .y = q[2], .z = q[3] };
    const t = u.cross(v).scale(2);
    return v.add(t.mulS(q[0])).add(u.cross(t));
}

/// 刚体姿态加上运动量变量（第 base 个起的 6 个）后的对偶姿态：p + δp，(1 + ½(0, δθ)) ⊗ q（一阶精确）
pub fn perturbed(p: Vec3, q: Quat, base: ?usize) struct { p: V, q: DQuat } {
    const b = base orelse return .{ .p = V.c(p), .q = dquat(q) };
    const dp: V = .{ .x = D.variable(p[0], b), .y = D.variable(p[1], b + 1), .z = D.variable(p[2], b + 2) };
    const w: DQuat = .{ D.c(0), D.variable(0, b + 3).scale(0.5), D.variable(0, b + 4).scale(0.5), D.variable(0, b + 5).scale(0.5) };
    const dq = dmul(w, dquat(q));
    return .{ .p = dp, .q = .{ dq[0].addC(q[0]), dq[1].addC(q[1]), dq[2].addC(q[2]), dq[3].addC(q[3]) } };
}

test "姿态：转动、指数、最小转动、世界惯量" {
    const t = std.testing;
    const q = axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0);
    const v = rotate(q, .{ 1, 0, 0 });
    try t.expectApproxEqAbs(@as(f64, 1), v[1], 1e-12);
    const e = exp(.{ 0, 0, std.math.pi / 2.0 });
    for (q, e) |a, b| try t.expectApproxEqAbs(a, b, 1e-12);
    const f = fromTo(.{ 0, 0, 1 }, .{ 0, 1, 0 });
    const z = rotate(f, .{ 0, 0, 1 });
    try t.expectApproxEqAbs(@as(f64, 1), z[1], 1e-12);
    const iw = worldInertia(q, .{ .{ 1, 0, 0 }, .{ 0, 2, 0 }, .{ 0, 0, 3 } });
    try t.expectApproxEqAbs(@as(f64, 2), iw[0][0], 1e-12);
    try t.expectApproxEqAbs(@as(f64, 1), iw[1][1], 1e-12);
    const inv = inverse3(iw);
    try t.expectApproxEqAbs(@as(f64, 0.5), inv[0][0], 1e-12);
    // 对偶的转动：对 δθz 的导数 = ez × v
    const pp = perturbed(.{ 0, 0, 0 }, identity, 0);
    const r = drotate(pp.q, V.c(.{ 1, 0, 0 }));
    try t.expectApproxEqAbs(@as(f64, 1), r.y.g[5], 1e-12);
}
