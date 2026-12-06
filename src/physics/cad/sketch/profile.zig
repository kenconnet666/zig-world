//! 草图 → 平面上的轮廓面（拉伸、旋转的截面）。
//! 线、圆弧和样条（两端是首尾控制点）按公共点连成闭合环（没闭合的悬线先剪掉、不算；剩下的点接三条以上算分叉，报错），圆单独成一个环；
//! 按包含关系分外环和洞（被偶数个环包着的是外环，洞归到直接包着它的外环），每个外环一个面。
//! 面的法向朝 dir：外环绕 dir 逆时针、洞顺时针（平移扫掠出的实体朝向就对，同 primitive.cylinder 的底圆）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const model = @import("../model/root.zig");
const sk = @import("sketch.zig");
const Sketch = sk.Sketch;
const Model = model.Model;
const builder = model.builder;
const Vec3 = @Vector(3, f64);
const Edge = topo.Edge;
const Face = topo.Face;
const Wire = topo.Wire;

/// 草图所在的平面：原点、x 轴、法向（都在世界坐标里；x 和法向要垂直、单位长）
pub const Plane = struct {
    origin: [3]f64 = .{ 0, 0, 0 },
    x: [3]f64 = .{ 1, 0, 0 },
    normal: [3]f64 = .{ 0, 0, 1 },

    pub const docs = .{ .origin = "原点", .x = "草图的 x 轴（单位向量）", .normal = "法向（单位向量，草图从这边看是逆时针为正）" };

    pub fn yAxis(p: Plane) Vec3 {
        return math.cross(@as(Vec3, p.normal), @as(Vec3, p.x));
    }
    /// 草图坐标 → 世界坐标
    pub fn at(p: Plane, uv: [2]f64) Vec3 {
        return @as(Vec3, p.origin) + @as(Vec3, p.x) * @as(Vec3, @splat(uv[0])) + p.yAxis() * @as(Vec3, @splat(uv[1]));
    }
};

pub const Error = error{
    /// 有点接了三条以上的边（分叉，分不清环）
    BranchingProfile,
    /// 没有闭合的环
    EmptyProfile,
    /// 偏移量大到吃掉了某一段（或圆、圆弧的半径变成负的）
    OffsetTooLarge,
    /// 扫掠路径不是一条不闭合、不分叉的链（闭合的、断成几截的、带圆的）
    NotAPath,
    /// 扫掠路径在两段的接头处不相切（要圆弧过渡）
    PathNotTangent,
} || model.Error;

const Seg = union(enum) { line: sk.LineId, arc: sk.ArcId, spline: sk.SplineId };

const LoopInfo = struct {
    /// 环上的边和走向（true 是从起点走到终点），圆是空的（circle 有值）
    segs: std.ArrayList(struct { seg: Seg, forward: bool }) = .empty,
    circle: ?sk.CircleId = null,
    /// 草图坐标里的采样多边形（判断绕向和包含）
    poly: std.ArrayList([2]f64) = .empty,

    fn deinit(l: *LoopInfo, gpa: Allocator) void {
        l.segs.deinit(gpa);
        l.poly.deinit(gpa);
    }
};

fn area(poly: []const [2]f64) f64 {
    var s: f64 = 0;
    for (poly, 0..) |p, i| {
        const q = poly[(i + 1) % poly.len];
        s += p[0] * q[1] - q[0] * p[1];
    }
    return s / 2;
}

fn inside(poly: []const [2]f64, p: [2]f64) bool {
    var in = false;
    for (poly, 0..) |a, i| {
        const b = poly[(i + 1) % poly.len];
        if ((a[1] > p[1]) != (b[1] > p[1]) and p[0] < a[0] + (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1])) in = !in;
    }
    return in;
}

/// 圆弧（逆时针）从起点转到终点的角度，(0, 2π]
fn arcAngle(c: [2]f64, a: [2]f64, b: [2]f64) f64 {
    const t0 = std.math.atan2(a[1] - c[1], a[0] - c[0]);
    const t1 = std.math.atan2(b[1] - c[1], b[0] - c[0]);
    var d = t1 - t0;
    while (d <= 1e-12) d += std.math.tau;
    return d;
}

