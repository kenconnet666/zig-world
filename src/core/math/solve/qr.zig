//! 列主元 Householder QR（A Π = Q R，带秩判断）和用它做的最小范数最小二乘。
//!
//! 对约束求解这样用：雅可比 J（约束 × 变量）的转置做列主元 QR，选出的主元列就是一组线性无关的约束，
//! 其余约束和它们相关（冗余，残差对不上时矛盾）；变量数 - 秩 = 自由度；最小范数步只动必须动的变量
//! （欠约束的草图拖动时其余部分不乱跑，SolveSpace 的做法）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Matrix = @import("matrix.zig").Matrix;

pub const PivotedQr = struct {
    /// R 在上三角（前 rank 行有效），Householder 向量在对角线下（首元素隐含为 1）
    a: Matrix,
    tau: []f64,
    /// A Π 的第 k 列是 A 的第 perm[k] 列
    perm: []usize,
    rank: usize,

    /// 分解 src（拷一份）。主元列的剩余范数不到第一个主元的 rel_tol 倍就停，那个位置就是秩
    pub fn factor(gpa: Allocator, src: Matrix, rel_tol: f64) Allocator.Error!PivotedQr {
        var a = try src.clone(gpa);
        errdefer a.deinit(gpa);
        const m = a.rows;
        const n = a.cols;
        const kmax = @min(m, n);
        const tau = try gpa.alloc(f64, kmax);
        errdefer gpa.free(tau);
        @memset(tau, 0);
        const perm = try gpa.alloc(usize, n);
        for (perm, 0..) |*p, i| p.* = i;
        var rank = kmax;
        var first: f64 = 0;
        for (0..kmax) |k| {
            // 主元：剩余部分范数最大的列（每步重算，不用增量更新，免得消去误差）
            var best = k;
            var best_sq: f64 = -1;
            for (k..n) |j| {
                var s: f64 = 0;
                for (k..m) |i| s += a.at(i, j) * a.at(i, j);
                if (s > best_sq) {
                    best_sq = s;
                    best = j;
                }
            }
            if (best != k) {
                for (0..m) |i| std.mem.swap(f64, a.ptr(i, k), a.ptr(i, best));
                std.mem.swap(usize, &perm[k], &perm[best]);
            }
            const nrm = @sqrt(best_sq);
            if (k == 0) first = nrm;
            if (nrm == 0 or nrm <= rel_tol * first) {
                rank = k;
                break;
            }
            // 反射把 a[k.., k] 变成 (beta, 0, …)
            const x0 = a.at(k, k);
            const beta = if (x0 >= 0) -nrm else nrm;
            const v0 = x0 - beta;
            for (k + 1..m) |i| a.ptr(i, k).* /= v0;
            tau[k] = (beta - x0) / beta;
            a.ptr(k, k).* = beta;
            for (k + 1..n) |j| {
                var s = a.at(k, j);
                for (k + 1..m) |i| s += a.at(i, k) * a.at(i, j);
                s *= tau[k];
                a.ptr(k, j).* -= s;
                for (k + 1..m) |i| a.ptr(i, j).* -= s * a.at(i, k);
            }
        }
        return .{ .a = a, .tau = tau, .perm = perm, .rank = rank };
    }

    pub fn deinit(q: *PivotedQr, gpa: Allocator) void {
        q.a.deinit(gpa);
        gpa.free(q.tau);
        gpa.free(q.perm);
        q.* = undefined;
    }

    fn reflect(q: PivotedQr, k: usize, x: []f64) void {
        var s = x[k];
        for (k + 1..q.a.rows) |i| s += q.a.at(i, k) * x[i];
        s *= q.tau[k];
        x[k] -= s;
        for (k + 1..q.a.rows) |i| x[i] -= s * q.a.at(i, k);
    }

    /// x ← Qᵀ x（x 长度是行数）
    pub fn applyQt(q: PivotedQr, x: []f64) void {
        for (0..q.rank) |k| q.reflect(k, x);
    }

    /// x ← Q x
    pub fn applyQ(q: PivotedQr, x: []f64) void {
        var k = q.rank;
        while (k > 0) {
            k -= 1;
            q.reflect(k, x);
        }
    }

    /// R 的 (i, j) 元（i ≤ j）
    pub fn r(q: PivotedQr, i: usize, j: usize) f64 {
        return q.a.at(i, j);
    }

    /// A x ≈ b 的最小二乘基本解（秩之外的变量取 0）。b 被改成 Qᵀ b
    pub fn leastSquares(q: PivotedQr, b: []f64, x: []f64) void {
        std.debug.assert(b.len == q.a.rows and x.len == q.a.cols);
        q.applyQt(b);
        @memset(x, 0);
        var k = q.rank;
        while (k > 0) {
            k -= 1;
            var v = b[k];
            for (k + 1..q.rank) |j| v -= q.r(k, j) * x[q.perm[j]];
            x[q.perm[k]] = v / q.r(k, k);
        }
    }
};

