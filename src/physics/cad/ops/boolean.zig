//! 实体的布尔运算：交（`intersect`）、并（`unite`）、差（`subtract`）。面之间横截相交，加上共面的平面面整个落在
//! 另一个里面或者部分重叠（贴面的凸台 / 贴板、齐平的凹槽、伸出边外的板，见「共面」一节）；边界共线贴合、曲面相切的还不行。
//!
//! 做法（truck 的 transversal）：
//! 1. 两个壳都网格化（边的折线放在一个缓存里）；
//! 2. 每对面的网格求干涉线、串成折线，再用「引导曲线是折线的两曲面交线」把折线点拉到真正的交线上；
//!    交线把两个面各分成「在另一个实体里」（进交集）和「在外面」（进并集）两侧，哪侧是哪个由交线切向和两法线定；
//! 3. 交线的端点落在面的边界上：切开那条边（落在端点上就换成交线的点），交线作为新边插进面的环，环被一分为二；
//! 4. 每个面按环在参数域里的绕向分成新面（外环逆时针、洞顺时针），带上侧别；
//! 5. 没有侧别的面：和有侧别的面连着就跟它，否则从面上一点打射线数穿过另一个壳的次数；
//! 6. 交线的引导曲线保留拉好的折线（自己定的：truck 拟合成二次 B 样条，但拟合会把两头的小折弯放大成弯，
//!    交线在那里求值来回跳、网格不封闭；折线的顶点都精确在两个曲面上，中间用双投影，导出 STEP 要样条时再在导出时拟合）。
//!
//! 结果的面、边都在同一个 Model 里；中间产物（切开前的边、被分开的旧面）留着，调用方用 `retain` 回收。
//!
//! 移植自 truck 94a2088 truck-shapeops/src/transversal（Apache-2.0）。和 truck 不同（自己定的）：
//! - truck 平行维护「折线壳」和「几何壳」两份环；这里只有一份，折线放在按边的缓存里（切边时一起切），只用来定位交线端点；
//! - 碰过的面（边被切、点被换）一律按环重建，truck 只重建有侧别的面（只是边被切了的相邻面还用旧面，结果可能不封闭）；
//! - 一个环里同一条边出现两次（接缝边）时都换掉；参数域的环按周期接续。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const model = @import("../model/root.zig");
const mesh = @import("../mesh/root.zig");
const base = geom.base;
const algo = geom.algo;
const Curve = geom.Curve;
const Surface = geom.Surface;
const Intersection = geom.geometry.Intersection;
const Polyline = geom.geometry.Polyline;
const Model = model.Model;
const Edge = topo.Edge;
const Face = topo.Face;
const Wire = topo.Wire;
const Shell = topo.Shell;
const Solid = topo.Solid;
const VertexId = topo.VertexId;
const EdgeCache = mesh.tessellate.EdgeCache;
const analyze = mesh.analyze;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);

pub const Error = error{
    /// 有面网格化不了
    TessellationFailed,
    /// 网格的交线拉不到两曲面真正的交线上
    IntersectionFailed,
    /// 交线端点投不到边界边上
    ProjectionFailed,
    /// 新的环在参数域里分不出面（洞找不到外环）
    DivisionFailed,
    /// 两个共面的平面面的边界共线贴在一起：还不支持（包含、边界穿过的部分重叠都支持）
    CoplanarOverlap,
};

// 实体可以有好几块（并了不相交的体、拉伸几个分开的轮廓）：朝外的壳各是一块的外壳，朝内的是空腔、归到包着它的那块。
// 布尔按块做（自己定的，truck 的实体也允许多个外壳）：
// - 交：两边的块两两求交（包围盒不重叠的跳过），结果合起来；
// - 差：a 的每块依次减去 b 的每一块（减完可能裂成几块，接着各自减）；
// - 并：两边的块放在一起，包围盒重叠的两块合并，合成一块就替换、合不成（其实没碰到）就记下这对不再试，直到没有能合的。
// 结果为空（不相交的两个求交、整块被减掉）时报 EmptyResult：不交出空实体（后面拿它再做布尔、网格化都会出错）。

/// 两个实体的交
pub fn intersect(m: *Model, a: *const Solid, b: *const Solid, tol: f64) !Solid {
    var la = try splitLumps(m, a.shells.items, tol);
    defer freeLumps(m.gpa, &la);
    var lb = try splitLumps(m, b.shells.items, tol);
    defer freeLumps(m.gpa, &lb);
    var out: std.ArrayList(Lump) = .empty;
    defer freeLumps(m.gpa, &out);
    for (la.items) |*x| for (lb.items) |*y| {
        if (!overlap(x.box, y.box)) continue;
        try appendPieces(m, &out, try runLump(m, x, y, tol, 0), tol);
    };
    return toSolid(m.gpa, &out);
}

/// 两个实体的并
pub fn unite(m: *Model, a: *const Solid, b: *const Solid, tol: f64) !Solid {
    const gpa = m.gpa;
    var pool = try splitLumps(m, a.shells.items, tol);
    defer freeLumps(gpa, &pool);
    {
        var lb = try splitLumps(m, b.shells.items, tol);
        defer lb.deinit(gpa);
        try pool.appendSlice(gpa, lb.items);
    }
    // 合不成的两块（包围盒重叠但没碰到）按块的编号记下，不再试
    var apart: std.AutoHashMapUnmanaged([2]u64, void) = .empty;
    defer apart.deinit(gpa);
    var next_id: u64 = pool.items.len;
    for (pool.items, 0..) |*l, k| l.id = k;
    outer: while (true) {
        for (pool.items, 0..) |*x, i| for (pool.items[i + 1 ..], i + 1..) |*y, j| {
            if (!overlap(x.box, y.box) or apart.contains(.{ x.id, y.id })) continue;
            var pieces: std.ArrayList(Lump) = .empty;
            defer freeLumps(gpa, &pieces);
            try appendPieces(m, &pieces, try runLump(m, x, y, tol, 1), tol);
            if (pieces.items.len != 1) {
                try apart.put(gpa, .{ x.id, y.id }, {});
                continue;
            }
            var merged = pieces.pop().?;
            merged.id = next_id;
            next_id += 1;
            var gone = pool.orderedRemove(j);
            gone.deinit(gpa);
            pool.items[i].deinit(gpa);
            pool.items[i] = merged;
            continue :outer;
        };
        break;
    }
    return toSolid(gpa, &pool);
}

/// a 减去 b：a 的每块和 b 的每块反过来（补集）求交
pub fn subtract(m: *Model, a: *const Solid, b: *const Solid, tol: f64) !Solid {
    const gpa = m.gpa;
    var cur = try splitLumps(m, a.shells.items, tol);
    defer freeLumps(gpa, &cur);
    var lb = try splitLumps(m, b.shells.items, tol);
    defer freeLumps(gpa, &lb);
    for (lb.items) |*y| {
        // 这一块的补集：壳都反过来（外壳在前）
        var neg: Lump = .{ .box = y.box };
        defer neg.deinit(gpa);
        for (y.shells.items) |sh| {
            var copy: Shell = .empty;
            errdefer copy.deinit(gpa);
            try copy.appendSlice(gpa, sh.items);
            try neg.shells.append(gpa, copy);
        }
        var tmp: Solid = .{ .shells = neg.shells };
        topo.shell.notSolid(&tmp);
        neg.shells = tmp.shells;
        var next: std.ArrayList(Lump) = .empty;
        errdefer freeLumps(gpa, &next);
        for (cur.items) |*x| {
            if (!overlap(x.box, y.box)) {
                try next.append(gpa, x.*);
                x.* = .{ .box = x.box };
                continue;
            }
            try appendPieces(m, &next, try runLump(m, x, &neg, tol, 0), tol);
        }
        freeLumps(gpa, &cur);
        cur = next;
    }
    return toSolid(gpa, &cur);
}

/// 一块：一个外壳（朝外）和它包着的空腔（朝内）；面列表是自己的
const Lump = struct {
    shells: std.ArrayList(Shell) = .empty,
    /// 外壳网格的包围盒（放宽了容差）
    box: [2]Vec3,
    /// 并运算里认块用
    id: u64 = 0,

    fn deinit(l: *Lump, gpa: Allocator) void {
        for (l.shells.items) |*s| s.deinit(gpa);
        l.shells.deinit(gpa);
    }
};

fn freeLumps(gpa: Allocator, list: *std.ArrayList(Lump)) void {
    for (list.items) |*l| l.deinit(gpa);
    list.deinit(gpa);
}

fn overlap(a: [2]Vec3, b: [2]Vec3) bool {
    return !(@reduce(.Or, a[1] < b[0]) or @reduce(.Or, b[1] < a[0]));
}

