//! 向量：直接用 `@Vector`（自己定的）。加减乘除、比较、`@splat`、`@select`、`@reduce` 都是语言自带的，编译成 SIMD；
//! 这里只补点积、叉积、长度这类函数。存文件、传给 GPU 或 C 接口时转成数组（`@Vector(3, f32)` 占 16 字节，`[3]f32` 占 12）。
const std = @import("std");

pub const Vec2 = @Vector(2, f32);
pub const Vec3 = @Vector(3, f32);
pub const Vec4 = @Vector(4, f32);
/// 世界坐标（双精度，和 Jolt 的 `-Djolt-double` 一致）
pub const Vec3d = @Vector(3, f64);
/// 双精度的二维、四维向量（网格布尔的投影、重心坐标等）
pub const Vec2d = @Vector(2, f64);
pub const Vec4d = @Vector(4, f64);

/// 向量的分量类型。
pub fn Scalar(comptime V: type) type {
    return @typeInfo(V).vector.child;
}

fn len(comptime V: type) comptime_int {
    return @typeInfo(V).vector.len;
}

/// 每个分量都是 s（表达式里推不出结果类型时用，如 `v * splat(Vec3d, 0.5)`）
pub fn splat(comptime V: type, s: Scalar(V)) V {
    return @splat(s);
}

/// 点积。浮点的 `@reduce(.Add)` 不开快速数学时是按分量从左到右累加（x·x + y·y + z·z），各种构建模式结果一样，
/// 和 Manifold、Detour 上游的写法逐位一致
pub fn dot(a: anytype, b: @TypeOf(a)) Scalar(@TypeOf(a)) {
    return @reduce(.Add, a * b);
}

pub fn cross(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = Scalar(@TypeOf(a));
    const yzx: @Vector(3, i32) = .{ 1, 2, 0 };
    const zxy: @Vector(3, i32) = .{ 2, 0, 1 };
    return @shuffle(T, a, undefined, yzx) * @shuffle(T, b, undefined, zxy) - @shuffle(T, a, undefined, zxy) * @shuffle(T, b, undefined, yzx);
}

pub fn lengthSq(v: anytype) Scalar(@TypeOf(v)) {
    return dot(v, v);
}

pub fn length(v: anytype) Scalar(@TypeOf(v)) {
    return @sqrt(dot(v, v));
}

pub fn distance(a: anytype, b: @TypeOf(a)) Scalar(@TypeOf(a)) {
    return length(a - b);
}

pub fn distanceSq(a: anytype, b: @TypeOf(a)) Scalar(@TypeOf(a)) {
    return lengthSq(a - b);
}

/// 每个分量都是有限数（不是 NaN、不是 ±∞）
pub fn isFinite(v: anytype) bool {
    inline for (0..len(@TypeOf(v))) |i| if (!std.math.isFinite(v[i])) return false;
    return true;
}

/// 单位化；长度为 0 时返回零向量（不产生 NaN）。
pub fn normalize(v: anytype) @TypeOf(v) {
    const l = length(v);
    return if (l > 0) v / @as(@TypeOf(v), @splat(l)) else @splat(0);
}

/// 不保护零向量的单位化 v / |v|（零向量得 NaN）：网格布尔、导航沿用上游的语义，退化的情况由调用方判断；
/// 要零向量得零向量用 `normalize`
pub fn normalizeRaw(v: anytype) @TypeOf(v) {
    return v / @as(@TypeOf(v), @splat(length(v)));
}

pub fn scale(v: anytype, s: Scalar(@TypeOf(v))) @TypeOf(v) {
    return v * @as(@TypeOf(v), @splat(s));
}

pub fn lerp(a: anytype, b: @TypeOf(a), t: Scalar(@TypeOf(a))) @TypeOf(a) {
    return a + (b - a) * @as(@TypeOf(a), @splat(t));
}

pub fn approxEq(a: anytype, b: @TypeOf(a), tolerance: Scalar(@TypeOf(a))) bool {
    return @reduce(.And, @abs(a - b) <= @as(@TypeOf(a), @splat(tolerance)));
}

/// 扩展一维（`Vec3` → `Vec4`，点用 w = 1，方向用 w = 0）。
pub fn extend(v: Vec3, w: f32) Vec4 {
    return .{ v[0], v[1], v[2], w };
}

pub fn xyz(v: Vec4) Vec3 {
    return .{ v[0], v[1], v[2] };
}

