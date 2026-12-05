//! B 样条曲线 `BSplineCurve(P)`：P 是控制点类型（`f64`、`Vec2d`、`Vec3d`；NURBS 用齐次坐标 `Vec4d`）。
//! 求值（subs / der / derN）不分配；修改形状不变的操作（插节点、删节点、升阶、夹紧、切分、拼接）要分配器。
//!
//! 移植自 truck 94a2088 truck-geometry/src/nurbs/bspcurve.rs（Apache-2.0）。
//! 和 truck 不同（自己定的）：插值 / 最小二乘一次消元解全部分量、选主元；构造时检查次数不超过 `knot.max_degree`，
//! 之后求值不会失败（truck 在求值时 panic）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base.zig");
const algo = @import("algo.zig");
const knot = @import("knot.zig");
const KnotVec = knot.KnotVec;
const Error = knot.Error;
const mulS = base.mulS;
const divS = base.divS;

/// 拼接两段曲线的错误（truck 的 `ConcatError`）
pub const ConcatError = error{
    /// 前一段的终点参数和后一段的起点参数不同
    DisconnectedParameters,
    /// 前一段的终点和后一段的起点不重合
    DisconnectedPoints,
};

pub fn BSplineCurve(comptime P: type) type {
    return struct {
        const Self = @This();
        pub const Point = P;

        knot_vec: KnotVec,
        control_points: std.ArrayList(P),

        /// 接管节点向量和控制点（出错时不接管，调用方自己释放）
        pub fn init(knot_vec: KnotVec, control_points: std.ArrayList(P)) Error!Self {
            if (control_points.items.len == 0) return error.EmptyControlPoints;
            if (knot_vec.len() <= control_points.items.len) return error.TooShortKnotVector;
            if (base.soSmall(knot_vec.rangeLength())) return error.ZeroRange;
            if (knot_vec.len() - control_points.items.len - 1 > knot.max_degree) return error.TooLargeDegree;
            return .{ .knot_vec = knot_vec, .control_points = control_points };
        }

        /// 拷一份节点和控制点来构造（节点要排好序）
        pub fn fromSlices(gpa: Allocator, knots: []const f64, pts: []const P) Error!Self {
            var kv = try KnotVec.fromSlice(gpa, knots);
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            try cp.appendSlice(gpa, pts);
            return init(kv, cp);
        }

        /// 不检查（内部算法保证合法时用）
        pub fn initUnchecked(knot_vec: KnotVec, control_points: std.ArrayList(P)) Self {
            return .{ .knot_vec = knot_vec, .control_points = control_points };
        }

        pub fn deinit(c: *Self, gpa: Allocator) void {
            c.knot_vec.deinit(gpa);
            c.control_points.deinit(gpa);
            c.* = undefined;
        }

        pub fn clone(c: *const Self, gpa: Allocator) Allocator.Error!Self {
            var kv = try c.knot_vec.clone(gpa);
            errdefer kv.deinit(gpa);
            return .{ .knot_vec = kv, .control_points = try c.control_points.clone(gpa) };
        }

        pub fn knotVec(c: *const Self) *const KnotVec {
            return &c.knot_vec;
        }

        pub fn knotAt(c: *const Self, i: usize) f64 {
            return c.knot_vec.at(i);
        }

        pub fn points(c: *const Self) []P {
            return c.control_points.items;
        }

        pub fn degree(c: *const Self) usize {
            return c.knot_vec.len() - c.control_points.items.len - 1;
        }

        pub fn isClamped(c: *const Self) bool {
            return c.knot_vec.isClamped(c.degree());
        }

        pub fn knotNormalize(c: *Self) Error!void {
            try c.knot_vec.normalize();
        }

        pub fn knotTranslate(c: *Self, x: f64) void {
            c.knot_vec.translate(x);
        }

        /// 参数仿射变换 t → scalar t + offset（truck 的 `ParameterTransform`）
        pub fn parameterTransform(c: *Self, scalar: f64, offset: f64) void {
            c.knot_vec.transform(scalar, offset);
        }

        // ─── 求值（曲线接口） ───

        pub fn derN(c: *const Self, n: usize, t: f64) P {
            const w = c.knot_vec.basisFunctions(c.degree(), n, t) catch unreachable; // 构造时已检查
            var sum = base.zero(P);
            for (c.control_points.items[w.base..][0..w.len], w.slice()) |p, b| sum += mulS(p, b);
            return sum;
        }

        pub fn subs(c: *const Self, t: f64) P {
            return c.derN(0, t);
        }

        pub fn der(c: *const Self, t: f64) P {
            return c.derN(1, t);
        }

        pub fn der2(c: *const Self, t: f64) P {
            return c.derN(2, t);
        }

        pub fn range(c: *const Self) base.Range {
            return .{ c.knot_vec.first(), c.knot_vec.last() };
        }

        pub fn front(c: *const Self) P {
            return c.subs(c.knot_vec.first());
        }

        pub fn back(c: *const Self) P {
            return c.subs(c.knot_vec.last());
        }

        fn deltaControlPoints(c: *const Self, i: usize) P {
            const cp = c.control_points.items;
            if (i == 0) return cp[0];
            if (i == cp.len) return -cp[i - 1];
            return cp[i] - cp[i - 1];
        }

        /// 导曲线（同一个节点向量、控制点多一个）
        pub fn derivation(c: *const Self, gpa: Allocator) Allocator.Error!Self {
            const n = c.control_points.items.len;
            const k = c.degree();
            var kv = try c.knot_vec.clone(gpa);
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            if (k > 0) {
                try cp.ensureTotalCapacity(gpa, n + 1);
                for (0..n + 1) |i| {
                    const coef = @as(f64, @floatFromInt(k)) * base.invOrZero(kv.at(i + k) - kv.at(i));
                    cp.appendAssumeCapacity(mulS(c.deltaControlPoints(i), coef));
                }
            } else try cp.appendNTimes(gpa, base.zero(P), n);
            return initUnchecked(kv, cp);
        }

        // ─── 拟合 ───

        /// 用给定的节点向量插值过这些点（参数 params[i] 处经过 pts[i]；次数 = 节点数 - 点数 - 1）。接管 knot_vec
        pub fn interpolate(gpa: Allocator, knot_vec: KnotVec, params: []const f64, pts: []const P) Error!Self {
            var kv = knot_vec;
            errdefer kv.deinit(gpa);
            const n = pts.len;
            if (params.len != n) return error.DifferentLength;
            if (kv.len() <= n) return error.TooShortKnotVector;
            const deg = kv.len() - n - 1;
            const a = try gpa.alloc(f64, n * n);
            defer gpa.free(a);
            for (params, 0..) |t, r| (try kv.basisFunctions(deg, 0, t)).toFull(a[r * n ..][0..n]);
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            try cp.appendSlice(gpa, pts);
            if (!base.gaussSolve(P, n, a, cp.items)) return error.GaussianEliminationFailure;
            return init(kv, cp);
        }

        /// 最小二乘逼近（正规方程）。接管 knot_vec
        pub fn leastSquare(gpa: Allocator, knot_vec: KnotVec, deg: usize, params: []const f64, pts: []const P) Error!Self {
            var kv = knot_vec;
            errdefer kv.deinit(gpa);
            if (params.len != pts.len) return error.DifferentLength;
            if (kv.len() < deg + 2) return error.TooShortKnotVector;
            const n = kv.len() - deg - 1;
            const a = try gpa.alloc(f64, n * n);
            defer gpa.free(a);
            @memset(a, 0);
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            try cp.appendNTimes(gpa, base.zero(P), n);
            for (params, pts) |t, pt| {
                const w = try kv.basisFunctions(deg, 0, t);
                for (w.slice(), 0..) |bi, li| {
                    const i = w.base + li;
                    for (w.slice()[li..], li..) |bj, lj| {
                        const j = w.base + lj;
                        a[i * n + j] += bi * bj;
                        if (i != j) a[j * n + i] += bi * bj;
                    }
                    cp.items[i] += mulS(pt, bi);
                }
            }
            if (!base.gaussSolve(P, n, a, cp.items)) return error.GaussianEliminationFailure;
            return initUnchecked(kv, cp);
        }

        /// 用二次均匀 B 样条 C⁰ 逼近任意曲线（误差 tol 以内，最多 trials 次加细）
        pub fn quadraticApproximation(gpa: Allocator, curve: anytype, r: [2]f64, tol: f64, trials: usize) Error!?Self {
            var params: std.ArrayList(f64) = .empty;
            defer params.deinit(gpa);
            var pts: std.ArrayList(P) = .empty;
            defer pts.deinit(gpa);
            for (0..trials) |n| {
                var kv = try KnotVec.uniform(gpa, 2, n + 1);
                kv.transform(r[1] - r[0], r[0]);
                const len = n + 2;
                params.clearRetainingCapacity();
                pts.clearRetainingCapacity();
                for (0..len + 1) |i| {
                    const t = r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(len));
                    try params.append(gpa, t);
                    try pts.append(gpa, curve.subs(t));
                }
                var bsp = interpolate(gpa, kv, params.items, pts.items) catch |e| switch (e) {
                    error.OutOfMemory => return e,
                    else => return null,
                };
                var ok = true;
                for (0..len) |i| {
                    const rat = 0.5 + (0.2 * base.hash1(bsp.points()[i]) - 0.1);
                    const t = r[0] + (r[1] - r[0]) * rat;
                    if (base.dist2(curve.subs(t), bsp.subs(t)) >= tol * tol) {
                        ok = false;
                        break;
                    }
                }
                if (ok) return bsp;
                bsp.deinit(gpa);
            }
            return null;
        }

        /// 用三次 B 样条 C¹ 逼近任意曲线：点误差 p_tol、导数误差 d_tol 以内，不够就二分（最多 trials 层）
        pub fn cubicApproximation(gpa: Allocator, curve: anytype, r: [2]f64, p_tol: f64, d_tol: f64, trials: usize) Error!?Self {
            const ends = [2]P{ curve.subs(r[0]), curve.subs(r[1]) };
            const enders = [2]P{ curve.der(r[0]), curve.der(r[1]) };
            var res = (try subCubicApproximation(gpa, curve, r, ends, enders, p_tol, d_tol, trials)) orelse return null;
            errdefer res.deinit(gpa);
            res.optimize();
            return res;
        }

        fn cubicBezierInterpolation(gpa: Allocator, p0: P, p1: P, d0: P, d1: P, r: [2]f64) Allocator.Error!Self {
            const width = r[1] - r[0];
            var kv = try KnotVec.bezier(gpa, 3);
            errdefer kv.deinit(gpa);
            kv.transform(width, r[0]);
            var cp: std.ArrayList(P) = .empty;
            try cp.appendSlice(gpa, &.{ p0, p0 + mulS(d0, width / 3), p1 - mulS(d1, width / 3), p1 });
            return initUnchecked(kv, cp);
        }

        fn subCubicApproximation(gpa: Allocator, curve: anytype, r: [2]f64, ends: [2]P, enders: [2]P, p_tol: f64, d_tol: f64, trials: usize) Error!?Self {
            var bezier = try cubicBezierInterpolation(gpa, ends[0], ends[1], enders[0], enders[1], r);
            const p = 0.5 + (0.2 * base.hash1(mulS(ends[0] + ends[1], 0.5)) - 0.1);
            const t = r[0] * (1 - p) + r[1] * p;
            const pt_d2 = base.dist2(bezier.subs(t), curve.subs(t));
            const der_d2 = base.dist2(bezier.der(t), curve.der(t));
            if (pt_d2 <= p_tol * p_tol and der_d2 <= d_tol * d_tol) return bezier;
            bezier.deinit(gpa);
            if (trials == 0) return null;
            const tm = (r[0] + r[1]) / 2;
            const pm = curve.subs(tm);
            const dm = curve.der(tm);
            var c0 = (try subCubicApproximation(gpa, curve, .{ r[0], tm }, .{ ends[0], pm }, .{ enders[0], dm }, p_tol, d_tol, trials - 1)) orelse return null;
            defer c0.deinit(gpa);
            var c1 = (try subCubicApproximation(gpa, curve, .{ tm, r[1] }, .{ pm, ends[1] }, .{ dm, enders[1] }, p_tol, d_tol, trials - 1)) orelse return null;
            defer c1.deinit(gpa);
            return c0.concat(gpa, &c1) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return null,
            };
        }

        // ─── 形状不变的修改 ───

        /// 所有控制点都重合（夹紧时就是常曲线）
        pub fn isConst(c: *const Self) bool {
            const cp = c.control_points.items;
            for (cp) |p| if (!base.near(p, cp[0])) return false;
            return true;
        }

        /// 插入节点 x，曲线形状不变（Boehm 算法）。x 在范围外时范围扩大、新的一段是 0
        pub fn addKnot(c: *Self, gpa: Allocator, x: f64) Allocator.Error!void {
            if (x < c.knot_vec.first()) {
                try c.control_points.ensureUnusedCapacity(gpa, 1);
                _ = try c.knot_vec.addKnot(gpa, x);
                c.control_points.insertAssumeCapacity(0, base.zero(P));
                return;
            }
            const k = c.degree();
            const n = c.control_points.items.len;
            try c.control_points.ensureUnusedCapacity(gpa, 1);
            const idx = try c.knot_vec.addKnot(gpa, x);
            const start = idx -| k;
            const end = if (idx > n) blk: {
                c.control_points.appendAssumeCapacity(base.zero(P));
                break :blk n + 1;
            } else blk: {
                c.control_points.insertAssumeCapacity(idx - 1, c.control_points.items[idx - 1]);
                break :blk idx;
            };
            const kv = c.knot_vec.items();
            for (start..end) |i| {
                const j = end + start - i - 1;
                const a = (kv[idx] - kv[j]) * base.invOrZero(kv[j + k + 1] - kv[j]);
                c.control_points.items[j] -= mulS(c.deltaControlPoints(j), 1 - a);
            }
        }

        /// 去掉第 idx 个节点，形状不变；去不掉就不改、返回 `CannotRemoveKnot`
        pub fn removeKnot(c: *Self, idx: usize) Error!void {
            const k = c.degree();
            const cp = c.control_points.items;
            const n = cp.len;
            if (idx < k + 1 or idx >= n) return error.CannotRemoveKnot;
            const kv = c.knot_vec.items();
            var new_points: [knot.max_degree + 2]P = undefined;
            var len: usize = 1;
            new_points[0] = cp[idx - k - 1];
            for (idx - k..idx) |i| {
                const a = base.invOrZero(kv[i + k + 1] - kv[i]) * (kv[idx] - kv[i]);
                if (base.soSmall(a)) break;
                const p = new_points[len - 1];
                new_points[len] = p + divS(cp[i] - p, a);
                len += 1;
            }
            if (!base.near(new_points[len - 1], cp[idx])) return error.CannotRemoveKnot;
            for (new_points[1..len], 0..) |v, i| cp[idx - k + i] = v;
            _ = c.control_points.orderedRemove(idx);
            _ = c.knot_vec.remove(idx);
        }

        /// 贝塞尔曲线升一阶
        fn elevateDegreeBezier(c: *Self, gpa: Allocator) Allocator.Error!void {
            const k = c.degree();
            try c.control_points.ensureUnusedCapacity(gpa, 1);
            _ = try c.knot_vec.addKnot(gpa, c.knot_vec.first());
            _ = try c.knot_vec.addKnot(gpa, c.knot_vec.last());
            c.control_points.appendAssumeCapacity(base.zero(P));
            for (0..k + 2) |i| {
                const j = k + 1 - i;
                const a = @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(k + 1));
                c.control_points.items[j] -= mulS(c.deltaControlPoints(j), a);
            }
        }

        /// 升一阶（分解成贝塞尔段各自升阶再拼回去）
        pub fn elevateDegree(c: *Self, gpa: Allocator) Error!void {
            const beziers = try c.bezierDecomposition(gpa);
            defer {
                for (beziers) |*b| b.deinit(gpa);
                gpa.free(beziers);
            }
            var result = try beziers[0].clone(gpa);
            errdefer result.deinit(gpa);
            try result.elevateDegreeBezier(gpa);
            for (beziers[1..]) |*b| {
                try b.elevateDegreeBezier(gpa);
                const next = result.concat(gpa, b) catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => unreachable, // 相邻的贝塞尔段本来就连着
                };
                result.deinit(gpa);
                result = next;
            }
            c.deinit(gpa);
            c.* = result;
        }

        /// 两端重数补到 degree + 1（夹紧）
        pub fn clamp(c: *Self, gpa: Allocator) Allocator.Error!void {
            const deg = c.degree();
            var s = c.knot_vec.multiplicity(0);
            while (s <= deg) : (s += 1) try c.addKnot(gpa, c.knot_vec.first());
            const n = c.knot_vec.len();
            s = c.knot_vec.multiplicity(n - 1);
            while (s <= deg) : (s += 1) try c.addKnot(gpa, c.knot_vec.last());
        }

        /// 从后往前反复删能删的节点，直到一个也删不掉
        pub fn optimize(c: *Self) void {
            outer: while (true) {
                const n = c.knot_vec.len();
                for (1..n + 1) |i| {
                    if (c.removeKnot(n - i)) |_| continue :outer else |_| {}
                }
                break;
            }
        }

        /// 两条曲线升到同一次数
        pub fn syncroDegree(c: *Self, gpa: Allocator, other: *Self) Error!void {
            while (c.degree() < other.degree()) try c.elevateDegree(gpa);
            while (other.degree() < c.degree()) try other.elevateDegree(gpa);
        }

        /// 两条曲线的节点向量归一后补成一样（形状不变）
        pub fn syncroKnots(c: *Self, gpa: Allocator, other: *Self) Error!void {
            try c.knotNormalize();
            try other.knotNormalize();
            var i: usize = 0;
            var j: usize = 0;
            while (!base.near2(c.knotAt(i), 1.0) or !base.near2(other.knotAt(j), 1.0)) {
                if (c.knotAt(i) - other.knotAt(j) > base.tolerance) {
                    try c.addKnot(gpa, other.knotAt(j));
                } else if (other.knotAt(j) - c.knotAt(i) > base.tolerance) {
                    try other.addKnot(gpa, c.knotAt(i));
                }
                i += 1;
                j += 1;
            }
            while (c.knot_vec.len() < other.knot_vec.len()) try c.addKnot(gpa, 1.0);
            while (other.knot_vec.len() < c.knot_vec.len()) try other.addKnot(gpa, 1.0);
        }

        /// 在每个内部节点处切开，得到一串贝塞尔曲线（结果和元素都归调用方）
        pub fn bezierDecomposition(c: *const Self, gpa: Allocator) Error![]Self {
            var bspline = try c.clone(gpa);
            var owned = true;
            defer if (owned) bspline.deinit(gpa);
            try bspline.clamp(gpa);
            const sm = try c.knot_vec.toSingleMulti(gpa);
            defer gpa.free(sm.knots);
            defer gpa.free(sm.mults);
            const n = sm.knots.len;
            var result: std.ArrayList(Self) = .empty;
            errdefer {
                for (result.items) |*b| b.deinit(gpa);
                result.deinit(gpa);
            }
            for (2..n) |i| {
                var part = try bspline.cut(gpa, sm.knots[n - i]);
                errdefer part.deinit(gpa);
                try result.append(gpa, part);
            }
            try result.append(gpa, bspline);
            owned = false;
            std.mem.reverse(Self, result.items);
            return result.toOwnedSlice(gpa);
        }

        /// 去掉退化成一点的段，让曲线局部单射（常曲线不动）
        pub fn makeLocallyInjective(c: *Self, gpa: Allocator) Error!void {
            const beziers = try c.bezierDecomposition(gpa);
            defer {
                for (beziers) |*b| b.deinit(gpa);
                gpa.free(beziers);
            }
            var first: ?usize = null;
            for (beziers, 0..) |*b, i| if (!b.isConst()) {
                first = i;
                break;
            };
            const start = first orelse return;
            var result = try beziers[start].clone(gpa);
            errdefer result.deinit(gpa);
            var x: f64 = 0;
            for (beziers[start + 1 ..]) |*b| {
                if (b.isConst()) {
                    x += b.knot_vec.rangeLength();
                } else {
                    b.knotTranslate(-x);
                    const next = result.concat(gpa, b) catch |e| switch (e) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => unreachable,
                    };
                    result.deinit(gpa);
                    result = next;
                }
            }
            c.deinit(gpa);
            c.* = result;
        }

        /// 作为曲线接近的通用判断：每个节点区间分成「次数 × div_coef」等份，各点经 project 映射后都在 tol 以内
        ///（NURBS 用 project = 齐次坐标投影）
        pub fn nearAsCurveWith(c: *const Self, other: *const Self, div_coef: usize, comptime project: anytype, tol: f64) bool {
            if (!c.knot_vec.sameRange(&other.knot_vec)) return false;
            const division = @max(c.degree(), other.degree()) * div_coef;
            const kv = c.knot_vec.items();
            for (0..kv.len - 1) |i| {
                const delta = kv[i + 1] - kv[i];
                if (base.soSmall(delta)) continue;
                for (0..division) |j| {
                    const t = kv[i] + delta * @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(division));
                    if (!base.nearTol(project(c.subs(t)), project(other.subs(t)), tol)) return false;
                }
            }
            return true;
        }

        fn identity(p: P) P {
            return p;
        }

        /// 作为曲线接近：每个节点区间分成「次数」等份，各点都在 tolerance 以内
        pub fn nearAsCurve(c: *const Self, other: *const Self) bool {
            return c.nearAsCurveWith(other, 1, identity, base.tolerance);
        }

        pub fn near2AsCurve(c: *const Self, other: *const Self) bool {
            return c.nearAsCurveWith(other, 1, identity, base.tolerance2);
        }

        /// 在 t 处切开：自己留下前一段，返回后一段
        pub fn cut(c: *Self, gpa: Allocator, t0: f64) Error!Self {
            var t = t0;
            const deg = c.degree();
            const idx = c.knot_vec.floor(t) orelse {
                // t 在范围前：前一段是 [t, 起点] 上的 0，后一段是整条曲线
                var kv = try KnotVec.fromSlice(gpa, &.{ t, c.knot_vec.first() });
                errdefer kv.deinit(gpa);
                var cp: std.ArrayList(P) = .empty;
                try cp.append(gpa, base.zero(P));
                const whole = c.*;
                c.* = initUnchecked(kv, cp);
                return whole;
            };
            var s: usize = 0;
            if (base.near(t, c.knotAt(idx))) {
                t = c.knotAt(idx);
                s = c.knot_vec.multiplicity(idx);
            }
            while (s <= deg) : (s += 1) try c.addKnot(gpa, t);
            const k = c.knot_vec.floor(t).?;
            const kv = c.knot_vec.items();
            const cp = c.control_points.items;
            var kv1 = try KnotVec.fromSlice(gpa, kv[k - deg ..]);
            errdefer kv1.deinit(gpa);
            var cp1: std.ArrayList(P) = .empty;
            try cp1.appendSlice(gpa, cp[k - deg ..]);
            c.knot_vec.knots.shrinkRetainingCapacity(k + 1);
            c.control_points.shrinkRetainingCapacity(k - deg);
            return initUnchecked(kv1, cp1);
        }

        /// 拼接：自己的终点接对方的起点（参数和点都要对上），返回新曲线
        pub fn concat(c: *const Self, gpa: Allocator, other: *const Self) (Error || ConcatError)!Self {
            var c0 = try c.clone(gpa);
            errdefer c0.deinit(gpa);
            var c1 = try other.clone(gpa);
            defer c1.deinit(gpa);
            try c0.syncroDegree(gpa, &c1);
            try c0.clamp(gpa);
            try c1.clamp(gpa);
            c0.knot_vec.concat(gpa, &c1.knot_vec, c0.degree()) catch |e| switch (e) {
                error.DifferentBackFront => return error.DisconnectedParameters,
                else => return e,
            };
            const p0 = c0.control_points.items[c0.control_points.items.len - 1];
            const p1 = c1.control_points.items[0];
            if (!base.near(p0, p1)) return error.DisconnectedPoints;
            try c0.control_points.appendSlice(gpa, c1.control_points.items);
            return c0;
        }

        /// 反向
        pub fn invert(c: *Self) void {
            c.knot_vec.invert();
            std.mem.reverse(P, c.control_points.items);
        }

        /// 对每个控制点做变换（ctx.map(p) P；仿射 / 射影变换由调用方给）
        pub fn transformControlPoints(c: *Self, ctx: anytype) void {
            for (c.control_points.items) |*p| p.* = ctx.map(p.*);
        }

        /// 控制点的包围盒（曲线在其中）
        pub fn roughBoundingBox(c: *const Self) [2]P {
            var lo = c.control_points.items[0];
            var hi = lo;
            for (c.control_points.items[1..]) |p| {
                lo = @min(lo, p);
                hi = @max(hi, p);
            }
            return .{ lo, hi };
        }

        // ─── 搜参数 ───

        /// 离 point 最近的参数（牛顿法，可能是局部解）
        pub fn searchNearestParameter(c: *const Self, point: P, hint: algo.Hint1, trials: usize) ?f64 {
            return algo.searchNearestParameter(c, point, algo.hintParameter(c, point, hint), trials);
        }

        /// curve(t) = point 的参数
        pub fn searchParameter(c: *const Self, point: P, hint: algo.Hint1, trials: usize) ?f64 {
            return algo.searchParameter(c, point, algo.hintParameter(c, point, hint), trials);
        }

        pub fn parameterDivision(c: *const Self, gpa: Allocator, r: [2]f64, tol: f64) Allocator.Error!algo.Division(P) {
            return algo.parameterDivision(gpa, c, r, tol);
        }

        /// 自己是不是 curve 的一段：hint 是 curve 上对应自己起点的参数；是就返回对应终点的参数
        pub fn isArcOf(c: *const Self, gpa: Allocator, curve: *const Self, hint0: f64) Allocator.Error!?f64 {
            var hint = hint0;
            const deg = @max(c.degree(), curve.degree()) * 3 + 1;
            const sm = try c.knot_vec.toSingleMulti(gpa);
            defer gpa.free(sm.knots);
            defer gpa.free(sm.mults);
            const ks = sm.knots;
            if (!base.near(c.subs(ks[0]), curve.subs(hint))) return null;
            for (1..ks.len) |i| {
                const w = ks[i] - ks[i - 1];
                for (1..deg + 1) |j| {
                    const t = ks[i - 1] + w * @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(deg));
                    const pt = c.subs(t);
                    const res = curve.searchNearestParameter(pt, .{ .parameter = hint }, 100) orelse return null;
                    if (!(hint <= res and base.near(curve.subs(res), pt))) return null;
                    hint = res;
                }
            }
            return hint;
        }
    };
}

