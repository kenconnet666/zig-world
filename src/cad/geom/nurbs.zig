//! NURBS 曲线和曲面：齐次坐标 `V`（如 `Vec4d` = (w x, w y, w z, w)）的 B 样条投影到 w = 1。
//! 形状不变的修改（插节点、升阶、切分……）直接作用在齐次 B 样条上；求值、导数按有理函数的求导公式。
//!
//! 移植自 truck 94a2088 truck-geometry/src/nurbs/{nurbscurve,nurbssurface}.rs、truck-base/src/cgmath_extend_traits.rs
//! 的 multi_rat_der（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base.zig");
const algo = @import("algo.zig");
const knot = @import("knot.zig");
const KnotVec = knot.KnotVec;
const Error = knot.Error;
const BSplineCurve = @import("bspline_curve.zig").BSplineCurve;
const ConcatError = @import("bspline_curve.zig").ConcatError;
const BSplineSurface = @import("bspline_surface.zig").BSplineSurface;
const mulS = base.mulS;

pub fn NurbsCurve(comptime V: type) type {
    return struct {
        const Self = @This();
        /// 曲线上的点（少一维）
        pub const Point = base.Truncated(V);
        pub const Homogeneous = BSplineCurve(V);

        /// 齐次坐标的 B 样条
        bsp: Homogeneous,

        pub fn init(bsp: Homogeneous) Self {
            return .{ .bsp = bsp };
        }

        pub fn fromSlices(gpa: Allocator, knots: []const f64, pts: []const V) Error!Self {
            return .{ .bsp = try Homogeneous.fromSlices(gpa, knots, pts) };
        }

        /// 从普通 B 样条和权重构造（控制点 p、权重 w → (w p, w)）
        pub fn fromBSplineAndWeights(gpa: Allocator, curve: *const BSplineCurve(Point), weights: []const f64) Error!Self {
            if (curve.points().len != weights.len) return error.DifferentLength;
            var kv = try curve.knot_vec.clone(gpa);
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(V) = .empty;
            errdefer cp.deinit(gpa);
            try cp.ensureTotalCapacity(gpa, weights.len);
            for (curve.points(), weights) |p, w| cp.appendAssumeCapacity(base.fromPoint(p, w));
            return .{ .bsp = Homogeneous.initUnchecked(kv, cp) };
        }

        /// 普通 B 样条换成 NURBS（权重都是 1）
        pub fn fromBSpline(gpa: Allocator, curve: *const BSplineCurve(Point)) Allocator.Error!Self {
            var kv = try curve.knot_vec.clone(gpa);
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(V) = .empty;
            errdefer cp.deinit(gpa);
            try cp.ensureTotalCapacity(gpa, curve.points().len);
            for (curve.points()) |p| cp.appendAssumeCapacity(base.fromPoint(p, 1));
            return .{ .bsp = Homogeneous.initUnchecked(kv, cp) };
        }

        pub fn deinit(c: *Self, gpa: Allocator) void {
            c.bsp.deinit(gpa);
        }

        pub fn clone(c: *const Self, gpa: Allocator) Allocator.Error!Self {
            return .{ .bsp = try c.bsp.clone(gpa) };
        }

        pub fn points(c: *const Self) []V {
            return c.bsp.points();
        }

        pub fn knotVec(c: *const Self) *const KnotVec {
            return &c.bsp.knot_vec;
        }

        pub fn degree(c: *const Self) usize {
            return c.bsp.degree();
        }

        pub fn isClamped(c: *const Self) bool {
            return c.bsp.isClamped();
        }

        pub fn knotNormalize(c: *Self) Error!void {
            try c.bsp.knotNormalize();
        }

        pub fn knotTranslate(c: *Self, x: f64) void {
            c.bsp.knotTranslate(x);
        }

        pub fn parameterTransform(c: *Self, scalar: f64, offset: f64) void {
            c.bsp.parameterTransform(scalar, offset);
        }

        // ─── 求值 ───

        pub fn subs(c: *const Self, t: f64) Point {
            return base.toPoint(c.bsp.subs(t));
        }

        pub fn der(c: *const Self, t: f64) Point {
            return base.ratDer(V, &.{ c.bsp.subs(t), c.bsp.der(t) });
        }

        pub fn der2(c: *const Self, t: f64) Point {
            return base.ratDer(V, &.{ c.bsp.subs(t), c.bsp.der(t), c.bsp.der2(t) });
        }

        pub fn derN(c: *const Self, n: usize, t: f64) Point {
            return c.ders(n, t).array[n];
        }

        pub fn ders(c: *const Self, n: usize, t: f64) base.Ders(Point) {
            return base.ders(&c.bsp, n, t).ratDers();
        }

        pub fn range(c: *const Self) base.Range {
            return c.bsp.range();
        }

        pub fn front(c: *const Self) Point {
            return c.subs(c.bsp.knot_vec.first());
        }

        pub fn back(c: *const Self) Point {
            return c.subs(c.bsp.knot_vec.last());
        }

        // ─── 形状不变的修改（作用在齐次 B 样条上） ───

        /// 投影后所有控制点重合（齐次坐标可以差一个倍数）
        pub fn isConst(c: *const Self) bool {
            const p0 = base.toPoint(c.points()[0]);
            for (c.points()) |v| if (!base.near(base.toPoint(v), p0)) return false;
            return true;
        }

        pub fn addKnot(c: *Self, gpa: Allocator, x: f64) Allocator.Error!void {
            try c.bsp.addKnot(gpa, x);
        }

        pub fn removeKnot(c: *Self, idx: usize) Error!void {
            try c.bsp.removeKnot(idx);
        }

        pub fn elevateDegree(c: *Self, gpa: Allocator) Error!void {
            try c.bsp.elevateDegree(gpa);
        }

        pub fn clamp(c: *Self, gpa: Allocator) Allocator.Error!void {
            try c.bsp.clamp(gpa);
        }

        pub fn optimize(c: *Self) void {
            c.bsp.optimize();
        }

        pub fn syncroDegree(c: *Self, gpa: Allocator, other: *Self) Error!void {
            try c.bsp.syncroDegree(gpa, &other.bsp);
        }

        pub fn syncroKnots(c: *Self, gpa: Allocator, other: *Self) Error!void {
            try c.bsp.syncroKnots(gpa, &other.bsp);
        }

        pub fn invert(c: *Self) void {
            c.bsp.invert();
        }

        pub fn cut(c: *Self, gpa: Allocator, t: f64) Error!Self {
            return .{ .bsp = try c.bsp.cut(gpa, t) };
        }

        /// 拼接：先把后一段整体缩放到接点权重相同（曲线不变），再拼齐次 B 样条
        pub fn concat(c: *const Self, gpa: Allocator, other: *const Self) (Error || ConcatError)!Self {
            var c1 = try other.clone(gpa);
            defer c1.deinit(gpa);
            const w0 = base.weight(c.points()[c.points().len - 1]);
            const w1 = base.weight(c1.points()[0]);
            for (c1.points()) |*p| p.* = mulS(p.*, w0 / w1);
            return .{ .bsp = try c.bsp.concat(gpa, &c1.bsp) };
        }

        /// 去掉退化成一点的段（投影后判断），让曲线局部单射
        pub fn makeLocallyInjective(c: *Self, gpa: Allocator) Error!void {
            const beziers = try c.bsp.bezierDecomposition(gpa);
            defer {
                for (beziers) |*b| b.deinit(gpa);
                gpa.free(beziers);
            }
            var first: ?usize = null;
            for (beziers, 0..) |*b, i| if (!(Self{ .bsp = b.* }).isConst()) {
                first = i;
                break;
            };
            const start = first orelse return;
            var result: Self = .{ .bsp = try beziers[start].clone(gpa) };
            errdefer result.deinit(gpa);
            var x: f64 = 0;
            for (beziers[start + 1 ..]) |*b| {
                const seg: Self = .{ .bsp = b.* };
                if (seg.isConst()) {
                    x += b.knot_vec.rangeLength();
                    continue;
                }
                b.knotTranslate(-x);
                const next = result.concat(gpa, &seg) catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => unreachable,
                };
                result.deinit(gpa);
                result = next;
            }
            c.deinit(gpa);
            c.* = result;
        }

        pub fn nearAsCurve(c: *const Self, other: *const Self) bool {
            return c.bsp.nearAsCurveWith(&other.bsp, 2, base.toPoint, base.tolerance);
        }

        pub fn near2AsCurve(c: *const Self, other: *const Self) bool {
            return c.bsp.nearAsCurveWith(&other.bsp, 2, base.toPoint, base.tolerance2);
        }

        /// 控制点投影的包围盒（权重都为正时曲线在其中）
        pub fn roughBoundingBox(c: *const Self) [2]Point {
            var lo = base.toPoint(c.points()[0]);
            var hi = lo;
            for (c.points()[1..]) |v| {
                lo = @min(lo, base.toPoint(v));
                hi = @max(hi, base.toPoint(v));
            }
            return .{ lo, hi };
        }

        pub fn transformControlPoints(c: *Self, ctx: anytype) void {
            c.bsp.transformControlPoints(ctx);
        }

        pub fn searchNearestParameter(c: *const Self, point: Point, hint: algo.Hint1, trials: usize) ?f64 {
            return algo.searchNearestParameter(c, point, algo.hintParameter(c, point, hint), trials);
        }

        pub fn searchParameter(c: *const Self, point: Point, hint: algo.Hint1, trials: usize) ?f64 {
            return algo.searchParameter(c, point, algo.hintParameter(c, point, hint), trials);
        }

        pub fn parameterDivision(c: *const Self, gpa: Allocator, r: [2]f64, tol: f64) Allocator.Error!algo.Division(Point) {
            return algo.parameterDivision(gpa, c, r, tol);
        }
    };
}

