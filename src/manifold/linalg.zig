//! Manifold 用的双精度线性代数：向量、3×3 / 3×4 矩阵（列主序）、包围盒。
//! 运算顺序照上游 linalg.h（点积 x·x + y·y + z·z 从左到右、矩阵乘向量按列累加），和 C++ 版对照时结果逐位一致；
//! 单位化照上游不做零长度保护（零向量得 NaN，调用方按需检查），要保护的用 `safeNormalize`。
//! 移植自 Manifold v3.5.2 include/manifold/linalg.h、common.h（Box）、src/utils.h、shared.h（Apache-2.0）。
const std = @import("std");

pub const Vec2 = @Vector(2, f64);
pub const Vec3 = @Vector(3, f64);
pub const Vec4 = @Vector(4, f64);
pub const IVec3 = [3]i32;

pub const pi: f64 = 3.14159265358979323846264338327950288;
pub const two_pi: f64 = 6.28318530717958647692528676655900576;
/// 相对精度：epsilon 至少是包围盒尺度的这么多倍（上游 kPrecision）
pub const precision: f64 = 1e-12;

pub fn splat(v: f64) Vec3 {
    return @splat(v);
}

pub fn dot(a: Vec3, b: Vec3) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

pub fn dot2(a: Vec2, b: Vec2) f64 {
    return a[0] * b[0] + a[1] * b[1];
}

pub fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

/// 二维叉积（z 分量）
pub fn cross2(a: Vec2, b: Vec2) f64 {
    return a[0] * b[1] - a[1] * b[0];
}

pub fn length2(a: Vec3) f64 {
    return dot(a, a);
}

pub fn length2d(a: Vec2) f64 {
    return @sqrt(dot2(a, a));
}

pub fn length(a: Vec3) f64 {
    return @sqrt(dot(a, a));
}

/// a / |a|（零向量得 NaN，同上游 la::normalize）
pub fn normalize(a: Vec3) Vec3 {
    return a / splat(length(a));
}

/// 单位化，结果不是有限数时给零向量（上游 SafeNormalize）
pub fn safeNormalize(a: Vec3) Vec3 {
    const n = normalize(a);
    return if (std.math.isFinite(n[0])) n else splat(0);
}

pub fn isFinite(a: Vec3) bool {
    return std.math.isFinite(a[0]) and std.math.isFinite(a[1]) and std.math.isFinite(a[2]);
}

pub fn absV(a: Vec3) Vec3 {
    return @abs(a);
}

/// 3×3 矩阵，列主序
pub const Mat3 = struct {
    cols: [3]Vec3,

    pub const identity: Mat3 = .{ .cols = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } } };

    pub fn mulVec(m: Mat3, v: Vec3) Vec3 {
        return m.cols[0] * splat(v[0]) + m.cols[1] * splat(v[1]) + m.cols[2] * splat(v[2]);
    }

    pub fn mul(a: Mat3, b: Mat3) Mat3 {
        return .{ .cols = .{ a.mulVec(b.cols[0]), a.mulVec(b.cols[1]), a.mulVec(b.cols[2]) } };
    }

    pub fn scale(m: Mat3, s: f64) Mat3 {
        return .{ .cols = .{ m.cols[0] * splat(s), m.cols[1] * splat(s), m.cols[2] * splat(s) } };
    }

    pub fn transpose(m: Mat3) Mat3 {
        const c = m.cols;
        return .{ .cols = .{ .{ c[0][0], c[1][0], c[2][0] }, .{ c[0][1], c[1][1], c[2][1] }, .{ c[0][2], c[1][2], c[2][2] } } };
    }

    /// 上游 la::determinant(mat3)
    pub fn determinant(m: Mat3) f64 {
        const a = m.cols;
        return a[0][0] * (a[1][1] * a[2][2] - a[2][1] * a[1][2]) + a[0][1] * (a[1][2] * a[2][0] - a[2][2] * a[1][0]) + a[0][2] * (a[1][0] * a[2][1] - a[2][0] * a[1][1]);
    }

    /// 伴随矩阵（上游 la::adjugate(mat3)）
    pub fn adjugate(m: Mat3) Mat3 {
        const a = m.cols;
        return .{ .cols = .{
            .{ a[1][1] * a[2][2] - a[2][1] * a[1][2], a[2][1] * a[0][2] - a[0][1] * a[2][2], a[0][1] * a[1][2] - a[1][1] * a[0][2] },
            .{ a[1][2] * a[2][0] - a[2][2] * a[1][0], a[2][2] * a[0][0] - a[0][2] * a[2][0], a[0][2] * a[1][0] - a[1][2] * a[0][0] },
            .{ a[1][0] * a[2][1] - a[2][0] * a[1][1], a[2][0] * a[0][1] - a[0][0] * a[2][1], a[0][0] * a[1][1] - a[1][0] * a[0][1] },
        } };
    }

    /// 上游 la::inverse = adjugate / determinant
    pub fn inverse(m: Mat3) Mat3 {
        const adj = m.adjugate();
        const det = m.determinant();
        return .{ .cols = .{ adj.cols[0] / splat(det), adj.cols[1] / splat(det), adj.cols[2] / splat(det) } };
    }
};

