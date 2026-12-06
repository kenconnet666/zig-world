//! 掏空（任意实体的抽壳）：实体的每个面往里（材料那边）偏移壁厚 t，拓扑不变地拷一份当内腔；开口的面不偏移，
//! 原面的外环和内腔对应面的环围成一圈「口沿」平面。结果 = 原来的面（去掉开口的）+ 口沿 + 反过来的内腔面；
//! 没有开口时内腔是一个单独的、朝里的壳（空心）。不用布尔。
//!
//! 几何（自己定的做法，没有新的曲面种类）：
//! - 平面精确平移；旋转面（圆柱、圆锥、球、环、旋转出来的）偏移母线再转：直线母线精确、还往两头延长 3t
//!   （凹棱处内腔的面要伸出原来的范围），别的母线取样点插值；其余曲面（B 样条、NURBS、倒圆角面）在面用到的参数范围里
//!   取 24 × 24 个偏移点插值成 B 样条曲面；
//! - 点和棱：相邻几个面的偏移面的交。从原来的点出发，用最小范数的高斯-牛顿（约束是各偏移面在投影点处的切平面，
//!   每步重投影）：相切的面（倒圆角和平面）切平面重合、合并成一个，欠定时取离原点最近的解，正好是沿公共法向挪 t；
//!   棱上的样点再加一个过原样点、垂直于棱的平面，样点插值成三次 B 样条（两个平面之间的直棱还是直线）。
//! 要求：壁厚比特征小（偏移后拓扑不变；某条棱偏移后反向就报 HollowFailed）；开口的面是只有一个环的平面。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const model = @import("../model/root.zig");
const Curve = geom.Curve;
const Surface = geom.Surface;
const Model = model.Model;
const Edge = topo.Edge;
const Face = topo.Face;
const Wire = topo.Wire;
const Shell = topo.Shell;
const Solid = topo.Solid;
const VertexId = topo.VertexId;
const Vec3 = @Vector(3, f64);

pub const Error = model.Error || error{
    /// 开口的面不是平面、或带洞（口沿要做成一个平面环）
    OpenFaceUnsupported,
    /// 偏移后的点 / 棱解不出来，或壁厚大到吃掉了某个特征（偏移后的棱反向）
    HollowFailed,
};

/// 内腔面的名字前缀（原面叫 shape.+z，内腔对应的面叫 hollow.shape.+z）
pub const name_prefix = "hollow.";

