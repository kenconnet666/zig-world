//! B 样条曲面 `BSplineSurface(P)`：控制点按 u 为行、v 为列存成一维数组（`pt(i, j)` = 第 i 行第 j 列，i 对应 u）。
//! v 方向的操作（插删节点、切分、升阶、求导）都是「交换 u v → 做 u 方向 → 换回来」，只写一遍（自己定的；
//! truck 两个方向各写一遍）。
//!
//! 移植自 truck 94a2088 truck-geometry/src/nurbs/bspsurface.rs（Apache-2.0）。
//! 修正：truck 的 `sectional_curve` 在判断 v 方向要不要切时误用了 u 坐标（`p[0]`、`q[0]`），这里用 v 坐标；
//! `boundary` 把已经反向的第 3、4 段又反向了一次（首尾接不上，上游没有测试覆盖），这里不再反向。
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base.zig");
const algo = @import("algo.zig");
const knot = @import("knot.zig");
const KnotVec = knot.KnotVec;
const Error = knot.Error;
const BSplineCurve = @import("bspline_curve.zig").BSplineCurve;
const mulS = base.mulS;
const divS = base.divS;

/// 判断曲线是否在曲面上时牛顿法的次数（truck 的 INCLUDE_CURVE_TRIALS）
pub const include_curve_trials = 100;