/// 草图的闭合环做成面；flip 时面的法向朝 -normal（往反方向拉伸）。结果用 m.gpa，调用方 deinit
pub fn faces(m: *Model, s: *const Sketch, plane: Plane, flip: bool) Error!std.ArrayList(Face) {
    const gpa = m.gpa;
    var loops: std.ArrayList(LoopInfo) = .empty;
    defer {
        for (loops.items) |*l| l.deinit(gpa);
        loops.deinit(gpa);
    }
    try findLoops(gpa, s, &loops);
    if (loops.items.len == 0) return error.EmptyProfile;
    // 包含深度：被几个别的环包着
    const depth = try gpa.alloc(usize, loops.items.len);
    defer gpa.free(depth);
    for (loops.items, depth, 0..) |l, *d, i| {
        d.* = 0;
        for (loops.items, 0..) |o, j| if (i != j and inside(o.poly.items, l.poly.items[0])) {
            d.* += 1;
        };
    }
    // 建模型里的边（同一个草图点、同一条线只建一次）
    var vmap: std.AutoHashMapUnmanaged(u32, topo.VertexId) = .empty;
    defer vmap.deinit(gpa);
    var wires: std.ArrayList(Wire) = .empty;
    defer {
        for (wires.items) |*w| w.deinit(gpa);
        wires.deinit(gpa);
    }
    for (loops.items, depth) |l, d| {
        var w = try makeWire(m, s, plane, l, &vmap);
        errdefer w.deinit(gpa);
        // 外环绕 dir 逆时针、洞顺时针；dir = flip ? -normal : normal
        const ccw = area(l.poly.items) > 0;
        const want_ccw = (d % 2 == 0) != flip;
        if (ccw != want_ccw) topo.wire.invert(&w);
        try wires.append(gpa, w);
    }
    var out: std.ArrayList(Face) = .empty;
    errdefer out.deinit(gpa);
    var group: std.ArrayList([]const Edge) = .empty;
    defer group.deinit(gpa);
    for (loops.items, depth, 0..) |l, d, i| {
        if (d % 2 != 0) continue;
        group.clearRetainingCapacity();
        try group.append(gpa, wires.items[i].items);
        // 洞：深度大一、被这个环包着
        for (loops.items, depth, 0..) |h, hd, j| if (hd == d + 1 and inside(l.poly.items, h.poly.items[0])) {
            try group.append(gpa, wires.items[j].items);
        };
        try out.append(gpa, try builder.attachPlane(m, group.items));
    }
    return out;
}

/// 草图里的线、圆弧、样条和它们两头的点
fn collectSegs(gpa: Allocator, s: *const Sketch, segs: *std.ArrayList(Seg), ends: *std.ArrayList([2]u32)) Allocator.Error!void {
    for (s.lines.items, 0..) |l, i| {
        try segs.append(gpa, .{ .line = @enumFromInt(i) });
        try ends.append(gpa, .{ @intFromEnum(l.a), @intFromEnum(l.b) });
    }
    for (s.arcs.items, 0..) |a, i| {
        try segs.append(gpa, .{ .arc = @enumFromInt(i) });
        try ends.append(gpa, .{ @intFromEnum(a.start), @intFromEnum(a.end) });
    }
    for (0..s.splines.items.len) |i| {
        const ctrl = s.splineControl(@enumFromInt(i));
        try segs.append(gpa, .{ .spline = @enumFromInt(i) });
        try ends.append(gpa, .{ @intFromEnum(ctrl[0]), @intFromEnum(ctrl[ctrl.len - 1]) });
    }
}

/// 线和圆弧按公共点连成环；圆各自一个环
fn findLoops(gpa: Allocator, s: *const Sketch, loops: *std.ArrayList(LoopInfo)) Error!void {
    var segs: std.ArrayList(Seg) = .empty;
    defer segs.deinit(gpa);
    var ends: std.ArrayList([2]u32) = .empty;
    defer ends.deinit(gpa);
    try collectSegs(gpa, s, &segs, &ends);
    // 点 → 接着的边
    const adj = try gpa.alloc(std.ArrayList(u32), s.points.items.len);
    defer {
        for (adj) |*x| x.deinit(gpa);
        gpa.free(adj);
    }
    @memset(adj, .empty);
    for (ends.items, 0..) |e, i| for (e) |p| try adj[p].append(gpa, @intCast(i));
    // 没闭合的悬线不算轮廓（同常见 CAD：只拉伸闭合的区域，画到一半的线不影响别的轮廓）：
    // 反复去掉只接一条边的点和那条边
    const used = try gpa.alloc(bool, segs.items.len);
    defer gpa.free(used);
    @memset(used, false);
    const degree = try gpa.alloc(u32, adj.len);
    defer gpa.free(degree);
    for (adj, degree) |a, *d| d.* = @intCast(a.items.len);
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(gpa);
    for (degree, 0..) |d, p| if (d == 1) try stack.append(gpa, @intCast(p));
    while (stack.pop()) |p| {
        if (degree[p] != 1) continue;
        const e = for (adj[p].items) |x| {
            if (!used[x]) break x;
        } else continue;
        used[e] = true;
        for (ends.items[e]) |q| {
            degree[q] -= 1;
            if (degree[q] == 1) try stack.append(gpa, q);
        }
    }
    for (degree) |d| if (d > 2) return error.BranchingProfile;
    for (0..segs.items.len) |start| {
        if (used[start]) continue;
        var l: LoopInfo = .{};
        errdefer l.deinit(gpa);
        var cur: u32 = @intCast(start);
        var at = ends.items[start][0];
        while (!used[cur]) {
            used[cur] = true;
            const forward = ends.items[cur][0] == at;
            try l.segs.append(gpa, .{ .seg = segs.items[cur], .forward = forward });
            try sample(gpa, s, segs.items[cur], forward, &l.poly);
            at = if (forward) ends.items[cur][1] else ends.items[cur][0];
            // 接着走这个点上另一条没用过的边（剪掉的悬线已经标成用过）；都用过了就是回到起点
            cur = for (adj[at].items) |x| {
                if (x != cur and !used[x]) break x;
            } else break;
        }
        try loops.append(gpa, l);
    }
    for (s.circles.items, 0..) |c, i| {
        var l: LoopInfo = .{ .circle = @enumFromInt(i) };
        errdefer l.deinit(gpa);
        const ctr = s.point(c.center);
        const r = s.params.items[c.radius];
        for (0..24) |k| {
            const t = std.math.tau * @as(f64, @floatFromInt(k)) / 24;
            try l.poly.append(gpa, .{ ctr[0] + r * @cos(t), ctr[1] + r * @sin(t) });
        }
        try loops.append(gpa, l);
    }
}