// ─── 测试（truck 的文档示例和单元测试） ───

const testing = std.testing;
const V2 = @Vector(2, f64);
const V3 = @Vector(3, f64);
const V4 = @Vector(4, f64);

test "B 样条曲线：圆的 NURBS 表示（齐次坐标投影在单位圆上）" {
    const gpa = testing.allocator;
    var c = try BSplineCurve(V4).fromSlices(gpa, &.{ 0, 0, 0, 0.25, 0.25, 0.5, 0.5, 0.75, 0.75, 1, 1, 1 }, &.{
        .{ 0, -2, 0, 2 }, .{ 1, -1, 0, 1 }, .{ 1, 0, 0, 1 },  .{ 1, 1, 0, 1 },   .{ 0, 2, 0, 2 },
        .{ -1, 1, 0, 1 }, .{ -1, 0, 0, 1 }, .{ -1, -1, 0, 1 }, .{ 0, -2, 0, 2 },
    });
    defer c.deinit(gpa);
    for (0..100) |i| {
        const v = c.subs(@as(f64, @floatFromInt(i)) / 100);
        const x = v[0] / v[3];
        const y = v[1] / v[3];
        try testing.expect(base.near2(x * x + y * y, 1.0));
    }
}

test "B 样条曲线：构造检查、次数、求值和导曲线" {
    const gpa = testing.allocator;
    try testing.expectError(error.EmptyControlPoints, BSplineCurve(V2).fromSlices(gpa, &.{ 0, 1 }, &.{}));
    try testing.expectError(error.TooShortKnotVector, BSplineCurve(V2).fromSlices(gpa, &.{ 0, 1 }, &.{ .{ 0, 0 }, .{ 1, 1 } }));
    try testing.expectError(error.ZeroRange, BSplineCurve(V2).fromSlices(gpa, &.{ 1, 1, 1 }, &.{ .{ 0, 0 }, .{ 1, 1 } }));

    var c = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 1, 2 }, .{ 2, 3 }, .{ 3, 4 } });
    defer c.deinit(gpa);
    try testing.expectEqual(2, c.degree());

    // (t, t²)，t ∈ [-1, 1]
    var p = try BSplineCurve(V2).fromSlices(gpa, &.{ -1, -1, -1, 1, 1, 1 }, &.{ .{ -1, 1 }, .{ 0, -1 }, .{ 1, 1 } });
    defer p.deinit(gpa);
    for (0..101) |i| {
        const t = -1 + 2 * @as(f64, @floatFromInt(i)) / 100;
        try testing.expect(base.near2(p.subs(t), V2{ t, t * t }));
    }

    // (t, t²) → (1, 2t)
    var q = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, 0 }, .{ 0.5, 0 }, .{ 1, 1 } });
    defer q.deinit(gpa);
    var d = try q.derivation(gpa);
    defer d.deinit(gpa);
    for (0..101) |i| {
        const t = @as(f64, @floatFromInt(i)) / 100;
        try testing.expect(base.near2(d.subs(t), V2{ 1, 2 * t }));
        try testing.expect(base.near2(q.der(t), V2{ 1, 2 * t }));
        try testing.expect(base.near2(q.der2(t), V2{ 0, 2 }));
    }
}