pub fn BSplineSurface(comptime P: type) type {
    return struct {
        const Self = @This();
        pub const Point = P;
        pub const Curve = BSplineCurve(P);

        /// u 和 v 的节点向量
        knot_vecs: [2]KnotVec,
        /// n0 行 × n1 列，行主序
        control_points: std.ArrayList(P),
        /// 列数（v 方向的控制点数）
        n1: usize,

        /// 接管节点向量和控制点（出错时不接管）
        pub fn init(knot_vecs: [2]KnotVec, control_points: std.ArrayList(P), n1: usize) Error!Self {
            if (n1 == 0 or control_points.items.len == 0) return error.EmptyControlPoints;
            if (control_points.items.len % n1 != 0) return error.IrregularControlPoints;
            const rows = control_points.items.len / n1;
            if (knot_vecs[0].len() <= rows or knot_vecs[1].len() <= n1) return error.TooShortKnotVector;
            if (base.soSmall(knot_vecs[0].rangeLength()) or base.soSmall(knot_vecs[1].rangeLength())) return error.ZeroRange;
            if (knot_vecs[0].len() - rows - 1 > knot.max_degree or knot_vecs[1].len() - n1 - 1 > knot.max_degree) return error.TooLargeDegree;
            return .{ .knot_vecs = knot_vecs, .control_points = control_points, .n1 = n1 };
        }

        /// 拷一份节点和控制点来构造（rows[i][j]，i 对应 u）
        pub fn fromSlices(gpa: Allocator, uknots: []const f64, vknots: []const f64, rows: []const []const P) Error!Self {
            var ku = try KnotVec.fromSlice(gpa, uknots);
            errdefer ku.deinit(gpa);
            var kv = try KnotVec.fromSlice(gpa, vknots);
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            if (rows.len == 0) return error.EmptyControlPoints;
            for (rows) |r| {
                if (r.len != rows[0].len) return error.IrregularControlPoints;
                try cp.appendSlice(gpa, r);
            }
            return init(.{ ku, kv }, cp, rows[0].len);
        }

        pub fn initUnchecked(knot_vecs: [2]KnotVec, control_points: std.ArrayList(P), n1: usize) Self {
            return .{ .knot_vecs = knot_vecs, .control_points = control_points, .n1 = n1 };
        }

        pub fn deinit(s: *Self, gpa: Allocator) void {
            s.knot_vecs[0].deinit(gpa);
            s.knot_vecs[1].deinit(gpa);
            s.control_points.deinit(gpa);
            s.* = undefined;
        }

        pub fn clone(s: *const Self, gpa: Allocator) Allocator.Error!Self {
            var ku = try s.knot_vecs[0].clone(gpa);
            errdefer ku.deinit(gpa);
            var kv = try s.knot_vecs[1].clone(gpa);
            errdefer kv.deinit(gpa);
            return .{ .knot_vecs = .{ ku, kv }, .control_points = try s.control_points.clone(gpa), .n1 = s.n1 };
        }

        /// 行数（u 方向的控制点数）
        pub fn n0(s: *const Self) usize {
            return s.control_points.items.len / s.n1;
        }

        pub fn pt(s: *const Self, i: usize, j: usize) P {
            return s.control_points.items[i * s.n1 + j];
        }

        pub fn ptPtr(s: *Self, i: usize, j: usize) *P {
            return &s.control_points.items[i * s.n1 + j];
        }

        /// 第 i 行（u 下标为 i 的一排，沿 v）
        pub fn row(s: *const Self, i: usize) []P {
            return s.control_points.items[i * s.n1 ..][0..s.n1];
        }

        pub fn uknot(s: *const Self, i: usize) f64 {
            return s.knot_vecs[0].at(i);
        }

        pub fn vknot(s: *const Self, i: usize) f64 {
            return s.knot_vecs[1].at(i);
        }

        pub fn udegree(s: *const Self) usize {
            return s.knot_vecs[0].len() - s.n0() - 1;
        }

        pub fn vdegree(s: *const Self) usize {
            return s.knot_vecs[1].len() - s.n1 - 1;
        }

        pub fn isClamped(s: *const Self) bool {
            return s.knot_vecs[0].isClamped(s.udegree()) and s.knot_vecs[1].isClamped(s.vdegree());
        }

        /// 交换 u 和 v（节点向量互换、控制点转置）
        pub fn swapAxes(s: *Self, gpa: Allocator) Allocator.Error!void {
            const a = s.n0();
            const b = s.n1;
            const t = try gpa.alloc(P, a * b);
            defer gpa.free(t);
            for (0..a) |i| for (0..b) |j| {
                t[j * a + i] = s.pt(i, j);
            };
            @memcpy(s.control_points.items, t);
            s.n1 = a;
            std.mem.swap(KnotVec, &s.knot_vecs[0], &s.knot_vecs[1]);
        }

        /// 反向（truck 的 `Invertible`：交换 u v）
        pub fn invert(s: *Self, gpa: Allocator) Allocator.Error!void {
            try s.swapAxes(gpa);
        }

        pub fn range(s: *const Self) [2]base.Range {
            return .{ .{ s.knot_vecs[0].first(), s.knot_vecs[0].last() }, .{ s.knot_vecs[1].first(), s.knot_vecs[1].last() } };
        }

        /// 第 i 行的控制点做成 v 方向的曲线
        pub fn columnCurve(s: *const Self, gpa: Allocator, i: usize) Allocator.Error!Curve {
            var kv = try s.knot_vecs[1].clone(gpa);
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(P) = .empty;
            try cp.appendSlice(gpa, s.row(i));
            return Curve.initUnchecked(kv, cp);
        }

        /// 第 j 列的控制点做成 u 方向的曲线
        pub fn rowCurve(s: *const Self, gpa: Allocator, j: usize) Allocator.Error!Curve {
            var kv = try s.knot_vecs[0].clone(gpa);
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            try cp.ensureTotalCapacity(gpa, s.n0());
            for (0..s.n0()) |i| cp.appendAssumeCapacity(s.pt(i, j));
            return Curve.initUnchecked(kv, cp);
        }

        // ─── 求值（曲面接口） ───

        pub fn derMn(s: *const Self, m: usize, n: usize, u: f64, v: f64) P {
            const b0 = s.knot_vecs[0].basisFunctions(s.udegree(), m, u) catch unreachable;
            const b1 = s.knot_vecs[1].basisFunctions(s.vdegree(), n, v) catch unreachable;
            var sum = base.zero(P);
            for (b0.slice(), b0.base..) |x0, i| {
                for (s.row(i)[b1.base..][0..b1.len], b1.slice()) |p, x1| sum += mulS(p, x0 * x1);
            }
            return sum;
        }

        pub fn subs(s: *const Self, u: f64, v: f64) P {
            return s.derMn(0, 0, u, v);
        }
        pub fn uder(s: *const Self, u: f64, v: f64) P {
            return s.derMn(1, 0, u, v);
        }
        pub fn vder(s: *const Self, u: f64, v: f64) P {
            return s.derMn(0, 1, u, v);
        }
        pub fn uuder(s: *const Self, u: f64, v: f64) P {
            return s.derMn(2, 0, u, v);
        }
        pub fn uvder(s: *const Self, u: f64, v: f64) P {
            return s.derMn(1, 1, u, v);
        }
        pub fn vvder(s: *const Self, u: f64, v: f64) P {
            return s.derMn(0, 2, u, v);
        }

        fn udelta(s: *const Self, i: usize, j: usize) P {
            if (i == 0) return s.pt(0, j);
            if (i == s.n0()) return -s.pt(i - 1, j);
            return s.pt(i, j) - s.pt(i - 1, j);
        }

        /// 对 u 的偏导曲面
        pub fn uderivation(s: *const Self, gpa: Allocator) Allocator.Error!Self {
            const a = s.n0();
            const k = s.udegree();
            var r = try s.clone(gpa);
            errdefer r.deinit(gpa);
            r.control_points.clearRetainingCapacity();
            if (k > 0) {
                try r.control_points.ensureTotalCapacity(gpa, (a + 1) * s.n1);
                for (0..a + 1) |i| {
                    const coef = @as(f64, @floatFromInt(k)) * base.invOrZero(s.uknot(i + k) - s.uknot(i));
                    for (0..s.n1) |j| r.control_points.appendAssumeCapacity(mulS(s.udelta(i, j), coef));
                }
            } else try r.control_points.appendNTimes(gpa, base.zero(P), a * s.n1);
            return r;
        }

        /// 对 v 的偏导曲面
        pub fn vderivation(s: *const Self, gpa: Allocator) Allocator.Error!Self {
            var t = try s.clone(gpa);
            defer t.deinit(gpa);
            try t.swapAxes(gpa);
            var r = try t.uderivation(gpa);
            errdefer r.deinit(gpa);
            try r.swapAxes(gpa);
            return r;
        }

        // ─── 拟合和构造 ───

        /// 最小二乘逼近散点 ((u, v), p)。接管两个节点向量
        pub fn leastSquare(gpa: Allocator, knot_vecs: [2]KnotVec, degrees: [2]usize, params: []const [2]f64, pts: []const P) Error!Self {
            var kvs = knot_vecs;
            errdefer for (&kvs) |*k| k.deinit(gpa);
            if (params.len != pts.len) return error.DifferentLength;
            const nu = kvs[0].len() - degrees[0] - 1;
            const nv = kvs[1].len() - degrees[1] - 1;
            const size = nu * nv;
            const a = try gpa.alloc(f64, size * size);
            defer gpa.free(a);
            @memset(a, 0);
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            try cp.appendNTimes(gpa, base.zero(P), size);
            for (params, pts) |uv, point| {
                const bu = try kvs[0].basisFunctions(degrees[0], 0, uv[0]);
                const bv = try kvs[1].basisFunctions(degrees[1], 0, uv[1]);
                for (bu.slice(), 0..) |ui, lui| for (bv.slice(), 0..) |vi, lvi| {
                    const i = (bu.base + lui) * nv + bv.base + lvi;
                    const bi = ui * vi;
                    for (bu.slice()[lui..], lui..) |uj, luj| {
                        const vstart = if (luj == lui) lvi else 0;
                        for (bv.slice()[vstart..], vstart..) |vj, lvj| {
                            const j = (bu.base + luj) * nv + bv.base + lvj;
                            a[i * size + j] += bi * uj * vj;
                            if (i != j) a[j * size + i] += bi * uj * vj;
                        }
                    }
                    cp.items[i] += mulS(point, bi);
                };
            }
            if (!base.gaussSolve(P, size, a, cp.items)) return error.GaussianEliminationFailure;
            return initUnchecked(kvs, cp, nv);
        }

        /// 连接两条曲线的直纹面（u 是曲线方向，v 从 curve0 到 curve1），节点向量归一。不改传入的曲线
        pub fn homotopy(gpa: Allocator, curve0: *const Curve, curve1: *const Curve) Error!Self {
            var c0 = try curve0.clone(gpa);
            defer c0.deinit(gpa);
            var c1 = try curve1.clone(gpa);
            defer c1.deinit(gpa);
            try c0.syncroDegree(gpa, &c1);
            try c0.syncroKnots(gpa, &c1);
            var ku = try c0.knot_vec.clone(gpa);
            errdefer ku.deinit(gpa);
            var kv = try KnotVec.fromSlice(gpa, &.{ 0, 0, 1, 1 });
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            for (c0.points(), c1.points()) |p0, p1| try cp.appendSlice(gpa, &.{ p0, p1 });
            return initUnchecked(.{ ku, kv }, cp, 2);
        }

        /// 由四条边界曲线围成的曲面（首尾相接、逆时针；接不上时 curve1、curve3 优先）
        pub fn byBoundary(gpa: Allocator, curves: [4]*const Curve) Error!Self {
            var c: [4]Curve = undefined;
            var made: usize = 0;
            defer for (c[0..made]) |*x| x.deinit(gpa);
            for (curves, 0..) |x, i| {
                c[i] = try x.clone(gpa);
                made += 1;
            }
            c[2].invert();
            c[3].invert();
            try c[0].syncroDegree(gpa, &c[2]);
            c[0].optimize();
            c[2].optimize();
            try c[0].syncroKnots(gpa, &c[2]);
            try c[1].syncroDegree(gpa, &c[3]);
            c[1].optimize();
            c[3].optimize();
            try c[1].syncroKnots(gpa, &c[3]);

            var ku = try c[0].knot_vec.clone(gpa);
            errdefer ku.deinit(gpa);
            var kv = try c[3].knot_vec.clone(gpa);
            errdefer kv.deinit(gpa);
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            const n = c[0].points().len;
            const m = c[3].points().len;
            try cp.appendSlice(gpa, c[3].points());
            for (1..n - 1) |i| {
                const u = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
                const p0 = c[2].points()[i] + mulS(c[0].points()[i] - c[2].points()[i], u);
                try cp.append(gpa, c[0].points()[i]);
                for (1..m - 1) |j| {
                    const v = @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(m));
                    const p1 = c[1].points()[j] + mulS(c[3].points()[j] - c[1].points()[j], v);
                    try cp.append(gpa, p0 + divS(p1 - p0, 2));
                }
                try cp.append(gpa, c[2].points()[i]);
            }
            try cp.appendSlice(gpa, c[1].points());
            return init(.{ ku, kv }, cp, m);
        }

        // ─── 形状不变的修改 ───

        pub fn isConst(s: *const Self) bool {
            const cp = s.control_points.items;
            for (cp) |p| if (!base.near(p, cp[0])) return false;
            return true;
        }

        /// u 方向插入节点 x（形状不变）
        pub fn addUknot(s: *Self, gpa: Allocator, x: f64) Allocator.Error!void {
            const n1 = s.n1;
            try s.control_points.ensureUnusedCapacity(gpa, n1);
            if (x < s.knot_vecs[0].first()) {
                _ = try s.knot_vecs[0].addKnot(gpa, x);
                s.control_points.insertSliceAssumeCapacity(0, zeros(n1));
                return;
            }
            const k = s.udegree();
            const rows = s.n0();
            const idx = try s.knot_vecs[0].addKnot(gpa, x);
            const start = idx -| k;
            const end = if (idx > rows) blk: {
                s.control_points.appendSliceAssumeCapacity(zeros(n1));
                break :blk rows + 1;
            } else blk: {
                // 第 idx-1 行复制一份插在它前面（先补尾部再整体后移，避免从自己里拷）
                const cp = &s.control_points;
                const at = (idx - 1) * n1;
                cp.items.len += n1;
                @memmove(cp.items[at + n1 ..], cp.items[at .. cp.items.len - n1]);
                break :blk idx;
            };
            for (start..end) |i| {
                const j0 = end + start - i - 1;
                const a = base.invOrZero(s.uknot(j0 + k + 1) - s.uknot(j0)) * (s.uknot(idx) - s.uknot(j0));
                for (0..n1) |j| s.ptPtr(j0, j).* -= mulS(s.udelta(j0, j), 1 - a);
            }
        }

        fn zeros(n: usize) []const P {
            const z = struct {
                const buf: [256]P = @splat(base.zero(P));
            };
            std.debug.assert(n <= z.buf.len);
            return z.buf[0..n];
        }

        /// v 方向插入节点 x（形状不变）
        pub fn addVknot(s: *Self, gpa: Allocator, x: f64) Allocator.Error!void {
            try s.swapAxes(gpa);
            defer s.swapAxes(gpa) catch unreachable; // 尺寸变了也只是临时内存：下面先备好
            try s.addUknot(gpa, x);
        }

        /// 去掉 u 方向第 idx 个节点；去不掉不改、返回 `CannotRemoveKnot`
        pub fn removeUknot(s: *Self, gpa: Allocator, idx: usize) Error!void {
            const k = s.udegree();
            const rows = s.n0();
            const n1 = s.n1;
            if (idx < k + 1 or idx >= rows) return error.CannotRemoveKnot;
            const buf = try gpa.alloc(P, (k + 1) * n1);
            defer gpa.free(buf);
            @memcpy(buf[0..n1], s.row(idx - k - 1));
            var len: usize = 1;
            for (idx - k..idx) |i| {
                const a = base.invOrZero(s.uknot(i + k + 1) - s.uknot(i)) * (s.uknot(idx) - s.uknot(i));
                if (base.soSmall(a)) break;
                const prev = buf[(len - 1) * n1 ..][0..n1];
                const cur = buf[len * n1 ..][0..n1];
                for (cur, prev, s.row(i)) |*c, p, q| c.* = p + divS(q - p, a);
                len += 1;
            }
            for (buf[(len - 1) * n1 ..][0..n1], s.row(idx)) |a, b| if (!base.near(a, b)) return error.CannotRemoveKnot;
            for (1..len) |r| @memcpy(s.row(idx - k + r - 1), buf[r * n1 ..][0..n1]);
            s.control_points.replaceRangeAssumeCapacity(idx * n1, n1, &.{});
            _ = s.knot_vecs[0].remove(idx);
        }

        pub fn removeVknot(s: *Self, gpa: Allocator, idx: usize) Error!void {
            try s.swapAxes(gpa);
            defer s.swapAxes(gpa) catch unreachable;
            try s.removeUknot(gpa, idx);
        }

        /// v 方向升一阶（每行作为 v 曲线各自升阶）
        pub fn elevateVdegree(s: *Self, gpa: Allocator) Error!void {
            var cp: std.ArrayList(P) = .empty;
            errdefer cp.deinit(gpa);
            var new_kv: ?KnotVec = null;
            errdefer if (new_kv) |*k| k.deinit(gpa);
            var n1: usize = 0;
            for (0..s.n0()) |i| {
                var c = try s.columnCurve(gpa, i);
                defer c.deinit(gpa);
                try c.elevateDegree(gpa);
                if (new_kv == null) new_kv = try c.knot_vec.clone(gpa);
                n1 = c.points().len;
                try cp.appendSlice(gpa, c.points());
            }
            s.knot_vecs[1].deinit(gpa);
            s.knot_vecs[1] = new_kv.?;
            s.control_points.deinit(gpa);
            s.control_points = cp;
            s.n1 = n1;
        }

        pub fn elevateUdegree(s: *Self, gpa: Allocator) Error!void {
            try s.swapAxes(gpa);
            try s.elevateVdegree(gpa);
            try s.swapAxes(gpa);
        }

        /// u v 升到同一次数
        pub fn syncroUvDegrees(s: *Self, gpa: Allocator) Error!void {
            while (s.vdegree() < s.udegree()) try s.elevateVdegree(gpa);
            while (s.udegree() < s.vdegree()) try s.elevateUdegree(gpa);
        }

        /// u v 节点向量归一后补成一样
        pub fn syncroUvKnots(s: *Self, gpa: Allocator) Error!void {
            try s.knot_vecs[0].normalize();
            try s.knot_vecs[1].normalize();
            var i: usize = 0;
            var j: usize = 0;
            while (!base.near2(s.uknot(i), 1.0) or !base.near2(s.vknot(j), 1.0)) {
                if (s.uknot(i) - s.vknot(j) > base.tolerance) {
                    try s.addUknot(gpa, s.vknot(j));
                } else if (s.vknot(j) - s.uknot(i) > base.tolerance) {
                    try s.addVknot(gpa, s.uknot(i));
                }
                i += 1;
                j += 1;
            }
            while (s.knot_vecs[0].len() < s.knot_vecs[1].len()) try s.addUknot(gpa, 1.0);
            while (s.knot_vecs[1].len() < s.knot_vecs[0].len()) try s.addVknot(gpa, 1.0);
        }

        /// 在 u 处切开：自己留下前一半，返回后一半
        pub fn ucut(s: *Self, gpa: Allocator, at: f64) Error!Self {
            var u = at;
            const deg = s.udegree();
            const n1 = s.n1;
            const idx = s.knot_vecs[0].floor(u) orelse {
                var ku = try KnotVec.fromSlice(gpa, &.{ u, s.knot_vecs[0].first() });
                errdefer ku.deinit(gpa);
                var kv = try s.knot_vecs[1].clone(gpa);
                errdefer kv.deinit(gpa);
                var cp: std.ArrayList(P) = .empty;
                try cp.appendSlice(gpa, zeros(n1));
                const whole = s.*;
                s.* = initUnchecked(.{ ku, kv }, cp, n1);
                return whole;
            };
            var m: usize = 0;
            if (base.near(u, s.uknot(idx))) {
                u = s.uknot(idx);
                m = s.knot_vecs[0].multiplicity(idx);
            }
            while (m <= deg) : (m += 1) try s.addUknot(gpa, u);
            const k = s.knot_vecs[0].floor(u).?;
            var ku1 = try KnotVec.fromSlice(gpa, s.knot_vecs[0].items()[k - deg ..]);
            errdefer ku1.deinit(gpa);
            var kv1 = try s.knot_vecs[1].clone(gpa);
            errdefer kv1.deinit(gpa);
            var cp1: std.ArrayList(P) = .empty;
            try cp1.appendSlice(gpa, s.control_points.items[(k - deg) * n1 ..]);
            s.knot_vecs[0].knots.shrinkRetainingCapacity(k + 1);
            s.control_points.shrinkRetainingCapacity((k - deg) * n1);
            return initUnchecked(.{ ku1, kv1 }, cp1, n1);
        }

        /// 在 v 处切开：自己留下前一半，返回后一半
        pub fn vcut(s: *Self, gpa: Allocator, v: f64) Error!Self {
            try s.swapAxes(gpa);
            var res = try s.ucut(gpa, v);
            errdefer res.deinit(gpa);
            try s.swapAxes(gpa);
            try res.swapAxes(gpa);
            return res;
        }

        /// 从参数 p 到 q 的对角截线（参数域里的直线段在曲面上的像），精确表示成 B 样条，节点归一
        pub fn sectionalCurve(s: *const Self, gpa: Allocator, p: [2]f64, q: [2]f64) Error!Curve {
            var bs = try s.clone(gpa);
            defer bs.deinit(gpa);
            if (!base.near(p[0], bs.uknot(0))) {
                const tail = try bs.ucut(gpa, p[0]);
                bs.deinit(gpa);
                bs = tail;
            }
            if (!base.near(q[0], bs.knot_vecs[0].last())) {
                var tail = try bs.ucut(gpa, q[0]);
                tail.deinit(gpa);
            }
            if (!base.near(p[1], bs.vknot(0))) {
                const tail = try bs.vcut(gpa, p[1]);
                bs.deinit(gpa);
                bs = tail;
            }
            if (!base.near(q[1], bs.knot_vecs[1].last())) {
                var tail = try bs.vcut(gpa, q[1]);
                tail.deinit(gpa);
            }
            try bs.syncroUvDegrees(gpa);
            try bs.syncroUvKnots(gpa);
            const deg = bs.udegree();
            var comb: [2 * knot.max_degree + 2]f64 = undefined;
            var comb2: [2 * knot.max_degree + 2]f64 = undefined;
            binomials(deg, &comb);
            binomials(2 * deg, &comb2);
            const sm = try bs.knot_vecs[0].toSingleMulti(gpa);
            defer gpa.free(sm.knots);
            defer gpa.free(sm.mults);
            const ks = sm.knots;
            var result: ?Curve = null;
            errdefer if (result) |*r| r.deinit(gpa);
            for (1..ks.len) |pi| {
                var backup: ?Self = null;
                defer if (backup) |*b| b.deinit(gpa);
                if (pi + 1 != ks.len) {
                    backup = try bs.ucut(gpa, ks[pi]);
                    var t = try bs.vcut(gpa, ks[pi]);
                    t.deinit(gpa);
                }
                var kv = try KnotVec.bezier(gpa, deg * 2);
                errdefer kv.deinit(gpa);
                kv.translate(@as(f64, @floatFromInt(pi)) - 1);
                var cp: std.ArrayList(P) = .empty;
                errdefer cp.deinit(gpa);
                for (0..deg * 2 + 1) |kk| {
                    var sum = base.zero(P);
                    for (0..kk + 1) |i| if (i <= deg and kk - i <= deg) {
                        sum += mulS(bs.pt(i, kk - i), comb[i] * comb[kk - i] / comb2[kk]);
                    };
                    try cp.append(gpa, sum);
                }
                var seg = Curve.initUnchecked(kv, cp);
                if (result) |*r| {
                    defer seg.deinit(gpa);
                    const next = r.concat(gpa, &seg) catch |e| switch (e) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => unreachable,
                    };
                    r.deinit(gpa);
                    r.* = next;
                } else result = seg;
                if (backup) |*b| {
                    const next = try b.vcut(gpa, ks[pi]);
                    bs.deinit(gpa);
                    bs = next;
                }
            }
            try result.?.knotNormalize();
            return result.?;
        }

        fn binomials(n: usize, out: []f64) void {
            out[0] = 1;
            for (1..n + 1) |i| out[i] = out[i - 1] * @as(f64, @floatFromInt(n - i + 1)) / @as(f64, @floatFromInt(i));
        }

        pub fn knotNormalize(s: *Self) Error!void {
            try s.knot_vecs[0].normalize();
            try s.knot_vecs[1].normalize();
        }

        pub fn knotTranslate(s: *Self, x: f64, y: f64) void {
            s.knot_vecs[0].translate(x);
            s.knot_vecs[1].translate(y);
        }

        /// 从后往前反复删能删的节点（u 和 v）
        pub fn optimize(s: *Self, gpa: Allocator) Allocator.Error!void {
            outer: while (true) {
                const a = s.knot_vecs[0].len();
                for (1..a + 1) |i| {
                    if (s.removeUknot(gpa, a - i)) |_| continue :outer else |e| if (e == error.OutOfMemory) return error.OutOfMemory;
                }
                const b = s.knot_vecs[1].len();
                for (1..b + 1) |j| {
                    if (s.removeVknot(gpa, b - j)) |_| continue :outer else |e| if (e == error.OutOfMemory) return error.OutOfMemory;
                }
                break;
            }
        }

        /// 四条边界曲线（逆时针：u=起的列、v=止的行、u=止的列反向、v=起的行反向）
        pub fn splittedBoundary(s: *const Self, gpa: Allocator) Allocator.Error![4]Curve {
            var res: [4]Curve = undefined;
            var made: usize = 0;
            errdefer for (res[0..made]) |*c| c.deinit(gpa);
            res[0] = try s.rowCurve(gpa, 0);
            made += 1;
            res[1] = try s.columnCurve(gpa, s.n0() - 1);
            made += 1;
            res[2] = try s.rowCurve(gpa, s.n1 - 1);
            made += 1;
            res[3] = try s.columnCurve(gpa, 0);
            made += 1;
            res[2].invert();
            res[3].invert();
            return res;
        }

        /// 整条边界（四段拼成一条闭曲线）
        pub fn boundary(s: *const Self, gpa: Allocator) Error!Curve {
            const r0 = s.knot_vecs[0].rangeLength();
            const r1 = s.knot_vecs[1].rangeLength();
            var b = try s.splittedBoundary(gpa);
            defer for (&b) |*c| c.deinit(gpa);
            b[1].knotTranslate(r0);
            b[2].knotTranslate(r0 + r1);
            b[3].knotTranslate(r0 * 2 + r1);
            var res = try b[0].clone(gpa);
            errdefer res.deinit(gpa);
            for (b[1..]) |*c| {
                const next = res.concat(gpa, c) catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => unreachable,
                };
                res.deinit(gpa);
                res = next;
            }
            return res;
        }

        fn subNearAsSurface(s: *const Self, other: *const Self, tol: f64) bool {
            if (!s.knot_vecs[0].sameRange(&other.knot_vecs[0]) or !s.knot_vecs[1].sameRange(&other.knot_vecs[1])) return false;
            const d0 = @max(s.udegree(), other.udegree());
            const d1 = @max(s.vdegree(), other.vdegree());
            const ku = s.knot_vecs[0].items();
            const kv = s.knot_vecs[1].items();
            for (1..ku.len) |a| {
                const du = ku[a] - ku[a - 1];
                if (base.soSmall(du)) continue;
                for (0..d0) |b| {
                    const u = ku[a - 1] + du * @as(f64, @floatFromInt(b)) / @as(f64, @floatFromInt(d0));
                    for (1..kv.len) |c| {
                        const dv = kv[c] - kv[c - 1];
                        if (base.soSmall(dv)) continue;
                        for (0..d1) |d| {
                            const v = kv[c - 1] + dv * @as(f64, @floatFromInt(d)) / @as(f64, @floatFromInt(d1));
                            if (!base.nearTol(s.subs(u, v), other.subs(u, v), tol)) return false;
                        }
                    }
                }
            }
            return true;
        }

        pub fn nearAsSurface(s: *const Self, other: *const Self) bool {
            return s.subNearAsSurface(other, base.tolerance);
        }

        pub fn near2AsSurface(s: *const Self, other: *const Self) bool {
            return s.subNearAsSurface(other, base.tolerance2);
        }

        pub fn roughBoundingBox(s: *const Self) [2]P {
            var lo = s.control_points.items[0];
            var hi = lo;
            for (s.control_points.items[1..]) |p| {
                lo = @min(lo, p);
                hi = @max(hi, p);
            }
            return .{ lo, hi };
        }

        pub fn transformControlPoints(s: *Self, ctx: anytype) void {
            for (s.control_points.items) |*p| p.* = ctx.map(p.*);
        }

        // ─── 搜参数、细分 ───

        pub fn searchParameter(s: *const Self, point: P, hint: algo.Hint2, trials: usize) ?[2]f64 {
            return algo.searchParameter2(s, point, algo.hintParameter2(s, point, hint), trials);
        }

        pub fn searchNearestParameter(s: *const Self, point: P, hint: algo.Hint2, trials: usize) ?[2]f64 {
            return algo.searchNearestParameter2(s, point, algo.hintParameter2(s, point, hint), trials);
        }

        pub fn parameterDivision(s: *const Self, gpa: Allocator, r: [2][2]f64, tol: f64) Allocator.Error!algo.Division2 {
            return algo.parameterDivision2(gpa, s, r, tol);
        }

        /// 曲线是否整条落在曲面上（每个节点区间取 6 × 次数个点，逐点接力搜参数）。curve 是任何有 knot_vec / degree / subs 的曲线
        pub fn includes(s: *const Self, gpa: Allocator, curve: anytype) Allocator.Error!bool {
            const p0 = curve.subs(curve.knot_vec.first());
            var hint = algo.presearch2(s, p0, s.range(), algo.presearch_division);
            hint = algo.searchParameter2(s, p0, hint, include_curve_trials) orelse return false;
            const ku = &s.knot_vecs[0];
            const kv = &s.knot_vecs[1];
            const deg = curve.degree() * 6;
            const sm = try curve.knot_vec.toSingleMulti(gpa);
            defer gpa.free(sm.knots);
            defer gpa.free(sm.mults);
            const ks = sm.knots;
            for (1..ks.len) |i| for (1..deg + 1) |j| {
                const p = @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(deg));
                const t = ks[i - 1] * (1 - p) + ks[i] * p;
                const q = curve.subs(t);
                hint = algo.searchParameter2(s, q, hint, include_curve_trials) orelse return false;
                if (!base.near(s.subs(hint[0], hint[1]), q) or
                    hint[0] < ku.first() - base.tolerance or hint[0] - ku.first() > ku.rangeLength() + base.tolerance or
                    hint[1] < kv.first() - base.tolerance or hint[1] - kv.first() > kv.rangeLength() + base.tolerance) return false;
            };
            return true;
        }
    };
}