/// 掏空 s：壁厚 t，open 里的面开口（不在实体里的忽略）。结果用 m.gpa，调用方 deinit
pub fn hollow(m: *Model, s: *const Solid, t: f64, open: []const Face) Error!Solid {
    if (!(t > 0)) return error.HollowFailed;
    const gpa = m.gpa;
    var faces: std.ArrayList(Face) = .empty;
    defer faces.deinit(gpa);
    for (s.shells.items) |sh| try faces.appendSlice(gpa, sh.items);
    const dist = try gpa.alloc(f64, faces.items.len);
    defer gpa.free(dist);
    for (faces.items, dist) |f, *d| {
        d.* = t;
        for (open) |o| if (o.sameAs(f)) {
            d.* = 0;
            if (m.surface(f).* != .plane or m.boundaryCount(f) != 1) return error.OpenFaceUnsupported;
        };
    }
    // 棱 → 两边的面、点 → 周围的面（面的下标）
    var edge_faces: std.AutoHashMapUnmanaged(u64, [2]u32) = .empty;
    defer edge_faces.deinit(gpa);
    var edge_count: std.AutoHashMapUnmanaged(u64, u8) = .empty;
    defer edge_count.deinit(gpa);
    for (faces.items, 0..) |f, fi| {
        var it = m.faceEdges(f);
        while (it.next()) |e| {
            const k = topo.key(e.id);
            const c = try edge_count.getOrPut(gpa, k);
            if (!c.found_existing) c.value_ptr.* = 0;
            const r = try edge_faces.getOrPut(gpa, k);
            if (!r.found_existing) r.value_ptr.* = .{ @intCast(fi), @intCast(fi) };
            switch (c.value_ptr.*) {
                0 => {},
                1 => r.value_ptr.*[1] = @intCast(fi),
                else => return error.HollowFailed, // 不是流形
            }
            c.value_ptr.* += 1;
        }
    }
    var vertex_faces: std.AutoHashMapUnmanaged(u64, std.ArrayList(u32)) = .empty;
    defer {
        var vit = vertex_faces.valueIterator();
        while (vit.next()) |l| l.deinit(gpa);
        vertex_faces.deinit(gpa);
    }
    var eit = edge_faces.iterator();
    while (eit.next()) |kv| {
        const e: Edge = .{ .id = @bitCast(kv.key_ptr.*) };
        for (m.ends(e)) |v| {
            const r = try vertex_faces.getOrPut(gpa, topo.key(v));
            if (!r.found_existing) r.value_ptr.* = .empty;
            for (kv.value_ptr.*) |fi| if (std.mem.indexOfScalar(u32, r.value_ptr.items, fi) == null) try r.value_ptr.append(gpa, fi);
        }
    }
    var samples: Samples = try .init(gpa, faces.items.len);
    defer samples.deinit(gpa);
    const ctx: Ctx = .{ .m = m, .faces = faces.items, .dist = dist, .samples = &samples };
    // 新的点
    var new_v: std.AutoHashMapUnmanaged(u64, VertexId) = .empty;
    defer new_v.deinit(gpa);
    var vfit = vertex_faces.iterator();
    while (vfit.next()) |kv| {
        const v: VertexId = @bitCast(kv.key_ptr.*);
        const p = ctx.solve(kv.value_ptr.items, null, m.point(v).*) orelse return error.HollowFailed;
        try new_v.put(gpa, kv.key_ptr.*, try m.addVertex(p));
    }
    // 偏移曲面（先算：不相切的两个面之间的棱是它们的交线）
    const surfaces = try gpa.alloc(Surface, faces.items.len);
    var n_surfaces: usize = 0;
    defer {
        for (surfaces[0..n_surfaces]) |*x| x.deinit(gpa);
        gpa.free(surfaces);
    }
    for (faces.items, dist, surfaces) |f, d, *out| {
        out.* = try ctx.offsetSurface(f, d);
        n_surfaces += 1;
    }
    // 新的棱（绝对方向和原来的一样）
    var new_e: std.AutoHashMapUnmanaged(u64, topo.EdgeId) = .empty;
    defer new_e.deinit(gpa);
    eit = edge_faces.iterator();
    while (eit.next()) |kv| {
        const e: Edge = .{ .id = @bitCast(kv.key_ptr.*) };
        const ends = m.ends(e);
        const v0 = new_v.get(topo.key(ends[0])).?;
        const v1 = new_v.get(topo.key(ends[1])).?;
        var c = try ctx.offsetEdge(e, kv.value_ptr.*, m.point(v0).*, m.point(v1).*, surfaces);
        errdefer c.deinit(gpa);
        // 偏移后反向：壁厚吃掉了这条棱
        const old = m.point(ends[1]).* - m.point(ends[0]).*;
        const new = m.point(v1).* - m.point(v0).*;
        if (math.dot(old, old) > 1e-18 and !(math.dot(old, new) > 0)) return error.HollowFailed;
        const ne = try m.addEdgeUnchecked(v0, v1, c);
        try new_e.put(gpa, kv.key_ptr.*, ne.id);
    }
    // 新的面（朝向和原来的一样）
    const copies = try gpa.alloc(Face, faces.items.len);
    defer gpa.free(copies);
    for (faces.items, copies, 0..) |f, *out, fi| {
        var srf = try surfaces[fi].clone(gpa);
        errdefer srf.deinit(gpa);
        var wires = try mapBoundaries(m, m.absoluteBoundaries(f), &new_e, false);
        defer freeWires(gpa, &wires);
        const views = try gpa.alloc([]const Edge, wires.items.len);
        defer gpa.free(views);
        for (wires.items, views) |w, *v| v.* = w.items;
        const nf = try m.addFaceUnchecked(views, srf);
        try nameCopy(m, nf, f);
        out.* = .{ .id = nf.id, .reversed = f.reversed };
    }
    // 拼壳
    var r: Solid = .{};
    errdefer r.deinit(gpa);
    var base_i: usize = 0;
    for (s.shells.items) |sh| {
        const fs = faces.items[base_i..][0..sh.items.len];
        const ds = dist[base_i..][0..sh.items.len];
        const cs = copies[base_i..][0..sh.items.len];
        base_i += sh.items.len;
        const has_open = std.mem.indexOfScalar(f64, ds, 0) != null;
        var outer: Shell = .empty;
        errdefer outer.deinit(gpa);
        for (fs, ds) |f, d| if (d > 0) try outer.append(gpa, f);
        var inner: Shell = .empty;
        errdefer inner.deinit(gpa);
        for (cs, ds) |c, d| if (d > 0) try inner.append(gpa, c.inverse());
        if (has_open) {
            // 口沿：原面的环 + 内腔对应面的环（反向），同一个平面
            for (fs, ds) |f, d| if (d == 0) {
                const abs = m.absoluteBoundaries(f);
                var cw = try mapBoundaries(m, abs, &new_e, true);
                defer freeWires(gpa, &cw);
                var srf = try m.surface(f).clone(gpa);
                errdefer srf.deinit(gpa);
                const rim = try m.addFaceUnchecked(&.{ abs[0].items, cw.items[0].items }, srf);
                m.inheritTag(rim, f);
                try outer.append(gpa, .{ .id = rim.id, .reversed = f.reversed });
            };
            try outer.appendSlice(gpa, inner.items);
            inner.deinit(gpa);
            try r.shells.append(gpa, outer);
        } else {
            try r.shells.append(gpa, outer);
            try r.shells.append(gpa, inner);
        }
    }
    return r;
}

