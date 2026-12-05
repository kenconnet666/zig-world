//! 几何的基础：容差、参数范围、齐次坐标、导数数组（曲线 / 曲面的各阶导数和有理化）、牛顿法，
//! 以及曲线 / 曲面接口的默认实现。
//!
//! 曲线是有这些方法的任何类型（truck 的 `ParametricCurve`，这里是编译期鸭子类型，见 docs/design/cad.md §3.2）：
//! `subs(t) P`、`der(t) V`、`der2(t) V`、`derN(n, t) V`，可选 `range() Range`（默认无界）、`period() ?f64`（默认 null）。
//! 曲面：`subs(u, v)`、`uder`、`vder`、`uuder`、`uvder`、`vvder`、`derMn(m, n, u, v)`，可选 `range() [2]Range`、`uPeriod` / `vPeriod`。
//! 类型自己有 `ders` / `front` / `back` / `normal` 等同名 `pub fn` 时下面的默认实现转去调它的。
//!
//! 移植自 truck 94a2088 truck-base/src/{tolerance,ders,newton,cgmath_extend_traits}.rs、
//! truck-geotrait/src/traits/{curve,surface,mod}.rs（Apache-2.0）。
//! 自己定的：参数范围是 `[2]f64`，无界用 ±inf（truck 用 `Bound`；它的 `Excluded` 只出现在周期曲线的右端，由 `period` 表达）。
const std = @import("std");

/// 全局容差（长度、参数）
pub const tolerance = 1.0e-6;
/// 平方量级的容差
pub const tolerance2 = tolerance * tolerance;

/// a、b 每个分量相差不超过 tol（标量、向量、数组、导数数组都行；同 cgmath 的 `abs_diff_eq`）
pub fn nearTol(a: anytype, b: @TypeOf(a), tol: f64) bool {
    const T = @TypeOf(a);
    switch (@typeInfo(T)) {
        .float, .comptime_float => return @abs(a - b) <= tol,
        .vector => return @reduce(.And, @abs(a - b) <= @as(T, @splat(tol))),
        .array => {
            for (a, b) |x, y| if (!nearTol(x, y, tol)) return false;
            return true;
        },
        .@"struct" => return a.nearTol(b, tol),
        else => @compileError("near: unsupported type " ++ @typeName(T)),
    }
}

pub fn near(a: anytype, b: @TypeOf(a)) bool {
    return nearTol(a, b, tolerance);
}

pub fn near2(a: anytype, b: @TypeOf(a)) bool {
    return nearTol(a, b, tolerance2);
}

pub fn soSmall(a: anytype) bool {
    return near(a, zero(@TypeOf(a)));
}

pub fn soSmall2(a: anytype) bool {
    return near2(a, zero(@TypeOf(a)));
}

pub fn zero(comptime T: type) T {
    return switch (@typeInfo(T)) {
        .float, .comptime_float => 0,
        .vector => @splat(0),
        else => @compileError("zero: unsupported type " ++ @typeName(T)),
    };
}

/// 标量乘向量（或标量）：`v * s` 对 `@Vector` 要先 splat
pub inline fn mulS(v: anytype, s: f64) @TypeOf(v) {
    return if (@typeInfo(@TypeOf(v)) == .vector) v * @as(@TypeOf(v), @splat(s)) else v * s;
}

pub inline fn divS(v: anytype, s: f64) @TypeOf(v) {
    return if (@typeInfo(@TypeOf(v)) == .vector) v / @as(@TypeOf(v), @splat(s)) else v / s;
}

/// 差不多是 0 时得 0，否则得倒数（节点重复时基函数递推里的 0/0 当 0）
pub fn invOrZero(delta: f64) f64 {
    return if (@abs(delta) <= tolerance) 0 else 1 / delta;
}

/// |a - b|²（标量也行）
pub inline fn dist2(a: anytype, b: @TypeOf(a)) f64 {
    const d = a - b;
    return if (@typeInfo(@TypeOf(a)) == .vector) @reduce(.Add, d * d) else d * d;
}

// ─── 确定性哈希：细分、拟合时用它在区间里取「看起来随机」但可复现的检查点（truck-base hash.rs） ───

fn mix64(x0: u64) u64 {
    var x = x0;
    x ^= x >> 30;
    x *%= 0xbf58_476d_1ce4_e5b9;
    x ^= x >> 27;
    x *%= 0x94d0_49bb_1331_11eb;
    return x ^ (x >> 31);
}

