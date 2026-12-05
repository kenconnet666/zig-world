//! 双精度的 3×3 矩阵和 3×4 仿射矩阵（列主序，列向量约定 `p' = M * p`）：网格布尔的变换、法线变换。
//! 运算顺序照 Manifold 的 linalg.h（矩阵乘向量按列累加、行列式和伴随矩阵按上游的展开），结果和上游逐位一致。
//! 移植自 Manifold v3.5.2 include/manifold/linalg.h、src/utils.h（Apache-2.0）。
const std = @import("std");
const vec = @import("vec.zig");
const Vec3d = vec.Vec3d;

fn s3(x: f64) Vec3d {
    return @splat(x);
}

/// 3×3 矩阵，列主序
pub const Mat3d = struct {
    cols: [3]Vec3d,

    pub const identity: Mat3d = .{ .cols = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } } };

    pub fn mulVec(m: Mat3d, v: Vec3d) Vec3d {
        return m.cols[0] * s3(v[0]) + m.cols[1] * s3(v[1]) + m.cols[2] * s3(v[2]);
    }

    pub fn mul(a: Mat3d, b: Mat3d) Mat3d {
        return .{ .cols = .{ a.mulVec(b.cols[0]), a.mulVec(b.cols[1]), a.mulVec(b.cols[2]) } };
    }

    pub fn scale(m: Mat3d, s: f64) Mat3d {
        return .{ .cols = .{ m.cols[0] * s3(s), m.cols[1] * s3(s), m.cols[2] * s3(s) } };
    }

    pub fn transpose(m: Mat3d) Mat3d {
        const c = m.cols;
        return .{ .cols = .{ .{ c[0][0], c[1][0], c[2][0] }, .{ c[0][1], c[1][1], c[2][1] }, .{ c[0][2], c[1][2], c[2][2] } } };
    }

    pub fn determinant(m: Mat3d) f64 {
        const a = m.cols;
        return a[0][0] * (a[1][1] * a[2][2] - a[2][1] * a[1][2]) + a[0][1] * (a[1][2] * a[2][0] - a[2][2] * a[1][0]) + a[0][2] * (a[1][0] * a[2][1] - a[2][0] * a[1][1]);
    }

    /// 伴随矩阵
    pub fn adjugate(m: Mat3d) Mat3d {
        const a = m.cols;
        return .{ .cols = .{
            .{ a[1][1] * a[2][2] - a[2][1] * a[1][2], a[2][1] * a[0][2] - a[0][1] * a[2][2], a[0][1] * a[1][2] - a[1][1] * a[0][2] },
            .{ a[1][2] * a[2][0] - a[2][2] * a[1][0], a[2][2] * a[0][0] - a[0][2] * a[2][0], a[0][2] * a[1][0] - a[1][2] * a[0][0] },
            .{ a[1][0] * a[2][1] - a[2][0] * a[1][1], a[2][0] * a[0][1] - a[0][0] * a[2][1], a[0][0] * a[1][1] - a[1][0] * a[0][1] },
        } };
    }

    /// 伴随矩阵 / 行列式（奇异时得无穷大 / NaN，同上游）
    pub fn inverse(m: Mat3d) Mat3d {
        const adj = m.adjugate();
        const det = m.determinant();
        return .{ .cols = .{ adj.cols[0] / s3(det), adj.cols[1] / s3(det), adj.cols[2] / s3(det) } };
    }

    /// 最大奇异值：AᵀA 的最大特征值开方，特征值用循环 Jacobi 求
    ///（上游 SpectralNorm 走完整 SVD；只拿来缩放容差，不要求和上游逐位一致，自己定的）
    pub fn spectralNorm(a: Mat3d) f64 {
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
};

