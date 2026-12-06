//! 草图：参数表（点的坐标、圆的半径）+ 实体 + 约束；求解、诊断（自由度、每个点能不能动、冗余 / 矛盾的约束）、拖动。
//! 用 core.math.solve：残差和雅可比由约束按对偶数算出（constraint.zig），求解默认 DogLeg（最小范数步，欠约束时只动必须动的）。
//!
//!   var s = Sketch.init(gpa);
//!   const a = try s.addPoint(0, 0);  const b = try s.addPoint(38, 2);
//!   const l = try s.addLine(a, b);
//!   _ = try s.add(.{ .horizontal = l });  _ = try s.add(.{ .length = .{ .l = l, .value = 40 } });
//!   _ = try s.solve(.{});
//!   var d = try s.diagnose();  // d.dof、d.points[i]（欠约束 / 全约束 / 矛盾）、d.conflicting
//!   try s.drag(b, .{ 10, 30 });  // 拖动：被约束挡住的方向不动，其余跟着指针
const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core");
const nl = core.math.solve;

const con = @import("constraint.zig");
pub const Constraint = con.Constraint;
pub const PointId = con.PointId;
pub const LineId = con.LineId;
pub const CircleId = con.CircleId;
pub const ArcId = con.ArcId;
pub const SplineId = con.SplineId;
pub const Round = con.Round;

/// 实体的约束状态（编辑器着色：欠约束蓝、全约束黑、矛盾红）
pub const Status = enum { under, full, conflict };

pub const Diagnosis = struct {
    dof: usize,
    /// 和别的约束重复的（约束下标）
    redundant: []usize,
    /// 和别的约束矛盾的（约束下标）
    conflicting: []usize,
    /// 每个点、线、圆、圆弧的状态
    points: []Status,
    lines: []Status,
    circles: []Status,
    arcs: []Status,
    splines: []Status,

    pub fn deinit(d: *Diagnosis, gpa: Allocator) void {
        gpa.free(d.redundant);
        gpa.free(d.conflicting);
        gpa.free(d.points);
        gpa.free(d.lines);
        gpa.free(d.circles);
        gpa.free(d.arcs);
        gpa.free(d.splines);
    }
};