fn floatBits(v: f64) u64 {
    if (v == 0) return 0;
    if (std.math.isNan(v)) return 0x7ff8_0000_0000_0000;
    return @bitCast(v);
}

fn hashValue(values: []const f64, channel: u64) f64 {
    var state: u64 = 0x9e37_79b9_7f4a_7c15 ^ (channel *% 0xd1b5_4a32_d192_ed03);
    for (values, 0..) |v, i| {
        const lane = @as(u64, i) *% 0x9e37_79b9_7f4a_7c15;
        state = mix64(state ^ mix64(floatBits(v) ^ lane));
    }
    return @as(f64, @floatFromInt(mix64(state) >> 11)) * (1.0 / @as(f64, @floatFromInt(@as(u64, 1) << 53)));
}

fn hashInput(gen: anytype) [if (@typeInfo(@TypeOf(gen)) == .vector) @typeInfo(@TypeOf(gen)).vector.len else 1]f64 {
    return if (@typeInfo(@TypeOf(gen)) == .vector) gen else .{gen};
}

/// 点（或标量）→ [0, 1) 的确定性伪随机数
pub fn hash1(gen: anytype) f64 {
    const a = hashInput(gen);
    return hashValue(&a, 0);
}

pub fn hash2(gen: anytype) [2]f64 {
    const a = hashInput(gen);
    return .{ hashValue(&a, 0), hashValue(&a, 1) };
}

/// 由点确定的一个单位向量（球面上均匀）
pub fn takeOneUnit(gen: anytype) @Vector(3, f64) {
    const u = hash2(gen);
    const theta = 2 * std.math.pi * u[0];
    const z = 2 * u[1] - 1;
    const r = @sqrt(1 - z * z);
    return .{ r * @cos(theta), r * @sin(theta), z };
}

// ─── 稠密线性方程组（插值、最小二乘） ───

/// 解 A x = b：A 是 n×n 行主序（会被改写），b 的元素是向量（每个分量一组右端，一次消元全解），结果写回 b。
/// 部分主元（truck 的高斯消元不选主元，对角为 0 就失败；自己定的：选主元更稳）。奇异时返回 false
pub fn gaussSolve(comptime P: type, n: usize, a: []f64, b: []P) bool {
    for (0..n) |col| {
        var piv = col;
        for (col + 1..n) |r| if (@abs(a[r * n + col]) > @abs(a[piv * n + col])) {
            piv = r;
        };
        if (@abs(a[piv * n + col]) < 1e-300) return false;
        if (piv != col) {
            for (0..n) |c| std.mem.swap(f64, &a[col * n + c], &a[piv * n + c]);
            std.mem.swap(P, &b[col], &b[piv]);
        }
        for (col + 1..n) |r| {
            const f = a[r * n + col] / a[col * n + col];
            if (f == 0) continue;
            for (col..n) |c| a[r * n + c] -= f * a[col * n + c];
            b[r] -= mulS(b[col], f);
        }
    }
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        var s = b[i];
        for (i + 1..n) |c| s -= mulS(b[c], a[i * n + c]);
        b[i] = divS(s, a[i * n + i]);
    }
    return true;
}

// ─── 参数范围 ───

/// 参数范围 `[起, 止]`，无界的一端是 ±inf
pub const Range = [2]f64;
pub const unbounded: Range = .{ -std.math.inf(f64), std.math.inf(f64) };

pub fn isBounded(r: Range) bool {
    return std.math.isFinite(r[0]) and std.math.isFinite(r[1]);
}

// ─── 齐次坐标（NURBS 的控制点 `(w x, w y, w z, w)`） ───

/// 齐次坐标对应的点的类型（少一维）
pub fn Truncated(comptime V: type) type {
    return @Vector(@typeInfo(V).vector.len - 1, f64);
}

/// 前 n-1 个分量
pub inline fn truncate(v: anytype) Truncated(@TypeOf(v)) {
    const n = @typeInfo(@TypeOf(v)).vector.len;
    const mask = comptime blk: {
        var m: [n - 1]i32 = undefined;
        for (&m, 0..) |*x, i| x.* = @intCast(i);
        break :blk m;
    };
    return @shuffle(f64, v, undefined, mask);
}