/// 一条边按走向的采样点（不含终点）
fn sample(gpa: Allocator, s: *const Sketch, seg: Seg, forward: bool, out: *std.ArrayList([2]f64)) Allocator.Error!void {
    switch (seg) {
        .line => |id| {
            const l = s.lines.items[@intFromEnum(id)];
            try out.append(gpa, s.point(if (forward) l.a else l.b));
        },
        .arc => |id| {
            const a = s.arcs.items[@intFromEnum(id)];
            const c = s.point(a.center);
            const p0 = s.point(a.start);
            const r = std.math.hypot(p0[0] - c[0], p0[1] - c[1]);
            const t0 = std.math.atan2(p0[1] - c[1], p0[0] - c[0]);
            const sweep_angle = arcAngle(c, p0, s.point(a.end));
            const n = 8;
            for (0..n) |k| {
                const f = @as(f64, @floatFromInt(if (forward) k else n - k)) / n;
                const t = t0 + sweep_angle * f;
                try out.append(gpa, .{ c[0] + r * @cos(t), c[1] + r * @sin(t) });
            }
        },
        .spline => |id| {
            const n = 16;
            for (0..n) |k| {
                const f = @as(f64, @floatFromInt(if (forward) k else n - k)) / n;
                try out.append(gpa, s.splinePoint(id, f));
            }
        },
    }
}

// ─── 扫掠路径 ───

/// 扫掠路径：草图里一条不闭合、不分叉、处处相切的链（线、圆弧、样条），按走向排好的段（model.sweep.PathStep）
pub const Path = struct {
    steps: std.ArrayList(model.sweep.PathStep) = .empty,
    /// 样条段的曲线（PathStep.curve 指着它们）
    curves: std.ArrayList(*geom.Curve) = .empty,
    /// 起点和起点处的走向（单位）
    start: Vec3 = .{ 0, 0, 0 },
    tangent: Vec3 = .{ 0, 0, 1 },

    pub fn deinit(p: *Path, gpa: Allocator) void {
        for (p.curves.items) |c| {
            c.deinit(gpa);
            gpa.destroy(c);
        }
        p.curves.deinit(gpa);
        p.steps.deinit(gpa);
    }
};

/// 草图 s（在 plane 上）里的路径；从离 near 近的那一头走起（截面草图的原点：截面画在哪头就从哪头扫）。
/// 两段接头处走向差超过 0.5° 报 PathNotTangent（自己定的：尖角处的截面要斩接、会自交，草图里用圆弧过渡）
pub fn path(gpa: Allocator, s: *const Sketch, plane: Plane, near: Vec3) Error!Path {
    if (s.circles.items.len > 0) return error.NotAPath;
    var segs: std.ArrayList(Seg) = .empty;
    defer segs.deinit(gpa);
    var ends: std.ArrayList([2]u32) = .empty;
    defer ends.deinit(gpa);
    try collectSegs(gpa, s, &segs, &ends);
    if (segs.items.len == 0) return error.NotAPath;
    const adj = try gpa.alloc(std.ArrayList(u32), s.points.items.len);
    defer {
        for (adj) |*x| x.deinit(gpa);
        gpa.free(adj);
    }
    @memset(adj, .empty);
    for (ends.items, 0..) |e, i| for (e) |p| try adj[p].append(gpa, @intCast(i));
    // 两头：只接一段的点，恰好两个；别的点接两段（或不在路径上）
    var tips: [2]u32 = undefined;
    var n_tips: usize = 0;
    for (adj, 0..) |x, p| switch (x.items.len) {
        0, 2 => {},
        1 => {
            if (n_tips == 2) return error.NotAPath;
            tips[n_tips] = @intCast(p);
            n_tips += 1;
        },
        else => return error.NotAPath,
    };
    if (n_tips != 2) return error.NotAPath;
    const tip_d = [2]f64{ dist2(plane.at(s.point(@enumFromInt(tips[0]))), near), dist2(plane.at(s.point(@enumFromInt(tips[1]))), near) };
    const first = if (tip_d[0] <= tip_d[1]) tips[0] else tips[1];
    var out: Path = .{};
    errdefer out.deinit(gpa);
    const used = try gpa.alloc(bool, segs.items.len);
    defer gpa.free(used);
    @memset(used, false);
    var at = first;
    var cur = adj[at].items[0];
    var prev_t: ?Vec3 = null;
    var count: usize = 0;
    while (true) {
        used[cur] = true;
        count += 1;
        const forward = ends.items[cur][0] == at;
        const t = try pathStep(gpa, s, plane, segs.items[cur], forward, &out);
        if (prev_t) |pt| {
            if (math.dot(pt, t[0]) < @cos(std.math.degreesToRadians(0.5))) return error.PathNotTangent;
        } else {
            out.start = plane.at(s.point(@enumFromInt(at)));
            out.tangent = t[0];
        }
        prev_t = t[1];
        at = if (forward) ends.items[cur][1] else ends.items[cur][0];
        cur = for (adj[at].items) |x| {
            if (!used[x]) break x;
        } else break;
    }
    // 有没走到的段：路径断成了几截（另外的是闭合的环）
    if (count != segs.items.len) return error.NotAPath;
    return out;
}