/// 原来的绝对边界换成新棱；reverse 时每个环倒过来（口沿用）
fn mapBoundaries(m: *Model, abs: []const Wire, map: *const std.AutoHashMapUnmanaged(u64, topo.EdgeId), reverse: bool) Allocator.Error!std.ArrayList(Wire) {
    const gpa = m.gpa;
    var out: std.ArrayList(Wire) = .empty;
    errdefer freeWires(gpa, &out);
    for (abs) |w| {
        var nw: Wire = .empty;
        errdefer nw.deinit(gpa);
        try nw.ensureTotalCapacity(gpa, w.items.len);
        for (0..w.items.len) |k| {
            const e = w.items[if (reverse) w.items.len - 1 - k else k];
            nw.appendAssumeCapacity(.{ .id = map.get(topo.key(e.id)).?, .reversed = e.reversed != reverse });
        }
        try out.append(gpa, nw);
    }
    return out;
}

fn freeWires(gpa: Allocator, ws: *std.ArrayList(Wire)) void {
    for (ws.items) |*w| w.deinit(gpa);
    ws.deinit(gpa);
}

/// 内腔面的名字：hollow. + 原面的名字（原面没名字就不起）
fn nameCopy(m: *Model, nf: Face, from: Face) Allocator.Error!void {
    const name = m.tagName(m.faceTag(from));
    if (name.len == 0) return;
    var buf: [256]u8 = undefined;
    const full = std.fmt.bufPrint(&buf, "{s}{s}", .{ name_prefix, name }) catch return;
    m.setFaceTag(nf, try m.intern(full));
}

/// 各面在曲面参数范围上的 17 × 17 个样点（用到时才取；参数范围无界的平面不取，它的投影本来就是精确的）
const Samples = struct {
    const n = 17;
    const Sample = struct { uv: [2]f64, p: Vec3 };
    per_face: []?[]Sample,
    gpa: Allocator,

    fn init(gpa: Allocator, count: usize) Allocator.Error!Samples {
        const pf = try gpa.alloc(?[]Sample, count);
        @memset(pf, null);
        return .{ .per_face = pf, .gpa = gpa };
    }

    fn deinit(s: *Samples, gpa: Allocator) void {
        for (s.per_face) |x| if (x) |list| gpa.free(list);
        gpa.free(s.per_face);
    }

    /// 面 fi 的样点里离 x 最近的参数；没有样点（无界、分配失败）时 null（不带提示搜）
    fn nearest(s: *Samples, m: *Model, faces: []const Face, fi: u32, x: Vec3) ?[2]f64 {
        const list = s.per_face[fi] orelse blk: {
            const srf = m.surface(faces[fi]);
            if (srf.* == .plane) return null;
            const r = srf.range();
            for (r) |ri| if (!std.math.isFinite(ri[0]) or !std.math.isFinite(ri[1])) return null;
            const list = s.gpa.alloc(Sample, n * n) catch return null;
            for (0..n) |i| for (0..n) |j| {
                const uv: [2]f64 = .{ r[0][0] + (r[0][1] - r[0][0]) * @as(f64, @floatFromInt(i)) / (n - 1), r[1][0] + (r[1][1] - r[1][0]) * @as(f64, @floatFromInt(j)) / (n - 1) };
                list[i * n + j] = .{ .uv = uv, .p = srf.subs(uv[0], uv[1]) };
            };
            s.per_face[fi] = list;
            break :blk list;
        };
        var best = list[0].uv;
        var best_d = std.math.inf(f64);
        for (list) |e| {
            const q = e.p - x;
            const d = math.dot(q, q);
            if (d < best_d) {
                best_d = d;
                best = e.uv;
            }
        }
        return best;
    }
};

/// 约束平面 n·(x − q) = 0
const Plane = struct { n: Vec3, q: Vec3 };