/// 有理曲面的 ∂^(m+n)/∂u^m∂v^n：ds[i][j] 是齐次曲面的 (i, j) 阶偏导（i ≤ m、j ≤ n 的矩形范围）
fn ratDerMn(comptime V: type, ds: anytype, m: usize, n: usize) base.Truncated(V) {
    const P = base.Truncated(V);
    var e: [base.max_der_order + 1][base.max_der_order + 1]P = undefined;
    const w00 = base.weight(ds[0][0]);
    for (0..m + 1) |a| for (0..n + 1) |b| {
        var sum = base.zero(P);
        var c0: f64 = 1;
        for (0..a + 1) |i| {
            var c1: f64 = 1;
            for (0..b + 1) |j| {
                if (!(i == a and j == b)) sum += mulS(e[i][j], base.weight(ds[a - i][b - j]) * c0 * c1);
                c1 = c1 * @as(f64, @floatFromInt(b - j)) / @as(f64, @floatFromInt(j + 1));
            }
            c0 = c0 * @as(f64, @floatFromInt(a - i)) / @as(f64, @floatFromInt(i + 1));
        }
        e[a][b] = base.divS(base.truncate(ds[a][b]) - sum, w00);
    };
    return e[m][n];
}

pub fn NurbsSurface(comptime V: type) type {
    return struct {
        const Self = @This();
        pub const Point = base.Truncated(V);
        pub const Homogeneous = BSplineSurface(V);
        pub const Curve = NurbsCurve(V);

        bsp: Homogeneous,

        pub fn init(bsp: Homogeneous) Self {
            return .{ .bsp = bsp };
        }

        pub fn fromSlices(gpa: Allocator, uknots: []const f64, vknots: []const f64, rows: []const []const V) Error!Self {
            return .{ .bsp = try Homogeneous.fromSlices(gpa, uknots, vknots, rows) };
        }

        /// 从普通 B 样条曲面和权重（和控制点同样排列）构造
        pub fn fromBSplineAndWeights(gpa: Allocator, s: *const BSplineSurface(Point), weights: []const f64) Error!Self {
            if (s.control_points.items.len != weights.len) return error.DifferentLength;
            var ku = try s.knot_vecs[0].clone(gpa);
            errdefer ku.deinit(gpa);
            var kv = try s.knot_vecs[1].clone(gpa);
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(V) = .empty;
            errdefer cp.deinit(gpa);
            try cp.ensureTotalCapacity(gpa, weights.len);
            for (s.control_points.items, weights) |p, w| cp.appendAssumeCapacity(base.fromPoint(p, w));
            return .{ .bsp = Homogeneous.initUnchecked(.{ ku, kv }, cp, s.n1) };
        }

        pub fn fromBSpline(gpa: Allocator, s: *const BSplineSurface(Point)) Error!Self {
            const ones = try gpa.alloc(f64, s.control_points.items.len);
            defer gpa.free(ones);
            @memset(ones, 1);
            return fromBSplineAndWeights(gpa, s, ones);
        }

        pub fn deinit(s: *Self, gpa: Allocator) void {
            s.bsp.deinit(gpa);
        }

        pub fn clone(s: *const Self, gpa: Allocator) Allocator.Error!Self {
            return .{ .bsp = try s.bsp.clone(gpa) };
        }

        pub fn udegree(s: *const Self) usize {
            return s.bsp.udegree();
        }

        pub fn vdegree(s: *const Self) usize {
            return s.bsp.vdegree();
        }

        pub fn range(s: *const Self) [2]base.Range {
            return s.bsp.range();
        }

        pub fn swapAxes(s: *Self, gpa: Allocator) Allocator.Error!void {
            try s.bsp.swapAxes(gpa);
        }

        pub fn invert(s: *Self, gpa: Allocator) Allocator.Error!void {
            try s.bsp.swapAxes(gpa);
        }

        pub fn columnCurve(s: *const Self, gpa: Allocator, i: usize) Allocator.Error!Curve {
            return .{ .bsp = try s.bsp.columnCurve(gpa, i) };
        }

        pub fn rowCurve(s: *const Self, gpa: Allocator, j: usize) Allocator.Error!Curve {
            return .{ .bsp = try s.bsp.rowCurve(gpa, j) };
        }

        // ─── 求值 ───

        pub fn subs(s: *const Self, u: f64, v: f64) Point {
            return base.toPoint(s.bsp.subs(u, v));
        }

        pub fn uder(s: *const Self, u: f64, v: f64) Point {
            return base.ratDer(V, &.{ s.bsp.subs(u, v), s.bsp.uder(u, v) });
        }

        pub fn vder(s: *const Self, u: f64, v: f64) Point {
            return base.ratDer(V, &.{ s.bsp.subs(u, v), s.bsp.vder(u, v) });
        }

        pub fn uuder(s: *const Self, u: f64, v: f64) Point {
            return base.ratDer(V, &.{ s.bsp.subs(u, v), s.bsp.uder(u, v), s.bsp.uuder(u, v) });
        }

        pub fn vvder(s: *const Self, u: f64, v: f64) Point {
            return base.ratDer(V, &.{ s.bsp.subs(u, v), s.bsp.vder(u, v), s.bsp.vvder(u, v) });
        }

        pub fn uvder(s: *const Self, u: f64, v: f64) Point {
            return s.derMn(1, 1, u, v);
        }

        pub fn derMn(s: *const Self, m: usize, n: usize, u: f64, v: f64) Point {
            std.debug.assert(m <= base.max_der_order and n <= base.max_der_order);
            var ds: [base.max_der_order + 1][base.max_der_order + 1]V = undefined;
            for (0..m + 1) |i| for (0..n + 1) |j| {
                ds[i][j] = s.bsp.derMn(i, j, u, v);
            };
            return ratDerMn(V, &ds, m, n);
        }

        /// 单位法线（三维）
        pub fn normal(s: *const Self, u: f64, v: f64) Point {
            const p = s.bsp.subs(u, v);
            const n = @import("core").math.cross(base.ratDer(V, &.{ p, s.bsp.uder(u, v) }), base.ratDer(V, &.{ p, s.bsp.vder(u, v) }));
            return base.divS(n, @sqrt(@reduce(.Add, n * n)));
        }

        // ─── 形状不变的修改 ───

        pub fn isConst(s: *const Self) bool {
            const cp = s.bsp.control_points.items;
            const p0 = base.toPoint(cp[0]);
            for (cp) |v| if (!base.near(base.toPoint(v), p0)) return false;
            return true;
        }

        pub fn addUknot(s: *Self, gpa: Allocator, x: f64) Allocator.Error!void {
            try s.bsp.addUknot(gpa, x);
        }
        pub fn addVknot(s: *Self, gpa: Allocator, x: f64) Allocator.Error!void {
            try s.bsp.addVknot(gpa, x);
        }
        pub fn removeUknot(s: *Self, gpa: Allocator, idx: usize) Error!void {
            try s.bsp.removeUknot(gpa, idx);
        }
        pub fn removeVknot(s: *Self, gpa: Allocator, idx: usize) Error!void {
            try s.bsp.removeVknot(gpa, idx);
        }
        pub fn elevateUdegree(s: *Self, gpa: Allocator) Error!void {
            try s.bsp.elevateUdegree(gpa);
        }
        pub fn elevateVdegree(s: *Self, gpa: Allocator) Error!void {
            try s.bsp.elevateVdegree(gpa);
        }
        pub fn syncroUvDegrees(s: *Self, gpa: Allocator) Error!void {
            try s.bsp.syncroUvDegrees(gpa);
        }
        pub fn syncroUvKnots(s: *Self, gpa: Allocator) Error!void {
            try s.bsp.syncroUvKnots(gpa);
        }
        pub fn ucut(s: *Self, gpa: Allocator, u: f64) Error!Self {
            return .{ .bsp = try s.bsp.ucut(gpa, u) };
        }
        pub fn vcut(s: *Self, gpa: Allocator, v: f64) Error!Self {
            return .{ .bsp = try s.bsp.vcut(gpa, v) };
        }
        pub fn knotNormalize(s: *Self) Error!void {
            try s.bsp.knotNormalize();
        }
        pub fn knotTranslate(s: *Self, x: f64, y: f64) void {
            s.bsp.knotTranslate(x, y);
        }
        pub fn optimize(s: *Self, gpa: Allocator) Allocator.Error!void {
            try s.bsp.optimize(gpa);
        }

        pub fn splittedBoundary(s: *const Self, gpa: Allocator) Allocator.Error![4]Curve {
            const b = try s.bsp.splittedBoundary(gpa);
            return .{ .{ .bsp = b[0] }, .{ .bsp = b[1] }, .{ .bsp = b[2] }, .{ .bsp = b[3] } };
        }

        pub fn boundary(s: *const Self, gpa: Allocator) Error!Curve {
            return .{ .bsp = try s.bsp.boundary(gpa) };
        }

        pub fn nearAsSurface(s: *const Self, other: *const Self) bool {
            return s.bsp.nearAsSurfaceWith(&other.bsp, 2, base.toPoint, base.tolerance);
        }

        pub fn near2AsSurface(s: *const Self, other: *const Self) bool {
            return s.bsp.nearAsSurfaceWith(&other.bsp, 2, base.toPoint, base.tolerance2);
        }

        pub fn roughBoundingBox(s: *const Self) [2]Point {
            const cp = s.bsp.control_points.items;
            var lo = base.toPoint(cp[0]);
            var hi = lo;
            for (cp[1..]) |v| {
                lo = @min(lo, base.toPoint(v));
                hi = @max(hi, base.toPoint(v));
            }
            return .{ lo, hi };
        }

        pub fn transformControlPoints(s: *Self, ctx: anytype) void {
            s.bsp.transformControlPoints(ctx);
        }

        pub fn searchParameter(s: *const Self, point: Point, hint: algo.Hint2, trials: usize) ?[2]f64 {
            return algo.searchParameter2(s, point, algo.hintParameter2(s, point, hint), trials);
        }

        pub fn searchNearestParameter(s: *const Self, point: Point, hint: algo.Hint2, trials: usize) ?[2]f64 {
            return algo.searchNearestParameter2(s, point, algo.hintParameter2(s, point, hint), trials);
        }

        pub fn parameterDivision(s: *const Self, gpa: Allocator, r: [2][2]f64, tol: f64) Allocator.Error!algo.Division2 {
            return algo.parameterDivision2(gpa, s, r, tol);
        }

        pub fn includes(s: *const Self, gpa: Allocator, curve: anytype) Allocator.Error!bool {
            return algo.surfaceIncludesCurve(gpa, s, curve);
        }
    };
}

