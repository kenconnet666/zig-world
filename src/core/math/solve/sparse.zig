//! 稀疏的方程组求解：上千个约束的草图实时拖动（docs/design/mech.md 的 M1）。稠密的牛顿每步一次 QR，
//! 1000 × 1000 的雅可比是 O(m n²)，拖动做不到每帧一次。这里：
//! - `Sparse`：按行压缩的稀疏矩阵（CSR），按行追加；
//! - `lsqr`：Paige–Saunders 的 LSQR，只要 A v 和 Aᵀ u，从 0 出发收敛到最小范数的最小二乘解：
//!   冗余的约束（相容）照常解、矛盾的给最小二乘，欠约束时只动必须动的变量（和稠密的最小范数步一样的性质）；
//! - `solve`：每步用 LSQR 解线性化方程的高斯–牛顿，回溯线搜索（同 nonlinear.zig 的 newton）。
//!
//! 问题是鸭子类型：`pub fn evalSparse(self, x: []const f64, f: []f64, jac: ?*Sparse) Allocator.Error!void`，
//! jac 不是 null 时先 `clear`，再每行 `beginRow` + 若干个 `put`，最后 `finish`。
//! 连通分量不单独拆：块对角的系统 LSQR 一样处理（各分量的迭代互不影响）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const nonlinear = @import("nonlinear.zig");

pub const Sparse = struct {
    cols: usize,
    /// 第 i 行的元素是 col[start[i]..start[i + 1]]（finish 之后 start 有 rows + 1 个）
    start: std.ArrayList(u32) = .empty,
    col: std.ArrayList(u32) = .empty,
    val: std.ArrayList(f64) = .empty,

    pub fn init(cols: usize) Sparse {
        return .{ .cols = cols };
    }
    pub fn deinit(s: *Sparse, gpa: Allocator) void {
        s.start.deinit(gpa);
        s.col.deinit(gpa);
        s.val.deinit(gpa);
    }
    pub fn clear(s: *Sparse) void {
        s.start.clearRetainingCapacity();
        s.col.clearRetainingCapacity();
        s.val.clearRetainingCapacity();
    }
    pub fn beginRow(s: *Sparse, gpa: Allocator) Allocator.Error!void {
        try s.start.append(gpa, @intCast(s.col.items.len));
    }
    /// 这一行的一个元素（同一列重复写会加起来）
    pub fn put(s: *Sparse, gpa: Allocator, c: usize, v: f64) Allocator.Error!void {
        try s.col.append(gpa, @intCast(c));
        try s.val.append(gpa, v);
    }
    pub fn finish(s: *Sparse, gpa: Allocator) Allocator.Error!void {
        try s.start.append(gpa, @intCast(s.col.items.len));
    }
    pub fn rows(s: *const Sparse) usize {
        return s.start.items.len -| 1;
    }

    /// y = A x
    pub fn mulVec(s: *const Sparse, x: []const f64, y: []f64) void {
        for (y, 0..) |*o, i| {
            var acc: f64 = 0;
            for (s.start.items[i]..s.start.items[i + 1]) |k| acc += s.val.items[k] * x[s.col.items[k]];
            o.* = acc;
        }
    }
    /// y = Aᵀ x
    pub fn mulTransVec(s: *const Sparse, x: []const f64, y: []f64) void {
        @memset(y, 0);
        for (x, 0..) |xi, i| {
            if (xi == 0) continue;
            for (s.start.items[i]..s.start.items[i + 1]) |k| y[s.col.items[k]] += s.val.items[k] * xi;
        }
    }
};

pub const LsqrOptions = struct {
    /// 相对容差：|r| ≤ atol |b| 或 |Aᵀ r| ≤ atol |A| |r| 就停
    atol: f64 = 1e-12,
    /// 最多迭代次数（0 是 4 × 列数）
    max_iterations: usize = 0,
};

