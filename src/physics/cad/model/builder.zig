//! 建模的构造函数：点、线段、圆弧、贝塞尔、同伦面、贴平面、变换（拷一份）、平移扫掠 tsweep、
//! 旋转扫掠 rsweep、圆锥式旋转 cone。所有对象都在一个 `Model`（拓扑存储）里。
//!
//! 移植自 truck 94a2088 truck-modeling/src/{builder,geom_impls}.rs（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const Mat3x4d = math.Mat3x4d;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const sweep = @import("sweep.zig");
const base = geom.base;
const Curve = geom.Curve;
const Surface = geom.Surface;
const Vec3 = @Vector(3, f64);
const Vec4 = @Vector(4, f64);
pub const Model = sweep.Model;
const VertexId = sweep.VertexId;
const Edge = sweep.Edge;
const Face = sweep.Face;
const Wire = sweep.Wire;
const Shell = sweep.Shell;
const Solid = sweep.Solid;
pub const Error = sweep.Error;

fn dot(a: Vec3, b: Vec3) f64 {
    return @reduce(.Add, a * b);
}

pub fn vertex(m: *Model, p: Vec3) Allocator.Error!VertexId {
    return m.addVertex(p);
}

/// 线段边
pub fn line(m: *Model, v0: VertexId, v1: VertexId) Error!Edge {
    return m.addEdge(v0, v1, sweep.lineCurve(m.point(v0).*, m.point(v1).*));
}

/// 圆弧的第三个条件
pub const ArcConstraint = union(enum) {
    /// 圆弧经过的点
    transit: Vec3,
    /// 起点处的切向
    tangent: Vec3,
};

/// v0 到 v1 的圆弧边
pub fn circleArc(m: *Model, v0: VertexId, v1: VertexId, constraint: ArcConstraint) Error!Edge {
    const p0 = m.point(v0).*;
    const p1 = m.point(v1).*;
    var c = switch (constraint) {
        .transit => |q| try arcByThreePoints(m.gpa, p0, p1, q),
        .tangent => |t| try arcByTangent(m.gpa, p0, p1, t),
    };
    errdefer c.deinit(m.gpa);
    return m.addEdge(v0, v1, c);
}

fn circumCenter(p0: Vec3, p1: Vec3, p2: Vec3) Vec3 {
    const a = p1 - p0;
    const b = p2 - p0;
    const a2 = dot(a, a);
    const ab = dot(a, b);
    const b2 = dot(b, b);
    const det = a2 * b2 - ab * ab;
    const u = a2 * b2 - ab * b2;
    const v = a2 * b2 - ab * a2;
    return p0 + base.mulS(a, u / (2 * det)) + base.mulS(b, v / (2 * det));
}

fn angleBetween(a: Vec3, b: Vec3) f64 {
    return std.math.atan2(math.length(math.cross(a, b)), dot(a, b));
}

fn arcByThreePoints(gpa: Allocator, p0: Vec3, p1: Vec3, q: Vec3) Error!Curve {
    const origin = circumCenter(p0, p1, q);
    const a = p0 - q;
    const b = p1 - q;
    const axis = math.normalize(math.cross(b, a));
    const angle = (std.math.pi - angleBetween(b, a)) * 2;
    return sweep.arcCurve(gpa, p0, origin, axis, angle);
}

fn arcByTangent(gpa: Allocator, p0: Vec3, p1: Vec3, tangent: Vec3) Error!Curve {
    const chord = p1 - p0;
    const t = math.normalize(tangent);
    const axis = math.normalize(math.cross(t, chord));
    const to_origin = math.cross(axis, t);
    const radius = dot(chord, chord) / (2 * dot(chord, to_origin));
    const origin = p0 + base.mulS(to_origin, radius);
    const a = p0 - origin;
    const b = p1 - origin;
    var angle = std.math.atan2(dot(axis, math.cross(a, b)), dot(a, b));
    if (angle <= 0) angle += std.math.tau;
    return sweep.arcCurve(gpa, p0, origin, axis, angle);
}

/// v0 到 v1 的贝塞尔曲线边（中间控制点 inter）
pub fn bezier(m: *Model, v0: VertexId, v1: VertexId, inter: []const Vec3) Error!Edge {
    const gpa = m.gpa;
    var cp: std.ArrayList(Vec3) = .empty;
    errdefer cp.deinit(gpa);
    try cp.append(gpa, m.point(v0).*);
    try cp.appendSlice(gpa, inter);
    try cp.append(gpa, m.point(v1).*);
    var kv = try geom.KnotVec.bezier(gpa, cp.items.len - 1);
    errdefer kv.deinit(gpa);
    var c: Curve = .{ .bspline = try geom.BSplineCurve(Vec3).init(kv, cp) };
    errdefer c.deinit(gpa);
    return m.addEdge(v0, v1, c);
}

/// 两条边之间的直纹面（两端用线段连起来）
pub fn homotopy(m: *Model, e0: Edge, e1: Edge) Error!Face {
    const l0 = try line(m, m.back(e0), m.back(e1));
    const l1 = try line(m, m.front(e1), m.front(e0));
    var c0 = try m.orientedCurve(e0);
    defer c0.deinit(m.gpa);
    var c1 = try m.orientedCurve(e1);
    defer c1.deinit(m.gpa);
    var s = try sweep.homotopySurface(m.gpa, &c0, &c1);
    errdefer s.deinit(m.gpa);
    return m.addFace(&.{&.{ e0, l0, e1.inverse(), l1 }}, s);
}