/// 壳们分块：朝外的各起一块，朝内的（空腔）归到包着它的最小的那块；输入没有壳时报 EmptyResult
fn splitLumps(m: *Model, shells: []const Shell, tol: f64) !std.ArrayList(Lump) {
    const gpa = m.gpa;
    if (shells.len == 0) return error.EmptyResult;
    var meshes: std.ArrayList(mesh.ShellMesh) = .empty;
    defer {
        for (meshes.items) |*sm| sm.deinit(gpa);
        meshes.deinit(gpa);
    }
    for (shells) |sh| {
        var sm = try mesh.tessellate.tessellateShell(m, sh.items, tol, .exact);
        errdefer sm.deinit(gpa);
        for (sm.faces.items) |f| if (f == null) return error.TessellationFailed;
        try meshes.append(gpa, sm);
    }
    var out: std.ArrayList(Lump) = .empty;
    errdefer freeLumps(gpa, &out);
    // 每块外壳的网格下标（判断空腔在哪块里）
    var outer_mesh: std.ArrayList(usize) = .empty;
    defer outer_mesh.deinit(gpa);
    for (shells, meshes.items, 0..) |sh, *sm, i| if (signedVolume(sm) >= 0) {
        var l: Lump = .{ .box = shellBox(sm) };
        errdefer l.deinit(gpa);
        var copy: Shell = .empty;
        errdefer copy.deinit(gpa);
        try copy.appendSlice(gpa, sh.items);
        try l.shells.append(gpa, copy);
        try out.append(gpa, l);
        try outer_mesh.append(gpa, i);
    };
    for (shells, meshes.items) |sh, *sm| if (signedVolume(sm) < 0) {
        if (out.items.len == 0) return error.EmptyResult;
        const pt = m.point(m.front(m.absoluteBoundaries(sh.items[0])[0].items[0])).*;
        const dir = base.takeOneUnit(pt);
        // 包着它的外壳里包围盒最小的（嵌套时是直接包着它的）
        var best: usize = 0;
        var best_size = std.math.inf(f64);
        for (outer_mesh.items, 0..) |mi, k| {
            var count: i32 = 0;
            for (meshes.items[mi].faces.items) |*fm| count += analyze.signedCrossings(tris(&fm.*.?), pt, dir);
            const b = out.items[k].box;
            const size = @reduce(.Mul, b[1] - b[0]);
            if (count >= 1 and size < best_size) {
                best = k;
                best_size = size;
            }
        }
        var copy: Shell = .empty;
        errdefer copy.deinit(gpa);
        try copy.appendSlice(gpa, sh.items);
        try out.items[best].shells.append(gpa, copy);
    };
    return out;
}

fn shellBox(sm: *const mesh.ShellMesh) [2]Vec3 {
    var lo: Vec3 = @splat(std.math.inf(f64));
    var hi: Vec3 = @splat(-std.math.inf(f64));
    for (sm.faces.items) |*fm| {
        const b = faceBox(&fm.*.?);
        lo = @min(lo, b[0]);
        hi = @max(hi, b[1]);
    }
    return .{ lo, hi };
}

/// 一块和一块：先两个外壳，再把结果和余下的壳（空腔）依次做；which：0 交、1 并。返回结果的面（可能是空的）
fn runLump(m: *Model, a: *const Lump, b: *const Lump, tol: f64, comptime which: usize) !Shell {
    const gpa = m.gpa;
    var acc = try pickOne(m, a.shells.items[0].items, b.shells.items[0].items, tol, which);
    errdefer acc.deinit(gpa);
    for ([_][]const Shell{ a.shells.items[1..], b.shells.items[1..] }) |rest| for (rest) |sh| {
        if (acc.items.len == 0) break;
        const next = try pickOne(m, acc.items, sh.items, tol, which);
        acc.deinit(gpa);
        acc = next;
    };
    return acc;
}

/// 结果的面按连通分成壳、再分块，接到 out 后面（faces 用掉）
fn appendPieces(m: *Model, out: *std.ArrayList(Lump), faces: Shell, tol: f64) !void {
    const gpa = m.gpa;
    var f = faces;
    defer f.deinit(gpa);
    if (f.items.len == 0) return;
    var comps = try topo.shell.connectedComponents(m, f.items);
    defer {
        for (comps.items) |*c| c.deinit(gpa);
        comps.deinit(gpa);
    }
    var lumps = try splitLumps(m, comps.items, tol);
    defer lumps.deinit(gpa);
    try out.appendSlice(gpa, lumps.items);
}

/// 各块的壳交给一个实体（每块外壳在前、空腔跟在后面）；一块都没有是 EmptyResult。lumps 里的壳交出去了
fn toSolid(gpa: Allocator, lumps: *std.ArrayList(Lump)) !Solid {
    if (lumps.items.len == 0) return error.EmptyResult;
    var s: Solid = .{};
    errdefer s.deinit(gpa);
    for (lumps.items) |*l| {
        try s.shells.appendSlice(gpa, l.shells.items);
        l.shells.clearRetainingCapacity();
    }
    return s;
}

fn pickOne(m: *Model, sh0: []const Face, sh1: []const Face, tol: f64, comptime which: usize) !Shell {
    var r = try processShells(m, sh0, sh1, tol);
    r[1 - which].deinit(m.gpa);
    return r[which];
}

// ─── 环 ───

const Side = enum {
    unknown,
    /// 在另一个实体里面：进交集
    inside,
    /// 在另一个实体外面：进并集
    outside,
    /// 共面重合区里留下的那一份：交集、并集都要（同向重合时壳 0 的面）
    both,
    /// 共面重合区里去掉的：哪边都不要（反向重合的两份、同向重合时壳 1 的面）
    none,

    fn not(s: Side) Side {
        return switch (s) {
            .inside => .outside,
            .outside => .inside,
            else => s,
        };
    }
};

const Loop = struct { wire: Wire, side: Side };

const FaceLoops = struct {
    loops: std.ArrayList(Loop) = .empty,
    /// 环被改过（点被换、边被切、加了交线）：要按环重建面
    dirty: bool = false,
    /// 整个面的侧别已经定了（整个落在另一个壳的共面面里）
    forced: ?Side = null,

    fn deinit(f: *FaceLoops, gpa: Allocator) void {
        for (f.loops.items) |*l| l.wire.deinit(gpa);
        f.loops.deinit(gpa);
    }
};

fn nearestOnSegment(a: Vec3, b: Vec3, p: Vec3) struct { f64, f64 } {
    const d = b - a;
    const dd = @reduce(.Add, d * d);
    const s = if (dd == 0) 0 else std.math.clamp(@reduce(.Add, (p - a) * d) / dd, 0, 1);
    return .{ s, base.dist2(a + base.mulS(d, s), p) };
}

fn dot(a: Vec3, b: Vec3) f64 {
    return @reduce(.Add, a * b);
}