fn dist2(a: Vec3, b: Vec3) f64 {
    return math.dot(a - b, a - b);
}

/// 一段加进路径；返回这段起点和终点处的走向（单位，按走的方向）
fn pathStep(gpa: Allocator, s: *const Sketch, plane: Plane, seg: Seg, forward: bool, out: *Path) Error![2]Vec3 {
    const n: Vec3 = plane.normal;
    switch (seg) {
        .line => |id| {
            const l = s.lines.items[@intFromEnum(id)];
            const a = plane.at(s.point(if (forward) l.a else l.b));
            const b = plane.at(s.point(if (forward) l.b else l.a));
            try out.steps.append(gpa, .{ .line = .{ .vector = b - a } });
            const d = math.normalize(b - a);
            return .{ d, d };
        },
        .arc => |id| {
            const a = s.arcs.items[@intFromEnum(id)];
            const c = plane.at(s.point(a.center));
            const angle = arcAngle(s.point(a.center), s.point(a.start), s.point(a.end));
            // 草图里的圆弧绕法向逆时针从 start 到 end；反着走就是绕 -法向转
            const axis = if (forward) n else -n;
            const p0 = plane.at(s.point(if (forward) a.start else a.end));
            const p1 = plane.at(s.point(if (forward) a.end else a.start));
            try out.steps.append(gpa, .{ .arc = .{ .origin = c, .axis = axis, .angle = angle } });
            return .{ math.normalize(math.cross(axis, p0 - c)), math.normalize(math.cross(axis, p1 - c)) };
        },
        .spline => |id| {
            const ctrl = s.splineControl(id);
            const knots = try gpa.alloc(f64, ctrl.len + Sketch.splineDegree(ctrl.len) + 1);
            defer gpa.free(knots);
            Sketch.splineKnots(ctrl.len, knots);
            const pts = try gpa.alloc(Vec3, ctrl.len);
            defer gpa.free(pts);
            // 夹紧的均匀节点前后对称：反着走把控制点倒过来就是同一条曲线反向
            for (pts, 0..) |*p, i| p.* = plane.at(s.point(ctrl[if (forward) i else ctrl.len - 1 - i]));
            const c = try gpa.create(geom.Curve);
            errdefer gpa.destroy(c);
            c.* = .{ .bspline = try geom.BSplineCurve(Vec3).fromSlices(gpa, knots, pts) };
            out.curves.append(gpa, c) catch |e| {
                c.deinit(gpa);
                return e;
            };
            try out.steps.append(gpa, .{ .curve = .{ .curve = c, .normal = n, .samples = @max(8, 6 * ctrl.len) } });
            return .{ math.normalize(pts[1] - pts[0]), math.normalize(pts[pts.len - 1] - pts[pts.len - 2]) };
        },
    }
}

// ─── 偏移（抽壳用）───

/// 偏移用的一段：线段，或圆弧（圆心、半径、是否逆时针走）；a → b 是环里的走向
const OSeg = struct {
    a: [2]f64,
    b: [2]f64,
    arc: ?struct { c: [2]f64, r: f64, ccw: bool } = null,

    /// 在端点 p（a 或 b）处走向左侧的单位法向
    fn leftNormal(s: OSeg, p: [2]f64) [2]f64 {
        if (s.arc) |c| {
            // 圆心在左侧（逆时针）时法向指向圆心
            const d = [2]f64{ c.c[0] - p[0], c.c[1] - p[1] };
            const l = std.math.hypot(d[0], d[1]);
            const k: f64 = if (c.ccw) 1 / l else -1 / l;
            return .{ d[0] * k, d[1] * k };
        }
        const d = [2]f64{ s.b[0] - s.a[0], s.b[1] - s.a[1] };
        const l = std.math.hypot(d[0], d[1]);
        return .{ -d[1] / l, d[0] / l };
    }

    /// 往左侧偏移 t 后的曲线（端点先按法向挪，拐角处再求交点）
    fn shifted(s: OSeg, t: f64) Error!OSeg {
        const na = s.leftNormal(s.a);
        const nb = s.leftNormal(s.b);
        var o: OSeg = .{ .a = .{ s.a[0] + na[0] * t, s.a[1] + na[1] * t }, .b = .{ s.b[0] + nb[0] * t, s.b[1] + nb[1] * t } };
        if (s.arc) |c| {
            const r = if (c.ccw) c.r - t else c.r + t;
            if (!(r > 1e-9)) return error.OffsetTooLarge;
            o.arc = .{ .c = c.c, .r = r, .ccw = c.ccw };
        }
        return o;
    }

    fn reversed(s: OSeg) OSeg {
        var o: OSeg = .{ .a = s.b, .b = s.a };
        if (s.arc) |c| o.arc = .{ .c = c.c, .r = c.r, .ccw = !c.ccw };
        return o;
    }
};