/// 两个边数相同的环之间逐边做直纹面（对应点之间的连线共用）
pub fn wireHomotopy(m: *Model, w0: []const Edge, w1: []const Edge) Error!Shell {
    if (w0.len != w1.len) return error.NotSameNumberOfEdges;
    const gpa = m.gpa;
    var lines: std.AutoHashMapUnmanaged([2]u64, Edge) = .empty;
    defer lines.deinit(gpa);
    var sh: Shell = .empty;
    errdefer sh.deinit(gpa);
    for (w0, w1) |e0, e1| {
        const a = try lineBetween(m, &lines, m.front(e0), m.front(e1));
        const b = try lineBetween(m, &lines, m.back(e0), m.back(e1));
        var c0 = try m.orientedCurve(e0);
        defer c0.deinit(gpa);
        var c1 = try m.orientedCurve(e1);
        defer c1.deinit(gpa);
        var s = try sweep.homotopySurface(gpa, &c0, &c1);
        errdefer s.deinit(gpa);
        try sh.append(gpa, try m.addFace(&.{&.{ e0, b, e1.inverse(), a.inverse() }}, s));
    }
    return sh;
}

/// 放样：两个边数相同的闭合平面环之间的实体（底面 + 逐边的直纹面 + 顶面）。
/// w1 从哪条边开始、哪个绕向都行：先把两个环各自平移到形心，挑对应顶点距离平方和最小的起点和绕向（自己定的）；
/// 结果朝外（底面的法向背离顶面，反了就整个翻过来）
pub fn loft(m: *Model, w0: []const Edge, w1_in: []const Edge) Error!Solid {
    const n = w0.len;
    if (n == 0 or w1_in.len != n) return error.NotSameNumberOfEdges;
    const gpa = m.gpa;
    var w1r = try topo.wire.inverse(gpa, w1_in);
    defer w1r.deinit(gpa);
    const c0 = centroid(m, w0);
    const c1 = centroid(m, w1_in);
    // 挑起点和绕向
    var best: struct { cost: f64 = std.math.inf(f64), shift: usize = 0, rev: bool = false } = .{};
    for ([_]bool{ false, true }) |rev| {
        const w1 = if (rev) w1r.items else w1_in;
        for (0..n) |s| {
            var cost: f64 = 0;
            for (0..n) |i| {
                const d = (m.point(m.front(w0[i])).* - c0) - (m.point(m.front(w1[(i + s) % n])).* - c1);
                cost += dot(d, d);
            }
            if (cost < best.cost) best = .{ .cost = cost, .shift = s, .rev = rev };
        }
    }
    const src = if (best.rev) w1r.items else w1_in;
    var w1: Wire = .empty;
    defer w1.deinit(gpa);
    try w1.appendSlice(gpa, src[best.shift..]);
    try w1.appendSlice(gpa, src[0..best.shift]);
    // 封闭壳：侧面顺着 w0、逆着 w1 用边，所以底面用 w0 的反向、顶面用 w1
    var inv0 = try topo.wire.inverse(gpa, w0);
    defer inv0.deinit(gpa);
    var sh = try wireHomotopy(m, w0, w1.items);
    defer sh.deinit(gpa);
    const bottom = try attachPlane(m, &.{inv0.items});
    try sh.append(gpa, bottom);
    try sh.append(gpa, try attachPlane(m, &.{w1.items}));
    var s = try m.orientedSurface(bottom);
    defer s.deinit(gpa);
    if (dot(s.normal(0, 0), c1 - c0) > 0) {
        for (sh.items) |*f| f.* = f.inverse();
    }
    return topo.shell.makeSolid(m, &.{sh.items});
}

/// 环的顶点的平均
fn centroid(m: *Model, w: []const Edge) Vec3 {
    var c: Vec3 = .{ 0, 0, 0 };
    for (w) |e| c += m.point(m.front(e)).*;
    return c / @as(Vec3, @splat(@floatFromInt(w.len)));
}

fn lineBetween(m: *Model, map: *std.AutoHashMapUnmanaged([2]u64, Edge), v0: VertexId, v1: VertexId) Error!Edge {
    const k = [2]u64{ topo.key(v0), topo.key(v1) };
    if (map.get(k)) |e| return e;
    const e = try line(m, v0, v1);
    try map.put(m.gpa, k, e);
    return e;
}

/// 用平面封住一组共面的边界环（第一个是外边界），得到平面面片。平面的法向按外边界的绕向
pub fn attachPlane(m: *Model, wires: []const []const Edge) Error!Face {
    const gpa = m.gpa;
    for (wires) |w| try topo.wire.checkBoundary(m, w);
    if (!try topo.wire.disjointWires(m, wires)) return error.NotSimpleWire;
    // 每条边取起点和中点
    var pts: std.ArrayList(std.ArrayList(Vec3)) = .empty;
    defer {
        for (pts.items) |*p| p.deinit(gpa);
        pts.deinit(gpa);
    }
    for (wires) |w| {
        var list: std.ArrayList(Vec3) = .empty;
        errdefer list.deinit(gpa);
        for (w) |e| {
            try list.append(gpa, m.point(m.front(e)).*);
            var c = try m.orientedCurve(e);
            defer c.deinit(gpa);
            const r = c.range();
            try list.append(gpa, c.subs((r[0] + r[1]) / 2));
        }
        try pts.append(gpa, list);
    }
    const plane = fitPlane(pts.items) orelse return error.WireNotInOnePlane;
    return m.addFaceUnchecked(wires, .{ .plane = plane });
}

