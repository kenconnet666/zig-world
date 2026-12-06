//! STEP 读入：把文件里的 MANIFOLD_SOLID_BREP / BREP_WITH_VOIDS 读成 Model 里的实体（每个一个），长度换成毫米。
//! 认识的实体：
//! - 几何：CARTESIAN_POINT、DIRECTION、VECTOR、AXIS1/AXIS2_PLACEMENT_3D；LINE、CIRCLE、B_SPLINE_CURVE_WITH_KNOTS（含有理的复合实例）、
//!   POLYLINE、SURFACE_CURVE / SEAM_CURVE（取三维曲线）；PLANE、CYLINDRICAL / CONICAL / SPHERICAL / TOROIDAL_SURFACE、
//!   SURFACE_OF_REVOLUTION、SURFACE_OF_LINEAR_EXTRUSION、B_SPLINE_SURFACE_WITH_KNOTS（含有理的）；
//! - 拓扑：VERTEX_POINT、EDGE_CURVE、ORIENTED_EDGE、EDGE_LOOP、FACE_BOUND / FACE_OUTER_BOUND、ADVANCED_FACE / FACE_SURFACE、
//!   CLOSED_SHELL / OPEN_SHELL；单位按 LENGTH_UNIT（SI 的前缀、英寸、英尺）。
//! 和这边表示的差别怎么处理（自己定的）：
//! - 这边的边的曲线要正好从起点到终点：直线、圆按两个端点重新造（圆弧是精确 NURBS），B 样条按端点的参数切出来；
//!   EDGE_CURVE 的 same_sense 是假时反过来；
//! - 平面、直线母线的参数范围是 [0, 1]：按面边界上的采样点定大小（平面的原点放在边界投影的角上、轴的长度是边界的范围）；
//! - 面的朝向：这边的曲面法向和 STEP 的定义（圆柱面朝外……）在边界的一个点上比，反了的话面的 reversed 再翻一次；
//!   环按 FACE_BOUND 的方向取向后，绕面的法向逆时针，存的时候按面的朝向存（同 write.zig）；
//! - 只有顶点环（VERTEX_LOOP）的面（OpenCascade 的整球）这边表示不了：整个壳只有这一个球面时换成 primitive.sphere，
//!   否则这个实体跳过、说明里写原因。
//! - 读完每个实体用 ops.heal 切开闭合边、给没有接缝的周期面补接缝。
//! 读不了的实体（不认识的曲面、切不出的边）跳过，说明里写原因，别的照常读。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const model = @import("../model/root.zig");
const part21 = @import("part21.zig");
const heal = @import("../ops/heal.zig");
const base = geom.base;
const Curve = geom.Curve;
const Surface = geom.Surface;
const Model = model.Model;
const Edge = topo.Edge;
const Face = topo.Face;
const Wire = topo.Wire;
const Shell = topo.Shell;
const Solid = topo.Solid;
const Vec3 = @Vector(3, f64);
const Vec4 = @Vector(4, f64);
const sweep = model.sweep;
const Instance = part21.Instance;
const Record = part21.Record;
const Param = part21.Param;

pub const Imported = struct { name: []const u8, solid: Solid };

pub const Result = struct {
    /// 名字在 arena 里
    arena: std.heap.ArenaAllocator,
    bodies: std.ArrayList(Imported) = .empty,
    /// 跳过的东西和原因（给人看的）
    notes: std.ArrayList([]const u8) = .empty,

    pub fn deinit(r: *Result, gpa: Allocator) void {
        for (r.bodies.items) |*b| b.solid.deinit(gpa);
        r.bodies.deinit(gpa);
        r.arena.deinit();
    }
};

pub const Error = error{
    /// 引用的编号没有定义、实体的参数不对
    BadEntity,
    /// 认识不了的几何（ELLIPSE 之类）或拓扑（只有顶点环的面）
    Unsupported,
    /// 边的端点不在它的曲线上
    EdgeTrim,
} || part21.Error || geom.Error || topo.Error || model.Error;

/// 读整个文件；实体放进 m（用 m.gpa 分配）
pub fn read(m: *Model, text: []const u8) !Result {
    const gpa = m.gpa;
    var res: Result = .{ .arena = .init(gpa) };
    errdefer res.deinit(gpa);
    var file_arena: std.heap.ArenaAllocator = .init(gpa);
    defer file_arena.deinit();
    var diag: part21.Diagnostic = .{};
    const file = try part21.parse(file_arena.allocator(), text, &diag);
    var r: Reader = .{ .m = m, .file = &file, .a = file_arena.allocator() };
    defer r.vertices.deinit(gpa);
    defer r.edges.deinit(gpa);
    r.scale = r.lengthScale();
    const ra = res.arena.allocator();
    var count: usize = 0;
    for (file.order.items) |id| {
        const inst = file.get(id).?;
        const brep = inst.record("MANIFOLD_SOLID_BREP") orelse inst.record("BREP_WITH_VOIDS") orelse continue;
        count += 1;
        const given = if (brep.param(0) == .string) brep.param(0).string else "";
        const name = try ra.dupe(u8, if (given.len > 0) given else try ra.print("solid{d}", .{count}));
        var solid = r.solid(brep) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => {
                try res.notes.append(ra, try ra.print("实体「{s}」（#{d}）读不了：{t}{s}{s}", .{ name, id, err, if (r.why.len > 0) "，" else "", r.why }));
                r.why = "";
                continue;
            },
        };
        errdefer solid.deinit(gpa);
        // 别的 CAD 的闭合边（整圆）、没有接缝的周期面：按这边的规矩修一下（ops.heal）
        for (solid.shells.items) |sh| {
            _ = try heal.splitClosedEdges(m, sh.items);
            _ = try heal.splitClosedFaces(m, sh.items);
        }
        try res.bodies.append(gpa, .{ .name = name, .solid = solid });
    }
    return res;
}