/// 3×4 仿射矩阵，列主序（三列线性部分 + 平移）
pub const Mat3x4d = struct {
    cols: [4]Vec3d,

    pub const identity: Mat3x4d = .{ .cols = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, 0 } } };

    pub fn linear(m: Mat3x4d) Mat3d {
        return .{ .cols = .{ m.cols[0], m.cols[1], m.cols[2] } };
    }

    /// m · (p, 1)
    pub fn mulPoint(m: Mat3x4d, p: Vec3d) Vec3d {
        return m.cols[0] * s3(p[0]) + m.cols[1] * s3(p[1]) + m.cols[2] * s3(p[2]) + m.cols[3] * s3(1);
    }

    /// a · b（b 当作最后一行是 0 0 0 1 的 4×4）
    pub fn mul(a: Mat3x4d, b: Mat3x4d) Mat3x4d {
        const l = a.linear();
        return .{ .cols = .{ l.mulVec(b.cols[0]), l.mulVec(b.cols[1]), l.mulVec(b.cols[2]), a.mulPoint(b.cols[3]) } };
    }

    pub fn eql(a: Mat3x4d, b: Mat3x4d) bool {
        inline for (0..4) |i| {
            if (@reduce(.Or, a.cols[i] != b.cols[i])) return false;
        }
        return true;
    }

    pub fn isFinite(m: Mat3x4d) bool {
        inline for (0..4) |i| {
            if (!vec.isFinite(m.cols[i])) return false;
        }
        return true;
    }

    /// 列主序的 12 个数
    pub fn fromArray(a: [12]f64) Mat3x4d {
        return .{ .cols = .{ .{ a[0], a[1], a[2] }, .{ a[3], a[4], a[5] }, .{ a[6], a[7], a[8] }, .{ a[9], a[10], a[11] } } };
    }

    /// 线性部分乘向量（不加平移）
    pub fn mulVec(m: Mat3x4d, v: Vec3d) Vec3d {
        return m.cols[0] * s3(v[0]) + m.cols[1] * s3(v[1]) + m.cols[2] * s3(v[2]);
    }

    /// 逆变换（线性部分可逆时）：(L, t)⁻¹ = (L⁻¹, -L⁻¹ t)
    pub fn inverse(m: Mat3x4d) Mat3x4d {
        const li = m.linear().inverse();
        return .{ .cols = .{ li.cols[0], li.cols[1], li.cols[2], -li.mulVec(m.cols[3]) } };
    }

    /// 平移
    pub fn translation(t: Vec3d) Mat3x4d {
        var m = identity;
        m.cols[3] = t;
        return m;
    }

    /// 绕过原点的单位轴 axis 转 angle 弧度（Rodrigues 公式，右手）
    pub fn rotation(axis: Vec3d, angle: f64) Mat3x4d {
        const s = @sin(angle);
        const c = @cos(angle);
        const k = 1 - c;
        const a = axis;
        return .{ .cols = .{
            .{ k * a[0] * a[0] + c, k * a[0] * a[1] + s * a[2], k * a[0] * a[2] - s * a[1] },
            .{ k * a[0] * a[1] - s * a[2], k * a[1] * a[1] + c, k * a[1] * a[2] + s * a[0] },
            .{ k * a[0] * a[2] + s * a[1], k * a[1] * a[2] - s * a[0], k * a[2] * a[2] + c },
            .{ 0, 0, 0 },
        } };
    }

    /// 均匀 / 各轴缩放
    pub fn scaling(s: Vec3d) Mat3x4d {
        return .{ .cols = .{ .{ s[0], 0, 0 }, .{ 0, s[1], 0 }, .{ 0, 0, s[2] }, .{ 0, 0, 0 } } };
    }

    /// 法线的变换：线性部分的逆转置（结果要再单位化）
    pub fn normalMatrix(m: Mat3x4d) Mat3d {
        return m.linear().transpose().inverse();
    }
};

const testing = std.testing;

test "3×3 / 3×4 矩阵：逆、行列式、谱范数、仿射变换" {
    const m: Mat3d = .{ .cols = .{ .{ 2, 0, 0 }, .{ 0, 4, 0 }, .{ 1, 0, 8 } } };
    const p = m.mul(m.inverse());
    inline for (0..3) |c| inline for (0..3) |r| try testing.expectApproxEqAbs(@as(f64, if (c == r) 1 else 0), p.cols[c][r], 1e-15);
    try testing.expectEqual(@as(f64, 64), m.determinant());
    // 谱范数：对角阵取最大的绝对值；旋转乘缩放不变
    try testing.expectApproxEqAbs(@as(f64, 8), m.spectralNorm(), 0.5);
    const d: Mat3d = .{ .cols = .{ .{ 2, 0, 0 }, .{ 0, -5, 0 }, .{ 0, 0, 3 } } };
    try testing.expectApproxEqAbs(@as(f64, 5), d.spectralNorm(), 1e-12);
    const r: Mat3d = .{ .cols = .{ .{ 0, 3, 0 }, .{ -3, 0, 0 }, .{ 0, 0, 1 } } };
    try testing.expectApproxEqAbs(@as(f64, 3), r.spectralNorm(), 1e-12);
    const t: Mat3x4d = .{ .cols = .{ .{ 2, 0, 0 }, .{ 0, 2, 0 }, .{ 0, 0, 2 }, .{ 1, 2, 3 } } };
    try testing.expectEqual(Vec3d{ 3, 4, 5 }, t.mulPoint(.{ 1, 1, 1 }));
    try testing.expect(t.mul(Mat3x4d.identity).eql(t));
    try testing.expectEqual(Vec3d{ 0.5, 0, 0 }, t.normalMatrix().mulVec(.{ 1, 0, 0 }));
    // 逆变换、旋转
    const ti = t.inverse();
    try testing.expectEqual(Vec3d{ 1, 1, 1 }, ti.mulPoint(.{ 3, 4, 5 }));
    const rz = Mat3x4d.rotation(.{ 0, 0, 1 }, std.math.pi / 2.0);
    const q = rz.mulPoint(.{ 1, 0, 0 });
    try testing.expectApproxEqAbs(@as(f64, 0), q[0], 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 1), q[1], 1e-15);
    try testing.expectEqual(Vec3d{ 2, 0, 0 }, Mat3x4d.translation(.{ 1, 0, 0 }).mul(Mat3x4d.scaling(.{ 1, 1, 1 })).mulPoint(.{ 1, 0, 0 }));
}