// ─── 测试 ───

const testing = std.testing;
const V2 = @Vector(2, f64);
const V3 = @Vector(3, f64);
const V4 = @Vector(4, f64);

test "NURBS 曲线：常曲线（齐次坐标可以差倍数）、曲线接近" {
    const gpa = testing.allocator;
    const pt = V3{ 1, 2, 1 };
    var c = try NurbsCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ pt, pt * @as(V3, @splat(2)), pt * @as(V3, @splat(3)) });
    defer c.deinit(gpa);
    try testing.expect(!c.bsp.isConst());
    try testing.expect(c.isConst());

    const pts = [_]V3{ .{ 1, 1, 1 }, .{ 3, 2, 2 }, .{ 2, 3, 1 }, .{ 4, 5, 2 }, .{ 5, 4, 1 }, .{ 1, 1, 2 } };
    var c0 = try NurbsCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 2, 3, 4, 4, 4 }, &pts);
    defer c0.deinit(gpa);
    var c1 = try c0.clone(gpa);
    defer c1.deinit(gpa);
    try testing.expect(c0.nearAsCurve(&c1));
    c1.points()[1] += V3{ 0.01, 0.0002, 0 };
    try testing.expect(!c0.nearAsCurve(&c1));
    var c2 = try c0.clone(gpa);
    defer c2.deinit(gpa);
    c2.points()[1] += V3{ 0.01, base.tolerance, 0 };
    try testing.expect(!c0.near2AsCurve(&c2));
}