const Reader = struct {
    m: *Model,
    file: *const part21.File,
    /// 临时的（采样点、说明）
    a: Allocator,
    /// 文件的长度单位换成毫米乘的数
    scale: f64 = 1,
    vertices: std.AutoHashMapUnmanaged(u64, topo.VertexId) = .empty,
    edges: std.AutoHashMapUnmanaged(u64, Edge) = .empty,
    /// 最近一次读不了的原因（实体名）
    why: []const u8 = "",

    fn fail(r: *Reader, comptime fmt: []const u8, args: anytype, err: Error) Error {
        r.why = r.a.print(fmt, args) catch "";
        return err;
    }

    fn get(r: *Reader, id: ?u64) Error!Instance {
        return r.file.get(id orelse return error.BadEntity) orelse r.fail("引用的 #{d} 没有定义", .{id.?}, error.BadEntity);
    }

    /// 实例的那一段（简单实例就是它本身）
    fn rec(r: *Reader, id: ?u64, comptime names: []const []const u8) Error!struct { inst: Instance, r: Record, which: usize } {
        const inst = try r.get(id);
        inline for (names, 0..) |n, i| if (inst.record(n)) |x| return .{ .inst = inst, .r = x, .which = i };
        return r.fail("#{d} 是 {s}，这里要 {s}", .{ inst.id, inst.first().name, names[0] }, error.Unsupported);
    }

    // ─── 单位 ───

    fn lengthScale(r: *Reader) f64 {
        for (r.file.order.items) |id| {
            const inst = r.file.get(id).?;
            if (!inst.is("LENGTH_UNIT")) continue;
            if (inst.record("SI_UNIT")) |si| {
                const prefix = si.param(0);
                if (prefix != .enumeration) return 1000; // 米
                const table = .{ .{ "MILLI", 1.0 }, .{ "CENTI", 10.0 }, .{ "DECI", 100.0 }, .{ "MICRO", 1e-3 }, .{ "KILO", 1e6 } };
                inline for (table) |t| if (std.mem.eql(u8, prefix.enumeration, t[0])) return t[1];
                return 1;
            }
            if (inst.record("CONVERSION_BASED_UNIT")) |cb| {
                const n = if (cb.param(0) == .string) cb.param(0).string else "";
                if (std.ascii.eqlIgnoreCase(n, "INCH")) return 25.4;
                if (std.ascii.eqlIgnoreCase(n, "FOOT")) return 304.8;
            }
            return 1;
        }
        return 1;
    }

    // ─── 几何的零件 ───

    fn triple(r: *Reader, p: Param, scale: f64) Error!Vec3 {
        const xs = p.items();
        if (xs.len < 2) return error.BadEntity;
        var v: [3]f64 = .{ 0, 0, 0 };
        for (0..@min(3, xs.len)) |k| v[k] = (xs[k].number() orelse return error.BadEntity) * scale;
        _ = r;
        return v;
    }

    fn point(r: *Reader, id: ?u64) Error!Vec3 {
        const x = try r.rec(id, &.{"CARTESIAN_POINT"});
        return r.triple(x.r.param(1), r.scale);
    }

    fn direction(r: *Reader, id: ?u64) Error!Vec3 {
        const x = try r.rec(id, &.{"DIRECTION"});
        return math.normalize(try r.triple(x.r.param(1), 1));
    }

    /// VECTOR：方向 × 长度（长度按单位换算）
    fn vector(r: *Reader, id: ?u64) Error!Vec3 {
        const x = try r.rec(id, &.{"VECTOR"});
        return base.mulS(try r.direction(x.r.param(1).reference()), (x.r.param(2).number() orelse return error.BadEntity) * r.scale);
    }

    const Frame = struct { o: Vec3, x: Vec3, y: Vec3, z: Vec3 };

    fn axis2(r: *Reader, id: ?u64) Error!Frame {
        const x = try r.rec(id, &.{"AXIS2_PLACEMENT_3D"});
        const o = try r.point(x.r.param(1).reference());
        const z: Vec3 = if (x.r.param(2).reference()) |d| try r.direction(d) else .{ 0, 0, 1 };
        var xd: Vec3 = if (x.r.param(3).reference()) |d| try r.direction(d) else .{ 1, 0, 0 };
        // x 轴正交化（不平行于 z）
        xd = xd - base.mulS(z, @reduce(.Add, xd * z));
        if (math.length(xd) < 1e-12) xd = perpendicular(z);
        xd = math.normalize(xd);
        return .{ .o = o, .x = xd, .y = math.cross(z, xd), .z = z };
    }

    // ─── 曲线 ───

    /// STEP 曲线的几何（还没按边的端点切）
    const Geo = union(enum) {
        line: struct { p: Vec3, d: Vec3 },
        circle: struct { f: Frame, r: f64 },
        curve: Curve,

        fn deinit(g: *Geo, gpa: Allocator) void {
            if (g.* == .curve) g.curve.deinit(gpa);
        }
    };

    fn curveGeo(r: *Reader, id: ?u64) Error!Geo {
        const gpa = r.m.gpa;
        const inst = try r.get(id);
        if (inst.record("SURFACE_CURVE") orelse inst.record("SEAM_CURVE")) |sc| return r.curveGeo(sc.param(1).reference());
        if (inst.record("LINE")) |l| return .{ .line = .{ .p = try r.point(l.param(1).reference()), .d = try r.vector(l.param(2).reference()) } };
        if (inst.record("CIRCLE")) |c| return .{ .circle = .{ .f = try r.axis2(c.param(1).reference()), .r = (c.param(2).number() orelse return error.BadEntity) * r.scale } };
        if (inst.record("POLYLINE")) |pl| {
            var pts: std.ArrayList(Vec3) = .empty;
            for (pl.param(1).items()) |p| try pts.append(r.a, try r.point(p.reference()));
            return .{ .curve = .{ .polyline = try geom.geometry.Polyline.fromSlice(gpa, pts.items) } };
        }
        if (inst.record("B_SPLINE_CURVE_WITH_KNOTS")) |kw| {
            // 简单实例：('', 次数, 控制点, 形式, 闭合, 自交, 重数, 节点, 节点类型)；复合实例：次数和控制点在 B_SPLINE_CURVE 里
            const bc = inst.record("B_SPLINE_CURVE");
            const deg_p, const pts_p, const mult_p, const knot_p = if (bc) |b| .{ b.param(0), b.param(1), kw.param(0), kw.param(1) } else .{ kw.param(1), kw.param(2), kw.param(6), kw.param(7) };
            _ = deg_p;
            const knots = try r.knotVector(mult_p, knot_p);
            var pts: std.ArrayList(Vec3) = .empty;
            for (pts_p.items()) |p| try pts.append(r.a, try r.point(p.reference()));
            if (inst.record("RATIONAL_B_SPLINE_CURVE")) |rat| {
                const ws = rat.param(0).items();
                if (ws.len != pts.items.len) return error.BadEntity;
                const h = try r.a.alloc(Vec4, pts.items.len);
                for (h, pts.items, ws) |*x, p, wt| {
                    const w = wt.number() orelse return error.BadEntity;
                    x.* = base.fromPoint(p, w);
                }
                return .{ .curve = .{ .nurbs = try geom.geometry.Nurbs.fromSlices(gpa, knots, h) } };
            }
            return .{ .curve = .{ .bspline = try geom.geometry.BSpline.fromSlices(gpa, knots, pts.items) } };
        }
        return r.fail("曲线 #{d} 是 {s}（不认识）", .{ inst.id, inst.first().name }, error.Unsupported);
    }

    /// 重数 + 节点 → 展开的节点列表
    fn knotVector(r: *Reader, mults: Param, knots: Param) Error![]f64 {
        var out: std.ArrayList(f64) = .empty;
        const ms = mults.items();
        const ks = knots.items();
        if (ms.len != ks.len) return error.BadEntity;
        for (ms, ks) |mp, kp| {
            const n: usize = @intFromFloat(mp.number() orelse return error.BadEntity);
            try out.appendNTimes(r.a, kp.number() orelse return error.BadEntity, n);
        }
        return out.items;
    }

    // ─── 拓扑 ───

    fn vertex(r: *Reader, id: ?u64) Error!topo.VertexId {
        const key = id orelse return error.BadEntity;
        if (r.vertices.get(key)) |v| return v;
        const x = try r.rec(id, &.{"VERTEX_POINT"});
        const v = try r.m.addVertex(try r.point(x.r.param(1).reference()));
        try r.vertices.put(r.m.gpa, key, v);
        return v;
    }

    /// EDGE_CURVE → 这边的边（曲线从起点到终点）
    fn edge(r: *Reader, id: ?u64) Error!Edge {
        const key = id orelse return error.BadEntity;
        if (r.edges.get(key)) |e| return e;
        const gpa = r.m.gpa;
        const x = try r.rec(id, &.{"EDGE_CURVE"});
        const v0 = try r.vertex(x.r.param(1).reference());
        const v1 = try r.vertex(x.r.param(2).reference());
        const same = x.r.param(4).boolean() orelse true;
        const p0 = r.m.point(v0).*;
        const p1 = r.m.point(v1).*;
        var g = try r.curveGeo(x.r.param(3).reference());
        defer g.deinit(gpa);
        const closed = v0.eql(v1);
        var c: Curve = switch (g) {
            .line => .{ .line = .{ .p0 = p0, .p1 = p1 } },
            .circle => |ci| try arc(gpa, ci.f, p0, p1, same, closed),
            .curve => |*cv| blk: {
                const out = try trim(gpa, cv, p0, p1, same, closed) orelse return r.fail("边 #{d} 的端点不在曲线上", .{key}, error.EdgeTrim);
                break :blk out;
            },
        };
        errdefer c.deinit(gpa);
        const e = if (closed) try r.m.addEdgeUnchecked(v0, v1, c) else try r.m.addEdge(v0, v1, c);
        try r.edges.put(gpa, key, e);
        return e;
    }

    /// EDGE_LOOP → 环（ORIENTED_EDGE 的方向）
    fn loop(r: *Reader, id: ?u64) Error!?Wire {
        const inst = try r.get(id);
        if (inst.is("VERTEX_LOOP")) return null;
        const l = inst.record("EDGE_LOOP") orelse return r.fail("#{d} 是 {s}，这里要 EDGE_LOOP", .{ inst.id, inst.first().name }, error.Unsupported);
        var w: Wire = .empty;
        errdefer w.deinit(r.m.gpa);
        for (l.param(1).items()) |p| {
            const oe = try r.rec(p.reference(), &.{"ORIENTED_EDGE"});
            const e = try r.edge(oe.r.param(3).reference());
            try w.append(r.m.gpa, if (oe.r.param(4).boolean() orelse true) e else e.inverse());
        }
        return w;
    }

    /// ADVANCED_FACE / FACE_SURFACE → 面（只有顶点环的面返回 null）
    fn face(r: *Reader, id: ?u64) Error!?Face {
        const gpa = r.m.gpa;
        const x = try r.rec(id, &.{ "ADVANCED_FACE", "FACE_SURFACE" });
        var wires: std.ArrayList(Wire) = .empty;
        defer {
            for (wires.items) |*w| w.deinit(gpa);
            wires.deinit(gpa);
        }
        for (x.r.param(1).items()) |bp| {
            const b = try r.rec(bp.reference(), &.{ "FACE_OUTER_BOUND", "FACE_BOUND" });
            var w = (try r.loop(b.r.param(1).reference())) orelse continue;
            if (!(b.r.param(2).boolean() orelse true)) {
                const inv = try topo.wire.inverse(gpa, w.items);
                w.deinit(gpa);
                w = inv;
            }
            try wires.append(gpa, w);
        }
        if (wires.items.len == 0) return null;
        // 边界上的采样点：定平面、母线的大小，比法向
        var samples: std.ArrayList(Vec3) = .empty;
        for (wires.items) |w| for (w.items) |e| {
            const c = r.m.curve(e);
            const cr = c.range();
            // 两头都取：只取起点时两条边都以某个顶点结尾就采不到它（碰轴的端面采不到极点、母线不到轴：实际碰到）
            for (0..9) |k| try samples.append(r.a, c.subs(cr[0] + (cr[1] - cr[0]) * @as(f64, @floatFromInt(k)) / 8));
        };
        var s = try r.surface(x.r.param(2).reference(), samples.items);
        errdefer s.surface.deinit(gpa);
        const same = x.r.param(3).boolean() orelse true;
        const reversed = same == s.flip;
        if (reversed) for (wires.items) |*w| topo.wire.invert(w);
        const views = try r.a.alloc([]const Edge, wires.items.len);
        for (wires.items, views) |w, *v| v.* = w.items;
        const f = try r.m.addFaceUnchecked(views, s.surface);
        return .{ .id = f.id, .reversed = reversed };
    }

    fn shell(r: *Reader, id: ?u64) Error!Shell {
        const gpa = r.m.gpa;
        const x = try r.rec(id, &.{ "CLOSED_SHELL", "OPEN_SHELL" });
        var out: Shell = .empty;
        errdefer out.deinit(gpa);
        const faces = x.r.param(1).items();
        for (faces) |fp| {
            if (try r.face(fp.reference())) |f| {
                try out.append(gpa, f);
                continue;
            }
            // 只有顶点环的面：整个壳只有一个球面时换成这边的球
            const fr = try r.rec(fp.reference(), &.{ "ADVANCED_FACE", "FACE_SURFACE" });
            const srf = try r.get(fr.r.param(2).reference());
            if (faces.len == 1) if (srf.record("SPHERICAL_SURFACE")) |sph| {
                const fm = try r.axis2(sph.param(1).reference());
                var ball = try model.primitive.sphere(r.m, fm.o, (sph.param(2).number() orelse return error.BadEntity) * r.scale);
                defer ball.deinit(gpa);
                const same = fr.r.param(3).boolean() orelse true;
                for (ball.shells.items[0].items) |bf| try out.append(gpa, if (same) bf else bf.inverse());
                continue;
            };
            return r.fail("面 #{d} 只有顶点环（{s} 的整个闭合面）", .{ fp.reference() orelse 0, srf.first().name }, error.Unsupported);
        }
        return out;
    }

    fn solid(r: *Reader, brep: Record) Error!Solid {
        const gpa = r.m.gpa;
        var out: Solid = .{};
        errdefer out.deinit(gpa);
        try out.shells.append(gpa, try r.shell(brep.param(1).reference()));
        // BREP_WITH_VOIDS 的空腔：ORIENTED_CLOSED_SHELL（方向是假时面都反过来）
        if (std.mem.eql(u8, brep.name, "BREP_WITH_VOIDS")) for (brep.param(2).items()) |vp| {
            const oc = try r.rec(vp.reference(), &.{"ORIENTED_CLOSED_SHELL"});
            var sh = try r.shell(oc.r.param(2).reference());
            if (!(oc.r.param(3).boolean() orelse true)) for (sh.items) |*f| {
                f.* = f.inverse();
            };
            out.shells.append(gpa, sh) catch |e| {
                sh.deinit(gpa);
                return e;
            };
        };
        return out;
    }

    // ─── 曲面 ───

    const Made = struct {
        surface: Surface,
        /// 这边的曲面法向和 STEP 定义的法向相反
        flip: bool,
    };

    /// 曲面；samples 是面边界上的点（定大小、比法向）
    fn surface(r: *Reader, id: ?u64, samples: []const Vec3) Error!Made {
        const gpa = r.m.gpa;
        const inst = try r.get(id);
        const ref = samples[0];
        if (inst.record("PLANE")) |pl| {
            const f = try r.axis2(pl.param(1).reference());
            // 原点放在边界投影的角上、两轴的长度是范围（参数 [0, 1]² 盖住整个面）
            var lo: [2]f64 = .{ std.math.inf(f64), std.math.inf(f64) };
            var hi: [2]f64 = .{ -std.math.inf(f64), -std.math.inf(f64) };
            for (samples) |p| {
                const uv: [2]f64 = .{ @reduce(.Add, (p - f.o) * f.x), @reduce(.Add, (p - f.o) * f.y) };
                for (0..2) |k| {
                    lo[k] = @min(lo[k], uv[k]);
                    hi[k] = @max(hi[k], uv[k]);
                }
            }
            const su = @max(hi[0] - lo[0], 1e-3);
            const sv = @max(hi[1] - lo[1], 1e-3);
            const o = f.o + base.mulS(f.x, lo[0]) + base.mulS(f.y, lo[1]);
            return .{ .surface = .{ .plane = geom.Plane.init(o, o + base.mulS(f.x, su), o + base.mulS(f.y, sv)) }, .flip = false };
        }
        if (inst.record("CYLINDRICAL_SURFACE") orelse inst.record("CONICAL_SURFACE")) |cs| {
            const f = try r.axis2(cs.param(1).reference());
            const rad = (cs.param(2).number() orelse return error.BadEntity) * r.scale;
            const tan: f64 = if (std.mem.eql(u8, cs.name, "CONICAL_SURFACE")) @tan(cs.param(3).number() orelse return error.BadEntity) else 0;
            // 母线：轴向范围按边界（两头各放一点余量）
            var lo = std.math.inf(f64);
            var hi = -std.math.inf(f64);
            for (samples) |p| {
                const h = @reduce(.Add, (p - f.o) * f.z);
                lo = @min(lo, h);
                hi = @max(hi, h);
            }
            // 余量不越过锥顶（顶点在面里的圆锥）
            const pad = @max((hi - lo) * 0.01, 1e-3);
            const tol = 1e-6 * @max(1, hi - lo);
            if (@abs(rad + tan * lo) > tol) lo -= pad;
            if (@abs(rad + tan * hi) > tol) hi += pad;
            const at = struct {
                fn of(fr: Frame, rr: f64, t: f64, h: f64) Vec3 {
                    return fr.o + base.mulS(fr.x, rr + h * t) + base.mulS(fr.z, h);
                }
            }.of;
            const line: Curve = .{ .line = .{ .p0 = at(f, rad, tan, lo), .p1 = at(f, rad, tan, hi) } };
            const s: Surface = .{ .revolved = .init(geom.Revolved(Curve).init(line, f.o, f.z)) };
            // STEP 的法向：朝外（圆锥带一点轴向：径向 - tan α · 轴）
            const radial = radialDir(f, ref);
            return .{ .surface = s, .flip = !sameNormal(&s, ref, radial - base.mulS(f.z, tan)) };
        }
        if (inst.record("SPHERICAL_SURFACE")) |ss| {
            const f = try r.axis2(ss.param(1).reference());
            const rad = (ss.param(2).number() orelse return error.BadEntity) * r.scale;
            // 母线：南极到北极的半圆（在 x-z 平面里，绕 -y 转 π 经过 +x），绕 z 轴转
            const half = try sweep.arcCurve(gpa, f.o - base.mulS(f.z, rad), f.o, -f.y, std.math.pi);
            const s: Surface = .{ .revolved = .init(geom.Revolved(Curve).init(half, f.o, f.z)) };
            return .{ .surface = s, .flip = !sameNormal(&s, ref, ref - f.o) };
        }
        if (inst.record("TOROIDAL_SURFACE")) |ts| {
            const f = try r.axis2(ts.param(1).reference());
            const big = (ts.param(2).number() orelse return error.BadEntity) * r.scale;
            const small = (ts.param(3).number() orelse return error.BadEntity) * r.scale;
            const c1 = f.o + base.mulS(f.x, big);
            const tube = try sweep.arcCurve(gpa, c1 + base.mulS(f.x, small), c1, -f.y, 2 * std.math.pi);
            const s: Surface = .{ .revolved = .init(geom.Revolved(Curve).init(tube, f.o, f.z)) };
            // STEP 的法向：从管子中心朝外
            const tc = f.o + base.mulS(radialDir(f, ref), big);
            return .{ .surface = s, .flip = !sameNormal(&s, ref, ref - tc) };
        }
        if (inst.record("SURFACE_OF_REVOLUTION")) |sr| {
            const ax = try r.rec(sr.param(2).reference(), &.{"AXIS1_PLACEMENT"});
            const ao = try r.point(ax.r.param(1).reference());
            const az: Vec3 = if (ax.r.param(2).reference()) |d| try r.direction(d) else .{ 0, 0, 1 };
            var g = try r.curveGeo(sr.param(1).reference());
            defer g.deinit(gpa);
            var profile: Curve = switch (g) {
                .line => |l| blk: {
                    // 无限长的直线：按边界（转回母线所在的平面）定范围
                    // 母线所在的半平面：取直线上离轴远的一点（直线的起点可能就在轴上，那里的径向是任意的：实际碰到）
                    const radial0 = profileRadial(ao, az, if (axisDistance(ao, az, l.p) >= axisDistance(ao, az, l.p + l.d)) l.p else l.p + l.d);
                    var lo = std.math.inf(f64);
                    var hi = -std.math.inf(f64);
                    for (samples) |p| {
                        const h = @reduce(.Add, (p - ao) * az);
                        const rr = math.length((p - ao) - base.mulS(az, h));
                        const q = ao + base.mulS(az, h) + base.mulS(radial0, rr);
                        const t = @reduce(.Add, (q - l.p) * l.d) / @reduce(.Add, l.d * l.d);
                        lo = @min(lo, t);
                        hi = @max(hi, t);
                    }
                    // 两头各放一点余量，但落在轴上的一头不放：母线穿过轴时轴上的点跑到参数范围里面，轴两侧同一个点有两组参数，
                    // 碰轴的端面网格化失败（液压缸筒导出再读回时碰到）
                    const pad = @max((hi - lo) * 0.01, 1e-6);
                    const len = @max(1, (hi - lo) * math.length(l.d));
                    const onAxis = struct {
                        fn f(p: Vec3, o: Vec3, z: Vec3, scale: f64) bool {
                            return math.length(math.cross(z, p - o)) < 1e-6 * scale;
                        }
                    }.f;
                    const lo2 = if (onAxis(l.p + base.mulS(l.d, lo), ao, math.normalize(az), len)) lo else lo - pad;
                    const hi2 = if (onAxis(l.p + base.mulS(l.d, hi), ao, math.normalize(az), len)) hi else hi + pad;
                    break :blk .{ .line = .{ .p0 = l.p + base.mulS(l.d, lo2), .p1 = l.p + base.mulS(l.d, hi2) } };
                },
                .circle => |ci| try sweep.arcCurve(gpa, ci.f.o + base.mulS(ci.f.x, ci.r), ci.f.o, ci.f.z, 2 * std.math.pi),
                .curve => |cv| try cv.clone(gpa),
            };
            errdefer profile.deinit(gpa);
            const s: Surface = .{ .revolved = .init(geom.Revolved(Curve).init(profile, ao, az)) };
            // STEP 的法向：(轴 × (点 - 轴上的点)) × 母线切向（这边曲面在那点沿母线的导数）。
            // 参考点取离轴最远的边界点：极点上这个法向是零（球的面一半朝向判反过：实际碰到）
            var far = ref;
            for (samples) |p| {
                if (math.length(math.cross(az, p - ao)) > math.length(math.cross(az, far - ao))) far = p;
            }
            const uv = s.searchParameter(far, .none, 100) orelse s.searchNearestParameter(far, .none, 100) orelse return r.fail("旋转面 #{d} 上找不到边界点", .{inst.id}, error.Unsupported);
            const n_step = math.cross(math.cross(az, far - ao), s.uder(uv[0], uv[1]));
            return .{ .surface = s, .flip = @reduce(.Add, n_step * s.normal(uv[0], uv[1])) < 0 };
        }
        if (inst.record("SURFACE_OF_LINEAR_EXTRUSION")) |se| {
            var g = try r.curveGeo(se.param(1).reference());
            defer g.deinit(gpa);
            const v = try r.vector(se.param(2).reference());
            var c: Curve = switch (g) {
                .curve => |cv| try cv.clone(gpa),
                .circle => |ci| try sweep.arcCurve(gpa, ci.f.o + base.mulS(ci.f.x, ci.r), ci.f.o, ci.f.z, 2 * std.math.pi),
                .line => return r.fail("直线拉伸的面 #{d}（应该写成平面）", .{inst.id}, error.Unsupported),
            };
            defer c.deinit(gpa);
            // 拉伸的范围按边界沿 v 的投影
            var lo = std.math.inf(f64);
            var hi = -std.math.inf(f64);
            const c0 = c.front();
            for (samples) |p| {
                const t = @reduce(.Add, (p - c0) * v) / @reduce(.Add, v * v);
                lo = @min(lo, t);
                hi = @max(hi, t);
            }
            c.transformBy(math.Mat3x4d.translation(base.mulS(v, lo)));
            const s = try sweep.extrudedSurface(gpa, &c, base.mulS(v, @max(hi - lo, 1e-6)));
            // STEP 的法向：曲线切向 × 拉伸方向；这边的直纹面同样是 (曲线, 拉伸) 的参数，法向同向
            return .{ .surface = s, .flip = false };
        }
        if (inst.record("B_SPLINE_SURFACE_WITH_KNOTS")) |kw| {
            const bs = inst.record("B_SPLINE_SURFACE");
            // 简单实例：('', u 次数, v 次数, 控制点, 形式, u 闭, v 闭, 自交, u 重数, v 重数, u 节点, v 节点, 类型)
            const pts_p, const um, const vm, const uk, const vk = if (bs) |b| .{ b.param(2), kw.param(0), kw.param(1), kw.param(2), kw.param(3) } else .{ kw.param(3), kw.param(8), kw.param(9), kw.param(10), kw.param(11) };
            const uknots = try r.knotVector(um, uk);
            const vknots = try r.knotVector(vm, vk);
            const rows_p = pts_p.items();
            const rational = inst.record("RATIONAL_B_SPLINE_SURFACE");
            const wrows = if (rational) |rat| rat.param(0).items() else &[_]Param{};
            if (rational != null) {
                const rows = try r.a.alloc([]const Vec4, rows_p.len);
                for (rows, rows_p, 0..) |*row, rp, i| {
                    const ps = rp.items();
                    const ws = if (i < wrows.len) wrows[i].items() else &[_]Param{};
                    if (ws.len != ps.len) return error.BadEntity;
                    const out = try r.a.alloc(Vec4, ps.len);
                    for (out, ps, ws) |*h, p, w| h.* = base.fromPoint(try r.point(p.reference()), w.number() orelse return error.BadEntity);
                    row.* = out;
                }
                return .{ .surface = .{ .nurbs = .{ .bsp = try geom.BSplineSurface(Vec4).fromSlices(gpa, uknots, vknots, rows) } }, .flip = false };
            }
            const rows = try r.a.alloc([]const Vec3, rows_p.len);
            for (rows, rows_p) |*row, rp| {
                const ps = rp.items();
                const out = try r.a.alloc(Vec3, ps.len);
                for (out, ps) |*q, p| q.* = try r.point(p.reference());
                row.* = out;
            }
            return .{ .surface = .{ .bspline = try geom.BSplineSurface(Vec3).fromSlices(gpa, uknots, vknots, rows) }, .flip = false };
        }
        return r.fail("曲面 #{d} 是 {s}（不认识）", .{ inst.id, inst.first().name }, error.Unsupported);
    }
};