// ─── 测试 ───

const testing = std.testing;
const V2 = @Vector(2, f64);
const V3 = @Vector(3, f64);

fn sample(gpa: Allocator) !BSplineSurface(V2) {
    return BSplineSurface(V2).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ 0, 0 }, .{ 0.5, -1 }, .{ 1, 0 } },
        &.{ .{ 0, 1 }, .{ 0.5, 2 }, .{ 1, 1 } },
    });
}

fn sample3(gpa: Allocator) !BSplineSurface(V2) {
    return BSplineSurface(V2).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ 0, 0 }, .{ 0.5, -1 }, .{ 1, 0 } },
        &.{ .{ 0, 1 }, .{ 0.5, 2 }, .{ 1, 1 } },
        &.{ .{ 0, 2 }, .{ 0.5, -1 }, .{ 1, 2 } },
    });
}

test "B 样条曲面：次数、行列曲线、交换 u v" {
    const gpa = testing.allocator;
    var s = try BSplineSurface(V3).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ 0, 0, 0 }, .{ 1, 0, 1 }, .{ 2, 0, 2 } },
        &.{ .{ 0, 1, 0 }, .{ 1, 1, 1 }, .{ 2, 1, 2 } },
    });
    defer s.deinit(gpa);
    try testing.expectEqual(1, s.udegree());
    try testing.expectEqual(2, s.vdegree());
    var c = try s.columnCurve(gpa, 1);
    defer c.deinit(gpa);
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 1, 1, 1 }, c.knot_vec.items());
    try testing.expectEqualSlices(V3, &.{ .{ 0, 1, 0 }, .{ 1, 1, 1 }, .{ 2, 1, 2 } }, c.points());
    var r = try s.rowCurve(gpa, 1);
    defer r.deinit(gpa);
    try testing.expectEqualSlices(f64, &.{ 0, 0, 1, 1 }, r.knot_vec.items());
    try testing.expectEqualSlices(V3, &.{ .{ 1, 0, 1 }, .{ 1, 1, 1 } }, r.points());

    var a = try sample(gpa);
    defer a.deinit(gpa);
    try a.swapAxes(gpa);
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 1, 1, 1 }, a.knot_vecs[0].items());
    try testing.expectEqualSlices(V2, &.{ .{ 0, 0 }, .{ 0, 1 }, .{ 0.5, -1 }, .{ 0.5, 2 }, .{ 1, 0 }, .{ 1, 1 } }, a.control_points.items);
    try testing.expectEqual(2, a.n1);
}

