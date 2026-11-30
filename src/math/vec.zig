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