/// 最后一个分量（权重）
pub inline fn weight(v: anytype) f64 {
    return v[@typeInfo(@TypeOf(v)).vector.len - 1];
}

/// 投影到权重 1 的平面：齐次坐标 → 点
pub inline fn toPoint(v: anytype) Truncated(@TypeOf(v)) {
    return divS(truncate(v), weight(v));
}

/// 点和权重 → 齐次坐标 `(w p, w)`
pub inline fn fromPoint(p: anytype, w: f64) @Vector(@typeInfo(@TypeOf(p)).vector.len + 1, f64) {
    const n = @typeInfo(@TypeOf(p)).vector.len;
    var a: [n + 1]f64 = undefined;
    const q: [n]f64 = mulS(p, w);
    a[0..n].* = q;
    a[n] = w;
    return a;
}

// ─── 导数数组 ───

/// 保证能算的最高导数阶数
pub const max_der_order = 10;

/// 曲线在一点的 0～max_order 阶导数（truck 的 `CurveDers`）
pub fn Ders(comptime V: type) type {
    return struct {
        const Self = @This();
        array: [max_der_order + 1]V = @splat(zero(V)),
        max_order: usize = 0,

        pub fn init(max_order: usize) Self {
            std.debug.assert(max_order <= max_der_order);
            return .{ .max_order = max_order };
        }

        /// 从 0 阶起的切片（长度 1～max_der_order+1）
        pub fn fromSlice(values: []const V) Self {
            std.debug.assert(values.len > 0 and values.len <= max_der_order + 1);
            var d: Self = .{ .max_order = values.len - 1 };
            @memcpy(d.array[0..values.len], values);
            return d;
        }

        pub fn slice(d: *const Self) []const V {
            return d.array[0 .. d.max_order + 1];
        }

        pub fn push(d: *Self, v: V) void {
            d.max_order += 1;
            d.array[d.max_order] = v;
        }

        /// 导函数的导数数组（去掉 0 阶、各阶前移）
        pub fn der(d: Self) Self {
            var r: Self = .{ .max_order = d.max_order - 1 };
            @memcpy(r.array[0..max_der_order], d.array[1..]);
            return r;
        }

        pub fn scaled(d: Self, s: f64) Self {
            var r = d;
            for (r.array[0 .. r.max_order + 1]) |*v| v.* = mulS(v.*, s);
            return r;
        }

        pub fn nearTol(a: Self, b: Self, tol: f64) bool {
            if (a.max_order != b.max_order) return false;
            for (a.array[0 .. a.max_order + 1], b.array[0 .. b.max_order + 1]) |x, y| {
                if (!@import("base.zig").nearTol(x, y, tol)) return false;
            }
            return true;
        }

        /// 齐次曲线投影后的各阶导数（有理曲线的 Leibniz 公式，The NURBS Book A4.2）
        pub fn ratDers(d: Self) Ders(Truncated(V)) {
            const P = Truncated(V);
            var r: Ders(P) = .{ .max_order = d.max_order };
            ratDersInto(V, d.slice(), r.array[0 .. d.max_order + 1]);
            return r;
        }

        /// 向量曲线的长度 |c(t)| 的各阶导数
        pub fn absDers(d: Self) Ders(f64) {
            var r: Ders(f64) = .{ .max_order = d.max_order };
            const e = &r.array;
            e[0] = @sqrt(dotAny(d.array[0], d.array[0]));
            for (1..d.max_order + 1) |m| {
                var c: usize = 1;
                var sum: f64 = 0;
                for (0..m) |i| {
                    const x = dotAny(d.array[i + 1], d.array[m - 1 - i]);
                    const y = e[i + 1] * e[m - 1 - i];
                    sum += (x - y) * @as(f64, @floatFromInt(c));
                    c = c * (m - 1 - i) / (i + 1);
                }
                e[m] = sum / e[0];
            }
            return r;
        }

        /// 两个函数的「乘积」`f(a, b)`（双线性）的 order 阶导数：Δⁿ(a·b) = Σ C(n,i) a⁽ⁱ⁾·b⁽ⁿ⁻ⁱ⁾
        pub fn combinatorialDer(d: Self, other: anytype, comptime f: anytype, order: usize) @TypeOf(f(d.array[0], other.array[0])) {
            const U = @TypeOf(f(d.array[0], other.array[0]));
            var c: usize = 1;
            var sum = zero(U);
            for (0..order + 1) |i| {
                const cm: f64 = @floatFromInt(c);
                c = c * (order - i) / (i + 1);
                sum += mulS(f(d.array[i], other.array[order - i]), cm);
            }
            return sum;
        }

        pub fn combinatorialDers(d: Self, other: anytype, comptime f: anytype) Ders(@TypeOf(f(d.array[0], other.array[0]))) {
            const U = @TypeOf(f(d.array[0], other.array[0]));
            var r: Ders(U) = .{ .max_order = @min(d.max_order, other.max_order) };
            for (0..r.max_order + 1) |n| r.array[n] = d.combinatorialDer(other, f, n);
            return r;
        }
    };
}