/// 两段偏移后的曲线（直线延长、圆弧取整圆）在拐角 guess 附近的交点；相切（没有交点或平行）时就是 guess
fn corner(p: OSeg, q: OSeg, guess: [2]f64) [2]f64 {
    var cands: [4][2]f64 = undefined;
    var n: usize = 0;
    if (p.arc == null and q.arc == null) {
        const d1 = [2]f64{ p.b[0] - p.a[0], p.b[1] - p.a[1] };
        const d2 = [2]f64{ q.b[0] - q.a[0], q.b[1] - q.a[1] };
        const den = d1[0] * d2[1] - d1[1] * d2[0];
        if (@abs(den) < 1e-12 * std.math.hypot(d1[0], d1[1]) * std.math.hypot(d2[0], d2[1])) return guess;
        const k = ((q.a[0] - p.a[0]) * d2[1] - (q.a[1] - p.a[1]) * d2[0]) / den;
        return .{ p.a[0] + d1[0] * k, p.a[1] + d1[1] * k };
    }
    if (p.arc != null and q.arc != null) {
        n = circleCircle(p.arc.?.c, p.arc.?.r, q.arc.?.c, q.arc.?.r, &cands);
    } else {
        const l = if (p.arc == null) p else q;
        const c = (if (p.arc == null) q else p).arc.?;
        n = lineCircle(l.a, l.b, c.c, c.r, &cands);
    }
    var best = guess;
    var bd: f64 = std.math.inf(f64);
    for (cands[0..n]) |x| {
        const d = std.math.hypot(x[0] - guess[0], x[1] - guess[1]);
        if (d < bd) {
            bd = d;
            best = x;
        }
    }
    return best;
}

fn lineCircle(a: [2]f64, b: [2]f64, c: [2]f64, r: f64, out: *[4][2]f64) usize {
    const d = [2]f64{ b[0] - a[0], b[1] - a[1] };
    const f = [2]f64{ a[0] - c[0], a[1] - c[1] };
    const A = d[0] * d[0] + d[1] * d[1];
    const B = 2 * (f[0] * d[0] + f[1] * d[1]);
    const C = f[0] * f[0] + f[1] * f[1] - r * r;
    const disc = B * B - 4 * A * C;
    if (disc < 0) return 0;
    const sq = @sqrt(disc);
    for ([_]f64{ (-B - sq) / (2 * A), (-B + sq) / (2 * A) }, 0..) |k, i| out[i] = .{ a[0] + d[0] * k, a[1] + d[1] * k };
    return 2;
}

fn circleCircle(c1: [2]f64, r1: f64, c2: [2]f64, r2: f64, out: *[4][2]f64) usize {
    const dx = c2[0] - c1[0];
    const dy = c2[1] - c1[1];
    const d = std.math.hypot(dx, dy);
    if (d < 1e-12 or d > r1 + r2 or d < @abs(r1 - r2)) return 0;
    const a = (r1 * r1 - r2 * r2 + d * d) / (2 * d);
    const h = @sqrt(@max(0, r1 * r1 - a * a));
    const mx = c1[0] + a * dx / d;
    const my = c1[1] + a * dy / d;
    out[0] = .{ mx + h * dy / d, my - h * dx / d };
    out[1] = .{ mx - h * dy / d, my + h * dx / d };
    return 2;
}