test "B 样条曲线：插值和最小二乘" {
    const gpa = testing.allocator;
    const params = [_]f64{ 0.1, 0.8, 0.4, 1.0 };
    const pts = [_]V3{ .{ 1, 2, 3 }, .{ 4, -1, 10 }, .{ -3, 5, 6 }, .{ 6, 2, 12 } };
    var c = try BSplineCurve(V3).interpolate(gpa, try KnotVec.uniform(gpa, 2, 2), &params, &pts);
    defer c.deinit(gpa);
    for (params, pts) |t, p| try testing.expect(base.near(c.subs(t), p));

    // 最小二乘逼近单位圆
    var ps: [21]f64 = undefined;
    var qs: [21]V2 = undefined;
    for (0..21) |i| {
        const t = @as(f64, @floatFromInt(i)) / 20;
        ps[i] = t;
        qs[i] = .{ @cos(std.math.tau * t), @sin(std.math.tau * t) };
    }
    var l = try BSplineCurve(V2).leastSquare(gpa, try KnotVec.uniform(gpa, 3, 5), 3, &ps, &qs);
    defer l.deinit(gpa);
    for (0..11) |i| {
        const t = @as(f64, @floatFromInt(i)) / 10;
        try testing.expect(base.dist2(l.subs(t), V2{ @cos(std.math.tau * t), @sin(std.math.tau * t) }) < 0.01 * 0.01);
    }
}