pub const Sketch = struct {
    gpa: Allocator,
    params: std.ArrayList(f64) = .empty,
    points: std.ArrayList(con.Point) = .empty,
    lines: std.ArrayList(con.Line) = .empty,
    circles: std.ArrayList(con.Circle) = .empty,
    arcs: std.ArrayList(con.Arc) = .empty,
    splines: std.ArrayList(con.Spline) = .empty,
    /// 各样条的控制点（接在一起，样条按 first / count 引用）
    spline_points: std.ArrayList(PointId) = .empty,
    constraints: std.ArrayList(Constraint) = .empty,

    pub fn init(gpa: Allocator) Sketch {
        return .{ .gpa = gpa };
    }

    pub fn deinit(s: *Sketch) void {
        s.params.deinit(s.gpa);
        s.points.deinit(s.gpa);
        s.lines.deinit(s.gpa);
        s.circles.deinit(s.gpa);
        s.arcs.deinit(s.gpa);
        s.splines.deinit(s.gpa);
        s.spline_points.deinit(s.gpa);
        s.constraints.deinit(s.gpa);
    }

    // ─── 实体 ───

    pub fn addPoint(s: *Sketch, x: f64, y: f64) Allocator.Error!PointId {
        const k: u32 = @intCast(s.params.items.len);
        try s.params.appendSlice(s.gpa, &.{ x, y });
        try s.points.append(s.gpa, .{ .param = k });
        return @enumFromInt(s.points.items.len - 1);
    }
    pub fn addLine(s: *Sketch, a: PointId, b: PointId) Allocator.Error!LineId {
        try s.lines.append(s.gpa, .{ .a = a, .b = b });
        return @enumFromInt(s.lines.items.len - 1);
    }
    pub fn addCircle(s: *Sketch, center: PointId, r: f64) Allocator.Error!CircleId {
        const k: u32 = @intCast(s.params.items.len);
        try s.params.append(s.gpa, r);
        try s.circles.append(s.gpa, .{ .center = center, .radius = k });
        return @enumFromInt(s.circles.items.len - 1);
    }
    /// 圆弧（逆时针从 start 到 end）；自动加「终点在圆上」的内部约束
    pub fn addArc(s: *Sketch, center: PointId, start: PointId, end: PointId) Allocator.Error!ArcId {
        try s.arcs.append(s.gpa, .{ .center = center, .start = start, .end = end });
        const id: ArcId = @enumFromInt(s.arcs.items.len - 1);
        _ = try s.add(.{ .arc_end = id });
        return id;
    }

    /// 样条（至少两个控制点）
    pub fn addSpline(s: *Sketch, control: []const PointId) Allocator.Error!SplineId {
        std.debug.assert(control.len >= 2);
        const first: u32 = @intCast(s.spline_points.items.len);
        try s.spline_points.appendSlice(s.gpa, control);
        try s.splines.append(s.gpa, .{ .first = first, .count = @intCast(control.len) });
        return @enumFromInt(s.splines.items.len - 1);
    }

    /// 样条的控制点
    pub fn splineControl(s: *const Sketch, id: SplineId) []const PointId {
        const sp = s.splines.items[@intFromEnum(id)];
        return s.spline_points.items[sp.first..][0..sp.count];
    }

    /// 样条的次数（控制点少于 4 个时降次）
    pub fn splineDegree(count: usize) usize {
        return @min(3, count - 1);
    }

    /// 两端夹紧的均匀节点向量（count + degree + 1 个，在 [0, 1]），写进 out
    pub fn splineKnots(count: usize, out: []f64) void {
        const d = splineDegree(count);
        const spans = count - d;
        for (out, 0..) |*k, i| k.* = if (i <= d) 0 else if (i >= count) 1 else @as(f64, @floatFromInt(i - d)) / @as(f64, @floatFromInt(spans));
    }

    /// 样条在参数 t（[0, 1]）处的点
    pub fn splinePoint(s: *const Sketch, id: SplineId, t: f64) [2]f64 {
        const ctrl = s.splineControl(id);
        var buf: [60][2]f64 = undefined;
        if (ctrl.len > buf.len) return s.point(ctrl[0]);
        for (buf[0..ctrl.len], ctrl) |*b, c| b.* = s.point(c);
        return evalSpline(buf[0..ctrl.len], t);
    }

    /// 控制点是 ctrl 的样条（同上：三次、两端夹紧的均匀 B 样条）在 t 处的点（de Boor）。编辑器画预览也用
    pub fn evalSpline(ctrl: []const [2]f64, t: f64) [2]f64 {
        const n = ctrl.len;
        const d = splineDegree(n);
        var knots: [64]f64 = undefined;
        var pts: [4][2]f64 = undefined;
        if (n + d + 1 > knots.len) return ctrl[0];
        splineKnots(n, knots[0 .. n + d + 1]);
        // 所在的节点区间 [knots[k], knots[k + 1])
        var k = d;
        while (k + 1 < n and t >= knots[k + 1]) k += 1;
        for (0..d + 1) |j| pts[j] = ctrl[k - d + j];
        for (1..d + 1) |r| {
            var j = d;
            while (j >= r) : (j -= 1) {
                const i = k - d + j;
                const den = knots[i + d - r + 1] - knots[i];
                const a = if (den > 0) (t - knots[i]) / den else 0;
                pts[j] = .{ (1 - a) * pts[j - 1][0] + a * pts[j][0], (1 - a) * pts[j - 1][1] + a * pts[j][1] };
            }
        }
        return pts[d];
    }

    pub fn add(s: *Sketch, c: Constraint) Allocator.Error!usize {
        try s.constraints.append(s.gpa, c);
        return s.constraints.items.len - 1;
    }

    pub fn point(s: *const Sketch, p: PointId) [2]f64 {
        const k = s.points.items[@intFromEnum(p)].param;
        return .{ s.params.items[k], s.params.items[k + 1] };
    }
    pub fn radius(s: *const Sketch, c: CircleId) f64 {
        return s.params.items[s.circles.items[@intFromEnum(c)].radius];
    }

    /// 相切约束：按当前位置定圆心在线的哪一侧
    pub fn tangentLine(s: *const Sketch, l: LineId, r: Round) Constraint {
        const line = s.lines.items[@intFromEnum(l)];
        const a = s.point(line.a);
        const b = s.point(line.b);
        const c = s.point(switch (r) {
            .circle => |id| s.circles.items[@intFromEnum(id)].center,
            .arc => |id| s.arcs.items[@intFromEnum(id)].center,
        });
        const side = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
        return .{ .tangent_line = .{ .l = l, .r = r, .side = if (side >= 0) 1 else -1 } };
    }

    fn rowCount(s: *const Sketch) usize {
        var n: usize = 0;
        for (s.constraints.items) |c| n += c.rows();
        return n;
    }

    // ─── 求解 ───

    /// 给 core.math.solve 的问题：约束（乘 weight）+ 可选的拖动（点贴向目标）
    const Problem = struct {
        s: *const Sketch,
        weight: f64 = 1,

        pub fn eval(pb: Problem, x: []const f64, f: []f64, jac: ?*nl.Matrix) void {
            const s = pb.s;
            var e: con.Eval = .{ .points = s.points.items, .lines = s.lines.items, .circles = s.circles.items, .arcs = s.arcs.items, .x = x };
            if (jac) |j| j.fill(0);
            var row: usize = 0;
            for (s.constraints.items) |c| {
                var out: [2]con.D = undefined;
                e.residuals(c, &out);
                for (out[0..c.rows()]) |r| {
                    f[row] = r.v * pb.weight;
                    if (jac) |j| for (e.vars[0..e.n], r.g[0..e.n]) |g, d| {
                        j.ptr(row, g).* = d * pb.weight;
                    };
                    row += 1;
                }
            }
        }

        /// 稀疏的雅可比（大草图用，见 sparse_params）
        pub fn evalSparse(pb: Problem, x: []const f64, f: []f64, jac: ?*nl.sparse.Sparse) Allocator.Error!void {
            const s = pb.s;
            var e: con.Eval = .{ .points = s.points.items, .lines = s.lines.items, .circles = s.circles.items, .arcs = s.arcs.items, .x = x };
            if (jac) |j| j.clear();
            var row: usize = 0;
            for (s.constraints.items) |c| {
                var out: [2]con.D = undefined;
                e.residuals(c, &out);
                for (out[0..c.rows()]) |r| {
                    f[row] = r.v * pb.weight;
                    if (jac) |j| {
                        try j.beginRow(s.gpa);
                        for (e.vars[0..e.n], r.g[0..e.n]) |g, d| if (d != 0) try j.put(s.gpa, g, d * pb.weight);
                    }
                    row += 1;
                }
            }
            if (jac) |j| try j.finish(s.gpa);
        }
    };

    /// 参数多于这么多时求解和拖动用稀疏雅可比 + LSQR（自己定的：小草图稠密的 DogLeg 更稳、也够快，
    /// 几百个参数以上稠密 QR 的 O(m n²) 拖不动）
    pub const sparse_params = 200;

    fn large(s: *const Sketch) bool {
        return s.params.items.len > sparse_params;
    }

    /// 解约束（参数原地更新）
    pub fn solve(s: *Sketch, opts: nl.Options) Allocator.Error!nl.Result {
        if (s.constraints.items.len == 0) return .{ .status = .converged, .iterations = 0, .residual = 0 };
        if (s.large()) return nl.sparse.solve(s.gpa, Problem{ .s = s }, s.rowCount(), s.params.items, opts);
        return nl.solve(s.gpa, Problem{ .s = s }, s.rowCount(), s.params.items, opts);
    }

    /// 把点 p 拖向 target：反复把「点到目标的位移」投到约束的零空间（只走约束允许的方向，牵连的实体一起动），
    /// 走一步再用牛顿按约束拉回来，直到走不动。被约束挡住的方向不动（点在圆上就沿圆滑到离目标最近处）
    pub fn drag(s: *Sketch, p: PointId, target: [2]f64) Allocator.Error!void {
        const gpa = s.gpa;
        const k = s.points.items[@intFromEnum(p)].param;
        const rows = s.rowCount();
        const x = s.params.items;
        if (rows == 0) {
            x[k], x[k + 1] = target;
            return;
        }
        const n = x.len;
        if (s.large()) return s.dragSparse(p, target);
        var jac = try nl.Matrix.init(gpa, rows, n);
        defer jac.deinit(gpa);
        const buf = try gpa.alloc(f64, rows * 2 + n * 3);
        defer gpa.free(buf);
        const f = buf[0..rows];
        const jd = buf[rows .. 2 * rows];
        const d = buf[2 * rows ..][0..n];
        const along = buf[2 * rows + n ..][0..n];
        const saved = buf[2 * rows + 2 * n ..][0..n];
        const dist = struct {
            fn of(xs: []const f64, kk: u32, t: [2]f64) f64 {
                return std.math.hypot(xs[kk] - t[0], xs[kk + 1] - t[1]);
            }
        }.of;
        // 步长：走完拉回后离目标没有更近就退回、步长减半（大步沿切线走会绕过头）
        var step: f64 = 1;
        var prev: [2]f64 = .{ 0, 0 };
        for (0..100) |_| {
            const before = dist(x, k, target);
            @memcpy(saved, x);
            (Problem{ .s = s }).eval(x, f, &jac);
            var mn = try nl.MinNorm.init(gpa, jac, 1e-10);
            defer mn.deinit(gpa);
            @memset(d, 0);
            d[k] = target[0] - x[k];
            d[k + 1] = target[1] - x[k + 1];
            // d 在行空间里的分量：满足 J y = J d 的最小范数 y；零空间里的是 d - y
            jac.mulVec(d, jd);
            mn.solve(jd, along);
            // 方向和上一步相反（越过了最近点、在两边来回摆）：步长减半
            const m: [2]f64 = .{ d[k] - along[k], d[k + 1] - along[k + 1] };
            if (m[0] * prev[0] + m[1] * prev[1] < 0) step /= 2;
            prev = .{ m[0] * step, m[1] * step };
            var moved: f64 = 0;
            for (x, d, along) |*xi, di, yi| {
                xi.* += (di - yi) * step;
                moved = @max(moved, @abs(di - yi) * step);
            }
            if (moved < 1e-10) break;
            _ = try nl.solve(gpa, Problem{ .s = s }, rows, x, .{ .method = .newton, .max_iterations = 20 });
            if (dist(x, k, target) >= before) {
                @memcpy(x, saved);
                step /= 2;
                if (step < 1e-6) break;
            }
        }
    }

    /// 同 drag，大草图用（自己定的，同 SolveSpace 的做法）：先把点放到目标，再按加权的最小范数步解约束——
    /// 被拖的两个坐标权重很小（挨动贵），约束满足得了就停在目标上，满足不了点退到最近能到的地方，其余参数只动必须动的。
    /// 一次求解（几步高斯–牛顿）就到位；稠密的 drag 是反复投影、拉回，大草图上尾巴很长（千个约束拖一次 3 秒：实际量到）
    fn dragSparse(s: *Sketch, p: PointId, target: [2]f64) Allocator.Error!void {
        const gpa = s.gpa;
        const k = s.points.items[@intFromEnum(p)].param;
        const x = s.params.items;
        const weights = try gpa.alloc(f64, x.len);
        defer gpa.free(weights);
        @memset(weights, 1);
        weights[k] = 1e-3;
        weights[k + 1] = 1e-3;
        x[k], x[k + 1] = target;
        _ = try nl.sparse.solveWeighted(gpa, Problem{ .s = s }, s.rowCount(), x, .{ .max_iterations = 30 }, weights);
    }

    // ─── 诊断 ───

    /// 自由度、每个实体的状态、冗余和矛盾的约束（在当前参数处线性化）
    pub fn diagnose(s: *Sketch) Allocator.Error!Diagnosis {
        const gpa = s.gpa;
        const n = s.params.items.len;
        const rows = s.rowCount();
        // 行 → 约束
        const owner = try gpa.alloc(usize, rows);
        defer gpa.free(owner);
        {
            var r: usize = 0;
            for (s.constraints.items, 0..) |c, i| for (0..c.rows()) |_| {
                owner[r] = i;
                r += 1;
            };
        }
        var redundant: std.ArrayList(usize) = .empty;
        errdefer redundant.deinit(gpa);
        var conflicting: std.ArrayList(usize) = .empty;
        errdefer conflicting.deinit(gpa);
        const free = try gpa.alloc(f64, n);
        defer gpa.free(free);
        var dof: usize = n;
        if (rows == 0) {
            @memset(free, 1);
        } else {
            var a = try nl.analyze(gpa, Problem{ .s = s }, rows, s.params.items, .{});
            defer a.deinit(gpa);
            dof = a.dof;
            for (a.redundant) |r| try appendUnique(gpa, &redundant, owner[r]);
            for (a.conflicting) |r| try appendUnique(gpa, &conflicting, owner[r]);
            // 每个参数在零空间里的分量
            var jac = try nl.Matrix.init(gpa, rows, n);
            defer jac.deinit(gpa);
            const f = try gpa.alloc(f64, rows);
            defer gpa.free(f);
            (Problem{ .s = s }).eval(s.params.items, f, &jac);
            var mn = try nl.MinNorm.init(gpa, jac, 1e-10);
            defer mn.deinit(gpa);
            try mn.freedom(gpa, free);
        }
        // 矛盾约束牵涉的参数
        const bad = try gpa.alloc(bool, n);
        defer gpa.free(bad);
        @memset(bad, false);
        for (conflicting.items) |ci| {
            var e: con.Eval = .{ .points = s.points.items, .lines = s.lines.items, .circles = s.circles.items, .arcs = s.arcs.items, .x = s.params.items };
            var out: [2]con.D = undefined;
            e.residuals(s.constraints.items[ci], &out);
            for (e.vars[0..e.n]) |g| bad[g] = true;
        }
        const st = struct {
            fn of(fr: []const f64, b: []const bool, ks: []const u32) Status {
                var r: Status = .full;
                for (ks) |k| {
                    if (b[k]) return .conflict;
                    if (fr[k] > 1e-7) r = .under;
                }
                return r;
            }
        };
        const points = try gpa.alloc(Status, s.points.items.len);
        errdefer gpa.free(points);
        for (s.points.items, points) |pt, *o| o.* = st.of(free, bad, &.{ pt.param, pt.param + 1 });
        const lines = try gpa.alloc(Status, s.lines.items.len);
        errdefer gpa.free(lines);
        for (s.lines.items, lines) |l, *o| o.* = worst(points[@intFromEnum(l.a)], points[@intFromEnum(l.b)]);
        const circles = try gpa.alloc(Status, s.circles.items.len);
        errdefer gpa.free(circles);
        for (s.circles.items, circles) |c, *o| o.* = worst(points[@intFromEnum(c.center)], st.of(free, bad, &.{c.radius}));
        const arcs = try gpa.alloc(Status, s.arcs.items.len);
        errdefer gpa.free(arcs);
        for (s.arcs.items, arcs) |a, *o| o.* = worst(points[@intFromEnum(a.center)], worst(points[@intFromEnum(a.start)], points[@intFromEnum(a.end)]));
        const splines = try gpa.alloc(Status, s.splines.items.len);
        errdefer gpa.free(splines);
        for (splines, 0..) |*o, i| {
            o.* = .full;
            for (s.splineControl(@enumFromInt(i))) |p| o.* = worst(o.*, points[@intFromEnum(p)]);
        }
        return .{
            .dof = dof,
            .redundant = try redundant.toOwnedSlice(gpa),
            .conflicting = try conflicting.toOwnedSlice(gpa),
            .points = points,
            .lines = lines,
            .circles = circles,
            .arcs = arcs,
            .splines = splines,
        };
    }
};