test "B 样条曲面：偏导曲面（(v, 2v(1 - v)(2u - 1) + u)）" {
    const gpa = testing.allocator;
    var s = try sample(gpa);
    defer s.deinit(gpa);
    var du = try s.uderivation(gpa);
    defer du.deinit(gpa);
    var dv = try s.vderivation(gpa);
    defer dv.deinit(gpa);
    for (0..21) |i| for (0..21) |j| {
        const u = @as(f64, @floatFromInt(i)) / 20;
        const v = @as(f64, @floatFromInt(j)) / 20;
        try testing.expect(base.near2(s.subs(u, v), V2{ v, 2 * v * (1 - v) * (2 * u - 1) + u }));
        if (i > 0) try testing.expect(base.near2(du.subs(u, v), V2{ 0, 4 * v * (1 - v) + 1 }));
        try testing.expect(base.near2(dv.subs(u, v), V2{ 1, -2 * (2 * u - 1) * (2 * v - 1) }));
        try testing.expect(base.near2(s.vder(u, v), V2{ 1, -2 * (2 * u - 1) * (2 * v - 1) }));
        try testing.expect(base.near2(s.uvder(u, v), V2{ 0, -4 * (2 * v - 1) }));
    };
}

test "B 样条曲面：最小二乘逼近环面" {
    const gpa = testing.allocator;
    const tau = std.math.tau;
    const torus = struct {
        fn f(u: f64, v: f64) V3 {
            const r = 2 + @cos(tau * v);
            return .{ r * @cos(tau * u), r * @sin(tau * u), @sin(tau * v) };
        }
    }.f;
    var params: [21 * 21][2]f64 = undefined;
    var pts: [21 * 21]V3 = undefined;
    for (0..21) |i| for (0..21) |j| {
        const u = @as(f64, @floatFromInt(i)) / 20;
        const v = @as(f64, @floatFromInt(j)) / 20;
        params[i * 21 + j] = .{ u, v };
        pts[i * 21 + j] = torus(u, v);
    };
    var s = try BSplineSurface(V3).leastSquare(gpa, .{ try KnotVec.uniform(gpa, 3, 8), try KnotVec.uniform(gpa, 3, 8) }, .{ 3, 3 }, &params, &pts);
    defer s.deinit(gpa);
    for (0..11) |i| for (0..11) |j| {
        const u = @as(f64, @floatFromInt(i)) / 10;
        const v = @as(f64, @floatFromInt(j)) / 10;
        try testing.expect(@sqrt(base.dist2(s.subs(u, v), torus(u, v))) < 0.01);
    };
}