test "B 样条曲线：常曲线判断（含未夹紧时的误判）" {
    const gpa = testing.allocator;
    var c = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 1, 2 }, .{ 1, 2 }, .{ 1, 2 } });
    defer c.deinit(gpa);
    try testing.expect(c.isConst());
    var d = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 1, 2 }, .{ 1, 2 }, .{ 2, 3 } });
    defer d.deinit(gpa);
    try testing.expect(!d.isConst());
    var u = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0.2, 0.4, 0.6, 0.8, 1, 1 }, &.{ .{ 1, 2 }, .{ 1, 2 } });
    defer u.deinit(gpa);
    try testing.expectEqual(V2{ 0, 0 }, u.subs(0));
    try testing.expect(!base.near(u.subs(0.5), V2{ 0, 0 }));
    try testing.expect(u.isConst());
}

test "B 样条曲线：插节点 / 删节点形状不变，范围外插节点扩大范围" {
    const gpa = testing.allocator;
    var org = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ -1, 1 }, .{ 0, -1 }, .{ 1, 1 } });
    defer org.deinit(gpa);
    var c = try org.clone(gpa);
    defer c.deinit(gpa);
    for ([_]f64{ 0.5, 0.5, 0.25, 0.75 }) |x| try c.addKnot(gpa, x);
    try testing.expectEqual(org.knot_vec.len() + 4, c.knot_vec.len());
    try testing.expect(c.near2AsCurve(&org));
    try c.removeKnot(3);
    try testing.expectError(error.CannotRemoveKnot, c.removeKnot(2));
    for (0..3) |_| try c.removeKnot(3);
    try testing.expect(c.near2AsCurve(&org));
    try testing.expectEqual(org.knot_vec.len(), c.knot_vec.len());

    var e = try org.clone(gpa);
    defer e.deinit(gpa);
    try testing.expectEqual(1.0, e.knot_vec.rangeLength());
    try testing.expectEqual(V2{ -1, 1 }, e.front());
    try testing.expectEqual(V2{ 1, 1 }, e.back());
    try e.addKnot(gpa, -1);
    try e.addKnot(gpa, 2);
    try testing.expectEqual(3.0, e.knot_vec.rangeLength());
    try testing.expectEqual(V2{ 0, 0 }, e.front());
    try testing.expectEqual(V2{ 0, 0 }, e.back());
}