fn worst(a: Status, b: Status) Status {
    if (a == .conflict or b == .conflict) return .conflict;
    if (a == .under or b == .under) return .under;
    return .full;
}

fn appendUnique(gpa: Allocator, list: *std.ArrayList(usize), v: usize) Allocator.Error!void {
    if (std.mem.findScalar(usize, list.items, v) == null) try list.append(gpa, v);
}

// ─── 测试 ───

const testing = std.testing;

/// 歪歪扭扭的四边形，按顺序 p0..p3、l0..l3（l_i 从 p_i 到 p_{i+1}）
fn quad(s: *Sketch) !struct { [4]PointId, [4]LineId } {
    const p = [4]PointId{ try s.addPoint(1, -2), try s.addPoint(37, 3), try s.addPoint(44, 26), try s.addPoint(-3, 33) };
    var l: [4]LineId = undefined;
    for (0..4) |i| l[i] = try s.addLine(p[i], p[(i + 1) % 4]);
    return .{ p, l };
}

fn rectangleConstraints(s: *Sketch, p: [4]PointId, l: [4]LineId) !void {
    _ = try s.add(.{ .horizontal = l[0] });
    _ = try s.add(.{ .vertical = l[1] });
    _ = try s.add(.{ .horizontal = l[2] });
    _ = try s.add(.{ .vertical = l[3] });
    _ = try s.add(.{ .fixed = .{ .p = p[0], .at = .{ 0, 0 } } });
    _ = try s.add(.{ .length = .{ .l = l[0], .value = 40 } });
}