/// 一个壳每个面的环（绝对方向），交线一条条加进去（truck 的 LoopsStore）
const LoopsStore = struct {
    m: *Model,
    /// 边的网格折线：定位交线端点落在哪条边上（交线的端点就是这些折线上的点）
    cache: *EdgeCache,
    faces: std.ArrayList(FaceLoops) = .empty,

    fn init(m: *Model, cache: *EdgeCache, shell: []const Face) !LoopsStore {
        const gpa = m.gpa;
        var s: LoopsStore = .{ .m = m, .cache = cache };
        errdefer s.deinit();
        for (shell) |f| {
            var fl: FaceLoops = .{};
            errdefer fl.deinit(gpa);
            for (m.absoluteBoundaries(f)) |w| {
                var copy: Wire = .empty;
                errdefer copy.deinit(gpa);
                try copy.appendSlice(gpa, w.items);
                try fl.loops.append(gpa, .{ .wire = copy, .side = .unknown });
            }
            try s.faces.append(gpa, fl);
        }
        return s;
    }

    fn deinit(s: *LoopsStore) void {
        for (s.faces.items) |*f| f.deinit(s.m.gpa);
        s.faces.deinit(s.m.gpa);
    }

    const Kind = enum { front, back, inner };
    const Located = struct { loop: usize, edge: usize, kind: Kind, seg: usize, s: f64 };

    /// pt 在第 fi 个面的哪条边上（按边的折线，容差内）：在边的绝对起点 / 终点 / 中间
    fn locate(s: *LoopsStore, fi: usize, pt: Vec3) !?Located {
        for (s.faces.items[fi].loops.items, 0..) |l, li| for (l.wire.items, 0..) |e, ei| {
            const poly = try s.cache.polyline(.{ .id = e.id });
            for (0..poly.len - 1) |k| {
                const sk, const d = nearestOnSegment(poly[k], poly[k + 1], pt);
                if (d >= base.tolerance2) continue;
                const t = @as(f64, @floatFromInt(k)) + sk;
                const n: f64 = @floatFromInt(poly.len - 1);
                const kind: Kind = if (t < base.tolerance) .front else if (t > n - base.tolerance) .back else .inner;
                return .{ .loop = li, .edge = ei, .kind = kind, .seg = k, .s = sk };
            }
        };
        return null;
    }

    /// 两个壳里端点是 old 的边都换成端点是 new 的新边（曲线和折线照拷，同一条旧边只建一条新边）。
    /// 两个壳一起换：交线边同时在两边的环里，只换一边结果就对不上
    fn changeVertex(all: *[2]LoopsStore, old: VertexId, new: VertexId) !void {
        const s = &all[0];
        const m = s.m;
        const gpa = m.gpa;
        var emap: std.AutoHashMapUnmanaged(u64, topo.EdgeId) = .empty;
        defer emap.deinit(gpa);
        for (all) |*st| for (st.faces.items) |*fl| for (fl.loops.items) |*l| for (l.wire.items) |*e| {
            const v = m.ends(.{ .id = e.id });
            if (!v[0].eql(old) and !v[1].eql(old)) continue;
            const r = try emap.getOrPut(gpa, topo.key(e.id));
            if (!r.found_existing) {
                errdefer _ = emap.remove(topo.key(e.id));
                var c = try m.curve(.{ .id = e.id }).clone(gpa);
                const ne = m.addEdgeUnchecked(if (v[0].eql(old)) new else v[0], if (v[1].eql(old)) new else v[1], c) catch |err| {
                    c.deinit(gpa);
                    return err;
                };
                try s.cache.put(ne.id, try s.cache.polyline(.{ .id = e.id }));
                r.value_ptr.* = ne.id;
            }
            e.* = .{ .id = r.value_ptr.*, .reversed = e.reversed };
            fl.dirty = true;
        };
    }

    /// 两个壳里的边 id 换成切开的两段（cut 按绝对方向）
    fn swapEdge(all: *[2]LoopsStore, id: topo.EdgeId, cut: [2]Edge) !void {
        const gpa = all[0].m.gpa;
        for (all) |*st| for (st.faces.items) |*fl| for (fl.loops.items) |*l| {
            var i: usize = 0;
            while (i < l.wire.items.len) {
                const e = l.wire.items[i];
                if (topo.key(e.id) != topo.key(id)) {
                    i += 1;
                    continue;
                }
                const sub: [2]Edge = if (e.reversed) .{ cut[1].inverse(), cut[0].inverse() } else cut;
                try l.wire.replaceRange(gpa, i, 1, &sub);
                fl.dirty = true;
                i += 2;
            }
        };
    }

    /// 交线端点 v 落在第 fi 个面的边界上时把它接进环：落在边的端点上就把那个点换成 v，
    /// 落在边中间就把 v 投到「边的曲线 ∩ 另一个曲面」上、在那里切开边。返回落没落在边界上
    fn addVertex(all: *[2]LoopsStore, k: usize, fi: usize, v: VertexId, other: *const Surface) !bool {
        const s = &all[k];
        const m = s.m;
        const gpa = m.gpa;
        const pt = m.point(v).*;
        const loc = (try s.locate(fi, pt)) orelse return false;
        const abs: Edge = .{ .id = s.faces.items[fi].loops.items[loc.loop].wire.items[loc.edge].id };
        var kind = loc.kind;
        var proj: ?Projected = null;
        if (kind == .inner) {
            const r = curveSurfaceProjection(m.curve(abs), other, pt, 100) orelse return error.ProjectionFailed;
            // 投到曲线上正好落在边的端点（交线端点离顶点近、按网格折线的参数没认成端点）：按端点处理，切不了边（M7 的盾臂碰到）
            const ends = m.ends(abs);
            if (base.near(r.p, m.point(ends[0]).*)) kind = .front else if (base.near(r.p, m.point(ends[1]).*)) kind = .back else proj = r;
        }
        switch (kind) {
            .front, .back => {
                const old = m.ends(abs)[if (kind == .front) 0 else 1];
                m.point(v).* = m.point(old).*;
                try changeVertex(all, old, v);
            },
            .inner => {
                const r = proj.?;
                m.point(v).* = r.p;
                const cut = (try m.cutEdgeWithParameter(abs, v, r.t)) orelse return error.ProjectionFailed;
                // 折线在原来的网格点处切开（以后的交线端点还是落在这些网格点上）
                var part: std.ArrayList(Vec3) = .empty;
                defer part.deinit(gpa);
                const poly = try s.cache.polyline(abs);
                try part.appendSlice(gpa, poly[0 .. loc.seg + 1]);
                try part.append(gpa, pt);
                try s.cache.put(cut[0].id, part.items);
                part.clearRetainingCapacity();
                try part.append(gpa, pt);
                try part.appendSlice(gpa, (try s.cache.polyline(abs))[loc.seg + 1 ..]);
                try s.cache.put(cut[1].id, part.items);
                try swapEdge(all, abs.id, cut);
            },
        }
        return true;
    }

    /// 交线边加进第 fi 个面的环（truck 的 Loops::add_edge）：两端都在同一个环上就把环一分为二（两边侧别相反），
    /// 在两个环上就把两个环连成一个，只有一端在环上就从那里伸出去又折回来，都不在就自己成一个来回的环
    fn addEdge(s: *LoopsStore, fi: usize, e: Edge, side: Side) !void {
        const m = s.m;
        const gpa = m.gpa;
        const fl = &s.faces.items[fi];
        const L = &fl.loops;
        fl.dirty = true;
        const Pos = struct { usize, usize };
        const find = struct {
            fn f(mm: *Model, loops: []const Loop, v: VertexId) ?Pos {
                for (loops, 0..) |l, i| for (l.wire.items, 0..) |x, j| {
                    if (mm.front(x).eql(v)) return .{ i, j };
                };
                return null;
            }
        }.f;
        const a = find(m, L.items, m.back(e));
        const b = find(m, L.items, m.front(e));
        if (a) |p| {
            const w = &L.items[p[0]].wire;
            std.mem.rotate(Edge, w.items, p[1]);
            try w.insert(gpa, 0, e);
            try w.append(gpa, e.inverse());
        }
        if (a != null and b != null) {
            const pa = a.?;
            const pb = b.?;
            if (pa[0] == pb[0]) {
                const w = &L.items[pa[0]].wire;
                const len = w.items.len - 2;
                const idx = (len + pb[1] - pa[1]) % len + 1;
                var tail: Wire = .empty;
                errdefer tail.deinit(gpa);
                try tail.appendSlice(gpa, w.items[idx..]);
                w.shrinkRetainingCapacity(idx);
                L.items[pa[0]].side = side;
                try L.append(gpa, .{ .wire = tail, .side = side.not() });
            } else {
                // 环 b 在 pb[1] 处断开，把环 a 夹进去，放在 a 的位置，删掉 b
                var merged: Wire = .empty;
                errdefer merged.deinit(gpa);
                const wb = L.items[pb[0]].wire.items;
                try merged.appendSlice(gpa, wb[0..pb[1]]);
                try merged.appendSlice(gpa, L.items[pa[0]].wire.items);
                try merged.appendSlice(gpa, wb[pb[1]..]);
                L.items[pa[0]].wire.deinit(gpa);
                L.items[pa[0]] = .{ .wire = merged, .side = L.items[pb[0]].side };
                var gone = L.swapRemove(pb[0]);
                gone.wire.deinit(gpa);
            }
        } else if (b) |p| {
            const w = &L.items[p[0]].wire;
            std.mem.rotate(Edge, w.items, p[1]);
            try w.insert(gpa, 0, e.inverse());
            try w.append(gpa, e);
        } else if (a == null) {
            var w: Wire = .empty;
            errdefer w.deinit(gpa);
            try w.appendSlice(gpa, &.{ e.inverse(), e });
            try L.append(gpa, .{ .wire = w, .side = .unknown });
        }
    }

    /// 不碰边界的闭合交线：环和它的反向都加进去（侧别相反）
    fn addIndependentLoop(s: *LoopsStore, fi: usize, w: []const Edge, side: Side) !void {
        const gpa = s.m.gpa;
        const fl = &s.faces.items[fi];
        var inv = try topo.wire.inverse(gpa, w);
        errdefer inv.deinit(gpa);
        try fl.loops.append(gpa, .{ .wire = inv, .side = side.not() });
        var copy: Wire = .empty;
        errdefer copy.deinit(gpa);
        try copy.appendSlice(gpa, w);
        try fl.loops.append(gpa, .{ .wire = copy, .side = side });
        fl.dirty = true;
    }
};

/// 曲线和曲面的交点（从 point 出发交替投影：曲线上最近点沿切线走到曲面的切平面）：交点和曲线参数
const Projected = struct { p: Vec3, t: f64 };

fn curveSurfaceProjection(curve: *const Curve, surface: *const Surface, point: Vec3, trials: usize) ?Projected {
    var p = point;
    var th: algo.Hint1 = .none;
    var sh: algo.Hint2 = .none;
    for (0..trials) |_| {
        const t = curve.searchNearestParameter(p, th, 10) orelse return null;
        const p0 = curve.subs(t);
        const uv = surface.searchNearestParameter(p, sh, 10) orelse return null;
        const p1 = surface.subs(uv[0], uv[1]);
        if (base.near(p, p0) and base.near(p, p1) and base.near(p0, p1)) return .{ .p = p, .t = t };
        const l = curve.der(t);
        const n = surface.normal(uv[0], uv[1]);
        const ln = dot(l, n);
        if (ln == 0) return null;
        p = p0 + base.mulS(l, dot(p1 - p0, n) / ln);
        th = .{ .parameter = t };
        sh = .{ .parameter = uv };
    }
    return null;
}

// ─── 交线 ───

/// 网格交线拉到两曲面真正的交线上：折线的每个点在「过它、垂直于折线」的平面上找两曲面的公共点；
/// 结果是以拉好的折线为引导的交线（堆上，调用方接管）
fn refine(gpa: Allocator, s0: *const Surface, s1: *const Surface, chain: []const Vec3) !*Intersection {
    const ic = try gpa.create(Intersection);
    errdefer gpa.destroy(ic);
    var c0 = try s0.clone(gpa);
    errdefer c0.deinit(gpa);
    var c1 = try s1.clone(gpa);
    errdefer c1.deinit(gpa);
    var pl = try Polyline.fromSlice(gpa, chain);
    errdefer pl.deinit(gpa);
    ic.* = Intersection.init(c0, c1, .{ .polyline = pl });
    errdefer ic.hints.deinit(gpa);
    var pts: std.ArrayList(Vec3) = .empty;
    defer pts.deinit(gpa);
    const n = chain.len;
    for (0..n - 1) |i| {
        const tr = ic.searchTriple(@floatFromInt(i), 100) orelse return error.IntersectionFailed;
        try pts.append(gpa, tr[0]);
        // 初值表：以后对这条交线求值（细分、网格化）都从这里起步
        try ic.hints.append(gpa, .{ .p = tr[0], .uv0 = tr[1], .uv1 = tr[2] });
    }
    if (base.near(chain[0], chain[n - 1])) {
        try pts.append(gpa, pts.items[0]);
    } else {
        const tr = ic.searchTriple(@floatFromInt(n - 1), 100) orelse return error.IntersectionFailed;
        try pts.append(gpa, tr[0]);
    }
    const lp = &ic.leader.polyline.points;
    @memcpy(lp.items, pts.items);
    return ic;
}