/// 按法向挑一个和它垂直的轴
fn axisByNormal(n: Vec3) Vec3 {
    const a = @abs(n);
    return if (a[0] > a[2] or a[1] > a[2]) math.normalize(Vec3{ -n[1], n[0], 0 }) else math.normalize(Vec3{ -n[2], 0, n[0] });
}

/// 一组闭合折线共面时给出平面：原点和轴取在折线在平面内的包围盒上，法向按折线的绕向
fn fitPlane(pts: []const std.ArrayList(Vec3)) ?geom.Plane {
    var center: Vec3 = @splat(0);
    var count: f64 = 0;
    for (pts) |l| for (l.items) |p| {
        center += p;
        count += 1;
    };
    // truck 除以环的个数（不是点数），只用来算法向，结果一样；这里取真正的重心
    center = base.divS(center, count);
    // 法向和参数域的绕向只按外边界（第一个环）算。truck 把所有环的有向面积加在一起：外边界是两段圆弧时只有 4 个采样点（内接
    // 正方形、面积 2R²），里面的洞采样得密、面积超过它时法向就反了（模数 2、66 齿、外圆 80 的齿圈：底面顶面网格化成 0 个三角形）
    var normal: Vec3 = @splat(0);
    for (pts[0].items, 0..) |p, i| normal += math.cross(p - center, pts[0].items[(i + 1) % pts[0].items.len] - center);
    if (base.soSmall(normal)) for (pts[1..]) |l| for (l.items, 0..) |p, i| {
        normal += math.cross(p - center, l.items[(i + 1) % l.items.len] - center);
    };
    if (base.soSmall(normal)) return null;
    const n = math.normalize(normal);
    const a = axisByNormal(n);
    const rot: Mat3x4d = .{ .cols = .{ a, math.cross(n, a), n, .{ 0, 0, 0 } } };
    const inv = rot.inverse();
    var lo: Vec3 = @splat(std.math.inf(f64));
    var hi: Vec3 = @splat(-std.math.inf(f64));
    var orient: f64 = 0;
    for (pts, 0..) |l, k| for (l.items, 0..) |p, i| {
        const q = inv.mulPoint(p);
        lo = @min(lo, q);
        hi = @max(hi, q);
        if (k > 0) continue;
        const r = inv.mulPoint(l.items[(i + 1) % l.items.len]);
        orient += (r[0] + q[0]) * (r[1] - q[1]);
    };
    if (!base.soSmall(hi[2] - lo[2])) return null;
    const mx = if (orient >= 0) hi else lo;
    const mn = if (orient >= 0) lo else hi;
    return geom.Plane.init(rot.mulPoint(.{ mn[0], mn[1], mn[2] }), rot.mulPoint(.{ mx[0], mn[1], mn[2] }), rot.mulPoint(.{ mn[0], mx[1], mn[2] }));
}

// ─── 变换（拷一份） ───

/// 变换后的副本：shape 是点 / 边 / 环（[]const Edge）/ 面 / 壳（[]const Face）/ *const Solid
pub fn transformed(m: *Model, shape: anytype, t: Mat3x4d) Error!Mapped(@TypeOf(shape)) {
    var mp = sweep.Mapper.init(m, t);
    defer mp.deinit();
    const T = @TypeOf(shape);
    if (T == VertexId) return mp.vertex(shape);
    if (T == Edge) return mp.edge(shape);
    if (T == Face) return mp.face(shape);
    if (T == *const Solid or T == *Solid) return mp.solid(shape);
    if (comptime isSliceOf(T, Edge)) return mp.wire(shape);
    if (comptime isSliceOf(T, Face)) return mp.shell(shape);
    @compileError("transformed: unsupported shape " ++ @typeName(T));
}

fn isSliceOf(comptime T: type, comptime E: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| p.child == E or (@typeInfo(p.child) == .array and @typeInfo(p.child).array.child == E),
        else => false,
    };
}

pub fn Mapped(comptime T: type) type {
    if (T == VertexId or T == Edge or T == Face) return T;
    if (T == *const Solid or T == *Solid) return Solid;
    if (isSliceOf(T, Edge)) return Wire;
    if (isSliceOf(T, Face)) return Shell;
    @compileError("unsupported shape " ++ @typeName(T));
}

pub fn translated(m: *Model, shape: anytype, v: Vec3) Error!Mapped(@TypeOf(shape)) {
    return transformed(m, shape, Mat3x4d.translation(v));
}

/// 绕过 origin 的轴 axis（单位）转 angle
pub fn rotated(m: *Model, shape: anytype, origin: Vec3, axis: Vec3, angle: f64) Error!Mapped(@TypeOf(shape)) {
    return transformed(m, shape, aroundAxis(origin, axis, angle));
}

pub fn scaled(m: *Model, shape: anytype, origin: Vec3, s: Vec3) Error!Mapped(@TypeOf(shape)) {
    return transformed(m, shape, Mat3x4d.translation(origin).mul(Mat3x4d.scaling(s)).mul(Mat3x4d.translation(-origin)));
}