test "草图：矩形全约束（自由度 0、都是全约束、角点到位），少一个尺寸就有 1 个自由度、右边两个点能动" {
    var s = Sketch.init(testing.allocator);
    defer s.deinit();
    const p, const l = try quad(&s);
    try rectangleConstraints(&s, p, l);
    _ = try s.add(.{ .length = .{ .l = l[1], .value = 30 } });
    const r = try s.solve(.{});
    try testing.expectEqual(core.math.solve.Status.converged, r.status);
    const c = s.point(p[2]);
    try testing.expectApproxEqAbs(@as(f64, 40), c[0], 1e-8);
    try testing.expectApproxEqAbs(@as(f64, 30), c[1], 1e-8);
    var d = try s.diagnose();
    defer d.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), d.dof);
    for (d.points) |st| try testing.expectEqual(Status.full, st);

    var s2 = Sketch.init(testing.allocator);
    defer s2.deinit();
    const p2, const l2 = try quad(&s2);
    try rectangleConstraints(&s2, p2, l2);
    _ = try s2.solve(.{});
    var d2 = try s2.diagnose();
    defer d2.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), d2.dof);
    try testing.expectEqual(Status.full, d2.points[0]);
    try testing.expectEqual(Status.full, d2.points[1]);
    try testing.expectEqual(Status.under, d2.points[2]);
    try testing.expectEqual(Status.under, d2.lines[1]);
}