test "B 样条曲线：升阶、夹紧、优化、同步次数和节点" {
    const gpa = testing.allocator;
    var l = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ .{ 0, 0 }, .{ 1, 1 } });
    defer l.deinit(gpa);
    try l.elevateDegree(gpa);
    try testing.expectEqual(2, l.degree());
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 1, 1, 1 }, l.knot_vec.items());
    try testing.expectEqual(V2{ 0.5, 0.5 }, l.points()[1]);

    var u = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 1, 2, 3, 4, 5 }, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 } });
    defer u.deinit(gpa);
    try testing.expect(!u.isClamped());
    try u.clamp(gpa);
    try testing.expect(u.isClamped());
    try testing.expectEqual(10, u.knot_vec.len());

    var org = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 1, 2 }, .{ 2, 3 }, .{ 3, 4 } });
    defer org.deinit(gpa);
    var o = try org.clone(gpa);
    defer o.deinit(gpa);
    for ([_]f64{ 0.5, 0.5, 0.25, 0.75 }) |x| try o.addKnot(gpa, x);
    o.optimize();
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 1, 1, 1 }, o.knot_vec.items());
    try testing.expect(o.near2AsCurve(&org));

    var a = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ .{ 1, 2 }, .{ 2, 3 } });
    defer a.deinit(gpa);
    var b = try org.clone(gpa);
    defer b.deinit(gpa);
    var a0 = try a.clone(gpa);
    defer a0.deinit(gpa);
    try a.syncroDegree(gpa, &b);
    try testing.expectEqual(a.degree(), b.degree());
    try testing.expect(a.near2AsCurve(&a0));
    try testing.expect(b.near2AsCurve(&org));

    var s0 = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 0.5, 1, 1, 1 }, &.{ .{ 0, 0 }, .{ 1, 1 }, .{ 2, 2 }, .{ 3, 3 } });
    defer s0.deinit(gpa);
    var s1 = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 1, 3, 4, 4 }, &.{ .{ 0, 0 }, .{ 1, 1 }, .{ 2, 2 }, .{ 3, 3 } });
    defer s1.deinit(gpa);
    var o0 = try s0.clone(gpa);
    defer o0.deinit(gpa);
    var o1 = try s1.clone(gpa);
    defer o1.deinit(gpa);
    try s0.syncroKnots(gpa, &s1);
    try testing.expect(s0.knot_vec.eql(&s1.knot_vec));
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 0.25, 0.5, 0.75, 1, 1, 1 }, s0.knot_vec.items());
    try testing.expectEqual(o0.degree(), s0.degree());
    try testing.expectEqual(o1.degree(), s1.degree());
    try o0.knotNormalize();
    try o1.knotNormalize();
    try testing.expect(s0.near2AsCurve(&o0));
    try testing.expect(s1.near2AsCurve(&o1));
}

