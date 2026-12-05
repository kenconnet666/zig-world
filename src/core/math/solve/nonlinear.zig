//! 非线性方程组 f(x) = 0 的求解和诊断（草图约束、装配运动学共用）。
//! - 牛顿：每步是线性化方程的最小范数解（欠约束时只动必须动的变量），回溯线搜索；
//! - DogLeg：信赖域里在最速下降步和牛顿步之间取折线（planegcs 的默认，初值差时更稳）；
//! - Levenberg–Marquardt：阻尼最小二乘（超定 / 矛盾时给最小二乘意义下的解）。
//! `analyze` 在当前点线性化，给出秩、自由度、冗余和矛盾的约束。
//!
//! 问题是鸭子类型：`pub fn eval(self, x: []const f64, f: []f64, jac: ?*Matrix) void`，
//! jac 不是 null 时填满雅可比（f.len 行 × x.len 列）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const mat = @import("matrix.zig");
const Matrix = mat.Matrix;
const qr = @import("qr.zig");

pub const Method = enum { newton, dogleg, levenberg_marquardt };

pub const Options = struct {
    method: Method = .dogleg,
    max_iterations: u32 = 100,
    /// 收敛：残差的无穷范数小于它
    tolerance: f64 = 1e-10,
    /// 秩判断的相对容差
    rank_tolerance: f64 = 1e-10,
};

pub const Status = enum {
    converged,
    max_iterations,
    /// 走不动了（局部极小、矛盾的约束）
    stalled,
};

pub const Result = struct { status: Status, iterations: u32, residual: f64 };

const Work = struct {
    f: []f64,
    f_new: []f64,
    neg_f: []f64,
    jh: []f64,
    x_new: []f64,
    h: []f64,
    h_sd: []f64,
    g: []f64,
    jac: Matrix,
    buf: []f64,

    fn init(gpa: Allocator, m: usize, n: usize) Allocator.Error!Work {
        const buf = try gpa.alloc(f64, 4 * m + 4 * n);
        errdefer gpa.free(buf);
        return .{
            .f = buf[0..m],
            .f_new = buf[m .. 2 * m],
            .neg_f = buf[2 * m .. 3 * m],
            .jh = buf[3 * m .. 4 * m],
            .x_new = buf[4 * m ..][0..n],
            .h = buf[4 * m + n ..][0..n],
            .h_sd = buf[4 * m + 2 * n ..][0..n],
            .g = buf[4 * m + 3 * n ..][0..n],
            .jac = try Matrix.init(gpa, m, n),
            .buf = buf,
        };
    }
    fn deinit(w: *Work, gpa: Allocator) void {
        w.jac.deinit(gpa);
        gpa.free(w.buf);
    }
    fn negate(w: *Work) void {
        for (w.neg_f, w.f) |*a, b| a.* = -b;
    }
};

/// 解 f(x) = 0（residuals 是 f 的长度），x 是初值、返回时是解
pub fn solve(gpa: Allocator, problem: anytype, residuals: usize, x: []f64, opts: Options) Allocator.Error!Result {
    var w = try Work.init(gpa, residuals, x.len);
    defer w.deinit(gpa);
    return switch (opts.method) {
        .newton => newton(gpa, problem, x, opts, &w),
        .dogleg => dogleg(gpa, problem, x, opts, &w),
        .levenberg_marquardt => levenbergMarquardt(gpa, problem, x, opts, &w),
    };
}

fn newton(gpa: Allocator, problem: anytype, x: []f64, opts: Options, w: *Work) Allocator.Error!Result {
    var it: u32 = 0;
    while (it < opts.max_iterations) : (it += 1) {
        problem.eval(x, w.f, &w.jac);
        const r = mat.normInf(w.f);
        if (r < opts.tolerance) return .{ .status = .converged, .iterations = it, .residual = r };
        var mn = try qr.MinNorm.init(gpa, w.jac, opts.rank_tolerance);
        defer mn.deinit(gpa);
        w.negate();
        mn.solve(w.neg_f, w.h);
        // 回溯：残差平方和下降才接受
        const f0 = mat.dot(w.f, w.f);
        var step: f64 = 1;
        const accepted = for (0..30) |_| {
            for (w.x_new, x, w.h) |*xn, xi, hi| xn.* = xi + step * hi;
            problem.eval(w.x_new, w.f_new, null);
            if (mat.dot(w.f_new, w.f_new) < f0) break true;
            step /= 2;
        } else false;
        if (!accepted) return .{ .status = .stalled, .iterations = it, .residual = r };
        @memcpy(x, w.x_new);
    }
    problem.eval(x, w.f, null);
    return finish(opts, it, w.f);
}