/// 3×4 仿射矩阵，列主序（三列线性部分 + 平移）
pub const Mat3x4 = struct {
    cols: [4]Vec3,

    pub const identity: Mat3x4 = .{ .cols = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, 0 } } };

    pub fn linear(m: Mat3x4) Mat3 {
        return .{ .cols = .{ m.cols[0], m.cols[1], m.cols[2] } };
    }

    /// m · (p, 1)
    pub fn mulPoint(m: Mat3x4, p: Vec3) Vec3 {
        return m.cols[0] * splat(p[0]) + m.cols[1] * splat(p[1]) + m.cols[2] * splat(p[2]) + m.cols[3] * splat(1);
    }

    /// a · b（b 当作最后一行是 0 0 0 1 的 4×4；上游 transform * Mat4(other)）
    pub fn mul(a: Mat3x4, b: Mat3x4) Mat3x4 {
        const l = a.linear();
        return .{ .cols = .{ l.mulVec(b.cols[0]), l.mulVec(b.cols[1]), l.mulVec(b.cols[2]), a.mulPoint(b.cols[3]) } };
    }

    pub fn eql(a: Mat3x4, b: Mat3x4) bool {
        inline for (0..4) |i| {
            if (@reduce(.Or, a.cols[i] != b.cols[i])) return false;
        }
        return true;
    }

    pub fn isFiniteM(m: Mat3x4) bool {
        inline for (0..4) |i| {
            if (!isFinite(m.cols[i])) return false;
        }
        return true;
    }

    pub fn fromArray(a: [12]f64) Mat3x4 {
        return .{ .cols = .{ .{ a[0], a[1], a[2] }, .{ a[3], a[4], a[5] }, .{ a[6], a[7], a[8] }, .{ a[9], a[10], a[11] } } };
    }
};

/// 法线的变换：线性部分的逆转置（上游 NormalTransform；结果要再单位化）
pub fn normalTransform(t: Mat3x4) Mat3 {
    return t.linear().transpose().inverse();
}

/// 包围盒（默认是空的：min = +∞、max = -∞）
pub const Box = struct {
    min: Vec3 = splat(std.math.inf(f64)),
    max: Vec3 = splat(-std.math.inf(f64)),

    pub fn fromPoints(p1: Vec3, p2: Vec3) Box {
        return .{ .min = @min(p1, p2), .max = @max(p1, p2) };
    }

    pub fn size(b: Box) Vec3 {
        return b.max - b.min;
    }

    pub fn center(b: Box) Vec3 {
        return splat(0.5) * (b.max + b.min);
    }

    /// 包含的点里绝对值最大的坐标
    pub fn scale(b: Box) f64 {
        const m = @max(@abs(b.min), @abs(b.max));
        return @max(m[0], @max(m[1], m[2]));
    }

    pub fn contains(b: Box, p: Vec3) bool {
        return @reduce(.And, p >= b.min) and @reduce(.And, b.max >= p);
    }

    pub fn unionPoint(b: *Box, p: Vec3) void {
        b.min = @min(b.min, p);
        b.max = @max(b.max, p);
    }

    pub fn unionBox(a: Box, b: Box) Box {
        return .{ .min = @min(a.min, b.min), .max = @max(a.max, b.max) };
    }

    /// 轴对齐的仿射变换（旋转是 90° 的倍数）
    pub fn transform(b: Box, t: Mat3x4) Box {
        const lo = t.mulPoint(b.min);
        const hi = t.mulPoint(b.max);
        return .{ .min = @min(lo, hi), .max = @max(lo, hi) };
    }

    pub fn doesOverlap(a: Box, b: Box) bool {
        return a.min[0] <= b.max[0] and a.min[1] <= b.max[1] and a.min[2] <= b.max[2] and a.max[0] >= b.min[0] and a.max[1] >= b.min[1] and a.max[2] >= b.min[2];
    }

    /// 点沿 z 投影在盒子的 xy 范围里（含边界；射线和缠绕数沿 z 方向用）
    pub fn doesOverlapPoint(b: Box, p: Vec3) bool {
        return p[0] <= b.max[0] and p[0] >= b.min[0] and p[1] <= b.max[1] and p[1] >= b.min[1];
    }

    pub fn isFiniteBox(b: Box) bool {
        return isFinite(b.min) and isFinite(b.max);
    }
};

/// epsilon 至少是包围盒尺度的 precision 倍；不是有限数时 -1（上游 MaxEpsilon）
pub fn maxEpsilon(min_epsilon: f64, b: Box) f64 {
    const e = @max(min_epsilon, precision * b.scale());
    return if (std.math.isFinite(e)) e else -1;
}