/// 交线左侧（曲面0 的法向 × 切向）在不在曲面1 里：按两个曲面的绝对方向算的曲面0 的侧别
fn sideOf(ic: *const Intersection) !Side {
    const r = ic.range();
    const t = (r[0] + r[1]) / 2;
    const tr = ic.searchTriple(t, 100) orelse return error.IntersectionFailed;
    const d = ic.leader.der(t);
    const n0 = ic.surface0.normal(tr[1][0], tr[1][1]);
    const n1 = ic.surface1.normal(tr[2][0], tr[2][1]);
    return if (dot(math.cross(n0, d), n1) > 0) .outside else .inside;
}

/// 第 i0 个面（壳0）和第 i1 个面（壳1）的一条网格交线加进两边的环
fn addIntersection(m: *Model, st: *[2]LoopsStore, idx: [2]usize, faces: [2]Face, chain: []const Vec3) !void {
    const gpa = m.gpa;
    const ic = try refine(gpa, m.surface(faces[0]), m.surface(faces[1]), chain);
    var curve: Curve = .{ .intersection = ic };
    var handed = false;
    errdefer if (!handed) curve.deinit(gpa);
    const side = try sideOf(ic);
    // 曲面按绝对方向算的侧别换成按面的朝向（truck 的四种组合）
    const sides: [2]Side = switch (@as(u2, @intFromBool(faces[0].reversed)) * 2 + @intFromBool(faces[1].reversed)) {
        0 => .{ side, side.not() },
        1 => .{ side.not(), side.not() },
        2 => .{ side, side },
        3 => .{ side.not(), side },
    };
    if (base.near(chain[0], chain[chain.len - 1])) {
        // 闭合的交线：从中间切成两条边成一个环
        const r = curve.range();
        var later = try curve.cut(gpa, (r[0] + r[1]) / 2);
        var later_handed = false;
        errdefer if (!later_handed) later.deinit(gpa);
        const v0 = try m.addVertex(curve.front());
        const v1 = try m.addVertex(later.front());
        const e0 = try m.addEdgeUnchecked(v0, v1, curve);
        handed = true;
        const e1 = try m.addEdgeUnchecked(v1, v0, later);
        later_handed = true;
        const w = [_]Edge{ e0, e1 };
        try st[0].addIndependentLoop(idx[0], &w, sides[0]);
        try st[1].addIndependentLoop(idx[1], &w, sides[1]);
        return;
    }
    const v0 = try m.addVertex(chain[0]);
    const v1 = try m.addVertex(chain[chain.len - 1]);
    const lp = ic.leader.polyline.points.items;
    for (0..2) |k| {
        const other = m.surface(faces[1 - k]);
        if (try LoopsStore.addVertex(st, k, idx[k], v0, other)) lp[0] = m.point(v0).*;
        if (try LoopsStore.addVertex(st, k, idx[k], v1, other)) lp[lp.len - 1] = m.point(v1).*;
    }
    straightenEnds(&ic.leader.polyline.points);
    const e = try m.addEdgeUnchecked(v0, v1, curve);
    handed = true;
    try st[0].cache.put(e.id, chain);
    try st[0].addEdge(idx[0], e, sides[0]);
    try st[1].addEdge(idx[1], e, sides[1]);
}

/// 端点换成投到边上的顶点之后，新端点可能越过了相邻的点、折线在两头往回折（法平面跟着翻，
/// 交线求值失败）：去掉开头 / 结尾往回折或贴得太近的点
fn straightenEnds(pts: *std.ArrayList(Vec3)) void {
    const bad = struct {
        fn of(a: Vec3, b: Vec3, c: Vec3) bool {
            return dot(b - a, c - b) <= 0 or base.near(a, b);
        }
    }.of;
    while (pts.items.len > 2 and bad(pts.items[0], pts.items[1], pts.items[2])) _ = pts.orderedRemove(1);
    while (pts.items.len > 2) {
        const n = pts.items.len;
        if (!bad(pts.items[n - 1], pts.items[n - 2], pts.items[n - 3])) break;
        _ = pts.orderedRemove(n - 2);
    }
}

// ─── 分面、分侧 ───

/// 面和它的侧别
const Classified = struct {
    faces: Shell = .empty,
    sides: std.ArrayList(Side) = .empty,

    fn deinit(c: *Classified, gpa: Allocator) void {
        c.faces.deinit(gpa);
        c.sides.deinit(gpa);
    }
    fn push(c: *Classified, gpa: Allocator, f: Face, s: Side) !void {
        try c.faces.append(gpa, f);
        errdefer _ = c.faces.pop();
        try c.sides.append(gpa, s);
    }
    fn set(c: *Classified, f: Face, s: Side) void {
        for (c.faces.items, c.sides.items) |x, *y| if (topo.key(x.id) == topo.key(f.id)) {
            y.* = s;
        };
    }
};

fn area(poly: []const Vec2) f64 {
    var sum: f64 = 0;
    for (poly, 0..) |p, i| {
        const q = poly[(i + 1) % poly.len];
        sum += p[0] * q[1] - q[0] * p[1];
    }
    return sum / 2;
}

fn inPolygon(poly: []const Vec2, p: Vec2) bool {
    var inside = false;
    for (poly, 0..) |a, i| {
        const b = poly[(i + 1) % poly.len];
        if ((a[1] > p[1]) != (b[1] > p[1]) and p[0] < a[0] + (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1])) inside = !inside;
    }
    return inside;
}

/// 环在曲面参数域里的折线（边按弦高细分，周期方向接续）
fn paramLoop(gpa: Allocator, m: *Model, s: *const Surface, w: []const Edge, divs: *EdgeCache) !std.ArrayList(Vec2) {
    const searchUv = mesh.tessellate.searchUv;
    const minDiff = mesh.tessellate.minDiff;
    var out: std.ArrayList(Vec2) = .empty;
    errdefer out.deinit(gpa);
    const up = s.uPeriod();
    const vp = s.vPeriod();
    var prev = searchUv(s, m.point(m.front(w[0])).*, null, .robust) orelse return error.DivisionFailed;
    try out.append(gpa, prev);
    for (w) |e| {
        const poly = try divs.polyline(.{ .id = e.id });
        for (1..poly.len) |k| {
            const p = if (e.reversed) poly[poly.len - 1 - k] else poly[k];
            var uv = searchUv(s, p, prev, .robust) orelse return error.DivisionFailed;
            if (up) |per| uv[0] = minDiff(uv[0], prev[0], per);
            if (vp) |per| uv[1] = minDiff(uv[1], prev[1], per);
            try out.append(gpa, uv);
            prev = uv;
        }
    }
    return out;
}

/// 按环重建一个面：参数域里逆时针的环各自成一个面，顺时针的（洞）归到包着它的那个面
fn divideOne(m: *Model, f: Face, fl: *const FaceLoops, divs: *EdgeCache, res: *Classified) !void {
    const gpa = m.gpa;
    const n = fl.loops.items.len;
    const uvs = try gpa.alloc(std.ArrayList(Vec2), n);
    defer gpa.free(uvs);
    @memset(uvs, .empty);
    defer for (uvs) |*u| u.deinit(gpa);
    var groups: std.ArrayList(std.ArrayList(usize)) = .empty;
    defer {
        for (groups.items) |*g| g.deinit(gpa);
        groups.deinit(gpa);
    }
    var holes: std.ArrayList(usize) = .empty;
    defer holes.deinit(gpa);
    for (fl.loops.items, 0..) |l, i| {
        uvs[i] = try paramLoop(gpa, m, m.surface(f), l.wire.items, divs);
        if (area(uvs[i].items) > 0) {
            var g: std.ArrayList(usize) = .empty;
            errdefer g.deinit(gpa);
            try g.append(gpa, i);
            try groups.append(gpa, g);
        } else try holes.append(gpa, i);
    }
    // 洞归到包着它的最小的外环（压印进来的环套在原来的外环里，取第一个包着的会归错）
    for (holes.items) |h| {
        const p = uvs[h].items[0];
        var best: ?*std.ArrayList(usize) = null;
        var best_area = std.math.inf(f64);
        for (groups.items) |*g| {
            // 和洞共用边的外环是它自己的反向（成对加进来的独立环、压印环）：洞上的点正好在它边界上，不算
            if (sharesEdge(fl.loops.items[g.items[0]].wire.items, fl.loops.items[h].wire.items)) continue;
            const poly = uvs[g.items[0]].items;
            const a = area(poly);
            if (a < best_area and inPolygon(poly, p)) {
                best = g;
                best_area = a;
            }
        }
        try (best orelse return error.DivisionFailed).append(gpa, h);
    }
    var wires: std.ArrayList([]const Edge) = .empty;
    defer wires.deinit(gpa);
    for (groups.items) |g| {
        var side: Side = .unknown;
        wires.clearRetainingCapacity();
        // 外环定侧别；外环不知道时看洞带的里 / 外（面上闭合的交线）——压印环的那一份带的共面两类不传给外面这块
        // （原来取第一个已知的：挖掉重合区后剩下的那块也成了「不要」，实际碰到）
        for (g.items, 0..) |i, gi| {
            const l = fl.loops.items[i];
            if (gi == 0) side = l.side else if (side == .unknown and (l.side == .inside or l.side == .outside)) side = l.side;
            try wires.append(gpa, l.wire.items);
        }
        var sf = try m.surface(f).clone(gpa);
        const nf = m.addFaceUnchecked(wires.items, sf) catch |err| {
            sf.deinit(gpa);
            return err;
        };
        m.inheritTag(nf, f);
        try res.push(gpa, if (f.reversed) nf.inverse() else nf, side);
    }
}

