//! 前向自动微分的对偶数：值 + 对 n 个局部变量的梯度。约束的残差用它写一遍，雅可比自动得到，不用每种约束手推导数
//! （草图约束二十来种、装配的关节和关系也不少，手推容易错）。草图（cad.sketch，n = 8：两条线四个点）和
//! 多体（physics.multibody，n = 12：两个刚体各 6 个运动量）共用。
//!
//!   const D = dual.Dual(2);
//!   const x = D.variable(3, 0);  const y = D.variable(4, 1);
//!   const r = (dual.V2(D){ .x = x, .y = y }).length();   // r.v = 5，r.g = { 0.6, 0.8 }
const std = @import("std");

pub fn Dual(comptime n: usize) type {
    return struct {
        v: f64,
        g: [n]f64 = @splat(0),

        const Self = @This();
        pub const vars = n;

        pub fn c(x: f64) Self {
            return .{ .v = x };
        }
        /// 第 i 个局部变量
        pub fn variable(x: f64, i: usize) Self {
            var r: Self = .{ .v = x };
            r.g[i] = 1;
            return r;
        }

        pub fn add(a: Self, b: Self) Self {
            var r: Self = .{ .v = a.v + b.v };
            for (&r.g, a.g, b.g) |*o, x, y| o.* = x + y;
            return r;
        }
        pub fn sub(a: Self, b: Self) Self {
            var r: Self = .{ .v = a.v - b.v };
            for (&r.g, a.g, b.g) |*o, x, y| o.* = x - y;
            return r;
        }
        pub fn mul(a: Self, b: Self) Self {
            var r: Self = .{ .v = a.v * b.v };
            for (&r.g, a.g, b.g) |*o, x, y| o.* = x * b.v + a.v * y;
            return r;
        }
        pub fn div(a: Self, b: Self) Self {
            var r: Self = .{ .v = a.v / b.v };
            const inv2 = 1 / (b.v * b.v);
            for (&r.g, a.g, b.g) |*o, x, y| o.* = (x * b.v - a.v * y) * inv2;
            return r;
        }
        pub fn scale(a: Self, k: f64) Self {
            var r: Self = .{ .v = a.v * k };
            for (&r.g, a.g) |*o, x| o.* = x * k;
            return r;
        }
        pub fn neg(a: Self) Self {
            return a.scale(-1);
        }
        pub fn addC(a: Self, k: f64) Self {
            var r = a;
            r.v += k;
            return r;
        }
        pub fn subC(a: Self, k: f64) Self {
            return a.addC(-k);
        }
        pub fn sqrt(a: Self) Self {
            const s = @sqrt(a.v);
            var r: Self = .{ .v = s };
            const k = if (s > 0) 0.5 / s else 0;
            for (&r.g, a.g) |*o, x| o.* = x * k;
            return r;
        }
        pub fn sin(a: Self) Self {
            var r: Self = .{ .v = @sin(a.v) };
            const k = @cos(a.v);
            for (&r.g, a.g) |*o, x| o.* = x * k;
            return r;
        }
        pub fn cos(a: Self) Self {
            var r: Self = .{ .v = @cos(a.v) };
            const k = -@sin(a.v);
            for (&r.g, a.g) |*o, x| o.* = x * k;
            return r;
        }
        /// atan2(y, x)
        pub fn atan2(y: Self, x: Self) Self {
            var r: Self = .{ .v = std.math.atan2(y.v, x.v) };
            const den = x.v * x.v + y.v * y.v;
            const k = if (den > 0) 1 / den else 0;
            for (&r.g, y.g, x.g) |*o, dy, dx| o.* = (x.v * dy - y.v * dx) * k;
            return r;
        }
    };
}

