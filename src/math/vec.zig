//! 向量：直接用 `@Vector`（自己定的）。加减乘除、比较、`@splat`、`@select`、`@reduce` 都是语言自带的，编译成 SIMD；
//! 这里只补点积、叉积、长度这类函数。存文件、传给 GPU 或 C 接口时转成数组（`@Vector(3, f32)` 占 16 字节，`[3]f32` 占 12）。
const std = @import("std");

pub const Vec2 = @Vector(2, f32);
pub const Vec3 = @Vector(3, f32);
pub const Vec4 = @Vector(4, f32);
/// 世界坐标（双精度，和 Jolt 的 `-Djolt-double` 一致）
pub const Vec3d = @Vector(3, f64);

/// 向量的分量类型。
pub fn Scalar(comptime V: type) type {
    return @typeInfo(V).vector.child;
}

fn len(comptime V: type) comptime_int {
    return @typeInfo(V).vector.len;
}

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

/// 单位化；长度为 0 时返回零向量（不产生 NaN）。
pub fn normalize(v: anytype) @TypeOf(v) {
    const l = length(v);
    return if (l > 0) v / @as(@TypeOf(v), @splat(l)) else @splat(0);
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

const testing = std.testing;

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