/// 按分量换精度（世界坐标 f64 ↔ 相对坐标 f32）。
pub fn cast(comptime T: type, v: anytype) @Vector(len(@TypeOf(v)), T) {
    var out: @Vector(len(@TypeOf(v)), T) = undefined;
    inline for (0..len(@TypeOf(v))) |i| out[i] = @floatCast(v[i]);
    return out;
}

/// f64 → f32，每个分量向负无穷取整（结果 ≤ 原值，包围盒的 min 用）。
pub fn castRoundDown(v: Vec3d) Vec3 {
    var out: Vec3 = undefined;
    inline for (0..3) |i| {
        const f: f32 = @floatCast(v[i]);
        out[i] = if (@as(f64, f) > v[i]) std.math.nextAfter(f32, f, -std.math.inf(f32)) else f;
    }
    return out;
}

/// f64 → f32，每个分量向正无穷取整（结果 ≥ 原值，包围盒的 max 用）。
pub fn castRoundUp(v: Vec3d) Vec3 {
    var out: Vec3 = undefined;
    inline for (0..3) |i| {
        const f: f32 = @floatCast(v[i]);
        out[i] = if (@as(f64, f) < v[i]) std.math.nextAfter(f32, f, std.math.inf(f32)) else f;
    }
    return out;
}

/// a·b - c·d，用 FMA 做 Kahan 式的误差补偿：两个乘积很大而差很小时不丢精度。标量和向量都行。
/// 移植自 JoltPhysics 56d45090 Jolt/Math/Math.h DifferenceOfProducts（MIT）。
pub fn differenceOfProducts(a: anytype, b: @TypeOf(a), c: @TypeOf(a), d: @TypeOf(a)) @TypeOf(a) {
    const T = @TypeOf(a);
    const cd = c * d;
    const err = @mulAdd(T, -c, d, cd);
    const dop = @mulAdd(T, a, b, -cd);
    return dop + err;
}

/// 更准的叉积（每个分量用 `differenceOfProducts`），几何上算法线、判断在平面哪侧时用。
pub fn crossPrecise(a: Vec3, b: Vec3) Vec3 {
    const yzx: @Vector(3, i32) = .{ 1, 2, 0 };
    const r = differenceOfProducts(a, @shuffle(f32, b, undefined, yzx), @shuffle(f32, a, undefined, yzx), b);
    return @shuffle(f32, r, undefined, yzx);
}

/// 和 v 垂直的单位向量（v 不能是零向量）。
pub fn normalizedPerpendicular(v: Vec3) Vec3 {
    const xx = v[0] * v[0];
    const yy = v[1] * v[1];
    const zz = v[2] * v[2];
    const p: Vec3 = if (xx > yy) .{ v[2], 0, -v[0] } else .{ 0, v[2], -v[1] };
    return p / @as(Vec3, @splat(@sqrt(@max(xx, yy) + zz)));
}

/// 每个分量的符号：负数和 -0 是 -1，其余是 1（和 Jolt 的 GetSign 一致，不返回 0）。
pub fn sign(v: anytype) @TypeOf(v) {
    const T = @TypeOf(v);
    const U = @Vector(len(T), @Int(.unsigned, @bitSizeOf(Scalar(T))));
    const sign_bit: U = @splat(@as(Scalar(U), 1) << (@bitSizeOf(Scalar(T)) - 1));
    const one: U = @bitCast(@as(T, @splat(1)));
    return @bitCast((@as(U, @bitCast(v)) & sign_bit) | one);
}

/// 长度平方 ≤ max_dist_sq。
pub fn isNearZero(v: anytype, max_dist_sq: Scalar(@TypeOf(v))) bool {
    return lengthSq(v) <= max_dist_sq;
}

/// 两点距离平方 ≤ max_dist_sq。
pub fn isClose(a: anytype, b: @TypeOf(a), max_dist_sq: Scalar(@TypeOf(a))) bool {
    return lengthSq(b - a) <= max_dist_sq;
}

/// |长度平方 - 1| ≤ tolerance。
pub fn isNormalized(v: anytype, tolerance: Scalar(@TypeOf(v))) bool {
    return @abs(lengthSq(v) - 1) <= tolerance;
}