/// 实体对过 origin、法向 normal 的平面镜像的副本。反射把曲面的法向和边界的绕向一起翻了（面本身一致），
/// 但朝外的面变成朝里：每个面再反过来
pub fn mirrored(m: *Model, s: *const Solid, origin: Vec3, normal: Vec3) Error!Solid {
    const n = math.normalize(normal);
    var t: Mat3x4d = undefined;
    inline for (0..3) |i| {
        var e: Vec3 = .{ 0, 0, 0 };
        e[i] = 1;
        t.cols[i] = e - base.mulS(n, 2 * n[i]);
    }
    t.cols[3] = base.mulS(n, 2 * dot(origin, n));
    const r = try transformed(m, s, t);
    for (r.shells.items) |sh| for (sh.items) |*f| {
        f.* = f.inverse();
    };
    return r;
}

fn aroundAxis(origin: Vec3, axis: Vec3, angle: f64) Mat3x4d {
    return Mat3x4d.translation(origin).mul(Mat3x4d.rotation(axis, angle)).mul(Mat3x4d.translation(-origin));
}

// ─── 扫掠 ───

/// 平移扫掠的结果：点→边、边→面、环→壳、面→实体、壳→若干实体
pub fn Swept(comptime T: type) type {
    if (T == VertexId) return Edge;
    if (T == Edge) return Face;
    if (T == Face) return Solid;
    if (isSliceOf(T, Edge)) return Shell;
    if (isSliceOf(T, Face)) return std.ArrayList(Solid);
    @compileError("unsupported shape " ++ @typeName(T));
}

/// 沿向量 v 平移扫掠
pub fn tsweep(m: *Model, shape: anytype, v: Vec3) Error!Swept(@TypeOf(shape)) {
    const t = Mat3x4d.translation(v);
    const conn: sweep.Translation = .{ .vector = v };
    const T = @TypeOf(shape);
    if (T == VertexId) return sweep.sweepVertex(m, shape, t, conn);
    if (T == Edge) return sweep.sweepEdge(m, shape, t, conn);
    if (T == Face) return sweep.sweepFace(m, shape, t, conn);
    if (comptime isSliceOf(T, Edge)) return sweep.sweepWire(m, shape, t, conn);
    if (comptime isSliceOf(T, Face)) return sweep.sweepShell(m, shape, t, conn);
    unreachable;
}

/// 螺旋扫掠一个面：绕过 origin 的轴 axis（单位）转 angle、同时沿轴走 advance（弹簧、螺纹；做法见 sweep.Screw）。
/// 面的法向要和起点处的扫掠方向同侧，实体才朝外
pub fn screwSweep(m: *Model, face: Face, origin: Vec3, axis: Vec3, angle: f64, advance: f64) Error!Solid {
    std.debug.assert(base.near(math.length(axis), 1.0));
    const s = sweep.Screw.init(origin, axis, angle, advance, 32);
    return sweep.sweepFace(m, face, s.transform(1), s);
}

/// 沿路径扫掠一个面：路径是一串段（直线平移、圆弧旋转、平面样条按标架插值，见 sweep.PathStep），要处处相切。
/// 面的法向要和起点处的走向同侧，实体才朝外
pub fn pathSweep(m: *Model, face: Face, steps: []const sweep.PathStep) Error!Solid {
    return sweep.pathSweepFace(m, face, steps);
}

/// 旋转扫掠的结果：点→环、边 / 环→壳、面→实体
pub fn RSwept(comptime T: type) type {
    if (T == VertexId) return Wire;
    if (T == Edge) return Shell;
    if (T == Face) return Solid;
    if (isSliceOf(T, Edge)) return Shell;
    @compileError("unsupported shape " ++ @typeName(T));
}

/// 绕过 origin 的轴 axis（单位）旋转扫掠 angle，分 division 段。|angle| ≥ 2π 时是闭合的（要 division ≥ 2）
pub fn rsweep(m: *Model, shape: anytype, origin: Vec3, axis0: Vec3, angle: f64, division: usize) Error!RSwept(@TypeOf(shape)) {
    std.debug.assert(base.near(math.length(axis0), 1.0));
    const sgn: f64 = if (angle < 0) -1 else 1;
    const axis = base.mulS(axis0, sgn);
    const whole = @abs(angle) >= std.math.tau;
    std.debug.assert(division >= if (whole) @as(usize, 2) else 1);
    const step = (if (whole) std.math.tau else @abs(angle)) / @as(f64, @floatFromInt(division));
    const t = aroundAxis(origin, axis, step);
    const conn: sweep.Rotation = .{ .origin = origin, .axis = axis, .angle = step };
    const T = @TypeOf(shape);
    if (T == VertexId) return if (whole) sweep.closedSweepVertex(m, shape, t, conn, division) else sweep.multiSweepVertex(m, shape, t, conn, division);
    if (T == Edge) return if (whole) sweep.closedSweepWire(m, &.{shape}, t, conn, division) else sweep.multiSweepWire(m, &.{shape}, t, conn, division);
    if (T == Face) return if (whole) sweep.closedSweepFace(m, shape, t, conn, division) else sweep.multiSweepFace(m, shape, t, conn, division);
    if (comptime isSliceOf(T, Edge)) return if (whole) sweep.closedSweepWire(m, shape, t, conn, division) else sweep.multiSweepWire(m, shape, t, conn, division);
    unreachable;
}