fn dotAny(a: anytype, b: @TypeOf(a)) f64 {
    return if (@typeInfo(@TypeOf(a)) == .vector) @reduce(.Add, a * b) else a * b;
}

/// 齐次曲线的导数 `ders` → 投影后的导数写进 `evals`（长度至少一样）
pub fn ratDersInto(comptime V: type, ds: []const V, evals: []Truncated(V)) void {
    std.debug.assert(evals.len >= ds.len);
    // c⁽ⁱ⁾ = (A⁽ⁱ⁾ - Σ_{j<i} C(i,j) w⁽ⁱ⁻ʲ⁾ c⁽ʲ⁾) / w
    for (0..ds.len) |i| {
        var sum = zero(Truncated(V));
        var c: usize = 1; // C(i, j)
        for (0..i) |j| {
            sum += mulS(evals[j], weight(ds[i - j]) * @as(f64, @floatFromInt(c)));
            c = c * (i - j) / (j + 1);
        }
        evals[i] = divS(truncate(ds[i]) - sum, weight(ds[0]));
    }
}

/// 齐次曲线投影后的最高阶导数（`ders` 从 0 阶到 n 阶）
pub fn ratDer(comptime V: type, ds: []const V) Truncated(V) {
    var evals: [max_der_order + 1]Truncated(V) = undefined;
    ratDersInto(V, ds, evals[0..ds.len]);
    return evals[ds.len - 1];
}

/// 曲面在一点的偏导数 ∂^(m+n) S / ∂u^m ∂v^n（m + n ≤ max_order；truck 的 `SurfaceDers`）
pub fn SurfaceDers(comptime V: type) type {
    return struct {
        const Self = @This();
        array: [max_der_order + 1][max_der_order + 1]V = @splat(@splat(zero(V))),
        max_order: usize = 0,

        pub fn init(max_order: usize) Self {
            std.debug.assert(max_order <= max_der_order);
            return .{ .max_order = max_order };
        }

        pub fn at(d: *const Self, m: usize, n: usize) V {
            return d.array[m][n];
        }

        pub fn nearTol(a: Self, b: Self, tol: f64) bool {
            if (a.max_order != b.max_order) return false;
            for (0..a.max_order + 1) |m| for (0..a.max_order + 1 - m) |n| {
                if (!@import("base.zig").nearTol(a.array[m][n], b.array[m][n], tol)) return false;
            };
            return true;
        }

        /// 齐次曲面投影后的偏导数（The NURBS Book A4.4）
        pub fn ratDers(d: Self) SurfaceDers(Truncated(V)) {
            const P = Truncated(V);
            var r: SurfaceDers(P) = .{ .max_order = d.max_order };
            const e = &r.array;
            const w00 = weight(d.array[0][0]);
            for (0..d.max_order + 1) |m| for (0..d.max_order + 1 - m) |n| {
                var sum = zero(P);
                var c0: usize = 1;
                for (0..m + 1) |i| {
                    var c1: usize = 1;
                    for (0..n + 1) |j| {
                        // 未知的 e[m][n] 本身不计入（它的系数是 w00，放在左边除掉）
                        if (!(i == m and j == n)) sum += mulS(e[i][j], weight(d.array[m - i][n - j]) * @as(f64, @floatFromInt(c0 * c1)));
                        c1 = c1 * (n - j) / (j + 1);
                    }
                    c0 = c0 * (m - i) / (i + 1);
                }
                e[m][n] = divS(truncate(d.array[m][n]) - sum, w00);
            };
            return r;
        }
    };
}

