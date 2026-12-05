//! 草图 → 平面上的轮廓面（拉伸、旋转的截面）。
//! 线和圆弧按公共点连成闭合环（没闭合的悬线先剪掉、不算；剩下的点接三条以上算分叉，报错），圆单独成一个环；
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
} || model.Error;

const Seg = union(enum) { line: sk.LineId, arc: sk.ArcId };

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

/// 线和圆弧按公共点连成环；圆各自一个环
fn findLoops(gpa: Allocator, s: *const Sketch, loops: *std.ArrayList(LoopInfo)) Error!void {
    var segs: std.ArrayList(Seg) = .empty;
    defer segs.deinit(gpa);
    var ends: std.ArrayList([2]u32) = .empty;
    defer ends.deinit(gpa);
    for (s.lines.items, 0..) |l, i| {
        try segs.append(gpa, .{ .line = @enumFromInt(i) });
        try ends.append(gpa, .{ @intFromEnum(l.a), @intFromEnum(l.b) });
    }
    for (s.arcs.items, 0..) |a, i| {
        try segs.append(gpa, .{ .arc = @enumFromInt(i) });
        try ends.append(gpa, .{ @intFromEnum(a.start), @intFromEnum(a.end) });
    }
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
    }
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
        };
        try w.append(gpa, if (x.forward) e else e.inverse());
    }
    return w;
}

// ─── 测试 ───

const testing = std.testing;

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