test "NURBS 曲线：半圆上搜最近点（好的提示收敛、坏的提示振荡发散）" {
    const gpa = testing.allocator;
    var c = try NurbsCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, -1, 1 }, .{ 1, 0, 0 }, .{ 0, 1, 1 } });
    defer c.deinit(gpa);
    const p = V2{ 1, 2 };
    const t = c.searchNearestParameter(p, .{ .parameter = 0.8 }, 100).?;
    try testing.expect(base.near(c.subs(t), base.divS(p, @sqrt(5.0))));
    try testing.expectEqual(null, c.searchNearestParameter(p, .{ .parameter = 0.5 }, 100));
    // 导数和差分对得上
    for (1..10) |i| {
        const s = @as(f64, @floatFromInt(i)) / 10;
        const h = 1e-5;
        const fd = base.divS(c.subs(s + h) - c.subs(s - h), 2 * h);
        try testing.expect(base.nearTol(c.der(s), fd, 1e-6));
        const fd2 = base.divS(c.der(s + h) - c.der(s - h), 2 * h);
        try testing.expect(base.nearTol(c.der2(s), fd2, 1e-5));
        try testing.expect(base.near(c.derN(2, s), c.der2(s)));
    }
}

test "NURBS 曲线：局部单射、拼接时对齐权重" {
    const gpa = testing.allocator;
    var c = try NurbsCurve(V4).fromSlices(gpa, &.{ 0, 0, 0, 1, 3, 4, 4, 4 }, &.{ .{ 1, 0, 0, 1 }, .{ 0, 1, 0, 1 }, .{ 0, 2, 0, 2 }, .{ 0, 3, 0, 3 }, .{ 0, 0, 3, 3 } });
    defer c.deinit(gpa);
    var flag = false;
    for (0..100) |i| {
        const t = 4 * @as(f64, @floatFromInt(i)) / 100;
        flag = flag or base.near(c.subs(t), c.subs(t + 0.01));
    }
    try testing.expect(flag);
    try c.makeLocallyInjective(gpa);
    try c.knotNormalize();
    flag = false;
    for (0..100) |i| {
        const t = @as(f64, @floatFromInt(i)) / 100;
        flag = flag or base.near(c.subs(t), c.subs(t + 0.01));
    }
    try testing.expect(!flag);

    var k = try NurbsCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 2, 2, 2 }, &.{ .{ 1, 1, 1 }, .{ 2, 2, 2 }, .{ 3, 3, 3 }, .{ 4, 4, 4 } });
    defer k.deinit(gpa);
    try k.makeLocallyInjective(gpa);
    try testing.expectEqualSlices(V3, &.{ .{ 1, 1, 1 }, .{ 2, 2, 2 }, .{ 3, 3, 3 }, .{ 4, 4, 4 } }, k.points());

    // 后一段的齐次坐标整体乘 3（曲线不变），拼接还是连得上
    var a = try NurbsCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, 0, 1 }, .{ 1, 1, 2 }, .{ 2, 0, 1 } });
    defer a.deinit(gpa);
    var b = try NurbsCurve(V3).fromSlices(gpa, &.{ 1, 1, 2, 2 }, &.{ .{ 6, 0, 3 }, .{ 9, 3, 3 } });
    defer b.deinit(gpa);
    var ab = try a.concat(gpa, &b);
    defer ab.deinit(gpa);
    try testing.expect(base.near(ab.subs(0.5), a.subs(0.5)));
    try testing.expect(base.near(ab.subs(1.5), b.subs(1.5)));
}