/// 圆上从 p0 到 p1 的弧（same 为真时绕 z 逆时针，否则顺时针）；闭合的是整圆
fn arc(gpa: Allocator, f: Reader.Frame, p0: Vec3, p1: Vec3, same: bool, closed: bool) !Curve {
    const angle = struct {
        fn of(fr: Reader.Frame, p: Vec3) f64 {
            return std.math.atan2(@reduce(.Add, (p - fr.o) * fr.y), @reduce(.Add, (p - fr.o) * fr.x));
        }
    }.of;
    const a0 = angle(f, p0);
    const a1 = angle(f, p1);
    var sweep_angle = if (same) a1 - a0 else a0 - a1;
    while (sweep_angle <= 1e-9) sweep_angle += 2 * std.math.pi;
    if (closed) sweep_angle = 2 * std.math.pi;
    return sweep.arcCurve(gpa, p0, f.o, if (same) f.z else -f.z, sweep_angle);
}

/// B 样条 / NURBS / 折线按端点的参数切出 [p0, p1]（same 为假时切 [p1, p0] 再反过来）；端点不在曲线上时 null
fn trim(gpa: Allocator, src: *const Curve, p0: Vec3, p1: Vec3, same: bool, closed: bool) !?Curve {
    var c = try src.clone(gpa);
    errdefer c.deinit(gpa);
    if (closed) {
        if (!same) c.invert();
        return c;
    }
    const start = if (same) p0 else p1;
    const end = if (same) p1 else p0;
    const ts = c.searchParameter(start, .none, 100) orelse c.searchNearestParameter(start, .none, 100) orelse return null;
    const te = c.searchParameter(end, .none, 100) orelse c.searchNearestParameter(end, .none, 100) orelse return null;
    if (!(ts < te)) return null;
    const r = c.range();
    if (!base.near(ts, r[0])) {
        const later = try c.cut(gpa, ts);
        c.deinit(gpa);
        c = later;
    }
    if (!base.near(te, r[1])) {
        var tail = try c.cut(gpa, te);
        tail.deinit(gpa);
    }
    if (!same) c.invert();
    return c;
}