/// 单位化；长度太小（长度平方 ≤ 最小正规数）时返回 `fallback`。
pub fn normalizeOr(v: anytype, fallback: @TypeOf(v)) @TypeOf(v) {
    const l2 = lengthSq(v);
    if (l2 <= std.math.floatMin(Scalar(@TypeOf(v)))) return fallback;
    return v / @as(@TypeOf(v), @splat(@sqrt(l2)));
}

/// 最大分量的下标（相等时的取法和 Jolt 一致：x 要严格大于 y，z 要严格大于前面胜出的）。
pub fn maxComponentIndex(v: Vec3) usize {
    return if (v[0] > v[1]) (if (v[2] > v[0]) 2 else 0) else (if (v[2] > v[1]) 2 else 1);
}

/// 最小分量的下标。
pub fn minComponentIndex(v: Vec3) usize {
    return if (v[0] < v[1]) (if (v[2] < v[0]) 2 else 0) else (if (v[2] < v[1]) 2 else 1);
}

pub fn reduceMin(v: anytype) Scalar(@TypeOf(v)) {
    return @reduce(.Min, v);
}

pub fn reduceMax(v: anytype) Scalar(@TypeOf(v)) {
    return @reduce(.Max, v);
}

/// 同时算 sin 和 cos。移植自 JoltPhysics 56d45090 Jolt/Math/Vec4.inl 的 Vec4::SinCos（MIT；基于 cephes 的 sinf.c，
/// Stephen L. Moshier）：按象限归约到 [-π/4, π/4]（两步 Cody-Waite），再用泰勒多项式。
/// 自己定的：物理每步每个物体都要转一步，@sin / @cos（libm）VTune 量出来每步 0.8 毫秒；误差约 1e-7，和上游的数一样。
/// |v| 要小于 2³¹·π/2（象限号放进 u32）。
pub fn sinCos(v: f32) struct { sin: f32, cos: f32 } {
    const sign_bit: u32 = 0x8000_0000;
    // 取绝对值，记下 sin 的符号（cos 是偶函数）
    var sin_sign: u32 = @as(u32, @bitCast(v)) & sign_bit;
    const a: f32 = @bitCast(@as(u32, @bitCast(v)) ^ sin_sign);
    // 离得最近的象限，再把 x 归约到它附近：π/2 拆成三段，前两段的低位是 0，乘象限号不丢位。
    // 象限 0（|v| < π/4，物理里几乎都是）时归约得到的就是 a，跳过整数转换和归约（结果一样）
    const t = 0.6366197723675814 * a + 0.5;
    var quadrant: u32 = 0;
    var x = a;
    if (t >= 1) {
        quadrant = @intFromFloat(t);
        const q: f32 = @floatFromInt(quadrant);
        x = ((a - q * 1.5703125) - q * 0.0004837512969970703125) - q * 7.549789948768648e-8;
    }
    const x2 = x * x;
    // 两个泰勒多项式放在两个通道里一起算，每个通道的运算顺序和上游一样（减一个数 = 加它的相反数，舍入一样）：
    // cos = ((A·x² - B)·x² + C)·x²·x² - x²/2 + 1，sin = ((-D·x² + E)·x² - F)·x²·x + x
    const V = @Vector(2, f32);
    const x2v: V = @splat(x2);
    var p: V = V{ 2.443315711809948e-5, -1.9515295891e-4 } * x2v + V{ -1.388731625493765e-3, 8.3321608736e-3 };
    p = p * x2v + V{ 4.166664568298827e-2, -1.6666654611e-1 };
    p = p * x2v * V{ x2, x } + V{ -0.5 * x2, x };
    const taylor_cos = p[0] + 1.0;
    const taylor_sin = p[1];
    // 象限号的最低位：用 sin 还是 cos 的展开；第二位：sin 取反；两位异或：cos 取反
    const bit1 = quadrant & 1 != 0;
    const bit2: u32 = (quadrant << 30) & sign_bit;
    const s = if (bit1) taylor_cos else taylor_sin;
    const c = if (bit1) taylor_sin else taylor_cos;
    sin_sign ^= bit2;
    const cos_sign = (quadrant << 31) ^ bit2;
    return .{ .sin = @bitCast(@as(u32, @bitCast(s)) ^ sin_sign), .cos = @bitCast(@as(u32, @bitCast(c)) ^ cos_sign) };
}

// ── 反三角函数：移植自 JoltPhysics 56d45090 Jolt/Math/Vec4.inl 的 ASin / ACos / ATan / sATan2（MIT；基于 cephes 的
// asinf.c / atanf.c，Stephen L. Moshier），运算顺序和上游一样（物理和 C++ 版对照）。误差约 1e-7，acos 用 π/2 - asin，精度低一些 ──