test "NURBS 曲面：常曲面、曲面接近、边界" {
    const gpa = testing.allocator;
    const pt = V3{ 1, 2, 1 };
    const sp = struct {
        fn f(x: f64) V3 {
            return @splat(x);
        }
    }.f;
    var c = try NurbsSurface(V3).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ pt, pt * sp(2), pt * sp(3) },
        &.{ pt * sp(0.5), pt * sp(0.25), pt * sp(0.125) },
    });
    defer c.deinit(gpa);
    try testing.expect(c.isConst());
    c.bsp.ptPtr(1, 2).* = .{ 2, 3, 1 };
    try testing.expect(!c.isConst());

    var s0 = try NurbsSurface(V3).fromSlices(gpa, &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ 0, 0, 1 }, .{ 0.5, -1, 2 }, .{ 1, 0, 1 } },
        &.{ .{ 0, 1, 1 }, .{ 0.5, 1, 1 }, .{ 1, 1, 1 } },
        &.{ .{ 0, 2, 1 }, .{ 0.5, 2, 3 }, .{ 1, 2, 1 } },
        &.{ .{ 0, 3, 1 }, .{ 0.5, 3.5, 2 }, .{ 1, 3, 1 } },
    });
    defer s0.deinit(gpa);
    var s1 = try s0.clone(gpa);
    defer s1.deinit(gpa);
    try testing.expect(s0.nearAsSurface(&s1));
    s1.bsp.ptPtr(1, 1).* = .{ 0.5, 1, 1 - base.tolerance };
    try testing.expect(s0.nearAsSurface(&s1));
    try testing.expect(!s0.near2AsSurface(&s1));
    s1.bsp.ptPtr(1, 1).* = .{ 0.5, 1, 0.9 };
    try testing.expect(!s0.nearAsSurface(&s1));

    var b = try s0.splittedBoundary(gpa);
    defer for (&b) |*x| x.deinit(gpa);
    try testing.expectEqualSlices(V3, &.{ .{ 0, 0, 1 }, .{ 0, 1, 1 }, .{ 0, 2, 1 }, .{ 0, 3, 1 } }, b[0].points());
    try testing.expectEqualSlices(V3, &.{ .{ 1, 0, 1 }, .{ 0.5, -1, 2 }, .{ 0, 0, 1 } }, b[3].points());
}