const Ctx = struct {
    m: *Model,
    faces: []const Face,
    dist: []const f64,
    /// 各面的参数样点（没有提示时取最近的当牛顿法的起点）
    samples: *Samples,

    /// 面 fi 的偏移面在 x 附近的切平面（x 投影到原曲面上，再沿朝外法向往里挪 d）
    fn constraint(c: Ctx, fi: u32, x: Vec3, hint: *?[2]f64) ?Plane {
        const f = c.faces[fi];
        const srf = c.m.surface(f);
        // 没有提示时从这个面的样点里离 x 最近的那个起步（不带提示要先在 50 × 50 的网格上预搜，倒圆角面求值贵：
        // 四条圆角的盒子掏空原来 7 秒。拿上次搜到的参数当种子不行：远处起步的牛顿法收敛不了，反复退到粗搜，跑了半小时没停）
        const uv = nearestParam(srf, x, hint.* orelse c.samples.nearest(c.m, c.faces, fi, x)) orelse return null;
        hint.* = uv;
        const n0 = safeNormal(srf, uv);
        const n = if (f.reversed) -n0 else n0;
        return .{ .n = n, .q = srf.subs(uv[0], uv[1]) - n * @as(Vec3, @splat(c.dist[fi])) };
    }

    const max_faces = 16;
    const Hints = [max_faces]?[2]f64;

    /// carry：各面的参数提示，调用方在连着的几次求解（棱上挨着的样点）之间传下去
    fn solveWith(c: Ctx, fis: []const u32, extra: ?Plane, x0: Vec3, carry: *Hints) ?Vec3 {
        const max = max_faces;
        if (fis.len + 1 > max) return null;
        const hints = carry;
        var x = x0;
        const scale = @max(1.0, math.length(x0));
        for (0..40) |_| {
            var planes: [max]Plane = undefined;
            var k: usize = 0;
            for (fis, 0..) |fi, i| {
                const p = c.constraint(fi, x, &hints[i]) orelse return null;
                // 和已有的切平面重合（相切的面、同一个面两边）：合并
                const dup = for (planes[0..k]) |o| {
                    if (@abs(math.dot(o.n, p.n)) > 1 - 1e-7 and @abs(math.dot(o.n, p.q - o.q)) < 1e-7 * scale) break true;
                } else false;
                if (!dup) {
                    planes[k] = p;
                    k += 1;
                }
            }
            if (extra) |p| {
                planes[k] = p;
                k += 1;
            }
            var res: [max]f64 = undefined;
            var worst: f64 = 0;
            for (planes[0..k], res[0..k]) |p, *r| {
                r.* = math.dot(p.n, x - p.q);
                worst = @max(worst, @abs(r.*));
            }
            if (worst < 1e-10 * scale) return x;
            // 最小范数的一步：(J Jᵀ + λI) y = r，x -= Jᵀ y（λ 很小：欠定、近乎平行时也解得出）
            var a: [max][max]f64 = undefined;
            for (0..k) |i| for (0..k) |j| {
                a[i][j] = math.dot(planes[i].n, planes[j].n) + @as(f64, if (i == j) 1e-12 else 0);
            };
            const y = solveDense(max, a, res, k) orelse return null;
            for (planes[0..k], y[0..k]) |p, yi| x -= p.n * @as(Vec3, @splat(yi));
        }
        return null;
    }

    /// 从 x0 出发找同时在这几个面的偏移面上（再加上 extra 平面）的点；解不出来 null
    fn solve(c: Ctx, fis: []const u32, extra: ?Plane, x0: Vec3) ?Vec3 {
        var hints: Hints = @splat(null);
        return c.solveWith(fis, extra, x0, &hints);
    }

    /// 偏移后的棱：两个平面之间的直棱还是直线；别的取样点（过原样点、垂直于棱的平面上）插值，
    /// 两个面不相切时做成两个偏移曲面的交线（插值的当引导线，求值精确落在两个面上；网格化要求边严格在面上）
    fn offsetEdge(c: Ctx, e: Edge, fis: [2]u32, p0: Vec3, p1: Vec3, surfaces: []const Surface) Error!Curve {
        const gpa = c.m.gpa;
        const old = c.m.curve(e);
        if (old.* == .line and c.m.surface(c.faces[fis[0]]).* == .plane and c.m.surface(c.faces[fis[1]]).* == .plane)
            return .{ .line = .{ .p0 = p0, .p1 = p1 } };
        const n = 17;
        var kv = try geom.KnotVec.uniform(gpa, 3, n - 3);
        errdefer kv.deinit(gpa);
        var g: [n]f64 = undefined;
        greville(&kv, &g);
        const r = old.range();
        var pts: [n]Vec3 = undefined;
        pts[0] = p0;
        pts[n - 1] = p1;
        const fl: []const u32 = if (fis[0] == fis[1]) fis[0..1] else &fis;
        var carry: Hints = @splat(null);
        for (1..n - 1) |i| {
            const tt = r[0] + (r[1] - r[0]) * g[i];
            const p = old.subs(tt);
            const tan = math.normalize(old.der(tt));
            pts[i] = c.solveWith(fl, .{ .n = tan, .q = p }, p, &carry) orelse return error.HollowFailed;
        }
        // 切平面重合（相切的面）时交线的牛顿法不收敛：做成非平面那个偏移面上的参数曲线（精确在它上面；
        // 另一个是平面时边界行正好插值在平面上，是同一个曲面的另一片时几何一样）
        const mid = pts[n / 2];
        var h0: ?[2]f64 = null;
        var h1: ?[2]f64 = null;
        const a = c.constraint(fis[0], mid, &h0) orelse return error.HollowFailed;
        const b = c.constraint(fis[1], mid, &h1) orelse return error.HollowFailed;
        if (fl.len == 1 or @abs(math.dot(a.n, b.n)) > 1 - 1e-6) {
            const host = &surfaces[if (surfaces[fis[0]] == .plane) fis[1] else fis[0]];
            // 样点还共线（圆柱两半之间的接缝、倒圆角和平面之间的直接触线）：直线，两边的面上都精确
            // （倒圆角的接触线原来做成倒圆角面上的参数曲线时，角上的网格折了：实际碰到）
            if (collinear(&pts)) {
                kv.deinit(gpa);
                return .{ .line = .{ .p0 = p0, .p1 = p1 } };
            }
            if (host.* == .plane) return .{ .bspline = try geom.BSplineCurve(Vec3).interpolate(gpa, kv, &g, &pts) };
            var uvs: [n]@Vector(2, f64) = undefined;
            var hint: ?[2]f64 = null;
            for (n / 2..n) |i| {
                const uv = nearestParam(host, pts[i], hint) orelse return error.HollowFailed;
                uvs[i] = uv;
                hint = uv;
            }
            hint = uvs[n / 2];
            var i: usize = n / 2;
            while (i > 0) {
                i -= 1;
                const uv = nearestParam(host, pts[i], hint) orelse return error.HollowFailed;
                uvs[i] = uv;
                hint = uv;
            }
            // 周期方向展开成连续的（接缝上 0 和 2π 是同一个点，来回跳会让插值曲线绕到另一边）
            inline for (0..2) |k| if (if (k == 0) host.uPeriod() else host.vPeriod()) |p| {
                for (1..n) |j| uvs[j][k] -= p * @round((uvs[j][k] - uvs[j - 1][k]) / p);
            };
            // 端点在极点上（一个方向的偏导数是 0，那个参数任意）：取相邻样点的，曲线不在参数域里乱拐
            for ([_][2]usize{ .{ 0, 1 }, .{ n - 1, n - 2 } }) |pair| {
                const uv = uvs[pair[0]];
                if (math.length(host.uder(uv[0], uv[1])) < 1e-9) uvs[pair[0]][0] = uvs[pair[1]][0];
                if (math.length(host.vder(uv[0], uv[1])) < 1e-9) uvs[pair[0]][1] = uvs[pair[1]][1];
            }
            const c2 = try geom.BSplineCurve(@Vector(2, f64)).interpolate(gpa, kv, &g, &uvs);
            return Curve.onSurface(gpa, c2, host);
        }
        var leader: Curve = .{ .bspline = try geom.BSplineCurve(Vec3).interpolate(gpa, kv, &g, &pts) };
        errdefer leader.deinit(gpa);
        var s0 = try surfaces[fis[0]].clone(gpa);
        errdefer s0.deinit(gpa);
        var s1 = try surfaces[fis[1]].clone(gpa);
        errdefer s1.deinit(gpa);
        const ic = try gpa.create(geom.geometry.Intersection);
        ic.* = .init(s0, s1, leader);
        var curve: Curve = .{ .intersection = ic };
        errdefer curve.deinit(gpa);
        // 初值表：样点和它们在两个面上的参数（求值时从最近的样点起步做牛顿，不用每次在曲面上粗搜：网格化快十倍）
        var hint0: ?[2]f64 = null;
        var hint1: ?[2]f64 = null;
        for (pts) |p| {
            const uv0 = nearestParam(&ic.surface0, p, hint0) orelse continue;
            const uv1 = nearestParam(&ic.surface1, p, hint1) orelse continue;
            hint0 = uv0;
            hint1 = uv1;
            try ic.hints.append(gpa, .{ .p = p, .uv0 = uv0, .uv1 = uv1 });
        }
        return curve;
    }

    /// 面的偏移曲面（d = 0 原样拷一份）
    fn offsetSurface(c: Ctx, f: Face, d: f64) Error!Surface {
        const gpa = c.m.gpa;
        const srf = c.m.surface(f);
        if (d == 0) return srf.clone(gpa);
        // 曲面自己的法向上的偏移量：反向的面朝外法向是 -n
        const dd = if (f.reversed) -d else d;
        switch (srf.*) {
            .plane => |p| {
                const dv = p.unitNormal() * @as(Vec3, @splat(-dd));
                return .{ .plane = .{ .o = p.o + dv, .p = p.p + dv, .q = p.q + dv } };
            },
            .revolved => |*rv| return offsetRevolved(gpa, srf, rv, dd, 3 * d),
            .fillet => |fp| if (fp.surface0 == .plane and fp.surface1 == .plane) return offsetPlaneFillet(gpa, srf, fp, dd) else return fitOffset(gpa, srf, dd, try c.paramBox(f)),
            else => return fitOffset(gpa, srf, dd, try c.paramBox(f)),
        }
    }

    /// 面的边界在曲面参数里的范围（往外放 2%，不超出曲面的范围）
    fn paramBox(c: Ctx, f: Face) Error![2][2]f64 {
        const srf = c.m.surface(f);
        var lo: [2]f64 = .{ std.math.inf(f64), std.math.inf(f64) };
        var hi: [2]f64 = .{ -std.math.inf(f64), -std.math.inf(f64) };
        var hint: ?[2]f64 = null;
        var it = c.m.faceEdges(f);
        while (it.next()) |e| {
            const cv = c.m.curve(e);
            const r = cv.range();
            for (0..9) |k| {
                const p = cv.subs(r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(k)) / 8);
                const uv = nearestParam(srf, p, hint) orelse return error.HollowFailed;
                hint = uv;
                for (0..2) |i| {
                    lo[i] = @min(lo[i], uv[i]);
                    hi[i] = @max(hi[i], uv[i]);
                }
            }
        }
        const sr = srf.range();
        var out: [2][2]f64 = undefined;
        for (0..2) |i| {
            const pad = 0.02 * (hi[i] - lo[i]);
            out[i] = .{ @max(sr[i][0], lo[i] - pad), @min(sr[i][1], hi[i] + pad) };
            if (!(out[i][1] > out[i][0])) return error.HollowFailed;
        }
        return out;
    }
};