fn divideFaces(m: *Model, st: *const LoopsStore, shell: []const Face, tol: f64) !Classified {
    var res: Classified = .{};
    errdefer res.deinit(m.gpa);
    // 参数域的环用边曲线的细分点（网格折线不在曲面上）
    var divs: EdgeCache = .{ .m = m, .tol = tol };
    defer divs.deinit();
    for (shell, st.faces.items) |f, *fl| {
        if (fl.dirty) try divideOne(m, f, fl, &divs, &res) else try res.push(m.gpa, f, fl.forced orelse .unknown);
    }
    return res;
}

fn sharesEdge(a: []const Edge, b: []const Edge) bool {
    for (a) |x| for (b) |y| if (topo.key(x.id) == topo.key(y.id)) return true;
    return false;
}

fn containsEdge(wires: []const Wire, id: topo.EdgeId) bool {
    for (wires) |w| for (w.items) |e| if (topo.key(e.id) == topo.key(id)) return true;
    return false;
}

fn freeWires(gpa: Allocator, ws: *std.ArrayList(Wire)) void {
    for (ws.items) |*w| w.deinit(gpa);
    ws.deinit(gpa);
}

/// 没有侧别的面按连通分量跟着和它接壤的有侧别的面走（truck 的 integrate_by_component）
fn integrate(m: *Model, c: *Classified) !void {
    const gpa = m.gpa;
    // 只看没定、里面、外面三类（共面重合区的两类不帮别的面定侧别）
    var sets: [3]Shell = .{ .empty, .empty, .empty };
    defer for (&sets) |*s| s.deinit(gpa);
    for (c.faces.items, c.sides.items) |f, s| switch (s) {
        .unknown, .inside, .outside => try sets[@intFromEnum(s)].append(gpa, f),
        .both, .none => {},
    };
    var b_in = try topo.shell.extractBoundaries(m, sets[@intFromEnum(Side.inside)].items);
    defer freeWires(gpa, &b_in);
    var b_out = try topo.shell.extractBoundaries(m, sets[@intFromEnum(Side.outside)].items);
    defer freeWires(gpa, &b_out);
    var comps = try topo.shell.connectedComponents(m, sets[@intFromEnum(Side.unknown)].items);
    defer {
        for (comps.items) |*x| x.deinit(gpa);
        comps.deinit(gpa);
    }
    for (comps.items) |comp| {
        var b = try topo.shell.extractBoundaries(m, comp.items);
        defer freeWires(gpa, &b);
        if (b.items.len == 0 or b.items[0].items.len == 0) continue;
        const id = b.items[0].items[0].id;
        const side: Side = if (containsEdge(b_in.items, id)) .inside else if (containsEdge(b_out.items, id)) .outside else continue;
        for (comp.items) |f| c.set(f, side);
    }
}

fn tris(f: *const mesh.FaceMesh) math.TriMesh {
    return .{ .vertices = f.positions.items, .triangles = f.triangles.items };
}

/// 面里面的一个点：单独网格化这个面，取面积最大的三角形的重心
/// （原来取边界上的顶点：贴面相接时顶点正好落在另一个实体的表面上，射线数次数不确定）
fn interiorPoint(m: *Model, f: Face, tol: f64) !Vec3 {
    var sm = try mesh.tessellate.tessellateShell(m, &.{f}, tol, .exact);
    defer sm.deinit(m.gpa);
    const fm = &(sm.faces.items[0] orelse return error.TessellationFailed);
    var best: Vec3 = m.point(m.front(m.absoluteBoundaries(f)[0].items[0])).*;
    var best_area: f64 = -1;
    for (fm.triangles.items) |t| {
        const a: Vec3 = fm.positions.items[t[0]];
        const b: Vec3 = fm.positions.items[t[1]];
        const cc: Vec3 = fm.positions.items[t[2]];
        const ar = math.length(math.cross(b - a, cc - a));
        if (ar > best_area) {
            best_area = ar;
            best = (a + b + cc) / @as(Vec3, @splat(3));
        }
    }
    return best;
}

/// 还没有侧别的面：从它里面的一个点打射线，数穿过另一个壳网格的带符号次数
/// 另一个壳朝内（法向朝里、体积为负：差运算里反过来的那个，代表它外面的全部空间）时，次数 0（在原实体外面）就是在里面
fn resolveUnknown(m: *Model, c: *Classified, other: *const mesh.ShellMesh, tol: f64) !void {
    const inverted = signedVolume(other) < 0;
    for (c.faces.items, c.sides.items) |f, *s| if (s.* == .unknown) {
        const pt = try interiorPoint(m, f, tol);
        const dir = base.takeOneUnit(pt);
        var count: i32 = 0;
        for (other.faces.items) |*fm| count += analyze.signedCrossings(tris(&fm.*.?), pt, dir);
        const inside = if (inverted) count >= 0 else count >= 1;
        s.* = if (inside) .inside else .outside;
    };
}

/// 壳的网格的带符号体积（各面的网格没焊接也能直接按三角形累加）：朝外为正
fn signedVolume(sm: *const mesh.ShellMesh) f64 {
    var vol: f64 = 0;
    for (sm.faces.items) |*fm| vol += analyze.signedVolume(tris(&fm.*.?));
    return vol;
}

fn faceBox(f: *const mesh.FaceMesh) [2]Vec3 {
    var lo: Vec3 = @splat(std.math.inf(f64));
    var hi: Vec3 = @splat(-std.math.inf(f64));
    for (f.positions.items) |p| {
        lo = @min(lo, @as(Vec3, p));
        hi = @max(hi, @as(Vec3, p));
    }
    const e: Vec3 = @splat(base.tolerance);
    return .{ lo - e, hi + e };
}

// ─── 共面 ───
//
// 两个壳里在同一个平面上、区域重叠的两个平面面（贴面相接的凸台 / 贴板、齐平的凹槽），网格干涉会得到退化的交线（自己定的做法）：
// - 一个面整个落在另一个面里面（内外边界不碰）：把里面那个面的环压印到外面的面上（两边共用同一组边），重合区按朝向定：
//   同向时壳 0 的那份交集、并集都要、壳 1 的不要；反向（两个实体从两边贴着）两份都不要。差运算用的是反过来的 b，规则照样对；
// - 不重叠：不用管；
// - 部分重叠（边界互相穿过）：在穿过点切开两边的边，对方边界落在自己里面的段当交线加进环，重合区的环按上面的规则定侧别
//   （imprintPartial）；边界共线贴在一起的还不支持，报 CoplanarOverlap。
// 曲面相切 / 重合（圆柱贴平面）也还不支持。

fn pairKey(i: usize, j: usize) u64 {
    return (@as(u64, @intCast(i)) << 32) | @as(u64, @intCast(j));
}

const PlaneEq = struct { n: Vec3, d: f64 };

/// 面网格所在的平面（所有点离平面都在容差内才算）：按面的朝向的单位法向和 n·x
fn planeOf(fm: *const mesh.FaceMesh) ?PlaneEq {
    var best: Vec3 = @splat(0);
    var best_len: f64 = 0;
    for (fm.triangles.items) |t| {
        const a: Vec3 = fm.positions.items[t[0]];
        const n = math.cross(@as(Vec3, fm.positions.items[t[1]]) - a, @as(Vec3, fm.positions.items[t[2]]) - a);
        const l = math.length(n);
        if (l > best_len) {
            best = n;
            best_len = l;
        }
    }
    if (best_len == 0) return null;
    const n = base.divS(best, best_len);
    const d = dot(n, fm.positions.items[0]);
    for (fm.positions.items) |p| if (@abs(dot(n, p) - d) > base.tolerance) return null;
    return .{ .n = n, .d = d };
}

/// 面原来的前 n 个环投到平面坐标里的折线（边的网格折线；第一个是外环）
fn loopPolys(a: Allocator, s: *LoopsStore, fi: usize, n: usize, u: Vec3, v: Vec3) ![]const []const Vec2 {
    const loops = s.faces.items[fi].loops.items[0..n];
    const out = try a.alloc([]const Vec2, loops.len);
    for (loops, out) |l, *o| {
        var pts: std.ArrayList(Vec2) = .empty;
        for (l.wire.items) |e| {
            const poly = try s.cache.polyline(.{ .id = e.id });
            for (0..poly.len - 1) |k| {
                const p = if (e.reversed) poly[poly.len - 1 - k] else poly[k];
                try pts.append(a, .{ dot(p, u), dot(p, v) });
            }
        }
        o.* = pts.items;
    }
    return out;
}

fn segDist(p: Vec2, a: Vec2, b: Vec2) f64 {
    const d = b - a;
    const dd = @reduce(.Add, d * d);
    const t = if (dd == 0) 0 else std.math.clamp(@reduce(.Add, (p - a) * d) / dd, 0, 1);
    const q = a + d * @as(Vec2, @splat(t)) - p;
    return @sqrt(@reduce(.Add, q * q));
}

/// 点和一组环围成的区域（外环减洞）：里面 / 边界上（容差内）/ 外面
fn where(polys: []const []const Vec2, p: Vec2, tol: f64) enum { inside, boundary, outside } {
    for (polys) |poly| for (poly, 0..) |a, i| {
        if (segDist(p, a, poly[(i + 1) % poly.len]) < tol) return .boundary;
    };
    if (!inPolygon(polys[0], p)) return .outside;
    for (polys[1..]) |h| if (inPolygon(h, p)) return .outside;
    return .inside;
}