/// 最小范数的最小二乘解 min |x| s.t. x 使 |A x - b| 最小（x 进来的值不用，出去是解）；返回迭代次数
pub fn lsqr(gpa: Allocator, a: *const Sparse, b: []const f64, x: []f64, o: LsqrOptions) Allocator.Error!usize {
    const m = b.len;
    const n = x.len;
    @memset(x, 0);
    const buf = try gpa.alloc(f64, m + 2 * n);
    defer gpa.free(buf);
    const u = buf[0..m];
    const v = buf[m..][0..n];
    const w = buf[m + n ..][0..n];
    @memcpy(u, b);
    var beta = norm(u);
    if (beta == 0) return 0;
    scale(u, 1 / beta);
    a.mulTransVec(u, v);
    var alpha = norm(v);
    if (alpha == 0) return 0;
    scale(v, 1 / alpha);
    @memcpy(w, v);
    var phi_bar = beta;
    var rho_bar = alpha;
    const b_norm = beta;
    // |A| 的估计（Frobenius 范数的累加，同原文）
    var a_norm2: f64 = alpha * alpha;
    const tmp_u = try gpa.alloc(f64, m);
    defer gpa.free(tmp_u);
    const tmp_v = try gpa.alloc(f64, n);
    defer gpa.free(tmp_v);
    const limit = if (o.max_iterations > 0) o.max_iterations else 4 * n + 20;
    var it: usize = 0;
    while (it < limit) : (it += 1) {
        // 双对角化：β u = A v - α u，α v = Aᵀ u - β v
        a.mulVec(v, tmp_u);
        for (u, tmp_u) |*ui, t| ui.* = t - alpha * ui.*;
        beta = norm(u);
        if (beta > 0) scale(u, 1 / beta);
        a.mulTransVec(u, tmp_v);
        for (v, tmp_v) |*vi, t| vi.* = t - beta * vi.*;
        alpha = norm(v);
        if (alpha > 0) scale(v, 1 / alpha);
        a_norm2 += alpha * alpha + beta * beta;
        // 平面旋转消掉 β
        const rho = std.math.hypot(rho_bar, beta);
        const c = rho_bar / rho;
        const s = beta / rho;
        const theta = s * alpha;
        rho_bar = -c * alpha;
        const phi = c * phi_bar;
        phi_bar = s * phi_bar;
        for (x, w) |*xi, wi| xi.* += (phi / rho) * wi;
        for (w, v) |*wi, vi| wi.* = vi - (theta / rho) * wi.*;
        // |r| = φ̄，|Aᵀ r| = φ̄ α |c|
        const r_norm = phi_bar;
        const ar_norm = phi_bar * alpha * @abs(c);
        if (r_norm <= o.atol * b_norm) return it + 1;
        if (ar_norm <= o.atol * @sqrt(a_norm2) * r_norm) return it + 1;
        if (alpha == 0 or beta == 0) return it + 1;
    }
    return it;
}

fn norm(v: []const f64) f64 {
    var s: f64 = 0;
    for (v) |x| s += x * x;
    return @sqrt(s);
}
fn scale(v: []f64, k: f64) void {
    for (v) |*x| x.* *= k;
}

/// 解 f(x) = 0（高斯–牛顿，每步 LSQR 的最小范数步，回溯：残差平方和下降才接受）
pub fn solve(gpa: Allocator, problem: anytype, residuals: usize, x: []f64, opts: nonlinear.Options) Allocator.Error!nonlinear.Result {
    return solveWeighted(gpa, problem, residuals, x, opts, null);
}