/// 旋转面的偏移：母线上每点沿曲面法向挪 dd（法向在母线所在的子午面里），变回实体坐标后再转一圈。
/// 直线母线还是直线，两头各延长 ext（端点在轴上的那头不延长）
fn offsetRevolved(gpa: Allocator, srf: *const Surface, rv: *const geom.geometry.RevolvedSurf, dd: f64, ext: f64) Error!Surface {
    const e = &rv.entity;
    const inv = rv.transform.inverse();
    // 母线参数 s 在这个曲面参数里的位置（转角 0）
    const At = struct {
        fn uv(o: bool, s: f64) [2]f64 {
            return if (o) .{ s, 0 } else .{ 0, s };
        }
    };
    const shifted = struct {
        fn f(sf: *const Surface, o: bool, iv: math.Mat3x4d, s: f64, d: f64) Vec3 {
            const a = At.uv(o, s);
            return iv.mulPoint(sf.subs(a[0], a[1]) - safeNormal(sf, a) * @as(Vec3, @splat(d)));
        }
    }.f;
    const r = e.curve.range();
    var curve: Curve = undefined;
    if (e.curve == .line) {
        var a = shifted(srf, rv.orientation, inv, r[0], dd);
        var b = shifted(srf, rv.orientation, inv, r[1], dd);
        const dir = math.normalize(b - a);
        const ax = e.revolution;
        const off_axis = struct {
            fn f(rev: @TypeOf(ax), p: Vec3) bool {
                return math.length(math.cross(p - rev.origin, rev.axis)) > 1e-9;
            }
        }.f;
        if (off_axis(ax, e.curve.line.p0)) a -= dir * @as(Vec3, @splat(ext));
        if (off_axis(ax, e.curve.line.p1)) b += dir * @as(Vec3, @splat(ext));
        curve = .{ .line = .{ .p0 = a, .p1 = b } };
    } else {
        const n = 65;
        var kv = try geom.KnotVec.uniform(gpa, 3, n - 3);
        errdefer kv.deinit(gpa);
        var g: [n]f64 = undefined;
        greville(&kv, &g);
        var pts: [n]Vec3 = undefined;
        for (&pts, g) |*p, x| p.* = shifted(srf, rv.orientation, inv, r[0] + (r[1] - r[0]) * x, dd);
        curve = .{ .bspline = try geom.BSplineCurve(Vec3).interpolate(gpa, kv, &g, &pts) };
    }
    errdefer curve.deinit(gpa);
    var out = try rv.clone(gpa);
    out.entity.curve.deinit(gpa);
    out.entity.curve = curve;
    return .{ .revolved = out };
}