fn segmentsCross(a0: Vec2, a1: Vec2, b0: Vec2, b1: Vec2) bool {
    const c = struct {
        fn f(o: Vec2, p: Vec2, q: Vec2) f64 {
            return (p[0] - o[0]) * (q[1] - o[1]) - (p[1] - o[1]) * (q[0] - o[0]);
        }
    }.f;
    const d1 = c(b0, b1, a0);
    const d2 = c(b0, b1, a1);
    const d3 = c(a0, a1, b0);
    const d4 = c(a0, a1, b1);
    return ((d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0)) and ((d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0));
}

const Relation = enum { disjoint, first_inside, second_inside, partial };

/// 两个共面的面的区域关系
fn relate(pa: []const []const Vec2, pb: []const []const Vec2, tol: f64) Relation {
    for (pa) |x| for (x, 0..) |a0, i| for (pb) |y| for (y, 0..) |b0, k| {
        if (segmentsCross(a0, x[(i + 1) % x.len], b0, y[(k + 1) % y.len])) return .partial;
    };
    var b_in: usize = 0;
    var b_out: usize = 0;
    var a_in: usize = 0;
    var a_out: usize = 0;
    for (pb) |y| for (y) |p| switch (where(pa, p, tol)) {
        .inside => b_in += 1,
        .outside => b_out += 1,
        .boundary => return .partial,
    };
    for (pa) |x| for (x) |p| switch (where(pb, p, tol)) {
        .inside => a_in += 1,
        .outside => a_out += 1,
        .boundary => return .partial,
    };
    if (b_out == 0 and a_in == 0) return .second_inside;
    if (a_out == 0 and b_in == 0) return .first_inside;
    if (b_in == 0 and a_in == 0) return .disjoint;
    return .partial;
}

/// 把壳 ki 的第 fi 个面的环压印到壳 ko 的第 fo 个面上（每个环正反各加一个：正的成新面、反的成外面那块的洞），
/// 外环围出的新面侧别是 outer_side，里面那个面整个的侧别是 inner_side
fn imprint(st: *[2]LoopsStore, ko: usize, fo: usize, ki: usize, fi: usize, inner_loops: usize, outer_side: Side, inner_side: Side) !void {
    const gpa = st[ko].m.gpa;
    const target = &st[ko].faces.items[fo];
    for (st[ki].faces.items[fi].loops.items[0..inner_loops], 0..) |l, li| {
        // 外环围的是重合区；里面那个面的洞围出来的还是外面这个面自己的区域
        const mark: Side = if (li == 0) outer_side else .unknown;
        var copy: Wire = .empty;
        errdefer copy.deinit(gpa);
        try copy.appendSlice(gpa, l.wire.items);
        try target.loops.append(gpa, .{ .wire = copy, .side = mark });
        var inv = try topo.wire.inverse(gpa, l.wire.items);
        errdefer inv.deinit(gpa);
        try target.loops.append(gpa, .{ .wire = inv, .side = mark });
    }
    target.dirty = true;
    st[ki].faces.items[fi].forced = inner_side;
}

/// 部分重叠：两个面的边界在平面里的一个穿过点（两条边和交点）：折线找、曲线求交精修；只算严格穿过（不含端点）
fn findCrossing(st: *[2]LoopsStore, idx: [2]usize, n: [2]usize, u: Vec3, v: Vec3) !?struct { edges: [2]Edge, p: Vec3 } {
    const m = st[0].m;
    const proj = struct {
        fn f(p: Vec3, uu: Vec3, vv: Vec3) Vec2 {
            return .{ dot(p, uu), dot(p, vv) };
        }
    }.f;
    for (st[0].faces.items[idx[0]].loops.items[0..n[0]]) |la| for (la.wire.items) |ea| {
        const pa = try st[0].cache.polyline(.{ .id = ea.id });
        for (st[1].faces.items[idx[1]].loops.items[0..n[1]]) |lb| for (lb.wire.items) |eb| {
            const pb = try st[1].cache.polyline(.{ .id = eb.id });
            for (0..pa.len - 1) |i| for (0..pb.len - 1) |k| {
                const a0 = proj(pa[i], u, v);
                const a1 = proj(pa[i + 1], u, v);
                const b0 = proj(pb[k], u, v);
                const b1 = proj(pb[k + 1], u, v);
                if (!segmentsCross(a0, a1, b0, b1)) continue;
                // 二维直线求交的近似点，再在两条曲线上求交
                const da = a1 - a0;
                const db = b1 - b0;
                const den = da[0] * db[1] - da[1] * db[0];
                const s = ((b0[0] - a0[0]) * db[1] - (b0[1] - a0[1]) * db[0]) / den;
                const approx = pa[i] + base.mulS(pa[i + 1] - pa[i], s);
                const ca = m.curve(.{ .id = ea.id });
                const cb = m.curve(.{ .id = eb.id });
                const ta = ca.searchNearestParameter(approx, .none, 100) orelse continue;
                const tb = cb.searchNearestParameter(approx, .none, 100) orelse continue;
                const t = algo.searchCurveIntersection(ca, cb, .{ ta, tb }, 100) orelse continue;
                return .{ .edges = .{ .{ .id = ea.id }, .{ .id = eb.id } }, .p = (ca.subs(t[0]) + cb.subs(t[1])) / @as(Vec3, @splat(2)) };
            };
        };
    };
    return null;
}

/// 两个壳里的边 abs 在点 v 处切开（折线在离 v 最近的段处切开）；v 贴着边的端点时把端点换成 v
fn splitEdgeAt(all: *[2]LoopsStore, abs: Edge, v: VertexId) !void {
    const s = &all[0];
    const m = s.m;
    const gpa = m.gpa;
    const pt = m.point(v).*;
    const ends = m.ends(abs);
    for (ends) |e| if (e.eql(v)) return;
    for (ends) |e| if (base.near(m.point(e).*, pt)) return changeVertexBoth(all, e, v);
    const c = m.curve(abs);
    const t = c.searchParameter(pt, .none, 100) orelse c.searchNearestParameter(pt, .none, 100) orelse return error.ProjectionFailed;
    m.point(v).* = c.subs(t);
    const cut = (try m.cutEdgeWithParameter(abs, v, t)) orelse return error.ProjectionFailed;
    const poly = try s.cache.polyline(abs);
    var seg: usize = 0;
    var best = std.math.inf(f64);
    for (0..poly.len - 1) |k| {
        _, const d = nearestOnSegment(poly[k], poly[k + 1], pt);
        if (d < best) {
            best = d;
            seg = k;
        }
    }
    var part: std.ArrayList(Vec3) = .empty;
    defer part.deinit(gpa);
    try part.appendSlice(gpa, poly[0 .. seg + 1]);
    try part.append(gpa, pt);
    try s.cache.put(cut[0].id, part.items);
    part.clearRetainingCapacity();
    try part.append(gpa, pt);
    try part.appendSlice(gpa, (try s.cache.polyline(abs))[seg + 1 ..]);
    try s.cache.put(cut[1].id, part.items);
    try LoopsStore.swapEdge(all, abs.id, cut);
}

fn changeVertexBoth(all: *[2]LoopsStore, old: VertexId, new: VertexId) !void {
    all[0].m.point(new).* = all[0].m.point(old).*;
    try LoopsStore.changeVertex(all, old, new);
}

/// 两个共面的平面面部分重叠（边界互相穿过）：在穿过点切开两边的边，对方边界落在自己里面的段当交线加进自己的环，
/// 再按环左侧的一点在不在对方里定重合区的侧别（同 「包含」 的规则），其余的环留给后面的射线判断。
/// 边界有共线贴合的段（落在对方边界上）还不支持，报 CoplanarOverlap
fn imprintPartial(st: *[2]LoopsStore, shells: [2][]const Face, idx: [2]usize, n: [2]usize, polys: [2][]const []const Vec2, u: Vec3, v: Vec3, same: bool) !void {
    const m = st[0].m;
    const gpa = m.gpa;
    // 1. 穿过点：两条边都在那里切开（共用一个点），切完重新找
    var rounds: usize = 0;
    while (try findCrossing(st, idx, n, u, v)) |x| : (rounds += 1) {
        if (rounds > 256) return error.CoplanarOverlap;
        const vx = try m.addVertex(x.p);
        try splitEdgeAt(st, x.edges[0], vx);
        try splitEdgeAt(st, x.edges[1], vx);
    }
    // 2. 对方边界落在自己里面的段：先都找出来（加进环会改环）
    var inner: [2]std.ArrayList(Edge) = .{ .empty, .empty };
    defer for (&inner) |*x| x.deinit(gpa);
    for (0..2) |k| {
        const other = 1 - k;
        for (st[other].faces.items[idx[other]].loops.items[0..n[other]]) |l| for (l.wire.items) |e| {
            const poly = try st[other].cache.polyline(.{ .id = e.id });
            const mid = if (poly.len > 2) poly[poly.len / 2] else (poly[0] + poly[poly.len - 1]) / @as(Vec3, @splat(2));
            switch (where(polys[k], .{ dot(mid, u), dot(mid, v) }, base.tolerance * 10)) {
                .inside => try inner[k].append(gpa, .{ .id = e.id }),
                .boundary => return error.CoplanarOverlap,
                .outside => {},
            }
        };
    }
    for (0..2) |k| for (inner[k].items) |e| try st[k].addEdge(idx[k], e, .unknown);
    // 3. 重合区：环左侧（绝对曲面法向 × 切向）一点在对方里的环
    for (0..2) |k| {
        const fl = &st[k].faces.items[idx[k]];
        fl.dirty = true;
        // 环是绝对方向的：绕绝对曲面法向逆时针，左侧是环围的区域
        const nrm = m.surface(shells[k][idx[k]]).normal(0, 0);
        for (fl.loops.items) |*l| {
            const e = l.wire.items[0];
            const poly = try st[k].cache.polyline(.{ .id = e.id });
            var a = poly[0];
            var b = poly[1];
            if (e.reversed) {
                a = poly[poly.len - 1];
                b = poly[poly.len - 2];
            }
            const mid = (a + b) / @as(Vec3, @splat(2));
            const left = math.normalize(math.cross(nrm, b - a));
            const probe = mid + base.mulS(left, @min(1e-3, math.length(b - a) * 0.1));
            if (where(polys[1 - k], .{ dot(probe, u), dot(probe, v) }, 0) == .inside) {
                // 同向重合：壳 0 的那份交集、并集都要、壳 1 的不要；反向两份都不要
                l.side = if (same and k == 0) .both else .none;
            }
        }
    }
}