/// 圆锥式旋转：绕过环起点的轴旋转扫掠，去掉轴上退化成一点的边（三角形的面），结果可以做封闭实体。
/// 环的起点在轴上；终点也在轴上时两头都去掉
pub fn cone(m: *Model, wire0: []const Edge, axis: Vec3, angle: f64, division: usize) Error!Shell {
    const gpa = m.gpa;
    if (wire0.len == 0) return .empty;
    var w: Wire = .empty;
    defer w.deinit(gpa);
    try w.appendSlice(gpa, wire0);
    const closed = @abs(angle) >= std.math.tau;
    const p0 = m.point(m.front(w.items[0])).*;
    const p1 = m.point(m.back(w.items[w.items.len - 1])).*;
    const p1_on_axis = base.soSmall(math.cross(p1 - p0, axis));
    if (w.items.len == 1 and p1_on_axis) {
        // 只有一条边且两端都在轴上：先在中间切成两段
        const e = w.pop().?;
        var c = try m.orientedCurve(e);
        errdefer c.deinit(gpa);
        const r = c.range();
        const tm = (r[0] + r[1]) / 2;
        const v1 = try m.addVertex(c.subs(tm));
        var c1 = try c.cut(gpa, tm);
        errdefer c1.deinit(gpa);
        try w.append(gpa, try m.addEdgeUnchecked(m.front(e), v1, c));
        try w.append(gpa, try m.addEdgeUnchecked(v1, m.back(e), c1));
    }
    var sh = try rsweep(m, @as([]const Edge, w.items), p0, axis, angle, division);
    errdefer sh.deinit(gpa);
    const n = w.items.len;
    const rounds = sh.items.len / n;
    // 起点一侧：每一圈第一个面的四边形 [e, 连线, -e', 退化的圆弧] 换成三角形
    var edge = m.boundary(sh.items[0], 0).at(0);
    for (0..rounds) |i| {
        const idx = i * n;
        const f = sh.items[idx];
        var old = try m.boundary(f, 0).toWire(gpa);
        defer old.deinit(gpa);
        var s = try m.orientedSurface(f);
        errdefer s.deinit(gpa);
        const new_edge = if (closed and i + 1 == rounds) m.boundary(sh.items[0], 0).at(0).inverse() else blk: {
            var c = try m.orientedCurve(old.items[2]);
            errdefer c.deinit(gpa);
            break :blk try m.addEdgeUnchecked(m.front(old.items[2]), m.front(edge), c);
        };
        sh.items[idx] = try m.addFaceUnchecked(&.{&.{ edge, old.items[1], new_edge }}, s);
        m.inheritTag(sh.items[idx], f);
        edge = new_edge.inverse();
    }
    if (p1_on_axis) {
        var e2 = m.boundary(sh.items[n - 1], 0).at(0);
        for (0..rounds) |i| {
            const idx = (i + 1) * n - 1;
            const f = sh.items[idx];
            var old = try m.boundary(f, 0).toWire(gpa);
            defer old.deinit(gpa);
            var s = try m.orientedSurface(f);
            errdefer s.deinit(gpa);
            const new_edge = if (closed and i + 1 == rounds) m.boundary(sh.items[n - 1], 0).at(0).inverse() else blk: {
                var c = try m.orientedCurve(old.items[2]);
                errdefer c.deinit(gpa);
                break :blk try m.addEdgeUnchecked(m.back(e2), m.back(old.items[2]), c);
            };
            sh.items[idx] = try m.addFaceUnchecked(&.{&.{ e2, new_edge, old.items[3] }}, s);
            m.inheritTag(sh.items[idx], f);
            e2 = new_edge.inverse();
        }
    }
    return sh;
}

/// 面的几何和拓扑一致：每条边的曲线两端和点重合、曲线在曲面上
pub fn faceIsGeometricConsistent(m: *Model, f: Face) Error!bool {
    var it = m.faceEdges(f);
    while (it.next()) |e| {
        if (!m.edgeIsGeometricConsistent(e)) return false;
        if (m.curve(e).* == .intersection) continue;
        if (!try m.surface(f).includes(m.gpa, m.curve(e))) return false;
    }
    return true;
}

pub fn shellIsGeometricConsistent(m: *Model, sh: []const Face) Error!bool {
    for (sh) |f| if (!try faceIsGeometricConsistent(m, f)) return false;
    return true;
}

// ─── 测试（truck builder.rs 的文档示例） ───

const testing = std.testing;
const shell_ops = topo.shell;

fn freeShell(m: *Model, sh: *Shell) void {
    sh.deinit(m.gpa);
}

test "建模：线段、圆弧（过第三点 / 给切向）、贝塞尔" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const a = try vertex(&m, .{ 1, 2, 3 });
    const b = try vertex(&m, .{ 6, 5, 4 });
    const l = try line(&m, a, b);
    for (0..11) |i| {
        const t = @as(f64, @floatFromInt(i)) / 10;
        try testing.expect(base.near2(m.curve(l).subs(t), Vec3{ 1, 2, 3 } + base.mulS(Vec3{ 5, 3, 1 }, t)));
    }
    const v0 = try vertex(&m, .{ 1, 0, 0 });
    const v1 = try vertex(&m, .{ -1, 0, 0 });
    const semi = try circleArc(&m, v0, v1, .{ .transit = .{ 0, 1, 0 } });
    const c = m.curve(semi);
    try testing.expect(base.near(c.front(), Vec3{ 1, 0, 0 }) and base.near(c.back(), Vec3{ -1, 0, 0 }));
    for (0..11) |i| {
        const p = c.subs(@as(f64, @floatFromInt(i)) / 10);
        try testing.expect(base.near(math.length(p), 1.0) and p[1] >= -1e-9);
    }
    const v2 = try vertex(&m, .{ 0, 1, 0 });
    const quarter = try circleArc(&m, v0, v2, .{ .tangent = .{ 0, 1, 0 } });
    for (0..11) |i| try testing.expect(base.near(math.length(m.curve(quarter).subs(@as(f64, @floatFromInt(i)) / 10)), 1.0));

    const o = try vertex(&m, .{ 0, 0, 0 });
    const e = try vertex(&m, .{ 3, 0, 0 });
    const bz = try bezier(&m, o, e, &.{ .{ 1, 1, 0 }, .{ 2, -1, 0 } });
    for (0..11) |i| {
        const t = @as(f64, @floatFromInt(i)) / 10;
        try testing.expect(base.near(m.curve(bz).subs(t), Vec3{ 3 * t, 6 * t * t * t - 9 * t * t + 3 * t, 0 }));
    }
}