/// 二维向量（对偶数）
pub fn V2(comptime D: type) type {
    return struct {
        x: D,
        y: D,

        const Self = @This();

        pub fn sub(a: Self, b: Self) Self {
            return .{ .x = a.x.sub(b.x), .y = a.y.sub(b.y) };
        }
        pub fn add(a: Self, b: Self) Self {
            return .{ .x = a.x.add(b.x), .y = a.y.add(b.y) };
        }
        pub fn scale(a: Self, k: f64) Self {
            return .{ .x = a.x.scale(k), .y = a.y.scale(k) };
        }
        pub fn dot(a: Self, b: Self) D {
            return a.x.mul(b.x).add(a.y.mul(b.y));
        }
        pub fn cross(a: Self, b: Self) D {
            return a.x.mul(b.y).sub(a.y.mul(b.x));
        }
        pub fn length(a: Self) D {
            return a.dot(a).sqrt();
        }
    };
}

/// 三维向量（对偶数）
pub fn V3(comptime D: type) type {
    return struct {
        x: D,
        y: D,
        z: D,

        const Self = @This();

        pub fn c(v: [3]f64) Self {
            return .{ .x = .c(v[0]), .y = .c(v[1]), .z = .c(v[2]) };
        }
        pub fn value(a: Self) [3]f64 {
            return .{ a.x.v, a.y.v, a.z.v };
        }
        pub fn add(a: Self, b: Self) Self {
            return .{ .x = a.x.add(b.x), .y = a.y.add(b.y), .z = a.z.add(b.z) };
        }
        pub fn sub(a: Self, b: Self) Self {
            return .{ .x = a.x.sub(b.x), .y = a.y.sub(b.y), .z = a.z.sub(b.z) };
        }
        pub fn scale(a: Self, k: f64) Self {
            return .{ .x = a.x.scale(k), .y = a.y.scale(k), .z = a.z.scale(k) };
        }
        pub fn mulS(a: Self, k: D) Self {
            return .{ .x = a.x.mul(k), .y = a.y.mul(k), .z = a.z.mul(k) };
        }
        pub fn dot(a: Self, b: Self) D {
            return a.x.mul(b.x).add(a.y.mul(b.y)).add(a.z.mul(b.z));
        }
        pub fn cross(a: Self, b: Self) Self {
            return .{
                .x = a.y.mul(b.z).sub(a.z.mul(b.y)),
                .y = a.z.mul(b.x).sub(a.x.mul(b.z)),
                .z = a.x.mul(b.y).sub(a.y.mul(b.x)),
            };
        }
        pub fn length(a: Self) D {
            return a.dot(a).sqrt();
        }
    };
}

test "对偶数：乘除、开方、atan2、三角函数的导数和解析式一致；三维叉积" {
    const t = std.testing;
    const D = Dual(3);
    const x = D.variable(3, 0);
    const y = D.variable(4, 1);
    const r = (V2(D){ .x = x, .y = y }).length();
    try t.expectApproxEqAbs(@as(f64, 5), r.v, 1e-15);
    try t.expectApproxEqAbs(@as(f64, 0.6), r.g[0], 1e-15);
    try t.expectApproxEqAbs(@as(f64, 0.8), r.g[1], 1e-15);
    const q = x.div(y);
    try t.expectApproxEqAbs(@as(f64, 0.25), q.g[0], 1e-15);
    try t.expectApproxEqAbs(@as(f64, -3.0 / 16.0), q.g[1], 1e-15);
    const a = D.atan2(y, x);
    try t.expectApproxEqAbs(@as(f64, -4.0 / 25.0), a.g[0], 1e-15);
    try t.expectApproxEqAbs(@as(f64, 3.0 / 25.0), a.g[1], 1e-15);
    const s = x.sin();
    try t.expectApproxEqAbs(@cos(@as(f64, 3)), s.g[0], 1e-15);
    // (x, y, z) × (1, 0, 0) = (0, z, -y)：对 z 的导数在 y 分量上是 1
    const z = D.variable(5, 2);
    const v: V3(D) = .{ .x = x, .y = y, .z = z };
    const w = v.cross(V3(D).c(.{ 1, 0, 0 }));
    try t.expectApproxEqAbs(@as(f64, 5), w.y.v, 1e-15);
    try t.expectApproxEqAbs(@as(f64, 1), w.y.g[2], 1e-15);
    try t.expectApproxEqAbs(@as(f64, -1), w.z.g[1], 1e-15);
}