test "B 样条曲面：常曲面、插删节点形状不变" {
    const gpa = testing.allocator;
    var c = try BSplineSurface(V2).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{ &.{ .{ 1, 2 }, .{ 1, 2 }, .{ 1, 2 } }, &.{ .{ 1, 2 }, .{ 1, 2 }, .{ 1, 2 } } });
    defer c.deinit(gpa);
    try testing.expect(c.isConst());
    c.ptPtr(1, 2).* = .{ 2, 3 };
    try testing.expect(!c.isConst());

    var org = try sample(gpa);
    defer org.deinit(gpa);
    var s = try org.clone(gpa);
    defer s.deinit(gpa);
    for ([_]f64{ 0, 0.3, 0.5, 1 }) |x| try s.addUknot(gpa, x);
    try testing.expect(s.near2AsSurface(&org));
    try testing.expectEqual(org.knot_vecs[0].len() + 4, s.knot_vecs[0].len());
    var t = try org.clone(gpa);
    defer t.deinit(gpa);
    for ([_]f64{ 0, 0.3, 0.5, 1 }) |x| try t.addVknot(gpa, x);
    try testing.expect(t.near2AsSurface(&org));
    try testing.expectEqual(org.knot_vecs[1].len() + 4, t.knot_vecs[1].len());

    var o3 = try sample3(gpa);
    defer o3.deinit(gpa);
    var r = try o3.clone(gpa);
    defer r.deinit(gpa);
    try r.addUknot(gpa, 0.3);
    try r.addUknot(gpa, 0.5);
    try r.removeUknot(gpa, 3);
    try testing.expectError(error.CannotRemoveKnot, r.removeUknot(gpa, 2));
    try testing.expectEqual(o3.knot_vecs[0].len() + 1, r.knot_vecs[0].len());
    try testing.expect(r.near2AsSurface(&o3));
    var w = try o3.clone(gpa);
    defer w.deinit(gpa);
    try w.addVknot(gpa, 0.3);
    try w.addVknot(gpa, 0.5);
    try w.removeVknot(gpa, 3);
    try testing.expectError(error.CannotRemoveKnot, w.removeVknot(gpa, 2));
    try testing.expect(w.near2AsSurface(&o3));
    try w.removeVknot(gpa, 3);
    try testing.expectEqual(o3.knot_vecs[1].len(), w.knot_vecs[1].len());
}