test "草图：重复的尺寸算冗余，对不上的算矛盾、牵涉的实体标红" {
    var s = Sketch.init(testing.allocator);
    defer s.deinit();
    const p, const l = try quad(&s);
    try rectangleConstraints(&s, p, l);
    _ = try s.add(.{ .length = .{ .l = l[1], .value = 30 } });
    const same = try s.add(.{ .length = .{ .l = l[2], .value = 40 } });
    _ = try s.solve(.{});
    var d = try s.diagnose();
    defer d.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), d.conflicting.len);
    try testing.expectEqual(@as(usize, 1), d.redundant.len);
    s.constraints.items[same] = .{ .length = .{ .l = l[2], .value = 50 } };
    _ = try s.solve(.{});
    var d2 = try s.diagnose();
    defer d2.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), d2.conflicting.len);
    try testing.expect(std.mem.findScalar(Status, d2.lines, .conflict) != null);
}

test "草图：圆和两条坐标轴相切、半径 10 → 圆心 (10, 10)；夹角 60°；拖动受约束的点只沿圆走" {
    var s = Sketch.init(testing.allocator);
    defer s.deinit();
    const o = try s.addPoint(0, 0);
    const ex = try s.addPoint(50, 0);
    const ey = try s.addPoint(0, 50);
    const lx = try s.addLine(o, ex);
    const ly = try s.addLine(ey, o);
    for ([_]PointId{ o, ex, ey }) |q| _ = try s.add(.{ .fixed = .{ .p = q, .at = s.point(q) } });
    const ctr = try s.addPoint(14, 8);
    const c = try s.addCircle(ctr, 7);
    _ = try s.add(.{ .radius = .{ .r = .{ .circle = c }, .value = 10 } });
    _ = try s.add(s.tangentLine(lx, .{ .circle = c }));
    _ = try s.add(s.tangentLine(ly, .{ .circle = c }));
    // 一条从原点出发的线，和 x 轴成 60°、长 20
    const tip = try s.addPoint(9, 15);
    const lt = try s.addLine(o, tip);
    _ = try s.add(.{ .angle = .{ .a = lx, .b = lt, .value = std.math.pi / 3.0 } });
    const r = try s.solve(.{});
    try testing.expectEqual(core.math.solve.Status.converged, r.status);
    try testing.expectApproxEqAbs(@as(f64, 10), s.point(ctr)[0], 1e-8);
    try testing.expectApproxEqAbs(@as(f64, 10), s.point(ctr)[1], 1e-8);
    const t = s.point(tip);
    try testing.expectApproxEqAbs(std.math.pi / 3.0, std.math.atan2(t[1], t[0]), 1e-8);
    // 拖动：tip 只剩沿 60° 线的自由度（长度没定），拖向 (0, 40) → 投影到线上
    _ = try s.add(.{ .length = .{ .l = lt, .value = 20 } });
    _ = try s.solve(.{});
    // 现在 tip 全约束：拖不动
    try s.drag(tip, .{ 0, 40 });
    const t2 = s.point(tip);
    try testing.expectApproxEqAbs(@as(f64, 10), t2[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 20 * @sin(std.math.pi / 3.0)), t2[1], 1e-6);
}