/// 最接近法线的轴对齐投影：取两个分量（第一个按法线方向可能取反），保证投影后逆时针、没有舍入误差
/// （上游 GetAxisAlignedProjection 是一个 2×3 的 0 / ±1 矩阵，结果和这里只差零的符号）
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
    const base2 = @max(dot2(v1, v1), dot2(v2, v2));
    if (area * area * 4 <= base2 * tol * tol) return 0;
    return if (area > 0) 1 else -1;
}

/// 最大奇异值：AᵀA 的最大特征值开方，特征值用循环 Jacobi 求
/// （上游 SpectralNorm 走完整 SVD；这里只拿来缩放 epsilon，不要求和上游逐位一致，自己定的）
pub fn spectralNorm(a: Mat3) f64 {
    const s = a.transpose().mul(a);
    var m: [3][3]f64 = undefined;
    inline for (0..3) |c| inline for (0..3) |r| {
        m[c][r] = s.cols[c][r];
    };
    const pairs = [_][2]usize{ .{ 0, 1 }, .{ 0, 2 }, .{ 1, 2 } };
    for (0..32) |_| {
        const off = m[0][1] * m[0][1] + m[0][2] * m[0][2] + m[1][2] * m[1][2];
        const diag = m[0][0] * m[0][0] + m[1][1] * m[1][1] + m[2][2] * m[2][2];
        if (off <= 1e-30 * diag) break;
        for (pairs) |pq| {
            const p = pq[0];
            const q = pq[1];
            if (m[p][q] == 0) continue;
            const theta = (m[q][q] - m[p][p]) / (2 * m[p][q]);
            const t = std.math.sign(theta) / (@abs(theta) + @sqrt(theta * theta + 1));
            const tt = if (theta == 0) 1 else t;
            const c = 1 / @sqrt(tt * tt + 1);
            const sn = tt * c;
            // m = Jᵀ m J（J 在 p、q 平面里旋转）
            for (0..3) |k| {
                const mkp = m[k][p];
                const mkq = m[k][q];
                m[k][p] = c * mkp - sn * mkq;
                m[k][q] = sn * mkp + c * mkq;
            }
            for (0..3) |k| {
                const mpk = m[p][k];
                const mqk = m[q][k];
                m[p][k] = c * mpk - sn * mqk;
                m[q][k] = sn * mpk + c * mqk;
            }
        }
    }
    return @sqrt(@max(m[0][0], @max(m[1][1], m[2][2])));
}

pub fn next3(i: u32) u32 {
    return if (i == 2) 0 else i + 1;
}

pub fn prev3(i: u32) u32 {
    return if (i == 0) 2 else i - 1;
}

const testing = std.testing;

test "linalg：矩阵逆、法线变换、包围盒" {
    const m: Mat3 = .{ .cols = .{ .{ 2, 0, 0 }, .{ 0, 4, 0 }, .{ 1, 0, 8 } } };
    const inv = m.inverse();
    const p = m.mul(inv);
    inline for (0..3) |c| inline for (0..3) |r| try testing.expectApproxEqAbs(@as(f64, if (c == r) 1 else 0), p.cols[c][r], 1e-15);
    try testing.expectEqual(@as(f64, 64), m.determinant());
    var b: Box = .{};
    b.unionPoint(.{ 1, -3, 2 });
    b.unionPoint(.{ -1, 2, 0 });
    try testing.expectEqual(@as(f64, 3), b.scale());
    try testing.expect(std.math.isNan(normalize(splat(0))[0]));
    try testing.expectEqual(splat(0), safeNormalize(splat(0)));
    // 谱范数：对角阵取最大的绝对值；旋转乘缩放不变
    try testing.expectApproxEqAbs(@as(f64, 8), spectralNorm(m), 0.5);
    const d: Mat3 = .{ .cols = .{ .{ 2, 0, 0 }, .{ 0, -5, 0 }, .{ 0, 0, 3 } } };
    try testing.expectApproxEqAbs(@as(f64, 5), spectralNorm(d), 1e-12);
    const r: Mat3 = .{ .cols = .{ .{ 0, 3, 0 }, .{ -3, 0, 0 }, .{ 0, 0, 1 } } };
    try testing.expectApproxEqAbs(@as(f64, 3), spectralNorm(r), 1e-12);
    try testing.expectEqual(@as(i32, 1), ccw(.{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, 1e-9));
    try testing.expectEqual(@as(i32, 0), ccw(.{ 0, 0 }, .{ 1, 0 }, .{ 2, 1e-12 }, 1e-9));
    const proj = axisAlignedProjection(.{ 0, -1, 0.1 });
    try testing.expectEqual(Vec2{ -3, 1 }, proj.apply(.{ 1, 2, 3 }));
}
