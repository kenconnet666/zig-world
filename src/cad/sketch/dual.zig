//! 前向自动微分的对偶数：值 + 对（最多 8 个）局部变量的梯度。约束的残差用它写一遍，雅可比自动得到，
//! 不用每种约束手推导数（手推容易错，草图约束有二十来种）。
const std = @import("std");

/// 一个约束最多牵涉的参数个数（两条线 = 4 个点 = 8 个坐标）
pub const max_vars = 8;

pub const D = struct {
    v: f64,
    g: [max_vars]f64 = @splat(0),

    pub fn c(x: f64) D {
        return .{ .v = x };
    }
    /// 第 i 个局部变量
    pub fn variable(x: f64, i: usize) D {
        var r: D = .{ .v = x };
        r.g[i] = 1;
        return r;
    }

    pub fn add(a: D, b: D) D {
        var r: D = .{ .v = a.v + b.v };
        for (&r.g, a.g, b.g) |*o, x, y| o.* = x + y;
        return r;
    }
    pub fn sub(a: D, b: D) D {
        var r: D = .{ .v = a.v - b.v };
        for (&r.g, a.g, b.g) |*o, x, y| o.* = x - y;
        return r;
    }
    pub fn mul(a: D, b: D) D {
        var r: D = .{ .v = a.v * b.v };
        for (&r.g, a.g, b.g) |*o, x, y| o.* = x * b.v + a.v * y;
        return r;
    }
    pub fn div(a: D, b: D) D {
        var r: D = .{ .v = a.v / b.v };
        const inv2 = 1 / (b.v * b.v);
        for (&r.g, a.g, b.g) |*o, x, y| o.* = (x * b.v - a.v * y) * inv2;
        return r;
    }
    pub fn scale(a: D, k: f64) D {
        var r: D = .{ .v = a.v * k };
        for (&r.g, a.g) |*o, x| o.* = x * k;
        return r;
    }
    pub fn neg(a: D) D {
        return a.scale(-1);
    }
    pub fn subC(a: D, k: f64) D {
        var r = a;
        r.v -= k;
        return r;
    }
    pub fn sqrt(a: D) D {
        const s = @sqrt(a.v);
        var r: D = .{ .v = s };
        const k = if (s > 0) 0.5 / s else 0;
        for (&r.g, a.g) |*o, x| o.* = x * k;
        return r;
    }
    /// atan2(y, x)
    pub fn atan2(y: D, x: D) D {
        var r: D = .{ .v = std.math.atan2(y.v, x.v) };
        const den = x.v * x.v + y.v * y.v;
        const k = if (den > 0) 1 / den else 0;
        for (&r.g, y.g, x.g) |*o, dy, dx| o.* = (x.v * dy - y.v * dx) * k;
        return r;
    }
};

/// 二维向量（对偶数）
pub const V2 = struct {
    x: D,
    y: D,

    pub fn sub(a: V2, b: V2) V2 {
        return .{ .x = a.x.sub(b.x), .y = a.y.sub(b.y) };
    }
    pub fn add(a: V2, b: V2) V2 {
        return .{ .x = a.x.add(b.x), .y = a.y.add(b.y) };
    }
    pub fn scale(a: V2, k: f64) V2 {
        return .{ .x = a.x.scale(k), .y = a.y.scale(k) };
    }
    pub fn dot(a: V2, b: V2) D {
        return a.x.mul(b.x).add(a.y.mul(b.y));
    }
    pub fn cross(a: V2, b: V2) D {
        return a.x.mul(b.y).sub(a.y.mul(b.x));
    }
    pub fn length(a: V2) D {
        return a.dot(a).sqrt();
    }
};

test "对偶数：乘除、开方、atan2 的导数和解析式一致" {
    const t = std.testing;
    const x = D.variable(3, 0);
    const y = D.variable(4, 1);
    const r = (V2{ .x = x, .y = y }).length();
    try t.expectApproxEqAbs(@as(f64, 5), r.v, 1e-15);
    try t.expectApproxEqAbs(@as(f64, 0.6), r.g[0], 1e-15);
    try t.expectApproxEqAbs(@as(f64, 0.8), r.g[1], 1e-15);
    const q = x.div(y);
    try t.expectApproxEqAbs(@as(f64, 0.25), q.g[0], 1e-15);
    try t.expectApproxEqAbs(@as(f64, -3.0 / 16.0), q.g[1], 1e-15);
    const a = D.atan2(y, x);
    try t.expectApproxEqAbs(@as(f64, -4.0 / 25.0), a.g[0], 1e-15);
    try t.expectApproxEqAbs(@as(f64, 3.0 / 25.0), a.g[1], 1e-15);
}