fn finish(opts: Options, it: u32, f: []const f64) Result {
    const r = mat.normInf(f);
    return .{ .status = if (r < opts.tolerance) .converged else .max_iterations, .iterations = it, .residual = r };
}

fn dogleg(gpa: Allocator, problem: anytype, x: []f64, opts: Options, w: *Work) Allocator.Error!Result {
    problem.eval(x, w.f, &w.jac);
    w.jac.mulTransVec(w.f, w.g);
    var big_f = mat.dot(w.f, w.f) / 2;
    var delta: f64 = @max(1, mat.norm(x)) * 0.1;
    var it: u32 = 0;
    while (it < opts.max_iterations) : (it += 1) {
        const r = mat.normInf(w.f);
        if (r < opts.tolerance) return .{ .status = .converged, .iterations = it, .residual = r };
        if (mat.normInf(w.g) < opts.tolerance * opts.tolerance) return .{ .status = .stalled, .iterations = it, .residual = r };
        // 最速下降步：-α g，α = |g|² / |J g|²
        w.jac.mulVec(w.g, w.jh);
        const alpha = mat.dot(w.g, w.g) / @max(mat.dot(w.jh, w.jh), 1e-300);
        for (w.h_sd, w.g) |*s, gi| s.* = -alpha * gi;
        // 牛顿步（最小范数）
        var mn = try qr.MinNorm.init(gpa, w.jac, opts.rank_tolerance);
        defer mn.deinit(gpa);
        w.negate();
        mn.solve(w.neg_f, w.h);
        const n_gn = mat.norm(w.h);
        const n_sd = mat.norm(w.h_sd);
        if (n_gn > delta) {
            if (n_sd >= delta) {
                for (w.h, w.h_sd) |*h, s| h.* = s * delta / n_sd;
            } else {
                // h = sd + β (gn - sd)，|h| = delta
                var a: f64 = 0;
                var b: f64 = 0;
                for (w.h, w.h_sd) |gn, s| {
                    const d = gn - s;
                    a += d * d;
                    b += s * d;
                }
                const c = n_sd * n_sd - delta * delta;
                const beta = (-b + @sqrt(b * b - a * c)) / a;
                for (w.h, w.h_sd) |*h, s| h.* = s + beta * (h.* - s);
            }
        }
        const n_h = mat.norm(w.h);
        if (n_h <= 1e-14 * (mat.norm(x) + 1e-14)) return .{ .status = .stalled, .iterations = it, .residual = r };
        for (w.x_new, x, w.h) |*xn, xi, hi| xn.* = xi + hi;
        problem.eval(w.x_new, w.f_new, null);
        const f_new = mat.dot(w.f_new, w.f_new) / 2;
        // 线性模型的下降：F - |f + J h|² / 2
        w.jac.mulVec(w.h, w.jh);
        var lin: f64 = 0;
        for (w.f, w.jh) |fi, jhi| lin += (fi + jhi) * (fi + jhi);
        const d_l = big_f - lin / 2;
        const rho = if (d_l > 0) (big_f - f_new) / d_l else -1;
        if (rho > 0) {
            @memcpy(x, w.x_new);
            problem.eval(x, w.f, &w.jac);
            w.jac.mulTransVec(w.f, w.g);
            big_f = f_new;
        }
        if (rho > 0.75) {
            delta = @max(delta, 3 * n_h);
        } else if (rho < 0.25) {
            delta /= 2;
            if (delta < 1e-15 * (mat.norm(x) + 1e-15)) return .{ .status = .stalled, .iterations = it, .residual = mat.normInf(w.f) };
        }
    }
    return finish(opts, it, w.f);
}