fn perpendicular(z: Vec3) Vec3 {
    const t: Vec3 = if (@abs(z[0]) < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
    return math.normalize(math.cross(z, t));
}

/// 点离轴的径向单位向量
fn radialDir(f: Reader.Frame, p: Vec3) Vec3 {
    const d = p - f.o;
    const rad = d - base.mulS(f.z, @reduce(.Add, d * f.z));
    return if (math.length(rad) > 1e-12) math.normalize(rad) else f.x;
}

fn axisDistance(ao: Vec3, az: Vec3, p: Vec3) f64 {
    const d = p - ao;
    return math.length(d - base.mulS(az, @reduce(.Add, d * az)));
}

fn profileRadial(ao: Vec3, az: Vec3, p: Vec3) Vec3 {
    const d = p - ao;
    const rad = d - base.mulS(az, @reduce(.Add, d * az));
    return if (math.length(rad) > 1e-12) math.normalize(rad) else perpendicular(az);
}

/// 这边的曲面在 p 处的法向和 n 同向
fn sameNormal(s: *const Surface, p: Vec3, n: Vec3) bool {
    const uv = s.searchParameter(p, .none, 100) orelse s.searchNearestParameter(p, .none, 100) orelse return true;
    return @reduce(.Add, s.normal(uv[0], uv[1]) * n) >= 0;
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");

test "STEP 读入：自己写出的文件读回来——实体个数、名字、每个都封闭、体积和原来的一样" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var box = try model.primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 40, 20, 10 });
    defer box.deinit(gpa);
    var cyl = try model.primitive.cylinder(&m, .{ 20, 10, -1 }, .{ 0, 0, 1 }, 4, 12);
    defer cyl.deinit(gpa);
    var holed = try @import("../ops/boolean.zig").subtract(&m, &box, &cyl, 0.1);
    defer holed.deinit(gpa);
    const fillet = @import("../ops/fillet.zig");
    var f = try fillet.filletEdge(&m, &holed, fillet.nearestEdge(&m, &holed, .{ 20, 20, 10 }).?, 3, 1e-3);
    defer f.deinit(gpa);
    var ball = try model.primitive.sphere(&m, .{ 80, 0, 0 }, 5);
    defer ball.deinit(gpa);
    var ring = try model.primitive.torus(&m, .{ 0, 60, 0 }, 8, 2);
    defer ring.deinit(gpa);
    // 两头在轴上的轮廓转一圈（缸筒：端面是碰轴的旋转面）
    var barrel = try @import("../parts/hydraulic.zig").barrel(&m, .{ .base = .{ 0, -60, 0 }, .axis = .{ 0, 0, 1 }, .bore = 50, .rod = 25, .stroke = 374 });
    defer barrel.deinit(gpa);
    const originals = [_]*const Solid{ &f, &ball, &ring, &barrel };
    const text = try @import("write.zig").write(gpa, &m, &.{ .{ .name = "块", .solid = &f }, .{ .name = "ball", .solid = &ball }, .{ .name = "ring", .solid = &ring }, .{ .name = "barrel", .solid = &barrel } }, .{});
    defer gpa.free(text);
    var m2 = Model.init(gpa);
    defer m2.deinit();
    var res = try read(&m2, text);
    defer res.deinit(gpa);
    for (res.notes.items) |n| std.log.warn("{s}", .{n});
    try testing.expectEqual(@as(usize, 4), res.bodies.items.len);
    try testing.expectEqualStrings("块", res.bodies.items[0].name);
    for (res.bodies.items, originals) |b, o| {
        try testing.expectEqual(topo.shell.Condition.closed, try topo.shell.condition(&m2, b.solid.shells.items[0].items));
        const v0 = (try mesh.tessellate.solidVolume(&m, o, 0.005)).?;
        // 拟合的曲面和边各自有 1e-3 的误差：边界点投到最近点（robust）
        const v1 = (try mesh.tessellate.solidVolumeWith(&m2, &b.solid, 0.005, .robust)) orelse {
            var sm = try mesh.tessellate.tessellateSolid(&m2, &b.solid, 0.005, .robust);
            defer sm.deinit(gpa);
            for (sm.faces.items, b.solid.shells.items[0].items) |fm, fc| {
                const sf = m2.surface(fc);
                const rg = sf.range();
                std.log.warn("{s} face {t} reversed {} tessellated {} u {any} ends {any} {any}", .{ b.name, sf.*, fc.reversed, fm != null, rg[0], sf.subs(rg[0][0], 0), sf.subs(rg[0][1], 0) });
                if (fm == null) {
                    var it = m2.faceEdges(fc);
                    while (it.next()) |e| std.log.warn("   edge {any} -> {any}", .{ m2.point(m2.front(e)).*, m2.point(m2.back(e)).* });
                }
            }
            return error.TestUnexpectedResult;
        };
        try testing.expectApproxEqRel(v0, v1, 2e-3);
    }
}