test "B 样条曲面：升阶、同步次数和节点" {
    const gpa = testing.allocator;
    var o = try sample3(gpa);
    defer o.deinit(gpa);
    var a = try o.clone(gpa);
    defer a.deinit(gpa);
    try a.elevateVdegree(gpa);
    try testing.expectEqual(o.udegree(), a.udegree());
    try testing.expectEqual(o.vdegree() + 1, a.vdegree());
    try testing.expect(a.near2AsSurface(&o));
    var b = try o.clone(gpa);
    defer b.deinit(gpa);
    try b.elevateUdegree(gpa);
    try testing.expectEqual(o.udegree() + 1, b.udegree());
    try testing.expect(b.near2AsSurface(&o));

    var c = try BSplineSurface(V3).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ 0, 0, 0 }, .{ 1, 0, 1 }, .{ 2, 0, 2 } },
        &.{ .{ 0, 1, 0 }, .{ 1, 1, 1 }, .{ 2, 1, 2 } },
    });
    defer c.deinit(gpa);
    var c0 = try c.clone(gpa);
    defer c0.deinit(gpa);
    try c.syncroUvDegrees(gpa);
    try testing.expectEqual(c.udegree(), c.vdegree());
    try testing.expect(c.near2AsSurface(&c0));

    var d = try BSplineSurface(V3).fromSlices(gpa, &.{ 0, 0, 0.5, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ 0, 0, 0 }, .{ 1, 0, 1 }, .{ 2, 0, 2 } },
        &.{ .{ 0, 1, 0 }, .{ 1, 1, 1 }, .{ 2, 1, 2 } },
        &.{ .{ 0, 2, 0 }, .{ 1, 2, 1 }, .{ 2, 2, 2 } },
    });
    defer d.deinit(gpa);
    var d0 = try d.clone(gpa);
    defer d0.deinit(gpa);
    try testing.expect(!d.knot_vecs[0].eql(&d.knot_vecs[1]));
    try d.syncroUvKnots(gpa);
    try testing.expect(d.knot_vecs[0].eql(&d.knot_vecs[1]));
    try testing.expect(d.near2AsSurface(&d0));
}