/// 同 solve，步长按列加权：h = c ⊙ z，z 是 (J diag(c)) z = -f 的最小范数解，也就是最小化 Σ (hᵢ / cᵢ)²：
/// c 小的变量挨动贵、尽量不动（草图拖动：被拖的点先放到目标，约束满足得了就停在那，满足不了才退回来，同 SolveSpace）
pub fn solveWeighted(gpa: Allocator, problem: anytype, residuals: usize, x: []f64, opts: nonlinear.Options, weights: ?[]const f64) Allocator.Error!nonlinear.Result {
    const m = residuals;
    const n = x.len;
    const buf = try gpa.alloc(f64, 3 * m + 2 * n);
    defer gpa.free(buf);
    const f = buf[0..m];
    const f_new = buf[m .. 2 * m];
    const neg_f = buf[2 * m .. 3 * m];
    const h = buf[3 * m ..][0..n];
    const x_new = buf[3 * m + n ..][0..n];
    var jac: Sparse = .init(n);
    defer jac.deinit(gpa);
    var it: u32 = 0;
    while (it < opts.max_iterations) : (it += 1) {
        try problem.evalSparse(x, f, &jac);
        const r = normInf(f);
        if (r < opts.tolerance) return .{ .status = .converged, .iterations = it, .residual = r };
        for (neg_f, f) |*a, b| a.* = -b;
        if (weights) |c| for (jac.col.items, jac.val.items) |j, *v| {
            v.* *= c[j];
        };
        // 先试带状的直接法（快），带宽太大或这一步不接受（矛盾的约束：正则化解出的步很大）再用 LSQR
        const f0 = dot(f, f);
        var accepted = false;
        for (0..2) |attempt| {
            const direct = attempt == 0 and try bandedStep(gpa, &jac, neg_f, h);
            if (attempt == 0 and !direct) continue;
            if (!direct) _ = try lsqr(gpa, &jac, neg_f, h, .{ .atol = 1e-10 });
            if (weights) |c| for (h, c) |*hi, ci| {
                hi.* *= ci;
            };
            var step: f64 = 1;
            accepted = for (0..30) |_| {
                for (x_new, x, h) |*xn, xi, hi| xn.* = xi + step * hi;
                try problem.evalSparse(x_new, f_new, null);
                if (dot(f_new, f_new) < f0) break true;
                step /= 2;
            } else false;
            if (accepted) break;
        }
        if (!accepted) return .{ .status = .stalled, .iterations = it, .residual = r };
        @memcpy(x, x_new);
    }
    try problem.evalSparse(x, f, null);
    const r = normInf(f);
    return .{ .status = if (r < opts.tolerance) .converged else .max_iterations, .iterations = it, .residual = r };
}

/// 带状直接法允许的最大带宽（代价 O(m b²)：1000 行、带宽 200 是 4 × 10⁷）
const max_band = 200;

