//! 缩放向量的判断和修正。移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/ScaleHelpers.h（MIT）。
const std = @import("std");
const math = @import("core").math;
const settings = @import("../settings.zig");
const Vec3 = math.Vec3;

/// 最小的缩放分量（防止除零）
pub const min_scale: f32 = 1.0e-6;
/// 判断分量是否相等的容差（距离平方）
pub const tolerance_sq: f32 = 1.0e-8;

const one: Vec3 = @splat(1);

fn yzx(s: Vec3) Vec3 {
    return @shuffle(f32, s, undefined, [3]i32{ 1, 2, 0 });
}

fn zyx(s: Vec3) Vec3 {
    return @shuffle(f32, s, undefined, [3]i32{ 2, 1, 0 });
}

pub fn isNotScaled(s: Vec3) bool {
    return math.isClose(s, one, tolerance_sq);
}

pub fn isUniform(s: Vec3) bool {
    return math.isClose(yzx(s), s, tolerance_sq);
}

pub fn isUniformXZ(s: Vec3) bool {
    return math.isClose(zyx(s), s, tolerance_sq);
}

/// 缩放后的凸半径（按最小的分量缩，不超过默认凸半径）。
pub fn scaleConvexRadius(radius: f32, s: Vec3) f32 {
    return @min(radius * math.reduceMin(@abs(s)), settings.default_convex_radius);
}

/// 奇数个分量为负：形状内外翻转（法线和多边形绕序都要反过来）。
pub fn isInsideOut(s: Vec3) bool {
    const neg: @Vector(3, u1) = @bitCast(s < @as(Vec3, @splat(0)));
    return @reduce(.Xor, neg) == 1;
}

pub fn isZero(s: Vec3) bool {
    return @reduce(.Or, @abs(s) < @as(Vec3, @splat(min_scale)));
}

pub fn makeNonZero(s: Vec3) Vec3 {
    return math.sign(s) * @max(@abs(s), @as(Vec3, @splat(min_scale)));
}

/// 不支持非等比缩放的形状用平均值。
pub fn makeUniform(s: Vec3) Vec3 {
    return @splat((s[0] + s[1] + s[2]) / 3);
}

pub fn makeUniformXZ(s: Vec3) Vec3 {
    return math.scale(s + zyx(s), 0.5);
}

/// Rᵀ·S·R（父形状空间的缩放搬到旋转过的子形状空间）的第 (i, j) 个元素。
fn childScaleAt(r: math.Mat4, s: Vec3, comptime i: usize, comptime j: usize) f32 {
    return math.dot(r.column3(i) * s, r.column3(j));
}

/// 缩放能不能搬到旋转过的子形状里（不产生剪切：Rᵀ·S·R 是对角阵）。
pub fn canBeRotated(rotation: math.Quat, s: Vec3) bool {
    const r = math.Mat4.fromQuat(rotation);
    const eps = 1.0e-6;
    inline for (0..3) |i| inline for (0..3) |j| {
        if (i != j and @abs(childScaleAt(r, s, i, j)) >= eps) return false;
    };
    return true;
}

/// 搬到旋转过的子形状里的缩放（Rᵀ·S·R 的对角线）。
pub fn rotate(rotation: math.Quat, s: Vec3) Vec3 {
    const r = math.Mat4.fromQuat(rotation);
    return .{ childScaleAt(r, s, 0, 0), childScaleAt(r, s, 1, 1), childScaleAt(r, s, 2, 2) };
}

const testing = std.testing;

test "缩放：等比、翻转、非零、旋转" {
    try testing.expect(isUniform(.{ 2, 2, 2 }));
    try testing.expect(!isUniform(.{ 2, 2, 3 }));
    try testing.expect(isUniformXZ(.{ 2, 5, 2 }));
    try testing.expect(isInsideOut(.{ -1, 1, 1 }));
    try testing.expect(!isInsideOut(.{ -1, -1, 1 }));
    try testing.expect(isInsideOut(.{ -1, -1, -1 }));
    try testing.expect(isZero(.{ 1, 0, 1 }));
    try testing.expectEqual(Vec3{ -min_scale, min_scale, 2 }, makeNonZero(.{ -0.0000001, 0, 2 }));
    // 绕 y 转 90°：x、z 互换
    const q = math.Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi / 2.0);
    try testing.expect(canBeRotated(q, .{ 1, 2, 3 }));
    const r = rotate(q, .{ 1, 2, 3 });
    try testing.expectApproxEqAbs(3, r[0], 1e-5);
    try testing.expectApproxEqAbs(2, r[1], 1e-5);
    try testing.expectApproxEqAbs(1, r[2], 1e-5);
    // 绕 y 转 45°：x、z 不等时会剪切
    try testing.expect(!canBeRotated(math.Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi / 4.0), .{ 1, 2, 3 }));
    try testing.expect(canBeRotated(math.Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi / 4.0), .{ 2, 3, 2 }));
}