/// 两个支撑面都是平面的倒圆角面的偏移（精确）：还是滚球面，球心线不变、半径 r ∓ t。
/// 两个支撑平面各自沿倒圆角面在那一侧的法向平移（平移后参数不变，接触线在参数域里的 B 样条照用），
/// 截面贝塞尔的端点切向量和半径成正比，按偏移前后接触点的弦长之比缩放，权重（只和夹角有关）不变。
/// 拟合的话相切棱两边差一点，角上的网格会折（盒子的 (0, 50) 竖棱：实际碰到）
fn offsetPlaneFillet(gpa: Allocator, srf: *const Surface, fp: *const geom.geometry.Fillet, dd: f64) Error!Surface {
    const r = fp.range();
    const v = (r[1][0] + r[1][1]) / 2;
    const shift = struct {
        fn f(pl: geom.specified.Plane, n_face: Vec3, d: f64) Vec3 {
            // 支撑平面自己的法向，朝向和倒圆角面在边上的法向一致（相切）
            const n = pl.unitNormal();
            const s: f64 = if (math.dot(n, n_face) < 0) -1 else 1;
            return n * @as(Vec3, @splat(-d * s));
        }
    }.f;
    const s0 = shift(fp.surface0.plane, srf.normal(0, v), dd);
    const s1 = shift(fp.surface1.plane, srf.normal(1, v), dd);
    const p0 = srf.subs(0, v);
    const p1 = srf.subs(1, v);
    const k = math.length((p0 + s0) - (p1 + s1)) / math.length(p0 - p1);
    if (!(k > 1e-6) or !std.math.isFinite(k)) return error.HollowFailed;
    const out = try gpa.create(geom.geometry.Fillet);
    errdefer gpa.destroy(out);
    out.* = try fp.clone(gpa);
    for ([_]*geom.specified.Plane{ &out.surface0.plane, &out.surface1.plane }, [_]Vec3{ s0, s1 }) |pl, sv| {
        pl.o += sv;
        pl.p += sv;
        pl.q += sv;
    }
    for (out.tangent0) |*t| t.* *= @splat(k);
    for (out.tangent1) |*t| t.* *= @splat(k);
    return .{ .fillet = out };
}