/// 最小范数步的直接法：h = Aᵀ y，(A Aᵀ + μ I) y = b。草图的约束图是链、环（轮廓上的点首尾相接），
/// 迭代法要按链长传播好多轮（143 个正方形一串：LSQR 每步 500 次迭代）；行按 Reverse Cuthill–McKee 重排后 A Aᵀ 是窄带，
/// 带状 Cholesky 一次解完。冗余的行让 A Aᵀ 奇异：加很小的 μ，相容时零空间里的分量经 Aᵀ 变成 0。
/// 带宽超过 max_band 时返回 false（调用方用 LSQR）
pub fn bandedStep(gpa: Allocator, a: *const Sparse, b: []const f64, h: []f64) Allocator.Error!bool {
    const m = a.rows();
    const n = a.cols;
    if (m == 0) {
        @memset(h, 0);
        return true;
    }
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const ar = arena.allocator();
    // 每行按列排好、同列合并
    const Entry = struct { c: u32, v: f64 };
    const rs = try ar.alloc(u32, m + 1);
    var entries: std.ArrayList(Entry) = .empty;
    for (0..m) |i| {
        rs[i] = @intCast(entries.items.len);
        const lo = entries.items.len;
        for (a.start.items[i]..a.start.items[i + 1]) |k| try entries.append(ar, .{ .c = a.col.items[k], .v = a.val.items[k] });
        const row = entries.items[lo..];
        std.mem.sort(Entry, row, {}, struct {
            fn less(_: void, x: Entry, y: Entry) bool {
                return x.c < y.c;
            }
        }.less);
        var w: usize = 0;
        for (row) |e| {
            if (w > 0 and row[w - 1].c == e.c) row[w - 1].v += e.v else {
                row[w] = e;
                w += 1;
            }
        }
        entries.shrinkRetainingCapacity(lo + w);
    }
    rs[m] = @intCast(entries.items.len);
    const ent = entries.items;
    // 列 → 用到它的行
    const cs = try ar.alloc(u32, n + 1);
    @memset(cs, 0);
    for (ent) |e| cs[e.c + 1] += 1;
    for (0..n) |c| cs[c + 1] += cs[c];
    const crow = try ar.alloc(u32, ent.len);
    const fill = try ar.dupe(u32, cs[0..n]);
    for (0..m) |i| for (ent[rs[i]..rs[i + 1]]) |e| {
        crow[fill[e.c]] = @intCast(i);
        fill[e.c] += 1;
    };
    // 行的度（近似：经过各列的行数之和）
    const degree = try ar.alloc(u32, m);
    for (degree, 0..) |*d, i| {
        var s: u32 = 0;
        for (ent[rs[i]..rs[i + 1]]) |e| s += cs[e.c + 1] - cs[e.c];
        d.* = s;
    }
    // Cuthill–McKee：每个连通块从度最小的行开始广度优先，邻居按度从小到大入队；最后反过来
    const order = try ar.alloc(u32, m);
    const seen = try ar.alloc(bool, m);
    @memset(seen, false);
    var count: usize = 0;
    var nbrs: std.ArrayList(u32) = .empty;
    while (count < m) {
        var start: usize = 0;
        var best: u32 = std.math.maxInt(u32);
        for (0..m) |i| if (!seen[i] and degree[i] < best) {
            best = degree[i];
            start = i;
        };
        seen[start] = true;
        order[count] = @intCast(start);
        var head = count;
        count += 1;
        while (head < count) : (head += 1) {
            const i = order[head];
            nbrs.clearRetainingCapacity();
            for (ent[rs[i]..rs[i + 1]]) |e| for (crow[cs[e.c]..cs[e.c + 1]]) |j| if (!seen[j]) {
                seen[j] = true;
                try nbrs.append(ar, j);
            };
            std.mem.sort(u32, nbrs.items, degree, struct {
                fn less(dg: []const u32, x: u32, y: u32) bool {
                    return dg[x] < dg[y];
                }
            }.less);
            for (nbrs.items) |j| {
                order[count] = j;
                count += 1;
            }
        }
    }
    std.mem.reverse(u32, order);
    const pos = try ar.alloc(u32, m);
    for (order, 0..) |old, new| pos[old] = @intCast(new);
    // 带宽
    var band: usize = 0;
    for (0..m) |i| for (ent[rs[i]..rs[i + 1]]) |e| for (crow[cs[e.c]..cs[e.c + 1]]) |j| {
        band = @max(band, if (pos[i] > pos[j]) pos[i] - pos[j] else pos[j] - pos[i]);
    };
    if (band > max_band) return false;
    const w = band + 1;
    // 下带：L[i][i - k] 存在 l[i * w + k]（先放 A Aᵀ 的下三角，再原地分解）
    const l = try ar.alloc(f64, m * w);
    @memset(l, 0);
    for (0..m) |i| {
        const pi = pos[i];
        for (ent[rs[i]..rs[i + 1]]) |e| for (crow[cs[e.c]..cs[e.c + 1]]) |j| {
            const pj = pos[j];
            if (pj > pi) continue;
            // Aᵢⱼ 里列 c 的那一项（行 j 在列 c 上的值：二分查）
            const row_j = ent[rs[j]..rs[j + 1]];
            var lo: usize = 0;
            var hi: usize = row_j.len;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                if (row_j[mid].c < e.c) lo = mid + 1 else hi = mid;
            }
            l[pi * w + (pi - pj)] += e.v * row_j[lo].v;
        };
    }
    var max_diag: f64 = 0;
    for (0..m) |i| max_diag = @max(max_diag, l[i * w]);
    const mu = 1e-12 * max_diag + 1e-300;
    for (0..m) |i| l[i * w] += mu;
    // 带状 Cholesky
    for (0..m) |i| {
        const k0 = i -| band;
        for (k0..i + 1) |k| {
            var s = l[i * w + (i - k)];
            const p0 = @max(k0, k -| band);
            for (p0..k) |p| s -= l[i * w + (i - p)] * l[k * w + (k - p)];
            if (k == i) {
                l[i * w] = @sqrt(@max(s, mu));
            } else l[i * w + (i - k)] = s / l[k * w];
        }
    }
    // L z = b（重排后），Lᵀ y = z
    const y = try ar.alloc(f64, m);
    for (0..m) |i| {
        var s = b[order[i]];
        for ((i -| band)..i) |p| s -= l[i * w + (i - p)] * y[p];
        y[i] = s / l[i * w];
    }
    var i = m;
    while (i > 0) {
        i -= 1;
        var s = y[i];
        for (i + 1..@min(m, i + band + 1)) |q| s -= l[q * w + (q - i)] * y[q];
        y[i] = s / l[i * w];
    }
    const y_old = try ar.alloc(f64, m);
    for (order, 0..) |old, new| y_old[old] = y[new];
    a.mulTransVec(y_old, h);
    return true;
}

fn dot(a: []const f64, b: []const f64) f64 {
    var s: f64 = 0;
    for (a, b) |x, y| s += x * y;
    return s;
}
fn normInf(v: []const f64) f64 {
    var s: f64 = 0;
    for (v) |x| s = @max(s, @abs(x));
    return s;
}