/// J x ≈ b 的最小范数最小二乘：对 Jᵀ 做列主元 QR（Jᵀ Π = Q R，秩 r），
/// 则 J = Π Rᵀ Qᵀ，前 r 个主元行（约束）恰好满足，其余行是它们的线性组合（只在相容时满足）
pub const MinNorm = struct {
    qr: PivotedQr,

    pub fn init(gpa: Allocator, j: Matrix, rel_tol: f64) Allocator.Error!MinNorm {
        var t = try j.transpose(gpa);
        defer t.deinit(gpa);
        return .{ .qr = try PivotedQr.factor(gpa, t, rel_tol) };
    }

    pub fn deinit(s: *MinNorm, gpa: Allocator) void {
        s.qr.deinit(gpa);
    }

    pub fn rank(s: MinNorm) usize {
        return s.qr.rank;
    }

    /// J 的行数（约束）、列数（变量）：分解的是 Jᵀ
    pub fn rows(s: MinNorm) usize {
        return s.qr.a.cols;
    }
    pub fn cols(s: MinNorm) usize {
        return s.qr.a.rows;
    }

    /// 主元约束（线性无关的一组）是 perm[0..rank]，其余是冗余或矛盾的
    pub fn dependent(s: MinNorm) []const usize {
        return s.qr.perm[s.qr.rank..];
    }

    /// 每个变量在零空间里的分量 ‖Q[i, r..n]‖（Jᵀ Π = Q R，零空间是 Q 的后 n - r 列）：
    /// 0 是被约束死了，大于 0 是还能动（草图里欠约束的实体标蓝用）
    pub fn freedom(s: MinNorm, gpa: Allocator, out: []f64) Allocator.Error!void {
        const q = s.qr;
        const n = q.a.rows;
        std.debug.assert(out.len == n);
        @memset(out, 0);
        const col = try gpa.alloc(f64, n);
        defer gpa.free(col);
        for (q.rank..n) |k| {
            @memset(col, 0);
            col[k] = 1;
            q.applyQ(col);
            for (out, col) |*o, c| o.* += c * c;
        }
        for (out) |*o| o.* = @sqrt(o.*);
    }

    /// x（长度是变量数）= 最小范数解
    pub fn solve(s: MinNorm, b: []const f64, x: []f64) void {
        const q = s.qr;
        std.debug.assert(b.len == q.a.cols and x.len == q.a.rows);
        @memset(x, 0);
        // R11ᵀ z = (Πᵀ b)[0..r]，R11ᵀ 是下三角：前代
        for (0..q.rank) |k| {
            var v = b[q.perm[k]];
            for (0..k) |i| v -= q.r(i, k) * x[i];
            x[k] = v / q.r(k, k);
        }
        q.applyQ(x);
    }
};

const testing = std.testing;

test "列主元 QR：秩、Q R 还原、最小范数解" {
    const gpa = testing.allocator;
    // 第三行 = 第一行 + 第二行：秩 2
    var j = try Matrix.init(gpa, 3, 3);
    defer j.deinit(gpa);
    @memcpy(j.data, &[_]f64{ 1, 2, 0, 0, 1, 1, 1, 3, 1 });
    var ms = try MinNorm.init(gpa, j, 1e-10);
    defer ms.deinit(gpa);
    try testing.expectEqual(@as(usize, 2), ms.rank());
    try testing.expectEqual(@as(usize, 1), ms.dependent().len);
    // 相容的右端：解满足全部三个方程，且和零空间正交（最小范数）
    const b = [_]f64{ 1, 2, 3 };
    var x: [3]f64 = undefined;
    ms.solve(&b, &x);
    var jx: [3]f64 = undefined;
    j.mulVec(&x, &jx);
    for (jx, b) |p, q| try testing.expectApproxEqAbs(q, p, 1e-12);
    // 零空间方向 (2, -1, 1)
    try testing.expectApproxEqAbs(@as(f64, 0), 2 * x[0] - x[1] + x[2], 1e-12);
    // 每个变量在零空间里的分量 = |(2, -1, 1)| 归一化后的各分量的绝对值
    var fr: [3]f64 = undefined;
    try ms.freedom(gpa, &fr);
    try testing.expectApproxEqAbs(@as(f64, 2) / @sqrt(6.0), fr[0], 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1) / @sqrt(6.0), fr[1], 1e-12);
    // 满秩方阵：Q R = A Π
    var a = try Matrix.init(gpa, 3, 3);
    defer a.deinit(gpa);
    @memcpy(a.data, &[_]f64{ 4, 1, 0, 1, 3, 1, 0, 1, 2 });
    var qr = try PivotedQr.factor(gpa, a, 1e-12);
    defer qr.deinit(gpa);
    try testing.expectEqual(@as(usize, 3), qr.rank);
    for (0..3) |c| {
        var col: [3]f64 = .{ 0, 0, 0 };
        for (0..c + 1) |i| col[i] = qr.r(i, c);
        qr.applyQ(&col);
        for (0..3) |i| try testing.expectApproxEqAbs(a.at(i, qr.perm[c]), col[i], 1e-12);
    }
    // 超定方程的最小二乘：拟合 y = 1 + 2t
    var ls = try Matrix.init(gpa, 4, 2);
    defer ls.deinit(gpa);
    @memcpy(ls.data, &[_]f64{ 1, 0, 1, 1, 1, 2, 1, 3 });
    var lq = try PivotedQr.factor(gpa, ls, 1e-12);
    defer lq.deinit(gpa);
    var rhs = [_]f64{ 1.1, 2.9, 5.1, 6.9 };
    var sol: [2]f64 = undefined;
    lq.leastSquares(&rhs, &sol);
    try testing.expectApproxEqAbs(@as(f64, 1.06), sol[0], 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1.96), sol[1], 1e-12);
}