test "建模：镜像——长方体对斜平面镜像后体积还是正的、不变，点落在反射的位置" {
    const tessellate = @import("../mesh/tessellate.zig");
    var m = Model.init(testing.allocator);
    defer m.deinit();
    var box = try @import("primitive.zig").cuboid(&m, .{ 1, 0, 0 }, .{ 3, 2, 1 });
    defer box.deinit(testing.allocator);
    var mb = try mirrored(&m, &box, .{ 0, 0, 0 }, .{ 1, 1, 0 });
    defer mb.deinit(testing.allocator);
    const v = (try tessellate.solidVolume(&m, &mb, 0.01)).?;
    try testing.expectApproxEqAbs(@as(f64, 4), v, 1e-9);
    // 对 x + y = 0 反射：(x, y, z) → (-y, -x, z)，所以点都在 x ∈ [-2, 0]、y ∈ [-3, -1]
    for (mb.shells.items[0].items) |f| {
        var it = m.faceEdges(f);
        while (it.next()) |e| {
            const p = m.point(m.front(e)).*;
            try testing.expect(p[0] > -2 - 1e-9 and p[0] < 1e-9 and p[1] > -3 - 1e-9 and p[1] < -1 + 1e-9);
        }
    }
}

test "建模：放样——方台（顶面起点错开、绕向相反也对得上）和圆台的体积等于公式，都朝外" {
    const tessellate = @import("../mesh/tessellate.zig");
    const primitive = @import("primitive.zig");
    var m = Model.init(testing.allocator);
    defer m.deinit();
    // 底 20×20（z = 0）、顶 10×10（z = 10，反着绕、从另一个角开始）
    var bottom = try primitive.rect(&m, .{ -10, -10 }, .{ 10, 10 }, geom.Plane.init(.{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }));
    defer bottom.deinit(testing.allocator);
    var top0 = try primitive.rect(&m, .{ -5, -5 }, .{ 5, 5 }, geom.Plane.init(.{ 0, 0, 10 }, .{ 0, 1, 10 }, .{ 1, 0, 10 }));
    defer top0.deinit(testing.allocator);
    var top: Wire = .empty;
    defer top.deinit(testing.allocator);
    try top.appendSlice(testing.allocator, top0.items[2..]);
    try top.appendSlice(testing.allocator, top0.items[0..2]);
    var frustum = try loft(&m, bottom.items, top.items);
    defer frustum.deinit(testing.allocator);
    const v = (try tessellate.solidVolume(&m, &frustum, 0.01)).?;
    try testing.expectApproxEqRel(10.0 / 3.0 * (400 + 100 + 200), v, 1e-9);
    // 圆台：半径 6 → 3，高 8（圆是两段圆弧）
    var c0 = try primitive.circle(&m, .{ 6, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2);
    defer c0.deinit(testing.allocator);
    var c1 = try primitive.circle(&m, .{ 3, 0, 8 }, .{ 0, 0, 8 }, .{ 0, 0, 1 }, 2);
    defer c1.deinit(testing.allocator);
    var frustum2 = try loft(&m, c0.items, c1.items);
    defer frustum2.deinit(testing.allocator);
    const vc = (try tessellate.solidVolume(&m, &frustum2, 0.005)).?;
    try testing.expectApproxEqRel(std.math.pi * 8.0 / 3.0 * (36 + 18 + 9), vc, 2e-3);
    try testing.expectError(error.NotSameNumberOfEdges, loft(&m, bottom.items, c1.items));
}

test "建模：同伦面和环之间的同伦" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const v0 = try vertex(&m, .{ 0, 0, 0 });
    const v1 = try vertex(&m, .{ 1, 0, 0 });
    const v2 = try vertex(&m, .{ 0, 1, 0 });
    const v3 = try vertex(&m, .{ 0, 1, 1 });
    const f = try homotopy(&m, try line(&m, v0, v1), try line(&m, v2, v3));
    var s = try m.orientedSurface(f);
    defer s.deinit(testing.allocator);
    for (0..11) |i| for (0..11) |j| {
        const u = @as(f64, @floatFromInt(i)) / 10;
        const v = @as(f64, @floatFromInt(j)) / 10;
        try testing.expect(base.near(s.subs(u, v), Vec3{ u * (1 - v), v, u * v }));
    };

    // 两个正方形段连起来
    var p: [6]VertexId = undefined;
    for (&p, [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 2, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 }, .{ 2, 1, 0 } }) |*x, q| x.* = try vertex(&m, q);
    var sh = try wireHomotopy(&m, &.{ try line(&m, p[0], p[1]), try line(&m, p[1], p[2]) }, &.{ try line(&m, p[3], p[4]), try line(&m, p[4], p[5]) });
    defer sh.deinit(testing.allocator);
    try testing.expectEqual(2, sh.items.len);
    var bd = try shell_ops.extractBoundaries(&m, sh.items);
    defer {
        for (bd.items) |*w| w.deinit(testing.allocator);
        bd.deinit(testing.allocator);
    }
    try testing.expectEqual(1, bd.items.len);
    try testing.expectEqual(6, bd.items[0].items.len);

    // 三棱管
    var q: [6]VertexId = undefined;
    for (&q, [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0.5, 0.5, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 1 }, .{ 0.5, 0.5, 1 } }) |*x, pt| x.* = try vertex(&m, pt);
    const w0 = [_]Edge{ try line(&m, q[0], q[1]), try line(&m, q[1], q[2]), try line(&m, q[2], q[0]) };
    const w1 = [_]Edge{ try line(&m, q[3], q[4]), try line(&m, q[4], q[5]), try line(&m, q[5], q[3]) };
    var tube = try wireHomotopy(&m, &w0, &w1);
    defer tube.deinit(testing.allocator);
    try testing.expectEqual(3, tube.items.len);
    var tb = try shell_ops.extractBoundaries(&m, tube.items);
    defer {
        for (tb.items) |*w| w.deinit(testing.allocator);
        tb.deinit(testing.allocator);
    }
    try testing.expectEqual(2, tb.items.len);
    try testing.expectError(error.NotSameNumberOfEdges, wireHomotopy(&m, w0[0..2], &w1));
}