/// 复合函数 S(u(t), v(t)) 的 0～n 阶导数：sd 是 S 在 (u0, v0) 的偏导数，cd 是 (u, v)(t) 的导数（cd[0] = (u0, v0)）。
/// 做法（自己定的，和 truck 的 Faà di Bruno 组合枚举结果一样、代码短）：截断泰勒级数相乘——
/// Δu、Δv 的泰勒系数求幂，S(c(t)) = Σ Sₘₙ / (m! n!) Δuᵐ Δvⁿ，再按 k! 换回导数
pub fn compositeDers(comptime V: type, sd: SurfaceDers(V), cd: Ders(@Vector(2, f64))) Ders(V) {
    const N = @min(sd.max_order, cd.max_order);
    const L = max_der_order + 1;
    var fact: [L]f64 = undefined;
    fact[0] = 1;
    for (1..L) |i| fact[i] = fact[i - 1] * @as(f64, @floatFromInt(i));
    // pu[m][k]：(Δu)^m 的 t^k 系数；pv 同理
    var pu: [L][L]f64 = @splat(@splat(0));
    var pv: [L][L]f64 = @splat(@splat(0));
    pu[0][0] = 1;
    pv[0][0] = 1;
    for (1..N + 1) |m| for (0..N + 1) |k| {
        var su: f64 = 0;
        var sv: f64 = 0;
        for (1..k + 1) |j| {
            su += pu[m - 1][k - j] * cd.array[j][0] / fact[j];
            sv += pv[m - 1][k - j] * cd.array[j][1] / fact[j];
        }
        pu[m][k] = su;
        pv[m][k] = sv;
    };
    var r: Ders(V) = .{ .max_order = N };
    for (0..N + 1) |k| {
        var sum = zero(V);
        for (0..k + 1) |m| for (0..k + 1 - m) |n| {
            // (Δu)^m (Δv)^n 的 t^k 系数
            var c: f64 = 0;
            for (0..k + 1) |i| c += pu[m][i] * pv[n][k - i];
            if (c != 0) sum += mulS(sd.array[m][n], c / (fact[m] * fact[n]));
        };
        r.array[k] = mulS(sum, fact[k]);
    }
    return r;
}

// ─── 曲线 / 曲面接口的默认实现 ───

fn Deref(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .pointer => |p| p.child,
        else => T,
    };
}

/// 曲线的导数向量类型
pub fn CurveVector(comptime C: type) type {
    return @typeInfo(@TypeOf(Deref(C).der)).@"fn".return_type.?;
}

pub fn range(curve: anytype) Range {
    return if (@hasDecl(Deref(@TypeOf(curve)), "range")) curve.range() else unbounded;
}

pub fn period(curve: anytype) ?f64 {
    return if (@hasDecl(Deref(@TypeOf(curve)), "period")) curve.period() else null;
}

/// 0～n 阶导数
pub fn ders(curve: anytype, n: usize, t: f64) Ders(CurveVector(@TypeOf(curve))) {
    if (@hasDecl(Deref(@TypeOf(curve)), "ders")) return curve.ders(n, t);
    var d: Ders(CurveVector(@TypeOf(curve))) = .init(n);
    for (0..n + 1) |i| d.array[i] = curve.derN(i, t);
    return d;
}

/// 有界曲线的起点 / 终点
pub fn front(curve: anytype) @TypeOf(curve.subs(0)) {
    if (@hasDecl(Deref(@TypeOf(curve)), "front")) return curve.front();
    return curve.subs(range(curve)[0]);
}

pub fn back(curve: anytype) @TypeOf(curve.subs(0)) {
    if (@hasDecl(Deref(@TypeOf(curve)), "back")) return curve.back();
    return curve.subs(range(curve)[1]);
}

pub fn surfaceRange(surface: anytype) [2]Range {
    return if (@hasDecl(Deref(@TypeOf(surface)), "range")) surface.range() else .{ unbounded, unbounded };
}

/// 曲面 u / v 方向的周期（没有就是 null）
pub fn uPeriod(surface: anytype) ?f64 {
    return if (@hasDecl(Deref(@TypeOf(surface)), "uPeriod")) surface.uPeriod() else null;
}

pub fn vPeriod(surface: anytype) ?f64 {
    return if (@hasDecl(Deref(@TypeOf(surface)), "vPeriod")) surface.vPeriod() else null;
}