/// 草图围成的区域往里缩 t（外环往里、洞往外）后的面，放在 plane 上（抽壳：这些面拉伸出来的就是要挖掉的腔）。
/// 环的走向调成材料在左侧，每段往左偏移：线段平移、圆弧同心改半径，拐角取相邻两段偏移后的交点（相切的就是按法向挪的点）；
/// 圆整个改半径。偏移大到某段反向（被吃掉）、半径不到 0 时报 OffsetTooLarge（自己定的：不处理偏移后自交、
/// 要删段的情况，这是外壳、箱体的壁厚，比轮廓的细节小得多）
pub fn offsetFaces(m: *Model, s: *const Sketch, plane: Plane, t: f64, flip: bool) Error!std.ArrayList(Face) {
    const gpa = m.gpa;
    var loops: std.ArrayList(LoopInfo) = .empty;
    defer {
        for (loops.items) |*l| l.deinit(gpa);
        loops.deinit(gpa);
    }
    try findLoops(gpa, s, &loops);
    if (loops.items.len == 0) return error.EmptyProfile;
    const depth = try gpa.alloc(usize, loops.items.len);
    defer gpa.free(depth);
    for (loops.items, depth, 0..) |l, *d, i| {
        d.* = 0;
        for (loops.items, 0..) |o, j| if (i != j and inside(o.poly.items, l.poly.items[0])) {
            d.* += 1;
        };
    }
    var wires: std.ArrayList(Wire) = .empty;
    defer {
        for (wires.items) |*w| w.deinit(gpa);
        wires.deinit(gpa);
    }
    var segs: std.ArrayList(OSeg) = .empty;
    defer segs.deinit(gpa);
    for (loops.items, depth) |l, d| {
        const outer = d % 2 == 0;
        if (l.circle) |id| {
            const c = s.circles.items[@intFromEnum(id)];
            const ctr = s.point(c.center);
            const r = s.params.items[c.radius] + (if (outer) -t else t);
            if (!(r > 1e-9)) return error.OffsetTooLarge;
            var w = try model.primitive.circle(m, plane.at(.{ ctr[0] + r, ctr[1] }), plane.at(ctr), if (outer != flip) plane.normal else -@as(Vec3, plane.normal), 2);
            errdefer w.deinit(gpa);
            try wires.append(gpa, w);
            continue;
        }
        // 环的段（按走向），调成材料在左侧：外环逆时针、洞顺时针
        segs.clearRetainingCapacity();
        for (l.segs.items) |x| {
            const sg: OSeg = switch (x.seg) {
                .line => |id| blk: {
                    const ln = s.lines.items[@intFromEnum(id)];
                    break :blk .{ .a = s.point(ln.a), .b = s.point(ln.b) };
                },
                .arc => |id| blk: {
                    const a = s.arcs.items[@intFromEnum(id)];
                    const c = s.point(a.center);
                    const p0 = s.point(a.start);
                    break :blk .{ .a = p0, .b = s.point(a.end), .arc = .{ .c = c, .r = std.math.hypot(p0[0] - c[0], p0[1] - c[1]), .ccw = true } };
                },
                // 样条的偏移不是样条（要拟合）：还不支持
                .spline => return error.Unsupported,
            };
            try segs.append(gpa, if (x.forward) sg else sg.reversed());
        }
        if ((area(l.poly.items) > 0) != outer) {
            std.mem.reverse(OSeg, segs.items);
            for (segs.items) |*x| x.* = x.reversed();
        }
        const n = segs.items.len;
        const moved = try gpa.alloc(OSeg, n);
        defer gpa.free(moved);
        for (segs.items, moved) |x, *o| o.* = try x.shifted(t);
        // 拐角：第 i 段的终点 = 第 i+1 段的起点
        const pts = try gpa.alloc([2]f64, n);
        defer gpa.free(pts);
        for (0..n) |i| pts[i] = corner(moved[i], moved[(i + 1) % n], moved[i].b);
        const verts = try gpa.alloc(topo.VertexId, n);
        defer gpa.free(verts);
        for (pts, verts) |p, *v| v.* = try m.addVertex(plane.at(p));
        var w: Wire = .empty;
        errdefer w.deinit(gpa);
        for (0..n) |i| {
            const prev = (i + n - 1) % n; // 这一段从上一个拐角到这个拐角
            const a = pts[prev];
            const b = pts[i];
            const o = segs.items[i];
            if (o.arc) |c0| {
                const c = moved[i].arc.?;
                const t0 = std.math.atan2(a[1] - c.c[1], a[0] - c.c[0]);
                const t1 = std.math.atan2(b[1] - c.c[1], b[0] - c.c[0]);
                var ang = if (c.ccw) t1 - t0 else t0 - t1;
                while (ang <= 1e-12) ang += std.math.tau;
                // 偏移后的弧和原来转的角差不多（差到半圈以上就是被吃掉、绕到另一边了）
                const a0 = std.math.atan2(o.a[1] - c0.c[1], o.a[0] - c0.c[0]);
                const a1 = std.math.atan2(o.b[1] - c0.c[1], o.b[0] - c0.c[0]);
                var orig = if (c0.ccw) a1 - a0 else a0 - a1;
                while (orig <= 1e-12) orig += std.math.tau;
                if (@abs(ang - orig) > std.math.pi) return error.OffsetTooLarge;
                var curve = try model.sweep.arcCurve(gpa, plane.at(a), plane.at(c.c), if (c.ccw) plane.normal else -@as(Vec3, plane.normal), ang);
                errdefer curve.deinit(gpa);
                try w.append(gpa, try m.addEdge(verts[prev], verts[i], curve));
            } else {
                // 线段反向了：偏移吃掉了它
                if ((b[0] - a[0]) * (o.b[0] - o.a[0]) + (b[1] - a[1]) * (o.b[1] - o.a[1]) <= 0) return error.OffsetTooLarge;
                try w.append(gpa, try builder.line(m, verts[prev], verts[i]));
            }
        }
        // 外环绕 dir 逆时针、洞顺时针（同 faces）；现在是绕 normal 材料在左侧，flip 时全反
        if (flip) topo.wire.invert(&w);
        try wires.append(gpa, w);
    }
    var out: std.ArrayList(Face) = .empty;
    errdefer out.deinit(gpa);
    var group: std.ArrayList([]const Edge) = .empty;
    defer group.deinit(gpa);
    for (loops.items, depth, 0..) |l, d, i| {
        if (d % 2 != 0) continue;
        group.clearRetainingCapacity();
        try group.append(gpa, wires.items[i].items);
        for (loops.items, depth, 0..) |h, hd, j| if (hd == d + 1 and inside(l.poly.items, h.poly.items[0])) {
            try group.append(gpa, wires.items[j].items);
        };
        try out.append(gpa, try builder.attachPlane(m, group.items));
    }
    return out;
}