test "NURBS 曲面：偏导和差分对得上、搜最近点、曲线在曲面上" {
    const gpa = testing.allocator;
    var s = try NurbsSurface(V4).fromSlices(gpa, &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ 0, 0, 1, 1 }, .{ 1, -2, 2, 2 }, .{ 1, 0, 1, 1 } },
        &.{ .{ 0, 2, 2, 2 }, .{ 2, 4, 4, 4 }, .{ 2, 2, 2, 2 } },
        &.{ .{ 0, 4, 2, 2 }, .{ 2, 8, 4, 4 }, .{ 2, 4, 2, 2 } },
        &.{ .{ 0, 3, 1, 1 }, .{ 1, 7, 2, 2 }, .{ 1, 3, 1, 1 } },
    });
    defer s.deinit(gpa);
    const p = s.subs(0.3, 0.7);
    const uv = s.searchNearestParameter(p, .{ .parameter = .{ 0.5, 0.5 } }, 100).?;
    try testing.expect(base.near(uv[0], 0.3) and base.near(uv[1], 0.7));

    const h = 1e-5;
    const u = 0.4;
    const v = 0.6;
    try testing.expect(base.nearTol(s.uder(u, v), base.divS(s.subs(u + h, v) - s.subs(u - h, v), 2 * h), 1e-5));
    try testing.expect(base.nearTol(s.vder(u, v), base.divS(s.subs(u, v + h) - s.subs(u, v - h), 2 * h), 1e-5));
    try testing.expect(base.nearTol(s.uvder(u, v), base.divS(s.vder(u + h, v) - s.vder(u - h, v), 2 * h), 1e-4));
    try testing.expect(base.nearTol(s.uuder(u, v), base.divS(s.uder(u + h, v) - s.uder(u - h, v), 2 * h), 1e-4));
    try testing.expect(base.near(s.derMn(2, 0, u, v), s.uuder(u, v)));
    try testing.expect(base.near(s.derMn(0, 2, u, v), s.vvder(u, v)));
    const n = s.normal(u, v);
    try testing.expect(base.near(@reduce(.Add, n * n), 1.0));
    try testing.expect(base.soSmall(@reduce(.Add, n * s.uder(u, v))) and base.soSmall(@reduce(.Add, n * s.vder(u, v))));

    // 曲面的一条列曲线在曲面上
    var col = try s.columnCurve(gpa, 0);
    defer col.deinit(gpa);
    try testing.expect(try s.includes(gpa, &col));
}