pub fn SurfaceVector(comptime S: type) type {
    return @typeInfo(@TypeOf(Deref(S).uder)).@"fn".return_type.?;
}

/// m + n ≤ max_order 的全部偏导数
pub fn surfaceDers(surface: anytype, max_order: usize, u: f64, v: f64) SurfaceDers(SurfaceVector(@TypeOf(surface))) {
    if (@hasDecl(Deref(@TypeOf(surface)), "ders")) return surface.ders(max_order, u, v);
    var d: SurfaceDers(SurfaceVector(@TypeOf(surface))) = .init(max_order);
    for (0..max_order + 1) |m| for (0..max_order + 1 - m) |n| {
        d.array[m][n] = surface.derMn(m, n, u, v);
    };
    return d;
}

/// 三维曲面的单位法线 uder × vder
pub fn normal(surface: anytype, u: f64, v: f64) @Vector(3, f64) {
    if (@hasDecl(Deref(@TypeOf(surface)), "normal")) return surface.normal(u, v);
    const n = cross3(surface.uder(u, v), surface.vder(u, v));
    return divS(n, @sqrt(dotAny(n, n)));
}

/// 法线对 u 的导数
pub fn normalUder(surface: anytype, u: f64, v: f64) @Vector(3, f64) {
    const d = surfaceDers(surface, 2, u, v);
    const c = cross3(d.array[1][0], d.array[0][1]);
    const cu = cross3(d.array[2][0], d.array[0][1]) + cross3(d.array[1][0], d.array[1][1]);
    return normalDer(c, cu);
}

/// 法线对 v 的导数
pub fn normalVder(surface: anytype, u: f64, v: f64) @Vector(3, f64) {
    const d = surfaceDers(surface, 2, u, v);
    const c = cross3(d.array[1][0], d.array[0][1]);
    const cv = cross3(d.array[1][1], d.array[0][1]) + cross3(d.array[1][0], d.array[0][2]);
    return normalDer(c, cv);
}

fn normalDer(c: @Vector(3, f64), cd: @Vector(3, f64)) @Vector(3, f64) {
    const abs = @sqrt(dotAny(c, c));
    const abs_d = dotAny(c, cd) / abs;
    return divS(mulS(cd, abs) - mulS(c, abs_d), abs * abs);
}

fn cross3(a: @Vector(3, f64), b: @Vector(3, f64)) @Vector(3, f64) {
    return @import("core").math.cross(a, b);
}

// ─── 牛顿法 ───

/// 雅可比矩阵的类型：标量时是标量，向量时是列向量组（列主序）
pub fn Jacobian(comptime V: type) type {
    return if (@typeInfo(V) == .vector) [@typeInfo(V).vector.len]V else f64;
}

pub fn NewtonStep(comptime V: type) type {
    return struct { value: V, jacobian: Jacobian(V) };
}

pub const NewtonError = error{
    /// 雅可比矩阵退化
    Degenerate,
    /// trials 次内没收敛
    NotConverged,
};

/// 牛顿法解 f(x) = 0：`ctx.eval(x)` 返回 `NewtonStep(V)`（值和雅可比矩阵）。连续两步差在 tolerance2 以内算收敛，
/// 返回上一步的点（同 truck）
pub fn newton(comptime V: type, ctx: anytype, hint: V, trials: usize) NewtonError!V {
    var x = hint;
    for (0..trials + 1) |_| {
        const s: NewtonStep(V) = ctx.eval(x);
        const delta = solveLinear(V, s.jacobian, s.value) orelse return error.Degenerate;
        const next = x - delta;
        if (!allFinite(next)) return error.NotConverged;
        if (near2(next, x)) return x;
        x = next;
    }
    return error.NotConverged;
}

fn allFinite(x: anytype) bool {
    if (@typeInfo(@TypeOf(x)) != .vector) return std.math.isFinite(x);
    const a: [@typeInfo(@TypeOf(x)).vector.len]f64 = x;
    for (a) |v| if (!std.math.isFinite(v)) return false;
    return true;
}