test "建模：贴平面（圆盘的法线、不闭合 / 不共面时报错）" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const v = try vertex(&m, .{ 1, 0, 0 });
    var circ = try rsweep(&m, v, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 7.0, 2);
    defer circ.deinit(testing.allocator);
    const disk = try attachPlane(&m, &.{circ.items});
    var s = try m.orientedSurface(disk);
    defer s.deinit(testing.allocator);
    try testing.expect(base.near(s.normal(0.5, 0.5), Vec3{ 0, 1, 0 }));
    try testing.expect(try faceIsGeometricConsistent(&m, disk));

    var p: [4]VertexId = undefined;
    for (&p, [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } }) |*x, q| x.* = try vertex(&m, q);
    const e01 = try line(&m, p[0], p[1]);
    const e12 = try line(&m, p[1], p[2]);
    try testing.expectError(error.NotClosedWire, attachPlane(&m, &.{&.{ e01, e12 }}));
    try testing.expectError(error.WireNotInOnePlane, attachPlane(&m, &.{&.{ e01, e12, try line(&m, p[2], p[3]), try line(&m, p[3], p[0]) }}));
    _ = try attachPlane(&m, &.{&.{ e01, e12, try line(&m, p[2], p[0]) }});
}

test "建模：平移扫掠出立方体（面数、点的顺序、封闭、几何一致）" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const v = try vertex(&m, .{ 0, 0, 0 });
    const l = try tsweep(&m, v, .{ 1, 0, 0 });
    const sq = try tsweep(&m, l, .{ 0, 1, 0 });
    var cube = try tsweep(&m, sq, .{ 0, 0, 1 });
    defer cube.deinit(testing.allocator);
    const sh = cube.shells.items[0].items;
    try testing.expectEqual(6, sh.len);
    try testing.expectEqual(shell_ops.Condition.closed, try shell_ops.condition(&m, sh));
    try testing.expect(try shellIsGeometricConsistent(&m, sh));
    const want = [_][4]Vec3{
        .{ .{ 0, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 }, .{ 1, 0, 0 } },
        .{ .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 1 }, .{ 1, 1, 1 } },
        .{ .{ 0, 0, 1 }, .{ 1, 0, 1 }, .{ 1, 1, 1 }, .{ 0, 1, 1 } },
    };
    for ([_]usize{ 0, 3, 5 }, want) |fi, wv| {
        const b = m.boundary(sh[fi], 0);
        for (0..4) |k| try testing.expect(base.near(m.point(m.front(b.at(k))).*, wv[k]));
    }
    var solid = try shell_ops.makeSolid(&m, &.{sh});
    solid.deinit(testing.allocator);
}

test "建模：旋转扫掠出环面（封闭实体、每个面都在环面上）" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const v = try vertex(&m, .{ 3, 0, 0 });
    var circ = try rsweep(&m, v, .{ 2, 0, 0 }, .{ 0, 0, 1 }, std.math.tau, 2);
    defer circ.deinit(testing.allocator);
    var tor = try rsweep(&m, @as([]const Edge, circ.items), .{ 0, 0, 0 }, .{ 0, 1, 0 }, std.math.tau, 2);
    defer tor.deinit(testing.allocator);
    var solid = try shell_ops.makeSolid(&m, &.{tor.items});
    defer solid.deinit(testing.allocator);
    try testing.expect(try shellIsGeometricConsistent(&m, tor.items));
    for (tor.items) |f| {
        const s = m.surface(f);
        for (0..11) |i| for (0..11) |j| {
            const r = s.range();
            const u = r[0][0] + (r[0][1] - r[0][0]) * @as(f64, @floatFromInt(i)) / 10;
            const w = r[1][0] + (r[1][1] - r[1][0]) * @as(f64, @floatFromInt(j)) / 10;
            const p = s.subs(u, w);
            const tmp = @sqrt(p[0] * p[0] + p[2] * p[2]) - 2;
            try testing.expect(base.near(tmp * tmp + p[1] * p[1], 1.0));
        };
    }
}