const testing = std.testing;

test "稀疏：LSQR 解出满秩方阵、欠定时取最小范数解、矛盾时取最小二乘" {
    const gpa = testing.allocator;
    var a: Sparse = .init(2);
    defer a.deinit(gpa);
    // [2 1; 1 3] x = [3; 5] → x = (0.8, 1.4)
    try a.beginRow(gpa);
    try a.put(gpa, 0, 2);
    try a.put(gpa, 1, 1);
    try a.beginRow(gpa);
    try a.put(gpa, 0, 1);
    try a.put(gpa, 1, 3);
    try a.finish(gpa);
    var x: [2]f64 = undefined;
    _ = try lsqr(gpa, &a, &.{ 3, 5 }, &x, .{});
    try testing.expectApproxEqAbs(@as(f64, 0.8), x[0], 1e-10);
    try testing.expectApproxEqAbs(@as(f64, 1.4), x[1], 1e-10);
    // x + y = 2（欠定）：最小范数 (1, 1)
    a.clear();
    try a.beginRow(gpa);
    try a.put(gpa, 0, 1);
    try a.put(gpa, 1, 1);
    try a.finish(gpa);
    _ = try lsqr(gpa, &a, &.{2}, &x, .{});
    try testing.expectApproxEqAbs(@as(f64, 1), x[0], 1e-10);
    try testing.expectApproxEqAbs(@as(f64, 1), x[1], 1e-10);
    // x = 1、x = 3（矛盾）、y = 2：x 取 2
    a.clear();
    for ([_][2]f64{ .{ 0, 1 }, .{ 0, 1 }, .{ 1, 1 } }) |e| {
        try a.beginRow(gpa);
        try a.put(gpa, @intFromFloat(e[0]), e[1]);
    }
    try a.finish(gpa);
    _ = try lsqr(gpa, &a, &.{ 1, 3, 2 }, &x, .{});
    try testing.expectApproxEqAbs(@as(f64, 2), x[0], 1e-10);
    try testing.expectApproxEqAbs(@as(f64, 2), x[1], 1e-10);
}

/// 单位圆上的点（同 nonlinear.zig 的 Circle，稀疏的写法）
const Circle = struct {
    pub fn evalSparse(_: @This(), x: []const f64, f: []f64, jac: ?*Sparse) Allocator.Error!void {
        f[0] = x[0] * x[0] + x[1] * x[1] - 1;
        if (jac) |j| {
            j.clear();
            try j.beginRow(testing.allocator);
            try j.put(testing.allocator, 0, 2 * x[0]);
            try j.put(testing.allocator, 1, 2 * x[1]);
            try j.finish(testing.allocator);
        }
    }
};

test "稀疏：带状直接法和 LSQR 给出同样的最小范数步（冗余的行也一样）" {
    const gpa = testing.allocator;
    var a: Sparse = .init(4);
    defer a.deinit(gpa);
    // 链：x0 - x1、x1 - x2、x2 - x3、x0 + x3，再重复一行 x0 - x1（冗余）
    const rows = [_][2][2]f64{ .{ .{ 0, 1 }, .{ 1, -1 } }, .{ .{ 1, 1 }, .{ 2, -1 } }, .{ .{ 2, 1 }, .{ 3, -1 } }, .{ .{ 0, 1 }, .{ 3, 1 } }, .{ .{ 0, 1 }, .{ 1, -1 } } };
    for (rows) |r| {
        try a.beginRow(gpa);
        for (r) |e| try a.put(gpa, @intFromFloat(e[0]), e[1]);
    }
    try a.finish(gpa);
    const b = [_]f64{ 1, 2, -1, 3, 1 };
    var h1: [4]f64 = undefined;
    var h2: [4]f64 = undefined;
    try testing.expect(try bandedStep(gpa, &a, &b, &h1));
    _ = try lsqr(gpa, &a, &b, &h2, .{});
    for (h1, h2) |x, y| try testing.expectApproxEqAbs(y, x, 1e-6);
}

test "稀疏：高斯–牛顿把点拉到圆上，最小范数步只沿径向走" {
    var x = [_]f64{ 2, 0 };
    const r = try solve(testing.allocator, Circle{}, 1, &x, .{});
    try testing.expectEqual(nonlinear.Status.converged, r.status);
    try testing.expectApproxEqAbs(@as(f64, 1), x[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0), x[1], 1e-12);
}