/// 找出共面的面对、压印；返回这些面对（不再求网格干涉）
fn coplanar(m: *Model, st: *[2]LoopsStore, shells: [2][]const Face, meshes: *const [2]mesh.ShellMesh, boxes1: []const [2]Vec3) !std.AutoHashMapUnmanaged(u64, void) {
    const gpa = m.gpa;
    var out: std.AutoHashMapUnmanaged(u64, void) = .empty;
    errdefer out.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // 各面原来有几个环（压印会加环，后面的面对只看原来的）
    var counts: [2][]usize = undefined;
    for (&counts, st) |*c, *s| {
        c.* = try a.alloc(usize, s.faces.items.len);
        for (c.*, s.faces.items) |*x, fl| x.* = fl.loops.items.len;
    }
    const planes1 = try a.alloc(?PlaneEq, boxes1.len);
    for (meshes[1].faces.items, planes1) |*f, *p| p.* = planeOf(&f.*.?);
    for (meshes[0].faces.items, 0..) |*fm0, i| {
        const p0 = planeOf(&fm0.*.?) orelse continue;
        const b0 = faceBox(&fm0.*.?);
        for (planes1, boxes1, 0..) |p1o, b1, j| {
            const p1 = p1o orelse continue;
            if (@reduce(.Or, b0[1] < b1[0]) or @reduce(.Or, b1[1] < b0[0])) continue;
            const c = dot(p0.n, p1.n);
            if (@abs(c) < 1 - 1e-9) continue;
            if (@abs(p0.d - std.math.sign(c) * p1.d) > base.tolerance) continue;
            try out.put(gpa, pairKey(i, j), {});
            const u = perpendicular(p0.n);
            const v = math.cross(p0.n, u);
            const pa = try loopPolys(a, &st[0], i, counts[0][i], u, v);
            const pb = try loopPolys(a, &st[1], j, counts[1][j], u, v);
            const same = c > 0;
            switch (relate(pa, pb, base.tolerance * 10)) {
                .disjoint => {},
                .partial => try imprintPartial(st, shells, .{ i, j }, .{ counts[0][i], counts[1][j] }, .{ pa, pb }, u, v, same),
                // 壳 1 的面在壳 0 的面里：压印到壳 0 的面上，重合区是壳 0 的新面
                .second_inside => try imprint(st, 0, i, 1, j, counts[1][j], if (same) .both else .none, .none),
                .first_inside => try imprint(st, 1, j, 0, i, counts[0][i], .none, if (same) .both else .none),
            }
        }
    }
    return out;
}

fn perpendicular(n: Vec3) Vec3 {
    const e: Vec3 = if (@abs(n[0]) < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
    return math.normalize(math.cross(n, e));
}

/// 交线的每个点和每段的中点都落在两个面已有的边界上（只看点不够：两个点的弦两头在边界上、中间穿过面内，实际碰到）
fn alongBoundary(st: *[2]LoopsStore, idx: [2]usize, chain: []const Vec3) !bool {
    for (0..2) |k| for (chain, 0..) |p, n| {
        if ((try st[k].locate(idx[k], p)) == null) return false;
        if (n + 1 < chain.len and (try st[k].locate(idx[k], (p + chain[n + 1]) / @as(Vec3, @splat(2)))) == null) return false;
    };
    return true;
}

/// 一对壳：返回 [交的壳, 并的壳]（用 m.gpa 分配）
fn processShells(m: *Model, sh0: []const Face, sh1: []const Face, tol: f64) ![2]Shell {
    const gpa = m.gpa;
    var cache: EdgeCache = .{ .m = m, .tol = tol };
    defer cache.deinit();
    var meshes: [2]mesh.ShellMesh = undefined;
    meshes[0] = try mesh.tessellate.tessellateShellWith(m, sh0, .exact, &cache);
    defer meshes[0].deinit(gpa);
    meshes[1] = try mesh.tessellate.tessellateShellWith(m, sh1, .exact, &cache);
    defer meshes[1].deinit(gpa);
    for (meshes) |sm| for (sm.faces.items) |f| if (f == null) return error.TessellationFailed;
    var st: [2]LoopsStore = undefined;
    st[0] = try LoopsStore.init(m, &cache, sh0);
    defer st[0].deinit();
    st[1] = try LoopsStore.init(m, &cache, sh1);
    defer st[1].deinit();
    // 每对面：网格包围盒不重叠的跳过
    const boxes1 = try gpa.alloc([2]Vec3, sh1.len);
    defer gpa.free(boxes1);
    for (meshes[1].faces.items, boxes1) |*f, *b| b.* = faceBox(&f.*.?);
    // 共面的两个平面面先压印（见 coplanar），这些面对不再求网格干涉
    var coplanar_pairs = try coplanar(m, &st, .{ sh0, sh1 }, &meshes, boxes1);
    defer coplanar_pairs.deinit(gpa);
    for (sh0, meshes[0].faces.items, 0..) |f0, *fm0, i| {
        const b0 = faceBox(&fm0.*.?);
        for (sh1, meshes[1].faces.items, boxes1, 0..) |f1, *fm1, b1, j| {
            if (@reduce(.Or, b0[1] < b1[0]) or @reduce(.Or, b1[1] < b0[0])) continue;
            if (coplanar_pairs.contains(pairKey(i, j))) continue;
            var segs = try analyze.interference(gpa, tris(&fm0.*.?), tris(&fm1.*.?));
            defer segs.deinit(gpa);
            if (segs.items.len == 0) continue;
            var chains = try analyze.chain(gpa, segs.items);
            defer analyze.freeChains(gpa, &chains);
            for (chains.items) |c| {
                if (c.items.len < 2) continue;
                // 贴着已有边界的干涉线（贴面相接时侧面和压印边碰在一起）：不是新的交线
                if (try alongBoundary(&st, .{ i, j }, c.items)) continue;
                try addIntersection(m, &st, .{ i, j }, .{ f0, f1 }, c.items);
            }
        }
    }
    var cls: [2]Classified = undefined;
    cls[0] = try divideFaces(m, &st[0], sh0, tol);
    defer cls[0].deinit(gpa);
    cls[1] = try divideFaces(m, &st[1], sh1, tol);
    defer cls[1].deinit(gpa);
    for (&cls, 0..) |*c, k| {
        try integrate(m, c);
        try resolveUnknown(m, c, &meshes[1 - k], tol);
    }
    var res: [2]Shell = .{ .empty, .empty };
    errdefer for (&res) |*r| r.deinit(gpa);
    for (cls) |c| for (c.faces.items, c.sides.items) |f, s| switch (s) {
        .inside => try res[0].append(gpa, f),
        .outside, .unknown => try res[1].append(gpa, f),
        .both => {
            try res[0].append(gpa, f);
            try res[1].append(gpa, f);
        },
        .none => {},
    };
    return res;
}

// ─── 测试 ───

const testing = std.testing;
const primitive = model.primitive;

fn expectVolume(m: *Model, s: *const Solid, expected: f64, rel: f64) !void {
    const v = (try mesh.tessellate.solidVolume(m, s, 0.005)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(expected, v, rel);
}

fn expectFaces(s: *const Solid, n: usize) !void {
    try testing.expectEqual(@as(usize, 1), s.shells.items.len);
    try testing.expectEqual(n, s.shells.items[0].items.len);
}

test "布尔：两个错开的立方体，交 / 并 / 差封闭、体积对" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var a = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit(gpa);
    var b = try primitive.cuboid(&m, .{ 0.5, 0.5, 0.5 }, .{ 1.5, 1.5, 1.5 });
    defer b.deinit(gpa);
    var i = try intersect(&m, &a, &b, 0.05);
    defer i.deinit(gpa);
    try expectVolume(&m, &i, 0.125, 1e-6);
    try expectFaces(&i, 6);
    var u = try unite(&m, &a, &b, 0.05);
    defer u.deinit(gpa);
    try expectVolume(&m, &u, 1.875, 1e-6);
    try expectFaces(&u, 12);
    var d = try subtract(&m, &a, &b, 0.05);
    defer d.deinit(gpa);
    try expectVolume(&m, &d, 0.875, 1e-6);
    try expectFaces(&d, 9);
    for ([_]*const Solid{ &i, &u, &d }) |s| try topo.shell.checkSolid(&m, &.{s.shells.items[0].items});
}

test "布尔：共面——贴在大方块侧面上的小板（并）、齐平的凹槽（差）、大方块里贴着顶面的小块（并、交）、只贴着的两块（交是空）" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var big = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 4, 4, 2 });
    defer big.deinit(gpa);
    // 贴在 x = 4 面上的小板：小板的 x = 4 面整个在大方块的 x = 4 面里面（反向重合：两份都去掉）
    var plate = try primitive.cuboid(&m, .{ 4, 1, 0.5 }, .{ 4.5, 3, 1.5 });
    defer plate.deinit(gpa);
    var u = try unite(&m, &big, &plate, 0.05);
    defer u.deinit(gpa);
    try expectVolume(&m, &u, 32 + 0.5 * 2 * 1, 1e-6);
    // 大方块 6 个面（x = 4 那个带洞）+ 小板 5 个面
    try expectFaces(&u, 11);
    try topo.shell.checkSolid(&m, &.{u.shells.items[0].items});
    // 交：只贴着，没有体积
    try testing.expectError(error.EmptyResult, intersect(&m, &big, &plate, 0.05));
    // 差：小板在外面，大方块原样
    var d0 = try subtract(&m, &big, &plate, 0.05);
    defer d0.deinit(gpa);
    try expectVolume(&m, &d0, 32, 1e-6);
    // 齐平的凹槽：小块的顶面在大方块的顶面里（同向重合；差里反过来成反向：两份都去掉，槽口敞开）
    var pocket = try primitive.cuboid(&m, .{ 1, 1, 1 }, .{ 3, 2, 2 });
    defer pocket.deinit(gpa);
    var d = try subtract(&m, &big, &pocket, 0.05);
    defer d.deinit(gpa);
    try expectVolume(&m, &d, 32 - 2, 1e-6);
    // 大方块 6 个面（顶面带洞）+ 槽的 4 个侧面和底
    try expectFaces(&d, 11);
    try topo.shell.checkSolid(&m, &.{d.shells.items[0].items});
    // 并：小块在里面，结果就是大方块（顶面分成重合区和其余两块）
    var inner_union = try unite(&m, &big, &pocket, 0.05);
    defer inner_union.deinit(gpa);
    try expectVolume(&m, &inner_union, 32, 1e-6);
    try topo.shell.checkSolid(&m, &.{inner_union.shells.items[0].items});
    // 交：就是小块（顶面用大方块的那份）
    var inner_common = try intersect(&m, &big, &pocket, 0.05);
    defer inner_common.deinit(gpa);
    try expectVolume(&m, &inner_common, 2, 1e-6);
    try expectFaces(&inner_common, 6);
    // 部分重叠的共面（顶面伸出大方块的顶面，边界穿过）：并、差、交
    var half = try primitive.cuboid(&m, .{ 3, 1, 1 }, .{ 5, 2, 2 });
    defer half.deinit(gpa);
    var hu = try unite(&m, &big, &half, 0.05);
    defer hu.deinit(gpa);
    try expectVolume(&m, &hu, 33, 1e-6);
    try topo.shell.checkSolid(&m, &.{hu.shells.items[0].items});
    var hd = try subtract(&m, &big, &half, 0.05);
    defer hd.deinit(gpa);
    try expectVolume(&m, &hd, 31, 1e-6);
    try topo.shell.checkSolid(&m, &.{hd.shells.items[0].items});
    var hi = try intersect(&m, &big, &half, 0.05);
    defer hi.deinit(gpa);
    try expectVolume(&m, &hi, 1, 1e-6);
    try topo.shell.checkSolid(&m, &.{hi.shells.items[0].items});
}