test "B 样条曲面：按 u / v 切开" {
    const gpa = testing.allocator;
    const row = [_]f64{ 0, 1, 1.5, 2.5 };
    var rows: [4][4]V2 = undefined;
    for (&rows, row) |*r, y| r.* = .{ .{ 0, y }, .{ 0.5, y }, .{ 2, y }, .{ 2.5, y } };
    const k = [_]f64{ 0, 0, 0, 0.5, 1, 1, 1 };
    var s = try BSplineSurface(V2).fromSlices(gpa, &k, &k, &.{ &rows[0], &rows[1], &rows[2], &rows[3] });
    defer s.deinit(gpa);
    var p0 = try s.clone(gpa);
    defer p0.deinit(gpa);
    var p1 = try p0.ucut(gpa, 0.68);
    defer p1.deinit(gpa);
    var q0 = try s.clone(gpa);
    defer q0.deinit(gpa);
    var q1 = try q0.vcut(gpa, 0.68);
    defer q1.deinit(gpa);
    for (0..21) |i| for (0..21) |j| {
        const a = @as(f64, @floatFromInt(i)) / 20;
        const b = @as(f64, @floatFromInt(j)) / 20;
        try testing.expect(base.near2(s.subs(0.68 * a, b), p0.subs(0.68 * a, b)));
        try testing.expect(base.near2(s.subs(0.68 + 0.32 * a, b), p1.subs(0.68 + 0.32 * a, b)));
        try testing.expect(base.near2(s.subs(b, 0.68 * a), q0.subs(b, 0.68 * a)));
        try testing.expect(base.near2(s.subs(b, 0.68 + 0.32 * a), q1.subs(b, 0.68 + 0.32 * a)));
    };
}