fn vertexOf(m: *Model, s: *const Sketch, plane: Plane, vmap: *std.AutoHashMapUnmanaged(u32, topo.VertexId), p: sk.PointId) !topo.VertexId {
    const r = try vmap.getOrPut(m.gpa, @intFromEnum(p));
    if (!r.found_existing) r.value_ptr.* = try m.addVertex(plane.at(s.point(p)));
    return r.value_ptr.*;
}

fn makeWire(m: *Model, s: *const Sketch, plane: Plane, l: LoopInfo, vmap: *std.AutoHashMapUnmanaged(u32, topo.VertexId)) Error!Wire {
    const gpa = m.gpa;
    if (l.circle) |id| {
        const c = s.circles.items[@intFromEnum(id)];
        const ctr = s.point(c.center);
        const r = s.params.items[c.radius];
        return model.primitive.circle(m, plane.at(.{ ctr[0] + r, ctr[1] }), plane.at(ctr), plane.normal, 2);
    }
    var w: Wire = .empty;
    errdefer w.deinit(gpa);
    for (l.segs.items) |x| {
        const e: Edge = switch (x.seg) {
            .line => |id| blk: {
                const ln = s.lines.items[@intFromEnum(id)];
                break :blk try builder.line(m, try vertexOf(m, s, plane, vmap, ln.a), try vertexOf(m, s, plane, vmap, ln.b));
            },
            .arc => |id| blk: {
                const a = s.arcs.items[@intFromEnum(id)];
                const angle = arcAngle(s.point(a.center), s.point(a.start), s.point(a.end));
                var curve = try model.sweep.arcCurve(gpa, plane.at(s.point(a.start)), plane.at(s.point(a.center)), plane.normal, angle);
                errdefer curve.deinit(gpa);
                break :blk try m.addEdge(try vertexOf(m, s, plane, vmap, a.start), try vertexOf(m, s, plane, vmap, a.end), curve);
            },
            .spline => |id| blk: {
                const ctrl = s.splineControl(id);
                const knots = try gpa.alloc(f64, ctrl.len + Sketch.splineDegree(ctrl.len) + 1);
                defer gpa.free(knots);
                Sketch.splineKnots(ctrl.len, knots);
                const pts = try gpa.alloc(Vec3, ctrl.len);
                defer gpa.free(pts);
                for (pts, ctrl) |*p, c| p.* = plane.at(s.point(c));
                var curve: geom.Curve = .{ .bspline = try geom.BSplineCurve(Vec3).fromSlices(gpa, knots, pts) };
                errdefer curve.deinit(gpa);
                break :blk try m.addEdge(try vertexOf(m, s, plane, vmap, ctrl[0]), try vertexOf(m, s, plane, vmap, ctrl[ctrl.len - 1]), curve);
            },
        };
        try w.append(gpa, if (x.forward) e else e.inverse());
    }
    return w;
}

// ─── 测试 ───

const testing = std.testing;

test "草图轮廓：三条线和一条样条围成的环 → 一个面，样条经过首尾控制点；拉伸后体积和采样多边形的面积 × 高一致" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var s = Sketch.init(gpa);
    defer s.deinit();
    // 底边 40、两边竖直高 20，顶上是从 (40, 20) 到 (0, 20) 拱起来的样条（两个中间控制点在 y = 35）
    const p = [_]sk.PointId{ try s.addPoint(0, 0), try s.addPoint(40, 0), try s.addPoint(40, 20), try s.addPoint(30, 35), try s.addPoint(10, 35), try s.addPoint(0, 20) };
    _ = try s.addLine(p[0], p[1]);
    _ = try s.addLine(p[1], p[2]);
    const sp = try s.addSpline(&.{ p[2], p[3], p[4], p[5] });
    _ = try s.addLine(p[5], p[0]);
    // 样条经过首尾控制点、中点在中间（三次贝塞尔：y = (20 + 3·35 + 3·35 + 20) / 8 = 31.25）
    try testing.expect(geom.near(@as(Vec3, .{ s.splinePoint(sp, 0)[0], s.splinePoint(sp, 0)[1], 0 }), .{ 40, 20, 0 }));
    try testing.expect(geom.near(@as(Vec3, .{ s.splinePoint(sp, 1)[0], s.splinePoint(sp, 1)[1], 0 }), .{ 0, 20, 0 }));
    try testing.expectApproxEqAbs(@as(f64, 31.25), s.splinePoint(sp, 0.5)[1], 1e-12);
    var fs = try faces(&m, &s, .{}, false);
    defer fs.deinit(gpa);
    try testing.expectEqual(@as(usize, 1), fs.items.len);
    var solid = try builder.tsweep(&m, fs.items[0], .{ 0, 0, 10 });
    defer solid.deinit(gpa);
    // 面积：矩形 40×20 + 样条下方到 y = 20 的拱（贝塞尔拱的面积 = 弦长 × 高度系数，用密采样的多边形算）
    var poly: std.ArrayList([2]f64) = .empty;
    defer poly.deinit(gpa);
    try poly.appendSlice(gpa, &.{ .{ 0, 0 }, .{ 40, 0 } });
    for (0..2000) |k| try poly.append(gpa, s.splinePoint(sp, @as(f64, @floatFromInt(k)) / 2000));
    try poly.append(gpa, .{ 0, 20 });
    const v = (try @import("../mesh/root.zig").tessellate.solidVolume(&m, &solid, 0.01)).?;
    try testing.expectApproxEqRel(area(poly.items) * 10, v, 2e-3);
}