fn levenbergMarquardt(gpa: Allocator, problem: anytype, x: []f64, opts: Options, w: *Work) Allocator.Error!Result {
    const m = w.f.len;
    const n = x.len;
    problem.eval(x, w.f, &w.jac);
    w.jac.mulTransVec(w.f, w.g);
    var big_f = mat.dot(w.f, w.f) / 2;
    // μ 的初值：10⁻³ × max diag(JᵀJ)
    var mu: f64 = 0;
    for (0..n) |j| {
        var s: f64 = 0;
        for (0..m) |i| s += w.jac.at(i, j) * w.jac.at(i, j);
        mu = @max(mu, s);
    }
    mu = 1e-3 * @max(mu, 1e-12);
    var nu: f64 = 2;
    var aug = try Matrix.init(gpa, m + n, n);
    defer aug.deinit(gpa);
    const rhs = try gpa.alloc(f64, m + n);
    defer gpa.free(rhs);
    var it: u32 = 0;
    while (it < opts.max_iterations) : (it += 1) {
        const r = mat.normInf(w.f);
        if (r < opts.tolerance) return .{ .status = .converged, .iterations = it, .residual = r };
        if (mat.normInf(w.g) < opts.tolerance * opts.tolerance) return .{ .status = .stalled, .iterations = it, .residual = r };
        // (JᵀJ + μI) h = -Jᵀf 写成 [J; √μ I] h ≈ [-f; 0] 的最小二乘（不平方条件数）
        @memcpy(aug.data[0 .. m * n], w.jac.data);
        @memset(aug.data[m * n ..], 0);
        for (0..n) |j| aug.ptr(m + j, j).* = @sqrt(mu);
        for (rhs[0..m], w.f) |*a, b| a.* = -b;
        @memset(rhs[m..], 0);
        var q = try qr.PivotedQr.factor(gpa, aug, 0);
        defer q.deinit(gpa);
        q.leastSquares(rhs, w.h);
        const n_h = mat.norm(w.h);
        if (n_h <= 1e-14 * (mat.norm(x) + 1e-14)) return .{ .status = .stalled, .iterations = it, .residual = r };
        for (w.x_new, x, w.h) |*xn, xi, hi| xn.* = xi + hi;
        problem.eval(w.x_new, w.f_new, null);
        const f_new = mat.dot(w.f_new, w.f_new) / 2;
        // 线性模型的下降：hᵀ(μ h - g) / 2
        var d_l: f64 = 0;
        for (w.h, w.g) |hi, gi| d_l += hi * (mu * hi - gi);
        d_l /= 2;
        const rho = if (d_l > 0) (big_f - f_new) / d_l else -1;
        if (rho > 0) {
            @memcpy(x, w.x_new);
            problem.eval(x, w.f, &w.jac);
            w.jac.mulTransVec(w.f, w.g);
            big_f = f_new;
            const t = 2 * rho - 1;
            mu *= @max(1.0 / 3.0, 1 - t * t * t);
            nu = 2;
        } else {
            mu *= nu;
            nu *= 2;
        }
    }
    return finish(opts, it, w.f);
}

/// 在当前点线性化的诊断
pub const Analysis = struct {
    rank: usize,
    /// 自由度 = 变量数 - 秩
    dof: usize,
    /// 和别的约束线性相关、但相容的（去掉不影响解）
    redundant: []usize,
    /// 相关且残差对不上的（和别的约束矛盾）
    conflicting: []usize,

    pub fn deinit(a: *Analysis, gpa: Allocator) void {
        gpa.free(a.redundant);
        gpa.free(a.conflicting);
    }
};

/// 在 x 处分析：秩、自由度；列主元选不到的约束是冗余的，其中线性化后满足不了的是矛盾的
pub fn analyze(gpa: Allocator, problem: anytype, residuals: usize, x: []const f64, opts: Options) Allocator.Error!Analysis {
    var w = try Work.init(gpa, residuals, x.len);
    defer w.deinit(gpa);
    problem.eval(x, w.f, &w.jac);
    var mn = try qr.MinNorm.init(gpa, w.jac, opts.rank_tolerance);
    defer mn.deinit(gpa);
    w.negate();
    mn.solve(w.neg_f, w.h);
    w.jac.mulVec(w.h, w.jh);
    var redundant: std.ArrayList(usize) = .empty;
    errdefer redundant.deinit(gpa);
    var conflicting: std.ArrayList(usize) = .empty;
    errdefer conflicting.deinit(gpa);
    const tol = @sqrt(opts.tolerance) * (1 + mat.normInf(w.f));
    for (mn.dependent()) |i| {
        if (@abs(w.jh[i] + w.f[i]) > tol) try conflicting.append(gpa, i) else try redundant.append(gpa, i);
    }
    std.mem.sort(usize, redundant.items, {}, std.sort.asc(usize));
    std.mem.sort(usize, conflicting.items, {}, std.sort.asc(usize));
    return .{
        .rank = mn.rank(),
        .dof = x.len - mn.rank(),
        .redundant = try redundant.toOwnedSlice(gpa),
        .conflicting = try conflicting.toOwnedSlice(gpa),
    };
}