/// 解 J x = b（列主序的 J；部分主元高斯消元，主元为 0 时 null）
pub fn solveLinear(comptime V: type, j: Jacobian(V), b: V) ?V {
    if (@typeInfo(V) != .vector) return if (j == 0) null else b / j;
    const n = @typeInfo(V).vector.len;
    // 行主序的增广矩阵
    var a: [n][n + 1]f64 = undefined;
    const rhs: [n]f64 = b;
    for (0..n) |c| {
        const col: [n]f64 = j[c];
        for (0..n) |r| a[r][c] = col[r];
    }
    for (0..n) |r| a[r][n] = rhs[r];
    for (0..n) |col| {
        var piv = col;
        for (col + 1..n) |r| if (@abs(a[r][col]) > @abs(a[piv][col])) {
            piv = r;
        };
        if (a[piv][col] == 0) return null;
        std.mem.swap([n + 1]f64, &a[col], &a[piv]);
        for (col + 1..n) |r| {
            const f = a[r][col] / a[col][col];
            for (col..n + 1) |c| a[r][c] -= f * a[col][c];
        }
    }
    var x: [n]f64 = undefined;
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        var s = a[i][n];
        for (i + 1..n) |c| s -= a[i][c] * x[c];
        x[i] = s / a[i][i];
    }
    return x;
}

const testing = std.testing;

test "容差：near / near2 对标量和向量" {
    try testing.expect(near(1.0, 1.0 + 0.5e-6));
    try testing.expect(!near(1.0, 2.0));
    try testing.expect(!near2(1.0, 1.0 + 0.5e-6));
    try testing.expect(near(@Vector(3, f64){ 1, 2, 3 }, .{ 1, 2, 3 + 1e-7 }));
    try testing.expect(soSmall(@Vector(2, f64){ 1e-7, -1e-7 }));
}

test "齐次坐标：truncate / weight / toPoint / fromPoint" {
    const v: @Vector(4, f64) = .{ 8, 6, 4, 2 };
    try testing.expectEqual(@Vector(3, f64){ 8, 6, 4 }, truncate(v));
    try testing.expectEqual(2.0, weight(v));
    try testing.expectEqual(@Vector(3, f64){ 4, 3, 2 }, toPoint(v));
    try testing.expectEqual(@Vector(4, f64){ 4, 3, 2, 1 }, fromPoint(@Vector(3, f64){ 4, 3, 2 }, 1));
}

test "导数数组：der 前移" {
    const d = Ders(f64).fromSlice(&.{ 0, 1, 2 });
    try testing.expectEqualSlices(f64, &.{ 1, 2 }, d.der().slice());
}

test "导数数组：有理曲线的各阶导数（c(t) = (t², t³, t⁴, t) 投影成 (t, t², t³)）" {
    const t = 1.5;
    const V = @Vector(4, f64);
    const raw = [_]V{ .{ t * t, t * t * t, t * t * t * t, t }, .{ 2 * t, 3 * t * t, 4 * t * t * t, 1 }, .{ 2, 6 * t, 12 * t * t, 0 }, .{ 0, 6, 24 * t, 0 } };
    const r = Ders(V).fromSlice(&raw).ratDers();
    const P = @Vector(3, f64);
    const ans = Ders(P).fromSlice(&.{ .{ t, t * t, t * t * t }, .{ 1, 2 * t, 3 * t * t }, .{ 0, 2, 6 * t }, .{ 0, 0, 6 } });
    try testing.expect(near2(r, ans));
    try testing.expect(near2(ratDer(V, raw[0..2]), P{ 1, 2 * t, 3 * t * t }));
    try testing.expect(near2(ratDer(V, &raw), P{ 0, 0, 6 }));
}

test "导数数组：长度的各阶导数（|(2t, 1 - t²)| = 1 + t²）" {
    const t = 0.3;
    const V = @Vector(2, f64);
    const a = Ders(V).fromSlice(&.{ .{ 2 * t, 1 - t * t }, .{ 2, -2 * t }, .{ 0, -2 }, .{ 0, 0 } }).absDers();
    try testing.expect(near(a.array[0], 1 + t * t));
    try testing.expect(near(a.array[1], 2 * t));
    try testing.expect(near(a.array[2], 2.0));
    try testing.expect(near(a.array[3], 0.0));
}

