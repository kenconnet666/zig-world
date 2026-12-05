//! 网格布尔自己的几何小工具（向量、矩阵、包围盒用 core.math）：容差、轴对齐投影、三点朝向。
//! 移植自 Manifold v3.5.2 include/manifold/common.h、src/utils.h、shared.h（Apache-2.0）。
const std = @import("std");
const math = @import("core").math;
const Vec2 = math.Vec2d;
const Vec3 = math.Vec3d;

pub const IVec3 = [3]i32;

/// 相对精度：epsilon 至少是包围盒尺度的这么多倍（上游 kPrecision）
pub const precision: f64 = 1e-12;

/// epsilon 至少是包围盒尺度的 precision 倍；不是有限数时 -1（上游 MaxEpsilon；空盒子的尺度是 ∞）
pub fn maxEpsilon(min_epsilon: f64, b: math.Aabbd) f64 {
    const e = @max(min_epsilon, precision * b.maxAbsCoord());
    return if (std.math.isFinite(e)) e else -1;
}

/// 点沿 z 投影在盒子的 xy 范围里（含边界；射线和缠绕数沿 z 方向用）
pub fn overlapsXY(b: math.Aabbd, p: Vec3) bool {
    return p[0] <= b.max[0] and p[0] >= b.min[0] and p[1] <= b.max[1] and p[1] >= b.min[1];
}

/// 最接近法线的轴对齐投影：取两个分量（第一个按法线方向可能取反），保证投影后逆时针、没有舍入误差
///（上游 GetAxisAlignedProjection 是一个 2×3 的 0 / ±1 矩阵，结果和这里只差零的符号）
pub const Projection = struct {
    a: u2,
    b: u2,
    negate: bool,

    pub fn apply(p: Projection, v: Vec3) Vec2 {
        const c: [3]f64 = v;
        const x = c[p.a];
        return .{ if (p.negate) -x else x, c[p.b] };
    }
};

pub fn axisAlignedProjection(normal: Vec3) Projection {
    const n = @abs(normal);
    if (n[2] > n[0] and n[2] > n[1]) return .{ .a = 0, .b = 1, .negate = normal[2] < 0 };
    if (n[1] > n[0]) return .{ .a = 2, .b = 0, .negate = normal[1] < 0 };
    return .{ .a = 1, .b = 2, .negate = normal[0] < 0 };
}

/// 三点逆时针 1、顺时针 -1、tol 内共线 0（上游 CCW）
pub fn ccw(p0: Vec2, p1: Vec2, p2: Vec2, tol: f64) i32 {
    const v1 = p1 - p0;
    const v2 = p2 - p0;
    const area = v1[0] * v2[1] - v1[1] * v2[0];
    const base2 = @max(math.dot(v1, v1), math.dot(v2, v2));
    if (area * area * 4 <= base2 * tol * tol) return 0;
    return if (area > 0) 1 else -1;
}

pub fn next3(i: u32) u32 {
    return if (i == 2) 0 else i + 1;
}

const testing = std.testing;

test "网格布尔的几何小工具：三点朝向、轴对齐投影、空盒子的容差无效" {
    try testing.expectEqual(@as(i32, 1), ccw(.{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, 1e-9));
    try testing.expectEqual(@as(i32, 0), ccw(.{ 0, 0 }, .{ 1, 0 }, .{ 2, 1e-12 }, 1e-9));
    const proj = axisAlignedProjection(.{ 0, -1, 0.1 });
    try testing.expectEqual(Vec2{ -3, 1 }, proj.apply(.{ 1, 2, 3 }));
    try testing.expectEqual(@as(f64, -1), maxEpsilon(0, .{}));
}