/// 一般曲面的偏移：box 里 24 × 24 个偏移点，先沿 v、再沿 u 插值成三次 B 样条曲面（参数域 [0, 1]²，方向和原曲面一样）
fn fitOffset(gpa: Allocator, srf: *const Surface, dd: f64, box: [2][2]f64) Error!Surface {
    const n = 24;
    var kv = try geom.KnotVec.uniform(gpa, 3, n - 3);
    defer kv.deinit(gpa);
    var g: [n]f64 = undefined;
    greville(&kv, &g);
    // 各行（固定 u）沿 v 插值出的控制点
    var rows: [n][n]Vec3 = undefined;
    for (0..n) |a| {
        var pts: [n]Vec3 = undefined;
        const u = box[0][0] + (box[0][1] - box[0][0]) * g[a];
        for (&pts, g) |*p, gv| {
            const v = box[1][0] + (box[1][1] - box[1][0]) * gv;
            p.* = srf.subs(u, v) - safeNormal(srf, .{ u, v }) * @as(Vec3, @splat(dd));
        }
        var row = try geom.BSplineCurve(Vec3).interpolate(gpa, try kv.clone(gpa), &g, &pts);
        defer row.deinit(gpa);
        @memcpy(&rows[a], row.control_points.items[0..n]);
    }
    // 各列沿 u 插值
    var grid: std.ArrayList(Vec3) = .empty;
    errdefer grid.deinit(gpa);
    try grid.resize(gpa, n * n);
    for (0..n) |b| {
        var col: [n]Vec3 = undefined;
        for (&col, 0..) |*p, a| p.* = rows[a][b];
        var cc = try geom.BSplineCurve(Vec3).interpolate(gpa, try kv.clone(gpa), &g, &col);
        defer cc.deinit(gpa);
        for (cc.control_points.items[0..n], 0..) |p, a| grid.items[a * n + b] = p;
    }
    return .{ .bspline = try geom.BSplineSurface(Vec3).init(.{ try kv.clone(gpa), try kv.clone(gpa) }, grid, n) };
}

/// 样点都在首尾连线上（差 1e-9 以内）
fn collinear(pts: []const Vec3) bool {
    const a = pts[0];
    const d = pts[pts.len - 1] - a;
    const l2 = math.dot(d, d);
    if (!(l2 > 0)) return false;
    for (pts) |p| {
        const q = p - a;
        const off = q - d * @as(Vec3, @splat(math.dot(q, d) / l2));
        if (math.dot(off, off) > 1e-18) return false;
    }
    return true;
}

/// 曲面上离 x 最近的参数：牛顿法（有提示先带提示）；不收敛时（极点上法向退化）在参数范围上粗搜最近的格点，
/// 从它再牛顿一次，还不行就用那个格点（极点正好在范围的端点上）
fn nearestParam(srf: *const Surface, x: Vec3, hint: ?[2]f64) ?[2]f64 {
    if (srf.searchNearestParameter(x, if (hint) |h| .{ .parameter = h } else .none, 50)) |uv| return uv;
    const r = srf.range();
    for (r) |ri| if (!std.math.isFinite(ri[0]) or !std.math.isFinite(ri[1])) return null;
    const n = 32;
    var best: [2]f64 = undefined;
    var best_d = std.math.inf(f64);
    for (0..n + 1) |i| for (0..n + 1) |j| {
        const uv: [2]f64 = .{ r[0][0] + (r[0][1] - r[0][0]) * @as(f64, @floatFromInt(i)) / n, r[1][0] + (r[1][1] - r[1][0]) * @as(f64, @floatFromInt(j)) / n };
        const q = srf.subs(uv[0], uv[1]) - x;
        const d = math.dot(q, q);
        if (d < best_d) {
            best_d = d;
            best = uv;
        }
    };
    return srf.searchNearestParameter(x, .{ .parameter = best }, 50) orelse best;
}

/// 曲面法向；退化的点（球、圆锥的极点：Sᵤ × Sᵥ = 0）往参数范围里面挪一点再取
fn safeNormal(srf: *const Surface, uv: [2]f64) Vec3 {
    const n = srf.normal(uv[0], uv[1]);
    if (math.dot(n, n) > 0.5) return n;
    const r = srf.range();
    var q = uv;
    for (0..2) |i| {
        const w = r[i][1] - r[i][0];
        const step = if (std.math.isFinite(w)) 1e-7 * w else 1e-7;
        q[i] += if (uv[i] - r[i][0] < r[i][1] - uv[i]) step else -step;
    }
    return srf.normal(q[0], q[1]);
}

/// 夹紧的均匀三次节点的 Greville 横坐标（插值的样点参数，同 sweep 的样点插值）
fn greville(kv: *const geom.KnotVec, out: []f64) void {
    const k = kv.items();
    for (out, 0..) |*x, i| x.* = (k[i + 1] + k[i + 2] + k[i + 3]) / 3;
}