test "建模：弯管（直管 + 弯头 + 直管，壳定向且几何一致）" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const gpa = testing.allocator;
    const v = try vertex(&m, .{ 1, 0, 4 });
    var circ = try rsweep(&m, v, .{ 2, 0, 4 }, .{ 0, 0, -1 }, std.math.tau, 2);
    defer circ.deinit(gpa);
    var pipe: Shell = .empty;
    defer pipe.deinit(gpa);
    var part1 = try tsweep(&m, @as([]const Edge, circ.items), .{ 0, 0, -4 });
    defer part1.deinit(gpa);
    try pipe.appendSlice(gpa, part1.items);
    var other = try otherBoundary(&m, pipe.items, circ.items);
    defer other.deinit(gpa);
    var bend = try rsweep(&m, @as([]const Edge, other.items), .{ 0, 0, 0 }, .{ 0, 1, 0 }, std.math.pi / 2.0, 2);
    defer bend.deinit(gpa);
    try pipe.appendSlice(gpa, bend.items);
    var other2 = try otherBoundary(&m, pipe.items, circ.items);
    defer other2.deinit(gpa);
    var part2 = try tsweep(&m, @as([]const Edge, other2.items), .{ -4, 0, 0 });
    defer part2.deinit(gpa);
    try pipe.appendSlice(gpa, part2.items);
    try testing.expectEqual(shell_ops.Condition.oriented, try shell_ops.condition(&m, pipe.items));
    try testing.expect(try shellIsGeometricConsistent(&m, pipe.items));
}

/// 壳的边界里不是 first 的那一个，反向（接着扫掠用）
fn otherBoundary(m: *Model, sh: []const Face, first: []const Edge) !Wire {
    var bd = try shell_ops.extractBoundaries(m, sh);
    defer {
        for (bd.items) |*w| w.deinit(m.gpa);
        bd.deinit(m.gpa);
    }
    for (bd.items) |w| {
        const same = for (w.items) |e| {
            if (e.sameAs(first[0])) break true;
        } else false;
        if (!same) return topo.wire.inverse(m.gpa, w.items);
    }
    return error.NotConnected;
}

test "建模：圆锥式旋转去掉退化的边（三角形的面，封闭）" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const v0 = try vertex(&m, .{ 0, 1, 0 });
    const v1 = try vertex(&m, .{ 0, 0, 1 });
    const v2 = try vertex(&m, .{ 0, 0, 0 });
    const w = [_]Edge{ try line(&m, v0, v1), try line(&m, v1, v2) };
    var cn = try cone(&m, &w, .{ 0, 1, 0 }, std.math.tau, 4);
    defer cn.deinit(testing.allocator);
    var irr = try rsweep(&m, @as([]const Edge, &w), .{ 0, 0, 0 }, .{ 0, 1, 0 }, std.math.tau, 4);
    defer irr.deinit(testing.allocator);
    for (0..4) |i| {
        try testing.expectEqual(3, m.boundary(cn.items[i * 2], 0).len());
        try testing.expectEqual(4, m.boundary(irr.items[i * 2], 0).len());
    }
    var solid = try shell_ops.makeSolid(&m, &.{cn.items});
    solid.deinit(testing.allocator);
}

test "建模：部分环体（正 / 反角度的旋转扫掠，面的朝向和边界绕向都对）" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const v = try vertex(&m, .{ 0.5, 0, 0 });
    var w = try rsweep(&m, v, .{ 0.75, 0, 0 }, .{ 0, 1, 0 }, 7.0, 2);
    defer w.deinit(testing.allocator);
    const face = try attachPlane(&m, &.{w.items});
    for ([_]f64{ 2, 5, -2, -5 }, [_]usize{ 1, 2, 1, 2 }) |angle, div| {
        var tor = try rsweep(&m, face, .{ 0, 0, 0 }, .{ 0, 0, 1 }, angle, div);
        defer tor.deinit(testing.allocator);
        const sh = tor.shells.items[0].items;
        try testing.expect(try shellIsGeometricConsistent(&m, sh));
        try testing.expectEqual(shell_ops.Condition.closed, try shell_ops.condition(&m, sh));
        const sgn: f64 = if (angle > 0) 1 else -1;
        for (sh) |f| {
            var s = try m.orientedSurface(f);
            defer s.deinit(testing.allocator);
            // 边界在参数域里逆时针
            var area: f64 = 0;
            var prev: ?[2]f64 = null;
            for (0..m.boundaryCount(f)) |bi| {
                const b = m.boundary(f, bi);
                for (0..b.len()) |k| {
                    var c = try m.orientedCurve(b.at(k));
                    defer c.deinit(testing.allocator);
                    const r = c.range();
                    for ([_]f64{ r[0], (r[0] + r[1]) / 2, r[1] }) |t| {
                        const uv = s.searchParameter(c.subs(t), .none, 100).?;
                        if (prev) |p| area += (p[0] + uv[0]) * (uv[1] - p[1]);
                        prev = uv;
                    }
                }
            }
            try testing.expect(area > 0);
            if (s == .revolved) {
                const rr = s.range();
                const u = (rr[0][0] + rr[0][1]) / 2;
                const vv = (rr[1][0] + rr[1][1]) / 2;
                const p = s.subs(u, vv);
                const q = base.mulS(math.normalize(Vec3{ p[0], p[1], 0 }), 0.75);
                try testing.expect(base.near(base.mulS(math.normalize(p - q), sgn), s.normal(u, vv)));
            }
        }
    }
}