test "草图：上千个约束（143 个正方形一串，走稀疏 + LSQR）——乱放的初值解成正方形，拖最后一个只有它跟着动" {
    const gpa = testing.allocator;
    var s = Sketch.init(gpa);
    defer s.deinit();
    const n = 143;
    var rng: std.Random.DefaultPrng = .init(7);
    const r = rng.random();
    var corners: [n][4]PointId = undefined;
    var sides: [n][4]LineId = undefined;
    for (0..n) |i| {
        const x0: f64 = @floatFromInt(i * 14);
        const base = [4][2]f64{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
        for (&corners[i], base) |*p, b| p.* = try s.addPoint(x0 + b[0] + (r.float(f64) - 0.5) * 3, b[1] + (r.float(f64) - 0.5) * 3);
        for (0..4) |k| sides[i][k] = try s.addLine(corners[i][k], corners[i][(k + 1) % 4]);
        _ = try s.add(.{ .horizontal = sides[i][0] });
        _ = try s.add(.{ .vertical = sides[i][1] });
        _ = try s.add(.{ .horizontal = sides[i][2] });
        _ = try s.add(.{ .vertical = sides[i][3] });
        _ = try s.add(.{ .length = .{ .l = sides[i][0], .value = 10 } });
        _ = try s.add(.{ .length = .{ .l = sides[i][1], .value = 10 } });
        // 第一个的角点固定，后面的底边和前一个的底边对齐（能横着滑）
        if (i == 0) _ = try s.add(.{ .fixed = .{ .p = corners[0][0], .at = .{ 0, 0 } } }) else _ = try s.add(.{ .horizontal_points = .{ corners[i - 1][1], corners[i][0] } });
    }
    try testing.expect(s.constraints.items.len >= 1000);
    try testing.expect(s.large());
    const io = testing.io;
    const t0 = std.Io.Clock.awake.now(io);
    const res = try s.solve(.{});
    const t1 = std.Io.Clock.awake.now(io);
    try testing.expectEqual(core.math.solve.Status.converged, res.status);
    for (corners) |c| {
        const a = s.point(c[0]);
        const b = s.point(c[2]);
        try testing.expectApproxEqAbs(@as(f64, 10), b[0] - a[0], 1e-7);
        try testing.expectApproxEqAbs(@as(f64, 10), b[1] - a[1], 1e-7);
        try testing.expectApproxEqAbs(@as(f64, 0), a[1], 1e-7);
    }
    // 拖最后一个正方形的右上角往右 20：它横着滑过去，别的不动（最小范数：只动必须动的）
    const before = s.point(corners[n - 2][0]);
    const last = s.point(corners[n - 1][2]);
    try s.drag(corners[n - 1][2], .{ last[0] + 20, last[1] + 5 });
    const t2 = std.Io.Clock.awake.now(io);
    const moved = s.point(corners[n - 1][2]);
    try testing.expectApproxEqAbs(last[0] + 20, moved[0], 1e-4);
    try testing.expectApproxEqAbs(last[1], moved[1], 1e-6);
    const still = s.point(corners[n - 2][0]);
    try testing.expectApproxEqAbs(before[0], still[0], 1e-6);
    std.log.info("sparse sketch: {d} constraints, {d} params; solve {d} ms ({d} iterations), drag {d} ms", .{ s.constraints.items.len, s.params.items.len, @divTrunc(t0.durationTo(t1).nanoseconds, 1000000), res.iterations, @divTrunc(t1.durationTo(t2).nanoseconds, 1000000) });
}

test "草图：拖动只受部分约束的点——长度固定的线绕定点转，终点跟着指针的方向" {
    var s = Sketch.init(testing.allocator);
    defer s.deinit();
    const a = try s.addPoint(0, 0);
    const b = try s.addPoint(10, 0);
    const l = try s.addLine(a, b);
    _ = try s.add(.{ .fixed = .{ .p = a, .at = .{ 0, 0 } } });
    _ = try s.add(.{ .length = .{ .l = l, .value = 10 } });
    try s.drag(b, .{ 0, 20 });
    const q = s.point(b);
    try testing.expectApproxEqAbs(@as(f64, 0), q[0], 1e-4);
    try testing.expectApproxEqAbs(@as(f64, 10), q[1], 1e-4);
}