test "导数数组：乘积的导数（(cos, sin) · cos(cos, sin) = cos）" {
    const t: f64 = 1.5;
    const V = @Vector(2, f64);
    const d0 = Ders(V).fromSlice(&.{ .{ @cos(t), @sin(t) }, .{ -@sin(t), @cos(t) }, .{ -@cos(t), -@sin(t) } });
    const d1 = Ders(V).fromSlice(&.{ .{ (1 + @cos(2 * t)) / 2, @sin(2 * t) / 2 }, .{ -@sin(2 * t), @cos(2 * t) }, .{ -2 * @cos(2 * t), -2 * @sin(2 * t) } });
    const dot = struct {
        fn f(a: V, b: V) f64 {
            return @reduce(.Add, a * b);
        }
    }.f;
    try testing.expect(near2(d0.combinatorialDer(d1, dot, 2), -@cos(t)));
    const all = d0.combinatorialDers(d1, dot);
    try testing.expect(near2(all, Ders(f64).fromSlice(&.{ @cos(t), -@sin(t), -@cos(t) })));
}

test "导数数组：有理曲面的偏导数（(u³v², u²v³, uv, u) 投影成 (u²v², uv³, v)）" {
    const u = 1.0;
    const v = 2.0;
    const V = @Vector(4, f64);
    var d: SurfaceDers(V) = .init(2);
    d.array[0][0] = .{ u * u * u * v * v, u * u * v * v * v, u * v, u };
    d.array[0][1] = .{ 2 * u * u * u * v, 3 * u * u * v * v, u, 0 };
    d.array[0][2] = .{ 2 * u * u * u, 6 * u * u * v, 0, 0 };
    d.array[1][0] = .{ 3 * u * u * v * v, 2 * u * v * v * v, v, 1 };
    d.array[1][1] = .{ 6 * u * u * v, 6 * u * v * v, 1, 0 };
    d.array[2][0] = .{ 6 * u * v * v, 2 * v * v * v, 0, 0 };
    const r = d.ratDers();
    const P = @Vector(3, f64);
    try testing.expect(near2(r.array[0][0], P{ u * u * v * v, u * v * v * v, v }));
    try testing.expect(near2(r.array[0][1], P{ 2 * u * u * v, 3 * u * v * v, 1 }));
    try testing.expect(near2(r.array[0][2], P{ 2 * u * u, 6 * u * v, 0 }));
    try testing.expect(near2(r.array[1][0], P{ 2 * u * v * v, v * v * v, 0 }));
    try testing.expect(near2(r.array[1][1], P{ 4 * u * v, 3 * v * v, 0 }));
    try testing.expect(near2(r.array[2][0], P{ 2 * v * v, 0, 0 }));
}

test "导数数组：复合函数的导数（s(u, v) = u³ + v，c(t) = (t, t²)）" {
    const t = 2.0;
    const cd = Ders(@Vector(2, f64)).fromSlice(&.{ .{ t, t * t }, .{ 1, 2 * t }, .{ 0, 2 }, .{ 0, 0 } });
    const u = t;
    var sd: SurfaceDers(f64) = .init(3);
    sd.array[0][0] = u * u * u + t * t;
    sd.array[0][1] = 1;
    sd.array[1][0] = 3 * u * u;
    sd.array[2][0] = 6 * u;
    sd.array[3][0] = 6;
    const r = compositeDers(f64, sd, cd);
    try testing.expect(near2(r, Ders(f64).fromSlice(&.{ t * t * t + t * t, 3 * t * t + 2 * t, 6 * t + 2, 6 })));
}

test "牛顿法：√2 和二维方程组" {
    const Sqrt2 = struct {
        pub fn eval(_: @This(), x: f64) NewtonStep(f64) {
            return .{ .value = x * x - 2, .jacobian = 2 * x };
        }
    };
    try testing.expect(near2(try newton(f64, Sqrt2{}, 1.0, 10), @sqrt(2.0)));
    // x² + y² = 2、x = y → (1, 1)
    const V = @Vector(2, f64);
    const Circle = struct {
        pub fn eval(_: @This(), p: V) NewtonStep(V) {
            return .{ .value = .{ p[0] * p[0] + p[1] * p[1] - 2, p[0] - p[1] }, .jacobian = .{ .{ 2 * p[0], 1 }, .{ 2 * p[1], -1 } } };
        }
    };
    try testing.expect(near2(try newton(V, Circle{}, .{ 2, 0.5 }, 20), V{ 1, 1 }));
    const Flat = struct {
        pub fn eval(_: @This(), x: f64) NewtonStep(f64) {
            return .{ .value = 1, .jacobian = 0 * x };
        }
    };
    try testing.expectError(error.Degenerate, newton(f64, Flat{}, 1.0, 10));
}