test "B 样条曲面：对角截线（抛物面上的直线段）" {
    const gpa = testing.allocator;
    var s = try BSplineSurface(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ -1, -1, 2 }, .{ -1, 0, 0 }, .{ -1, 1, 2 } },
        &.{ .{ 0, -1, 0 }, .{ 0, 0, -2 }, .{ 0, 1, 0 } },
        &.{ .{ 1, -1, 2 }, .{ 1, 0, 0 }, .{ 1, 1, 2 } },
    });
    defer s.deinit(gpa);
    for ([_]f64{ 0.26, 0.64 }) |x| try s.addUknot(gpa, x);
    for ([_]f64{ 0.23, 0.82 }) |x| try s.addVknot(gpa, x);
    var c = try s.sectionalCurve(gpa, .{ 0.2, 0.3 }, .{ 0.8, 0.6 });
    defer c.deinit(gpa);
    try testing.expect(base.near2(c.subs(0), s.subs(0.2, 0.3)));
    try testing.expect(base.near2(c.subs(1), s.subs(0.8, 0.6)));
    for (0..101) |i| {
        const q = c.subs(@as(f64, @floatFromInt(i)) / 100);
        try testing.expect(base.near2(q[1], q[0] * 0.5 - 0.1));
        try testing.expect(base.near2(q[2], q[0] * q[0] + q[1] * q[1]));
    }
}

test "B 样条曲面：直纹面、四边围成的曲面、边界" {
    const gpa = testing.allocator;
    const C = BSplineSurface(V2).Curve;
    var c0 = try C.fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, 0 }, .{ 0.5, -1 }, .{ 1, 0 } });
    defer c0.deinit(gpa);
    var c1 = try C.fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, 2 }, .{ 0.5, 1 }, .{ 1, 2 } });
    defer c1.deinit(gpa);
    var h = try BSplineSurface(V2).homotopy(gpa, &c0, &c1);
    defer h.deinit(gpa);
    try testing.expectEqualSlices(V2, &.{ .{ 0, 0 }, .{ 0, 2 }, .{ 0.5, -1 }, .{ 0.5, 1 }, .{ 1, 0 }, .{ 1, 2 } }, h.control_points.items);

    var b0 = try C.fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ .{ 0, 0 }, .{ 1, 0 } });
    defer b0.deinit(gpa);
    var b1 = try C.fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 1, 0 }, .{ 2, 0.5 }, .{ 1, 1 } });
    defer b1.deinit(gpa);
    var b2 = try C.fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ .{ 1, 1 }, .{ 0, 1 } });
    defer b2.deinit(gpa);
    var b3 = try C.fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, 1 }, .{ -1, 0.5 }, .{ 0, 0 } });
    defer b3.deinit(gpa);
    var bb = try BSplineSurface(V2).byBoundary(gpa, .{ &b0, &b1, &b2, &b3 });
    defer bb.deinit(gpa);
    try testing.expectEqualSlices(V2, &.{ .{ 0, 0 }, .{ -1, 0.5 }, .{ 0, 1 }, .{ 1, 0 }, .{ 2, 0.5 }, .{ 1, 1 } }, bb.control_points.items);

    var s = try BSplineSurface(V2).fromSlices(gpa, &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ 0, 0 }, .{ 0.5, -1 }, .{ 1, 0 } },
        &.{ .{ 0, 1 }, .{ 0.5, 1 }, .{ 1, 1 } },
        &.{ .{ 0, 2 }, .{ 0.5, 2 }, .{ 1, 2 } },
        &.{ .{ 0, 3 }, .{ 0.5, 3.5 }, .{ 1, 3 } },
    });
    defer s.deinit(gpa);
    var sb = try s.splittedBoundary(gpa);
    defer for (&sb) |*x| x.deinit(gpa);
    try testing.expectEqualSlices(V2, &.{ .{ 0, 0 }, .{ 0, 1 }, .{ 0, 2 }, .{ 0, 3 } }, sb[0].points());
    try testing.expectEqualSlices(V2, &.{ .{ 0, 3 }, .{ 0.5, 3.5 }, .{ 1, 3 } }, sb[1].points());
    try testing.expectEqualSlices(V2, &.{ .{ 1, 3 }, .{ 1, 2 }, .{ 1, 1 }, .{ 1, 0 } }, sb[2].points());
    try testing.expectEqualSlices(V2, &.{ .{ 1, 0 }, .{ 0.5, -1 }, .{ 0, 0 } }, sb[3].points());
    var bd = try s.boundary(gpa);
    defer bd.deinit(gpa);
    try testing.expect(base.near(bd.front(), bd.back()));
    try testing.expect(base.near(bd.subs(1), V2{ 0, 3 }));

    var n0 = try s.clone(gpa);
    defer n0.deinit(gpa);
    try testing.expect(s.nearAsSurface(&n0));
    n0.ptPtr(1, 1).* += V2{ base.tolerance, base.tolerance / 2.0 };
    try testing.expect(s.nearAsSurface(&n0));
    try testing.expect(!s.near2AsSurface(&n0));
    n0.ptPtr(1, 1).* = .{ 0.4, 1 };
    try testing.expect(!s.nearAsSurface(&n0));
}

test "B 样条曲面：搜参数、最近点、曲线在曲面上、参数域细分" {
    const gpa = testing.allocator;
    var s = try BSplineSurface(V3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ 0, 0, 0, 1, 1, 1 }, &.{
        &.{ .{ -1, -1, 2 }, .{ -1, 0, 0 }, .{ -1, 1, 2 } },
        &.{ .{ 0, -1, 0 }, .{ 0, 0, -2 }, .{ 0, 1, 0 } },
        &.{ .{ 1, -1, 2 }, .{ 1, 0, 0 }, .{ 1, 1, 2 } },
    });
    defer s.deinit(gpa);
    const p = s.subs(0.3, 0.7);
    const uv = s.searchParameter(p, .none, 100).?;
    try testing.expect(base.near(uv[0], 0.3) and base.near(uv[1], 0.7));
    // 沿法线抬高的点，最近点还是原参数
    const q = p + mulS(base.normal(&s, 0.3, 0.7), 0.1);
    const nr = s.searchNearestParameter(q, .{ .parameter = .{ 0.35, 0.65 } }, 100).?;
    try testing.expect(base.near(nr[0], 0.3) and base.near(nr[1], 0.7));
    try testing.expectEqual(null, s.searchParameter(q, .none, 100));

    var c = try s.sectionalCurve(gpa, .{ 0.1, 0.2 }, .{ 0.9, 0.7 });
    defer c.deinit(gpa);
    try testing.expect(try s.includes(gpa, &c));
    c.points()[1] += V3{ 0, 0, 0.1 };
    try testing.expect(!try s.includes(gpa, &c));

    var d = try s.parameterDivision(gpa, s.range(), 0.01);
    defer d.deinit(gpa);
    try testing.expect(d.u.items.len > 3 and d.v.items.len > 3);
}
