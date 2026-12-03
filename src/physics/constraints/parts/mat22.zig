//! 两个约束方程的部件（铰链转动、双轴平移）用的 2×2 矩阵，列主序（`cols[c][r]`）。
//! 移植自 JoltPhysics 56d45090 Jolt/Math/Matrix.h 的 Matrix<2, 2>（MIT），运算顺序一样。
const math = @import("core").math;

pub const Vec2 = [2]f32;

pub const Mat22 = struct {
    cols: [2]Vec2 = .{ .{ 0, 0 }, .{ 0, 0 } },

    pub const zero: Mat22 = .{};

    pub fn isZero(m: Mat22) bool {
        return m.cols[0][0] == 0 and m.cols[0][1] == 0 and m.cols[1][0] == 0 and m.cols[1][1] == 0;
    }

    /// 逆；行列式是 0 时返回 null（上游 SetInversed 的 2×2 特化，行列式用差积）
    pub fn inversed(m: Mat22) ?Mat22 {
        const a = m.cols[0][0];
        const b = m.cols[1][0];
        const c = m.cols[0][1];
        const d = m.cols[1][1];
        const det = math.differenceOfProducts(a, d, b, c);
        if (det == 0) return null;
        return .{ .cols = .{ .{ d / det, -c / det }, .{ -b / det, a / det } } };
    }

    /// 矩阵乘向量（上游 operator *：每行从 0 开始累加）
    pub fn mulVec(m: Mat22, v: Vec2) Vec2 {
        var out: Vec2 = undefined;
        inline for (0..2) |r| {
            var dot: f32 = 0;
            inline for (0..2) |c| dot += m.cols[c][r] * v[c];
            out[r] = dot;
        }
        return out;
    }
};

pub fn isZero2(v: Vec2) bool {
    return v[0] == 0 and v[1] == 0;
}