test "B 样条曲线：贝塞尔分解和局部单射" {
    const gpa = testing.allocator;
    var c = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 0.5, 1, 1, 1 }, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 4 } });
    defer c.deinit(gpa);
    const bs = try c.bezierDecomposition(gpa);
    defer {
        for (bs) |*b| b.deinit(gpa);
        gpa.free(bs);
    }
    for (0..101) |i| {
        const t = 0.5 * @as(f64, @floatFromInt(i)) / 100;
        try testing.expect(base.near2(c.subs(t), bs[0].subs(t)));
        try testing.expect(base.near2(c.subs(t + 0.5), bs[1].subs(t + 0.5)));
    }

    var m = try BSplineCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 3, 4, 4, 4 }, &.{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } });
    defer m.deinit(gpa);
    var flag = false;
    for (0..101) |i| {
        const t = 4 * @as(f64, @floatFromInt(i)) / 100;
        flag = flag or base.near(m.subs(t), m.subs(t + 0.01));
    }
    try testing.expect(flag);
    try m.makeLocallyInjective(gpa);
    try m.knotNormalize();
    flag = false;
    for (0..101) |i| {
        const t = @as(f64, @floatFromInt(i)) / 100;
        flag = flag or base.near(m.subs(t), m.subs(t + 0.01));
    }
    try testing.expect(!flag);

    var k = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 1, 2, 2, 2 }, &.{ .{ 1, 1 }, .{ 1, 1 }, .{ 1, 1 }, .{ 1, 1 } });
    defer k.deinit(gpa);
    try k.makeLocallyInjective(gpa);
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 1, 2, 2, 2 }, k.knot_vec.items());
}