const testing = std.testing;

/// Rosenbrock 写成残差：f = (10 (y - x²), 1 - x)，解 (1, 1)
const Rosenbrock = struct {
    pub fn eval(_: @This(), x: []const f64, f: []f64, jac: ?*Matrix) void {
        f[0] = 10 * (x[1] - x[0] * x[0]);
        f[1] = 1 - x[0];
        if (jac) |j| {
            j.ptr(0, 0).* = -20 * x[0];
            j.ptr(0, 1).* = 10;
            j.ptr(1, 0).* = -1;
            j.ptr(1, 1).* = 0;
        }
    }
};

/// 单位圆上的点（一个方程两个变量，欠约束）
const Circle = struct {
    pub fn eval(_: @This(), x: []const f64, f: []f64, jac: ?*Matrix) void {
        f[0] = x[0] * x[0] + x[1] * x[1] - 1;
        if (jac) |j| {
            j.ptr(0, 0).* = 2 * x[0];
            j.ptr(0, 1).* = 2 * x[1];
        }
    }
};

/// x + y = 1、2x + 2y = 2（冗余）、x + y = 3（矛盾）、x - y = 0
const Lines = struct {
    pub fn eval(_: @This(), x: []const f64, f: []f64, jac: ?*Matrix) void {
        f[0] = x[0] + x[1] - 1;
        f[1] = 2 * x[0] + 2 * x[1] - 2;
        f[2] = x[0] + x[1] - 3;
        f[3] = x[0] - x[1];
        if (jac) |j| @memcpy(j.data, &[_]f64{ 1, 1, 2, 2, 1, 1, 1, -1 });
    }
};

test "非线性求解：三种方法都解出 Rosenbrock，欠约束时取离初值最近的解" {
    const gpa = testing.allocator;
    for ([_]Method{ .newton, .dogleg, .levenberg_marquardt }) |method| {
        var x = [_]f64{ -1.2, 1 };
        const r = try solve(gpa, Rosenbrock{}, 2, &x, .{ .method = method });
        try testing.expectEqual(Status.converged, r.status);
        try testing.expectApproxEqAbs(@as(f64, 1), x[0], 1e-8);
        try testing.expectApproxEqAbs(@as(f64, 1), x[1], 1e-8);
    }
    for ([_]Method{ .newton, .dogleg }) |method| {
        var x = [_]f64{ 2, 0 };
        const r = try solve(gpa, Circle{}, 1, &x, .{ .method = method });
        try testing.expectEqual(Status.converged, r.status);
        // 最小范数步只沿径向走：y 不动
        try testing.expectApproxEqAbs(@as(f64, 1), x[0], 1e-9);
        try testing.expectApproxEqAbs(@as(f64, 0), x[1], 1e-12);
    }
}

test "非线性求解：自由度、冗余和矛盾的约束" {
    const gpa = testing.allocator;
    var a = try analyze(gpa, Lines{}, 4, &.{ 0, 0 }, .{});
    defer a.deinit(gpa);
    try testing.expectEqual(@as(usize, 2), a.rank);
    try testing.expectEqual(@as(usize, 0), a.dof);
    try testing.expectEqual(@as(usize, 1), a.redundant.len);
    try testing.expectEqual(@as(usize, 1), a.conflicting.len);
    var c = try analyze(gpa, Circle{}, 1, &.{ 2, 0 }, .{});
    defer c.deinit(gpa);
    try testing.expectEqual(@as(usize, 1), c.dof);
}