test "STEP 读入：OpenCascade 写的文件（CIRCLE、圆柱 / 圆锥 / 球 / 环面、接缝边、整球的顶点环、毫米）——体积和 OpenCascade 算的一致" {
    const gpa = testing.allocator;
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/step/occ_parts.step", gpa, .limited(1 << 22));
    defer gpa.free(text);
    var m = Model.init(gpa);
    defer m.deinit();
    var res = try read(&m, text);
    defer res.deinit(gpa);
    for (res.notes.items) |n| std.log.warn("{s}", .{n});
    try testing.expectEqual(@as(usize, 0), res.notes.items.len);
    // OpenCascade 算的体积（docs/examples/step/README 里记着）：块 7478.031、球 523.5988、环 631.6547、圆台 544.5427
    const expected = [_]f64{ 7478.031, 523.5988, 631.6547, 544.5427 };
    try testing.expectEqual(expected.len, res.bodies.items.len);
    for (res.bodies.items, expected) |b, v| {
        try testing.expectEqual(topo.shell.Condition.closed, try topo.shell.condition(&m, b.solid.shells.items[0].items));
        const vol = (try mesh.tessellate.solidVolume(&m, &b.solid, 0.002)) orelse return error.TestUnexpectedResult;
        try testing.expectApproxEqRel(v, vol, 2e-3);
    }
}