test "B 样条曲线：曲线接近的判断" {
    const gpa = testing.allocator;
    const pts = [_]V2{ .{ 1, 1 }, .{ 3, 2 }, .{ 2, 3 }, .{ 4, 5 }, .{ 5, 4 }, .{ 1, 1 } };
    var c0 = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 0, 1, 2, 3, 4, 4, 4 }, &pts);
    defer c0.deinit(gpa);
    var c1 = try c0.clone(gpa);
    defer c1.deinit(gpa);
    try testing.expect(c0.nearAsCurve(&c1));
    c1.points()[1] += V2{ 0.01, 0.0002 };
    try testing.expect(!c0.nearAsCurve(&c1));
    var c2 = try c0.clone(gpa);
    defer c2.deinit(gpa);
    c2.points()[1] += V2{ base.tolerance, 0 };
    try testing.expect(c0.nearAsCurve(&c2));
    try testing.expect(!c0.near2AsCurve(&c2));
}

/// 固定种子的伪随机测试（truck 的 `cut_random_test` 等）
fn checkCut(curve: anytype, r: std.Random) !void {
    const gpa = testing.allocator;
    var p0 = try curve.clone(gpa);
    defer p0.deinit(gpa);
    const rg = curve.range();
    const t = rg[0] + (rg[1] - rg[0]) * r.float(f64);
    var p1 = try p0.cut(gpa, t);
    defer p1.deinit(gpa);
    try testing.expect(base.near(p0.range()[0], rg[0]));
    try testing.expect(base.near(p0.range()[1], t));
    try testing.expect(base.near(p1.range()[0], t));
    try testing.expect(base.near(p1.range()[1], rg[1]));
    const s0 = rg[0] + (t - rg[0]) * r.float(f64);
    try testing.expect(base.near(p0.subs(s0), curve.subs(s0)));
    try testing.expect(base.near(p0.front(), curve.front()));
    try testing.expect(base.near(p0.back(), curve.subs(t)));
    const s1 = t + (rg[1] - t) * r.float(f64);
    try testing.expect(base.near(p1.subs(s1), curve.subs(s1)));
    try testing.expect(base.near(p1.front(), curve.subs(t)));
    try testing.expect(base.near(p1.back(), curve.back()));
}

fn checkConcat(c0: anytype, c1: anytype, r: std.Random) !void {
    const gpa = testing.allocator;
    var c = try c0.concat(gpa, c1);
    defer c.deinit(gpa);
    const r0 = c0.range();
    const r1 = c1.range();
    try testing.expect(base.near(c.range()[0], r0[0]));
    try testing.expect(base.near(c.range()[1], r1[1]));
    const t0 = r0[0] + (r0[1] - r0[0]) * r.float(f64);
    try testing.expect(base.near(c.subs(t0), c0.subs(t0)));
    try testing.expect(base.near(c.der(t0), c0.der(t0)));
    try testing.expect(base.near(c.der2(t0), c0.der2(t0)));
    const t1 = r1[0] + (r1[1] - r1[0]) * r.float(f64);
    try testing.expect(base.near(c.subs(t1), c1.subs(t1)));
    try testing.expect(base.near(c.der(t1), c1.der(t1)));
    try testing.expect(base.near(c.der2(t1), c1.der2(t1)));
    try testing.expect(base.near(c.front(), c0.front()));
    try testing.expect(base.near(c.back(), c1.back()));
}