test "布尔：共面部分重叠——两块等高的方块错开放（顶面、底面都部分重叠），并 / 差 / 交的体积和面数" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var a = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 10, 10, 10 });
    defer a.deinit(gpa);
    var b = try primitive.cuboid(&m, .{ 5, 5, 0 }, .{ 15, 15, 10 });
    defer b.deinit(gpa);
    var u = try unite(&m, &a, &b, 0.1);
    defer u.deinit(gpa);
    try expectVolume(&m, &u, 1750, 1e-6);
    try topo.shell.checkSolid(&m, &.{u.shells.items[0].items});
    var d = try subtract(&m, &a, &b, 0.1);
    defer d.deinit(gpa);
    try expectVolume(&m, &d, 750, 1e-6);
    try topo.shell.checkSolid(&m, &.{d.shells.items[0].items});
    var i = try intersect(&m, &a, &b, 0.1);
    defer i.deinit(gpa);
    try expectVolume(&m, &i, 250, 1e-6);
    try topo.shell.checkSolid(&m, &.{i.shells.items[0].items});
    // 反向的部分重叠：贴在 x = 10 面上、往 y 方向伸出边外的小板（两份重合区都去掉）
    var plate = try primitive.cuboid(&m, .{ 10, 7, 2 }, .{ 12, 13, 6 });
    defer plate.deinit(gpa);
    var up = try unite(&m, &a, &plate, 0.1);
    defer up.deinit(gpa);
    try expectVolume(&m, &up, 1000 + 2 * 6 * 4, 1e-6);
    try topo.shell.checkSolid(&m, &.{up.shells.items[0].items});
}

test "布尔：前臂（盒子 ∪ 横穿顶面的圆柱）再并上一块切到圆柱的板（M7 机甲的盾臂）" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var arm = try primitive.cuboid(&m, .{ -90, -90, -650 }, .{ 90, 90, 0 });
    defer arm.deinit(gpa);
    var elbow = try primitive.cylinder(&m, .{ 0, -100, 0 }, .{ 0, 1, 0 }, 95, 200);
    defer elbow.deinit(gpa);
    var a = try unite(&m, &arm, &elbow, 1);
    defer a.deinit(gpa);
    var shield = try primitive.cuboid(&m, .{ -220, 60, -820 }, .{ 260, 140, -40 });
    defer shield.deinit(gpa);
    // 交线端点投到边上正好落在顶点：原来按参数切边失败（ProjectionFailed）
    var u = try unite(&m, &a, &shield, 1);
    defer u.deinit(gpa);
    try topo.shell.checkSolid(&m, &.{u.shells.items[0].items});
    try testing.expect((try mesh.tessellate.solidVolume(&m, &u, 0.5)) != null);
}

test "布尔：不相交的两个实体——并是两块、差是原样、交是空" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var a = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit(gpa);
    var b = try primitive.cuboid(&m, .{ 3, 0, 0 }, .{ 4, 2, 1 });
    defer b.deinit(gpa);
    var u = try unite(&m, &a, &b, 0.05);
    defer u.deinit(gpa);
    try testing.expectEqual(@as(usize, 2), u.shells.items.len);
    try expectVolume(&m, &u, 3, 1e-6);
    var d = try subtract(&m, &a, &b, 0.05);
    defer d.deinit(gpa);
    try expectVolume(&m, &d, 1, 1e-6);
    try testing.expectError(error.EmptyResult, intersect(&m, &a, &b, 0.05));
    // 两块的实体（上面的并）再减一个只打穿第二块的圆柱：还是两块，第一块不动；再并一个把两块连起来的长方体：一块
    var hole = try primitive.cylinder(&m, .{ 3.5, 1, -1 }, .{ 0, 0, 1 }, 0.25, 3);
    defer hole.deinit(gpa);
    var drilled = try subtract(&m, &u, &hole, 0.05);
    defer drilled.deinit(gpa);
    try testing.expectEqual(@as(usize, 2), drilled.shells.items.len);
    try expectVolume(&m, &drilled, 3 - std.math.pi * 0.0625, 0.01);
    var bridge = try primitive.cuboid(&m, .{ 0.5, 0.25, 0.25 }, .{ 3.25, 0.75, 0.75 });
    defer bridge.deinit(gpa);
    var joined = try unite(&m, &drilled, &bridge, 0.05);
    defer joined.deinit(gpa);
    try testing.expectEqual(@as(usize, 1), joined.shells.items.len);
    try expectVolume(&m, &joined, 3 - std.math.pi * 0.0625 + 2 * 0.5 * 0.5, 0.01);
}

test "布尔：毫米尺度的底板打孔（交线在圆柱接缝上相接）——体积、拓扑封闭" {
    const gpa = testing.allocator;
    for ([_][3]f64{ .{ 15, 15, 5 }, .{ 60, 40, 12 } }) |hole| {
        var m = Model.init(gpa);
        defer m.deinit();
        var a = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 120, 80, 15 });
        defer a.deinit(gpa);
        var c = try primitive.cylinder(&m, .{ hole[0], hole[1], -1 }, .{ 0, 0, 1 }, hole[2], 17);
        defer c.deinit(gpa);
        var d = try subtract(&m, &a, &c, 0.2);
        defer d.deinit(gpa);
        try topo.shell.checkSolid(&m, &.{d.shells.items[0].items});
        // 网格封闭（每条边恰好两个反向三角形），体积和解析值一致
        const v = (try mesh.tessellate.solidVolume(&m, &d, 0.2)) orelse return error.TestUnexpectedResult;
        try testing.expectApproxEqRel(120.0 * 80 * 15 - std.math.pi * hole[2] * hole[2] * 15, v, 1e-3);
    }
}

test "布尔：立方体打通一个圆孔" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var a = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit(gpa);
    var c = try primitive.cylinder(&m, .{ 0.5, 0.5, -0.5 }, .{ 0, 0, 1 }, 0.25, 2);
    defer c.deinit(gpa);
    var d = try subtract(&m, &a, &c, 0.02);
    defer d.deinit(gpa);
    try expectVolume(&m, &d, 1 - std.math.pi / 16.0, 0.01);
    // 六个面（上下两个带孔）+ 孔壁（圆柱的两个半侧面各被上下两个平面截出一段）
    try expectFaces(&d, 8);
    try topo.shell.checkSolid(&m, &.{d.shells.items[0].items});
}