test "草图轮廓：带圆孔和圆角缺口的矩形 → 一个面（外环 + 一个洞），拉伸后体积对" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var s = Sketch.init(gpa);
    defer s.deinit();
    // 外轮廓：60×40 的矩形，右上角换成半径 10 的圆弧（逆时针：从 (60,30) 绕 (50,30) 到 (50,40)）
    const p = [_]sk.PointId{ try s.addPoint(0, 0), try s.addPoint(60, 0), try s.addPoint(60, 30), try s.addPoint(50, 40), try s.addPoint(0, 40) };
    const ctr = try s.addPoint(50, 30);
    _ = try s.addLine(p[0], p[1]);
    _ = try s.addLine(p[1], p[2]);
    _ = try s.addArc(ctr, p[2], p[3]);
    _ = try s.addLine(p[3], p[4]);
    _ = try s.addLine(p[4], p[0]);
    // 孔
    _ = try s.addCircle(try s.addPoint(20, 20), 8);
    var fs = try faces(&m, &s, .{}, false);
    defer fs.deinit(gpa);
    try testing.expectEqual(@as(usize, 1), fs.items.len);
    try testing.expectEqual(@as(usize, 2), m.boundaryCount(fs.items[0]));
    var solid = try builder.tsweep(&m, fs.items[0], .{ 0, 0, 5 });
    defer solid.deinit(gpa);
    const pi = std.math.pi;
    const expected = (60 * 40 - (100 - pi * 25) - pi * 64) * 5;
    const v = (try @import("../mesh/root.zig").tessellate.solidVolume(&m, &solid, 0.05)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(expected, v, 2e-3);
}

test "草图轮廓偏移：带圆孔和圆角缺口的矩形往里缩 2，拉伸后体积 = 缩小的面积 × 高；缩太多报错" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var s = Sketch.init(gpa);
    defer s.deinit();
    // 同上一个测试：60×40，右上角是半径 10 的圆角（和两边相切），孔半径 8
    const p = [_]sk.PointId{ try s.addPoint(0, 0), try s.addPoint(60, 0), try s.addPoint(60, 30), try s.addPoint(50, 40), try s.addPoint(0, 40) };
    const ctr = try s.addPoint(50, 30);
    _ = try s.addLine(p[0], p[1]);
    _ = try s.addLine(p[1], p[2]);
    _ = try s.addArc(ctr, p[2], p[3]);
    _ = try s.addLine(p[3], p[4]);
    _ = try s.addLine(p[4], p[0]);
    _ = try s.addCircle(try s.addPoint(20, 20), 8);
    var fs = try offsetFaces(&m, &s, .{}, 2, false);
    defer fs.deinit(gpa);
    try testing.expectEqual(@as(usize, 1), fs.items.len);
    var solid = try builder.tsweep(&m, fs.items[0], .{ 0, 0, 5 });
    defer solid.deinit(gpa);
    const pi = std.math.pi;
    // 缩 2：56×36 的矩形、圆角半径 8（同心）、孔半径 10
    const expected = (56 * 36 - (64 - pi * 16) - pi * 100) * 5;
    const v = (try @import("../mesh/root.zig").tessellate.solidVolume(&m, &solid, 0.05)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(expected, v, 2e-3);
    // 缩 11：圆角半径变负
    try testing.expectError(error.OffsetTooLarge, offsetFaces(&m, &s, .{}, 11, false));
}

test "草图轮廓：开口和分叉报错" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var s = Sketch.init(gpa);
    defer s.deinit();
    const a = try s.addPoint(0, 0);
    const b = try s.addPoint(1, 0);
    const c = try s.addPoint(1, 1);
    _ = try s.addLine(a, b);
    _ = try s.addLine(b, c);
    // 没闭合的只有悬线：没有闭合的轮廓
    try testing.expectError(error.EmptyProfile, faces(&m, &s, .{}, false));
    _ = try s.addLine(c, a);
    // 三角形闭合了，另有一条和它不相连的悬线（画到一半）：不影响，一个面
    _ = try s.addLine(try s.addPoint(5, 5), try s.addPoint(6, 7));
    {
        var fs = try faces(&m, &s, .{}, false);
        defer fs.deinit(m.gpa);
        try testing.expectEqual(@as(usize, 1), fs.items.len);
    }
    // 从 b 伸出一条悬线：剪掉，照样一个面（上面已验）；再加一个和三角形共用 c-a 边的三角形：c、a 各接三条边，分不清环
    _ = try s.addLine(b, try s.addPoint(2, 0));
    const d = try s.addPoint(0, 1);
    _ = try s.addLine(c, d);
    _ = try s.addLine(d, a);
    try testing.expectError(error.BranchingProfile, faces(&m, &s, .{}, false));
}