/// 小的稠密方程组（高斯消元、选主元）；奇异时 null
fn solveDense(comptime max: usize, a_in: [max][max]f64, b_in: [max]f64, k: usize) ?[max]f64 {
    var a = a_in;
    var b = b_in;
    for (0..k) |col| {
        var piv = col;
        for (col + 1..k) |r| if (@abs(a[r][col]) > @abs(a[piv][col])) {
            piv = r;
        };
        if (@abs(a[piv][col]) < 1e-300) return null;
        std.mem.swap([max]f64, &a[col], &a[piv]);
        std.mem.swap(f64, &b[col], &b[piv]);
        for (col + 1..k) |r| {
            const f = a[r][col] / a[col][col];
            for (col..k) |cc| a[r][cc] -= f * a[col][cc];
            b[r] -= f * b[col];
        }
    }
    var x: [max]f64 = undefined;
    var i = k;
    while (i > 0) {
        i -= 1;
        var s = b[i];
        for (i + 1..k) |cc| s -= a[i][cc] * x[cc];
        x[i] = s / a[i][i];
    }
    return x;
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");
const primitive = model.primitive;

fn volume(m: *Model, s: *const Solid) !f64 {
    return (try mesh.tessellate.solidVolume(m, s, 0.005)) orelse error.TestUnexpectedResult;
}

test "掏空：长方体开顶面 → 体积是外减内（内腔顶面和外面平齐）；不开口是空心的两个壳" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var box = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 40, 20, 10 });
    defer box.deinit(gpa);
    // 顶面：法向 +z 的那个
    const top = for (box.shells.items[0].items) |f| {
        const s = m.surface(f);
        const n0 = s.normal(0, 0);
        const n = if (f.reversed) -n0 else n0;
        if (n[2] > 0.99) break f;
    } else unreachable;
    var open = try hollow(&m, &box, 2, &.{top});
    defer open.deinit(gpa);
    try testing.expectEqual(@as(usize, 1), open.shells.items.len);
    try testing.expectApproxEqRel(40.0 * 20 * 10 - 36.0 * 16 * 8, try volume(&m, &open), 1e-9);
    var closed = try hollow(&m, &box, 2, &.{});
    defer closed.deinit(gpa);
    try testing.expectEqual(@as(usize, 2), closed.shells.items.len);
    try testing.expectApproxEqRel(40.0 * 20 * 10 - 36.0 * 16 * 6, try volume(&m, &closed), 1e-9);
    // 壁厚超过宽度的一半：棱反向
    try testing.expectError(error.HollowFailed, hollow(&m, &box, 11, &.{top}));
}

test "掏空：圆柱开顶面，体积和解析值一致" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    const pi = std.math.pi;
    var cyl = try primitive.cylinder(&m, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 10, 20);
    defer cyl.deinit(gpa);
    const top = for (cyl.shells.items[0].items) |f| {
        if (m.surface(f).* != .plane) continue;
        const n0 = m.surface(f).normal(0, 0);
        if ((if (f.reversed) -n0 else n0)[2] > 0.99) break f;
    } else unreachable;
    var cup = try hollow(&m, &cyl, 1, &.{top});
    defer cup.deinit(gpa);
    try testing.expectApproxEqRel(pi * 100 * 20 - pi * 81 * 19, try volume(&m, &cup), 2e-3);
}

test "掏空：一条竖棱倒过 R4 圆角的长方体开顶面，内腔的圆角是 R3，体积对得上" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    const fillet = @import("fillet.zig");
    var box = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 40, 20, 10 });
    defer box.deinit(gpa);
    var rounded = try fillet.filletEdge(&m, &box, fillet.nearestEdge(&m, &box, .{ 40, 20, 5 }).?, 4, 0.05);
    defer rounded.deinit(gpa);
    const top = for (rounded.shells.items[0].items) |f| {
        if (m.surface(f).* != .plane) continue;
        const n0 = m.surface(f).normal(0, 0);
        if ((if (f.reversed) -n0 else n0)[2] > 0.99) break f;
    } else unreachable;
    var cup = try hollow(&m, &rounded, 1, &.{top});
    defer cup.deinit(gpa);
    const corner = 1 - std.math.pi / 4.0;
    const outer = 40.0 * 20 * 10 - corner * 16 * 10;
    const inner = 38.0 * 18 * 9 - corner * 9 * 9;
    try testing.expectApproxEqRel(outer - inner, try volume(&m, &cup), 2e-3);
}

test "掏空：四条竖棱都倒了 R6 的盒子开顶面（外壳）" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    const fillet = @import("fillet.zig");
    var cur = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 80, 50, 30 });
    for ([_]Vec3{ .{ 80, 50, 15 }, .{ 80, 0, 15 }, .{ 0, 50, 15 }, .{ 0, 0, 15 } }) |p| {
        const next = try fillet.filletEdge(&m, &cur, fillet.nearestEdge(&m, &cur, p).?, 6, 0.05);
        cur.deinit(gpa);
        cur = next;
    }
    defer cur.deinit(gpa);
    const top = for (cur.shells.items[0].items) |f| {
        if (m.surface(f).* != .plane) continue;
        const n0 = m.surface(f).normal(0, 0);
        if ((if (f.reversed) -n0 else n0)[2] > 0.99) break f;
    } else unreachable;
    var cup = try hollow(&m, &cur, 2, &.{top});
    defer cup.deinit(gpa);
    const corner = 1 - std.math.pi / 4.0;
    const outer = 80.0 * 50 * 30 - 4 * corner * 36 * 30;
    const inner = 76.0 * 46 * 28 - 4 * corner * 16 * 28;
    try testing.expectApproxEqRel(outer - inner, try volume(&m, &cup), 3e-3);
}

test "掏空：球不开口" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    const pi = std.math.pi;
    var ball = try primitive.sphere(&m, .{ 0, 0, 0 }, 10);
    defer ball.deinit(gpa);
    var shell = try hollow(&m, &ball, 1, &.{});
    defer shell.deinit(gpa);
    try testing.expectApproxEqRel(4.0 / 3.0 * pi * (1000 - 729), try volume(&m, &shell), 3e-3);
}