const sign_mask32: u32 = 0x8000_0000;

fn flipSign(x: f32, bits: u32) f32 {
    return @bitCast(@as(u32, @bitCast(x)) ^ bits);
}

/// 反正弦（输入稍大于 1 时夹到 1）
pub fn asin(v: f32) f32 {
    const sv = @as(u32, @bitCast(v)) & sign_mask32;
    const a = @min(flipSign(v, sv), 1);
    // |x| ≤ 0.5 直接用多项式；否则 asin(x) = π/2 - 2·asin(√((1 - x) / 2))
    const greater = a > 0.5;
    const z2 = 0.5 * (1 - a);
    var z = if (greater) z2 else a * a;
    const x = if (greater) @sqrt(z2) else a;
    z = ((((4.2163199048e-2 * z + 2.4181311049e-2) * z + 4.5470025998e-2) * z + 7.4953002686e-2) * z + 1.6666752422e-1) * z * x + x;
    if (greater) z = 0.5 * std.math.pi - (z + z);
    return flipSign(z, sv);
}

pub fn acos(v: f32) f32 {
    return 0.5 * std.math.pi - asin(v);
}

/// 反正切（[-π/2, π/2]）
pub fn atan(v: f32) f32 {
    const sv = @as(u32, @bitCast(v)) & sign_mask32;
    var x = flipSign(v, sv);
    var y: f32 = 0;
    // x > tan(π/8) 和 x > tan(3π/8) 时换元（上游两边都算再选，结果一样）
    if (x > 2.414213562373095) {
        x = -1 / x;
        y = 0.5 * std.math.pi;
    } else if (x > 0.4142135623730950) {
        x = (x - 1) / (x + 1);
        y = 0.25 * std.math.pi;
    }
    const z = x * x;
    y += (((8.05374449538e-2 * z - 1.38776856032e-1) * z + 1.99777106478e-1) * z - 3.33329491539e-1) * z * x + x;
    return flipSign(y, sv);
}

/// y / x 的反正切，按符号取象限（[-π, π]）
pub fn atan2(y: f32, x: f32) f32 {
    const y_sign = @as(u32, @bitCast(y)) & sign_mask32;
    const x_sign = @as(u32, @bitCast(x)) & sign_mask32;
    const y_abs = flipSign(y, y_sign);
    const x_abs = flipSign(x, x_sign);
    // 总是小的除以大的（不会除以 0）；算的是 x / y 时结果是 π/2 - 结果
    const x_is_numerator = x_abs < y_abs;
    const num = if (x_is_numerator) x_abs else y_abs;
    const den = if (x_is_numerator) y_abs else x_abs;
    var r = atan(num / den);
    if (x_is_numerator) r = 0.5 * std.math.pi - r;
    // 映射到象限：x_sign·y_sign·(atan - (x < 0 ? π : 0))
    if (x_sign != 0) r -= std.math.pi;
    return flipSign(r, x_sign ^ y_sign);
}

/// 角度换到 [-π, π]（上游 CenterAngleAroundZero）
pub fn centerAngleAroundZero(v: f32) f32 {
    var a = v;
    if (a < -std.math.pi) {
        while (a < -std.math.pi) a += 2 * std.math.pi;
    } else if (a > std.math.pi) {
        while (a > std.math.pi) a -= 2 * std.math.pi;
    }
    return a;
}

const testing = std.testing;

test "反三角：和 std 差不到 3e-7（含负数、各象限、夹到 [-1, 1]）" {
    var x: f32 = -1;
    while (x <= 1) : (x += 0.01) {
        try testing.expectApproxEqAbs(std.math.asin(x), asin(x), 3e-7);
        try testing.expectApproxEqAbs(std.math.acos(x), acos(x), 3e-7);
    }
    try testing.expectEqual(@as(f32, std.math.pi / 2.0), asin(1.0000001));
    x = -50;
    while (x < 50) : (x += 0.37) try testing.expectApproxEqAbs(std.math.atan(x), atan(x), 3e-7);
    var a: f32 = -3.1;
    while (a < 3.1) : (a += 0.1) {
        const s = sinCos(a);
        try testing.expectApproxEqAbs(a, atan2(s.sin * 2, s.cos * 2), 5e-7);
    }
    try testing.expectApproxEqAbs(@as(f32, 0.5), centerAngleAroundZero(0.5 + 4 * std.math.pi), 1e-5);
    try testing.expectApproxEqAbs(@as(f32, -0.5), centerAngleAroundZero(-0.5 - 2 * std.math.pi), 1e-6);
}