fn checkParameterTransform(curve: anytype, r: std.Random) !void {
    const gpa = testing.allocator;
    const a = r.float(f64) + 0.5;
    const b = r.float(f64) * 2;
    var tr = try curve.clone(gpa);
    defer tr.deinit(gpa);
    tr.parameterTransform(a, b);
    const rg = curve.range();
    try testing.expect(base.near(tr.range()[0], rg[0] * a + b));
    try testing.expect(base.near(tr.range()[1], rg[1] * a + b));
    const t = rg[0] + (rg[1] - rg[0]) * r.float(f64);
    try testing.expect(base.near(tr.subs(t * a + b), curve.subs(t)));
    try testing.expect(base.near(mulS(tr.der(t * a + b), a), curve.der(t)));
    try testing.expect(base.near(mulS(tr.der2(t * a + b), a * a), curve.der2(t)));
    try testing.expect(base.near(tr.front(), curve.front()));
    try testing.expect(base.near(tr.back(), curve.back()));
}

test "B 样条曲线：切分、拼接、参数变换（伪随机）" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x7275636b);
    const r = prng.random();
    var c = try BSplineCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 2, 3, 3, 3 }, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 1 } });
    defer c.deinit(gpa);
    for (0..10) |_| try checkCut(&c, r);
    for (0..10) |_| try checkParameterTransform(&c, r);

    var a = try BSplineCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 } });
    defer a.deinit(gpa);
    var b = try BSplineCurve(V3).fromSlices(gpa, &.{ 1, 1, 2, 2 }, &.{ .{ 1, 1, 0 }, .{ 0, 1, 1 } });
    defer b.deinit(gpa);
    for (0..10) |_| try checkConcat(&a, &b, r);

    // 参数对不上
    var x = try BSplineCurve(V2).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ .{ 0, 0 }, .{ 1, 1 } });
    defer x.deinit(gpa);
    var y = try BSplineCurve(V2).fromSlices(gpa, &.{ 2, 2, 3, 3 }, &.{ .{ 1, 1 }, .{ 2, 2 } });
    defer y.deinit(gpa);
    try testing.expectError(error.DisconnectedParameters, x.concat(gpa, &y));
}

test "B 样条曲线：搜最近点、是否是一段弧" {
    const gpa = testing.allocator;
    var c = try BSplineCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 2, 3, 3, 3 }, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 1 } });
    defer c.deinit(gpa);
    const t = c.searchNearestParameter(c.subs(1.2), .{ .parameter = 0.8 }, 100).?;
    try testing.expect(base.near(t, 1.2));
    // 局部解
    const pt = V3{ 0, 0.5, 1 };
    const t1 = c.searchNearestParameter(pt, .{ .parameter = 0.8 }, 100).?;
    try testing.expect(base.dist2(c.subs(t1), pt) > base.dist2(c.subs(3), pt));

    var part = try c.clone(gpa);
    defer part.deinit(gpa);
    const rest = try part.cut(gpa, 0.6);
    part.deinit(gpa);
    part = rest;
    var tail = try part.cut(gpa, 2.8);
    tail.deinit(gpa);
    try testing.expect(base.near((try part.isArcOf(gpa, &c, 0.6)).?, 2.8));
    try testing.expectEqual(null, try part.isArcOf(gpa, &c, 0.7));
    part.points()[2] += V3{ 1, 2, 3 };
    try testing.expectEqual(null, try part.isArcOf(gpa, &c, 0.6));
}

test "B 样条曲线：三次贝塞尔插值和二次 / 三次逼近单位圆" {
    const gpa = testing.allocator;
    var c = try BSplineCurve(V2).cubicBezierInterpolation(gpa, .{ 0, 0 }, .{ 1, 0 }, .{ 0.5, 1 }, .{ 0.5, -1 }, .{ 1.23, 3.45 });
    defer c.deinit(gpa);
    var d = try c.derivation(gpa);
    defer d.deinit(gpa);
    try testing.expect(base.near(c.front(), V2{ 0, 0 }));
    try testing.expect(base.near(c.back(), V2{ 1, 0 }));
    try testing.expect(base.near(d.front(), V2{ 0.5, 1 }));
    try testing.expect(base.near(d.back(), V2{ 0.5, -1 }));

    const Circle = struct {
        pub fn subs(_: @This(), t: f64) V2 {
            return .{ @cos(t), @sin(t) };
        }
        pub fn der(_: @This(), t: f64) V2 {
            return .{ -@sin(t), @cos(t) };
        }
    };
    const pi = std.math.pi;
    var q = (try BSplineCurve(V2).quadraticApproximation(gpa, Circle{}, .{ -pi, pi }, 0.01, 10)).?;
    defer q.deinit(gpa);
    var k = (try BSplineCurve(V2).cubicApproximation(gpa, Circle{}, .{ -pi, pi }, 0.01, 0.01, 10)).?;
    defer k.deinit(gpa);
    for (0..100) |i| {
        const t = @as(f64, @floatFromInt(i)) / 100;
        try testing.expect(@sqrt(base.dist2(Circle.subs(.{}, t), q.subs(t))) < 0.02);
        try testing.expect(@sqrt(base.dist2(Circle.subs(.{}, t), k.subs(t))) < 0.02);
        try testing.expect(@sqrt(base.dist2(Circle.der(.{}, t), k.der(t))) < 0.02);
    }
}

test "B 样条曲线：自适应细分的弦高在容差内" {
    const gpa = testing.allocator;
    var c = try BSplineCurve(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 2, 3, 3, 3 }, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 1 } });
    defer c.deinit(gpa);
    var div = try c.parameterDivision(gpa, .{ 0, 3 }, 0.01);
    defer div.deinit(gpa);
    try testing.expect(div.params.items.len > 4);
    try testing.expectEqual(0.0, div.params.items[0]);
    try testing.expectEqual(3.0, div.params.items[div.params.items.len - 1]);
    for (div.params.items[0 .. div.params.items.len - 1], div.params.items[1..], 0..) |a, b, i| {
        const mid = mulS(div.points.items[i] + div.points.items[i + 1], 0.5);
        try testing.expect(@sqrt(base.dist2(c.subs((a + b) / 2), mid)) < 0.02);
    }
}