test "sinCos：和 libm 差不到 2e-7（含负数、各象限、很小的角）" {
    var x: f32 = -20;
    while (x < 20) : (x += 0.0137) {
        const r = sinCos(x);
        try testing.expectApproxEqAbs(@sin(x), r.sin, 2e-7 * @max(1, @abs(x)));
        try testing.expectApproxEqAbs(@cos(x), r.cos, 2e-7 * @max(1, @abs(x)));
    }
    try testing.expectEqual(@as(f32, 0), sinCos(0).sin);
    try testing.expectEqual(@as(f32, 1), sinCos(0).cos);
    try testing.expectApproxEqAbs(@as(f32, 1e-5), sinCos(1e-5).sin, 1e-12);
}

test "向量：点积、叉积、长度、单位化" {
    const x: Vec3 = .{ 1, 0, 0 };
    const y: Vec3 = .{ 0, 1, 0 };
    try testing.expectEqual(Vec3{ 0, 0, 1 }, cross(x, y)); // 右手系
    try testing.expectEqual(0, dot(x, y));
    try testing.expectEqual(5, length(Vec2{ 3, 4 }));
    try testing.expect(approxEq(normalize(Vec3{ 0, 3, 4 }), .{ 0, 0.6, 0.8 }, 1e-6));
    try testing.expectEqual(Vec3{ 0, 0, 0 }, normalize(Vec3{ 0, 0, 0 }));
    try testing.expectEqual(Vec3d{ 0, 0, -1 }, cross(Vec3d{ 0, 1, 0 }, Vec3d{ 1, 0, 0 }));
    try testing.expectEqual(Vec3{ 1, 2, 3 }, cast(f32, Vec3d{ 1, 2, 3 }));
    // 点积按分量从左到右累加（上游的写法）：换个顺序会差最后一位的例子
    const p: Vec3d = .{ 1e16, 1, -1e16 };
    try testing.expectEqual(p[0] * p[0] + p[1] * p[1] + p[2] * p[2], dot(p, p));
    try testing.expect(std.math.isNan(normalizeRaw(Vec3d{ 0, 0, 0 })[0]));
    try testing.expectEqual(@as(f64, 25), distanceSq(Vec2d{ 0, 0 }, Vec2d{ 3, 4 }));
    try testing.expect(isFinite(Vec4d{ 1, 2, 3, 4 }) and !isFinite(Vec3d{ 1, std.math.inf(f64), 0 }));
    try testing.expectEqual(Vec3d{ 2, 2, 2 }, splat(Vec3d, 2));
}

test "向量：精确差积、垂直向量、符号、向外取整" {
    // a·b - c·d 两个乘积接近时：普通写法丢光有效位，FMA 补偿后得到精确差
    const a: f32 = 1 + 1.0 / 4096.0;
    const exact = @as(f64, a) * a - 1.0;
    try testing.expectEqual(@as(f32, @floatCast(exact)), differenceOfProducts(a, a, @as(f32, 1), @as(f32, 1)));
    try testing.expect(approxEq(crossPrecise(.{ 1, 0, 0 }, .{ 0, 1, 0 }), .{ 0, 0, 1 }, 0));
    for ([_]Vec3{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 3, -4, 5 } }) |v| {
        const p = normalizedPerpendicular(v);
        try testing.expectApproxEqAbs(0, dot(p, v), 1e-6);
        try testing.expect(isNormalized(p, 1e-6));
    }
    try testing.expectEqual(Vec3{ -1, 1, -1 }, sign(Vec3{ -2, 0, -0.0 }));
    try testing.expectEqual(2, maxComponentIndex(.{ 1, 1, 2 }));
    try testing.expectEqual(1, maxComponentIndex(.{ 1, 1, 1 }));
    const d: Vec3d = .{ 0.1, -0.1, 1e8 + 0.3 };
    const lo = castRoundDown(d);
    const hi = castRoundUp(d);
    inline for (0..3) |i| try testing.expect(@as(f64, lo[i]) <= d[i] and @as(f64, hi[i]) >= d[i]);
}
