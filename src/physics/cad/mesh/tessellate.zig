//! 把建模结果（壳 / 实体）网格化：边先按弦高细分成折线（同一条边只分一次，相邻的面共用，网格不开裂），
//! 每个面把边界折线投到曲面的参数域（处理周期曲面的接缝和极点），再和参数域里按弦高采的点一起做
//! 约束 Delaunay 三角化，去掉边界外的三角形，映回三维。
//!
//! 结果：每个面一个 `FaceMesh`（位置、法线、参数、三角形），`ShellMesh.toTriMesh` 合成 `core.math.TriMesh`（tag 是面的序号，
//! 点拣选、布尔来源用），`weld` 合并重合的点得到封闭网格（物理、导航用）。
//!
//! 移植自 truck 94a2088 truck-meshalgo/src/tessellation/{mod,triangulation}.rs（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const model = @import("../model/root.zig");
const Cdt = @import("cdt.zig").Cdt;
const analyze = @import("analyze.zig");
const base = geom.base;
const algo = geom.algo;
const Surface = geom.Surface;
const Model = model.Model;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);

/// 一个面的网格
pub const FaceMesh = struct {
    positions: std.ArrayList([3]f64) = .empty,
    normals: std.ArrayList([3]f64) = .empty,
    uvs: std.ArrayList([2]f64) = .empty,
    triangles: std.ArrayList([3]u32) = .empty,

    pub fn deinit(f: *FaceMesh, gpa: Allocator) void {
        f.positions.deinit(gpa);
        f.normals.deinit(gpa);
        f.uvs.deinit(gpa);
        f.triangles.deinit(gpa);
    }
};

/// 一个壳的网格：每个面一个（边界投不到曲面上时是 null）
pub const ShellMesh = struct {
    faces: std.ArrayList(?FaceMesh) = .empty,

    pub fn deinit(s: *ShellMesh, gpa: Allocator) void {
        for (s.faces.items) |*f| if (f.*) |*x| x.deinit(gpa);
        s.faces.deinit(gpa);
    }

    /// 三角形总数
    pub fn triangleCount(s: *const ShellMesh) usize {
        var n: usize = 0;
        for (s.faces.items) |f| if (f) |x| {
            n += x.triangles.items.len;
        };
        return n;
    }

    /// 合成一个三角网格（面之间不共用点，法线单独给）；tag 是面的序号。调用方用 `TriMesh.free` 和 gpa.free(normals) 释放
    pub fn toTriMesh(s: *const ShellMesh, gpa: Allocator) Allocator.Error!struct { mesh: math.TriMesh, normals: [][3]f64 } {
        var b: math.TriMesh.Builder = .{};
        errdefer b.deinit(gpa);
        var normals: std.ArrayList([3]f64) = .empty;
        errdefer normals.deinit(gpa);
        for (s.faces.items, 0..) |f, fi| if (f) |x| {
            const off: u32 = @intCast(b.vertices.items.len);
            try b.vertices.appendSlice(gpa, x.positions.items);
            try normals.appendSlice(gpa, x.normals.items);
            for (x.triangles.items) |t| {
                try b.triangles.append(gpa, .{ t[0] + off, t[1] + off, t[2] + off });
                try b.tags.append(gpa, @intCast(fi));
            }
        };
        return .{
            .mesh = .{ .vertices = try b.vertices.toOwnedSlice(gpa), .triangles = try b.triangles.toOwnedSlice(gpa), .tags = try b.tags.toOwnedSlice(gpa) },
            .normals = try normals.toOwnedSlice(gpa),
        };
    }
};

/// 合并位置完全相同的点（相邻的面共用边的折线，边界点是同一个值），去掉退化的三角形；结果用 TriMesh.free 释放
pub fn weld(gpa: Allocator, mesh: math.TriMesh) Allocator.Error!math.TriMesh {
    var map: std.AutoHashMapUnmanaged([3]u64, u32) = .empty;
    defer map.deinit(gpa);
    var verts: std.ArrayList([3]f64) = .empty;
    errdefer verts.deinit(gpa);
    const remap = try gpa.alloc(u32, mesh.vertices.len);
    defer gpa.free(remap);
    for (mesh.vertices, remap) |v, *r| {
        const k: [3]u64 = .{ @bitCast(v[0] + 0.0), @bitCast(v[1] + 0.0), @bitCast(v[2] + 0.0) };
        const e = try map.getOrPut(gpa, k);
        if (!e.found_existing) {
            e.value_ptr.* = @intCast(verts.items.len);
            try verts.append(gpa, v);
        }
        r.* = e.value_ptr.*;
    }
    var tris: std.ArrayList([3]u32) = .empty;
    errdefer tris.deinit(gpa);
    var tags: std.ArrayList(u32) = .empty;
    errdefer tags.deinit(gpa);
    for (mesh.triangles, 0..) |t, i| {
        const n = [3]u32{ remap[t[0]], remap[t[1]], remap[t[2]] };
        if (n[0] == n[1] or n[1] == n[2] or n[2] == n[0]) continue;
        try tris.append(gpa, n);
        if (mesh.tags.len > 0) try tags.append(gpa, mesh.tags[i]);
    }
    return .{ .vertices = try verts.toOwnedSlice(gpa), .triangles = try tris.toOwnedSlice(gpa), .tags = try tags.toOwnedSlice(gpa) };
}

/// 边界点投到曲面上的方式
pub const Mode = enum {
    /// 边的曲线严格在曲面上：只用搜参数
    exact,
    /// 曲线不一定在曲面上：搜不到时投到最近点（更慢）
    robust,
};

/// 壳的网格化（tol：弦高，≥ tolerance）
pub fn tessellateShell(m: *Model, shell: []const topo.Face, tol: f64, mode: Mode) !ShellMesh {
    var cache: EdgeCache = .{ .m = m, .tol = tol };
    defer cache.deinit();
    return tessellateShellWith(m, shell, mode, &cache);
}

/// 同上，边的折线用调用方的缓存（弦高是 cache.tol；布尔接着用这些折线定位交线的端点）
pub fn tessellateShellWith(m: *Model, shell: []const topo.Face, mode: Mode, cache: *EdgeCache) !ShellMesh {
    std.debug.assert(cache.tol >= base.tolerance);
    const gpa = m.gpa;
    var res: ShellMesh = .{};
    errdefer res.deinit(gpa);
    for (shell) |f| {
        var fm = try tessellateFace(m, f, cache.tol, mode, cache);
        errdefer if (fm) |*x| x.deinit(gpa);
        try res.faces.append(gpa, fm);
    }
    return res;
}

/// 实体的网格化：所有壳的面放在一起（tag 是面在实体里的序号，按壳的顺序）
pub fn tessellateSolid(m: *Model, solid: *const topo.Solid, tol: f64, mode: Mode) !ShellMesh {
    var all: topo.Shell = .empty;
    defer all.deinit(m.gpa);
    for (solid.shells.items) |sh| try all.appendSlice(m.gpa, sh.items);
    return tessellateShell(m, all.items, tol, mode);
}

/// 边的折线（绝对方向）缓存：同一条边在相邻的面里用同一串点
pub const EdgeCache = struct {
    m: *Model,
    tol: f64,
    map: std.AutoHashMapUnmanaged(u64, std.ArrayList(Vec3)) = .empty,

    pub fn deinit(c: *EdgeCache) void {
        var it = c.map.valueIterator();
        while (it.next()) |l| l.deinit(c.m.gpa);
        c.map.deinit(c.m.gpa);
    }

    /// 指定一条边的折线（拷一份；已有的替换掉）
    pub fn put(c: *EdgeCache, id: topo.EdgeId, pts: []const Vec3) Allocator.Error!void {
        const gpa = c.m.gpa;
        var l: std.ArrayList(Vec3) = .empty;
        errdefer l.deinit(gpa);
        try l.appendSlice(gpa, pts);
        const r = try c.map.getOrPut(gpa, topo.key(id));
        if (r.found_existing) r.value_ptr.deinit(gpa);
        r.value_ptr.* = l;
    }

    /// 边的折线（绝对方向），没有就按弦高细分曲线。切片活到下一次 put / polyline
    pub fn polyline(c: *EdgeCache, e: topo.Edge) ![]const Vec3 {
        const gpa = c.m.gpa;
        const r = try c.map.getOrPut(gpa, topo.key(e.id));
        if (!r.found_existing) {
            r.value_ptr.* = .empty;
            errdefer _ = c.map.remove(topo.key(e.id));
            const curve = c.m.curve(.{ .id = e.id });
            var d = try curve.parameterDivision(gpa, curve.range(), c.tol);
            d.params.deinit(gpa);
            // 两端用点的坐标（和拓扑完全一致，相邻的边在端点处的点也就一致）
            const pts = d.points.items;
            pts[0] = c.m.point(c.m.front(.{ .id = e.id })).*;
            pts[pts.len - 1] = c.m.point(c.m.back(.{ .id = e.id })).*;
            // 去掉贴在一起的点（容差内；两端保留）：三角剖分会把它们并成一个，相邻的面要是没并就出 T 形接缝、网格不封闭
            var n: usize = 1;
            for (pts[1..], 1..) |p, i| {
                const last = i == pts.len - 1;
                if (base.near(p, pts[n - 1])) {
                    if (last and n > 1) pts[n - 1] = p;
                    continue;
                }
                pts[n] = p;
                n += 1;
            }
            d.points.shrinkRetainingCapacity(@max(n, 2));
            r.value_ptr.* = d.points;
        }
        return r.value_ptr.items;
    }
};

const SurfacePoint = struct { uv: Vec2, p: Vec3 };
const Loop = std.ArrayList(SurfacePoint);

/// 点在曲面上的参数：先带提示、再不带提示搜；robust 时搜不到就取最近点。
/// 带提示搜到了非周期方向的参数范围外时不带提示再搜一次：极点附近同一个点有两组参数（旋转面的 (t, v) 和
/// (-t, v + π)），提示在极点上时牛顿法会走到范围外那组，边界在参数域里翻到另一边、三角化出错
/// （球心在某些位置时网格不封闭：做轴承的钢球时碰到）
pub fn searchUv(s: *const Surface, p: Vec3, hint: ?Vec2, mode: Mode) ?Vec2 {
    const h: algo.Hint2 = if (hint) |x| .{ .parameter = x } else .none;
    const hinted = if (hint != null) s.searchParameter(p, h, 100) else null;
    if (hinted) |x| if (!inRange(s, x)) {
        if (s.searchParameter(p, .none, 100)) |y| if (inRange(s, y)) return .{ y[0], y[1] };
    };
    const r = hinted orelse s.searchParameter(p, .none, 100) orelse switch (mode) {
        .exact => null,
        .robust => s.searchNearestParameter(p, h, 100) orelse s.searchNearestParameter(p, .none, 100),
    };
    return if (r) |x| .{ x[0], x[1] } else null;
}

/// 参数在非周期、有界的方向上都不出范围（容差内）
fn inRange(s: *const Surface, uv: anytype) bool {
    const rg = s.range();
    const periods = [2]?f64{ s.uPeriod(), s.vPeriod() };
    inline for (0..2) |k| if (periods[k] == null) if (finite(rg[k])) |r| {
        if (uv[k] < r[0] - base.tolerance or uv[k] > r[1] + base.tolerance) return false;
    };
    return true;
}

/// u 加减整数个周期里离 target 最近的那个
pub fn minDiff(u: f64, target: f64, period: f64) f64 {
    var best = u;
    var k: f64 = -2;
    while (k <= 2) : (k += 1) {
        const x = u + k * period;
        if (@abs(x - target) < @abs(best - target)) best = x;
    }
    return best;
}

fn finite(r: base.Range) ?[2]f64 {
    return if (base.isBounded(r)) r else null;
}

/// 一个边界环的点投到参数域：周期方向取离上一点最近的周期；经过极点（偏导退化）时补一个点沿边界走
fn boundaryPiece(gpa: Allocator, s: *const Surface, pts3: []const Vec3, mode: Mode) !?Loop {
    const up = s.uPeriod();
    const vp = s.vPeriod();
    const rg = s.range();
    var out: Loop = .empty;
    errdefer out.deinit(gpa);
    var prev: ?Vec2 = null;
    for (pts3) |p| {
        var uv = searchUv(s, p, prev, mode) orelse {
            out.deinit(gpa);
            return null;
        };
        if (prev) |q| {
            if (up) |per| uv[0] = minDiff(uv[0], q[0], per);
            if (vp) |per| uv[1] = minDiff(uv[1], q[1], per);
            if (!base.near(q[0], uv[0]) and base.soSmall(s.uder(q[0], q[1]))) {
                try out.append(gpa, .{ .uv = .{ uv[0], q[1] }, .p = p });
            } else if (!base.near(q[1], uv[1]) and base.soSmall(s.vder(q[0], q[1]))) {
                try out.append(gpa, .{ .uv = .{ q[0], uv[1] }, .p = p });
            }
        }
        try out.append(gpa, .{ .uv = uv, .p = p });
        prev = uv;
    }
    // 整体挪到重心所在的周期里
    var g: Vec2 = .{ 0, 0 };
    for (out.items) |x| g += x.uv;
    g /= @splat(@floatFromInt(out.items.len));
    if (up) |per| if (finite(rg[0])) |r| {
        const q = @floor((g[0] - r[0]) / per);
        for (out.items) |*x| x.uv[0] -= q * per;
    };
    if (vp) |per| if (finite(rg[1])) |r| {
        const q = @floor((g[1] - r[0]) / per);
        for (out.items) |*x| x.uv[1] -= q * per;
    };
    const last = out.items[out.items.len - 1];
    if (!base.near(out.items[0].uv, last.uv)) {
        if (base.soSmall(s.uder(last.uv[0], last.uv[1])) or base.soSmall(s.vder(last.uv[0], last.uv[1]))) try out.append(gpa, out.items[0]);
    }
    return out;
}

/// 参数域里 p 到 q 的直线段在曲面上按弦高细分的点（含两端）
fn polylineOnSurface(gpa: Allocator, s: *const Surface, p: SurfacePoint, q: SurfacePoint, tol: f64) !Loop {
    const C = struct {
        s: *const Surface,
        a: Vec2,
        b: Vec2,
        pub fn subs(c: @This(), t: f64) Vec3 {
            const uv = c.a + (c.b - c.a) * @as(Vec2, @splat(t));
            return c.s.subs(uv[0], uv[1]);
        }
    };
    const c: C = .{ .s = s, .a = p.uv, .b = q.uv };
    var d = try algo.parameterDivision(gpa, c, .{ 0, 1 }, tol);
    defer d.deinit(gpa);
    var out: Loop = .empty;
    errdefer out.deinit(gpa);
    for (d.params.items, d.points.items) |t, pt| try out.append(gpa, .{ .uv = p.uv + (q.uv - p.uv) * @as(Vec2, @splat(t)), .p = pt });
    return out;
}

/// 按周期把一条跨过接缝的开曲线归到 [u0, u1] 里：越过 u1 的部分挪回一个周期、接到前面（truck 的 normalize_range）
fn normalizeRange(gpa: Allocator, curve: *Loop, comptime k: usize, r: [2]f64) !void {
    const items = curve.items;
    const tmp = @min(items[0].uv[k], items[items.len - 1].uv[k]) + base.tolerance;
    const del = @floor((tmp - r[0]) / (r[1] - r[0])) * (r[1] - r[0]);
    for (items) |*p| p.uv[k] -= del;
    const c0 = items[0].uv[k];
    const i = for (items, 0..) |p, idx| {
        if ((c0 - r[1]) * (p.uv[k] - r[1]) < 0) break idx;
    } else return;
    var tail: Loop = .empty;
    defer tail.deinit(gpa);
    try tail.append(gpa, items[i]);
    try tail.appendSlice(gpa, items[i + 1 .. items.len - 1]);
    curve.shrinkRetainingCapacity(i + 1);
    const first_lower = curve.items[0].uv[k] < curve.items[curve.items.len - 1].uv[k];
    const shift_list = if (first_lower) tail.items else curve.items;
    for (shift_list) |*p| p.uv[k] -= r[1] - r[0];
    try tail.appendSlice(gpa, curve.items);
    curve.clearRetainingCapacity();
    try curve.appendSlice(gpa, tail.items);
}

fn loopOrientation(l: []const SurfacePoint) bool {
    var sum: f64 = 0;
    for (l, 0..) |p, i| {
        const q = l[(i + 1) % l.len];
        sum += (q.uv[0] + p.uv[0]) * (q.uv[1] - p.uv[1]);
    }
    return sum > 0;
}

/// 参数域里的边界：若干个闭合环（外边界逆时针，洞顺时针）
const Boundary = struct {
    loops: std.ArrayList(Loop) = .empty,
    /// 按 u 分桶的边界线段（includes 用）：第 k 桶是 segs[start[k]..start[k+1]]，线段的 u 范围碰到哪些桶就放进哪些桶。
    /// 原来每次判断遍历全部线段，网格化对每个采样点和每个三角形都问一次：5 圈的弹簧侧面（边界几千段、采样点几万个）
    /// 网格化要 65 秒
    segs: std.ArrayList([2]Vec2) = .empty,
    start: std.ArrayList(u32) = .empty,
    u0: f64 = 0,
    du: f64 = 1,

    fn deinit(b: *Boundary, gpa: Allocator) void {
        for (b.loops.items) |*l| l.deinit(gpa);
        b.loops.deinit(gpa);
        b.segs.deinit(gpa);
        b.start.deinit(gpa);
    }

    /// 建 includes 用的分桶：桶数取线段数的平方根
    fn buildIndex(b: *Boundary, gpa: Allocator) !void {
        var n: usize = 0;
        var lo: f64 = std.math.inf(f64);
        var hi: f64 = -std.math.inf(f64);
        for (b.loops.items) |l| for (l.items) |p| {
            n += 1;
            lo = @min(lo, p.uv[0]);
            hi = @max(hi, p.uv[0]);
        };
        if (n == 0) return;
        const k: usize = std.math.clamp(std.math.sqrt(n), 1, 4096);
        b.u0 = lo;
        b.du = if (hi > lo) (hi - lo) / @as(f64, @floatFromInt(k)) else 1;
        const counts = try gpa.alloc(u32, k + 1);
        defer gpa.free(counts);
        @memset(counts, 0);
        // 两遍：先数每桶多少、再填
        for (0..2) |pass| {
            if (pass == 1) {
                try b.start.resize(gpa, k + 1);
                var acc: u32 = 0;
                for (counts[0..k], 0..) |c, i| {
                    b.start.items[i] = acc;
                    acc += c;
                }
                b.start.items[k] = acc;
                try b.segs.resize(gpa, acc);
                @memset(counts, 0);
            }
            for (b.loops.items) |l| for (l.items, 0..) |p, i| {
                const q = l.items[(i + 1) % l.items.len];
                const k0 = b.bucket(@min(p.uv[0], q.uv[0]), k);
                const k1 = b.bucket(@max(p.uv[0], q.uv[0]), k);
                for (k0..k1 + 1) |j| {
                    if (pass == 1) b.segs.items[b.start.items[j] + counts[j]] = .{ p.uv, q.uv };
                    counts[j] += 1;
                }
            };
        }
    }

    fn bucket(b: *const Boundary, u: f64, k: usize) usize {
        const x = (u - b.u0) / b.du;
        if (!(x > 0)) return 0;
        return @min(k - 1, @as(usize, @intFromFloat(x)));
    }

    /// 把拼好的几段（每段去掉最后一点）接成闭合环
    fn pushJoined(b: *Boundary, gpa: Allocator, parts: []const []const SurfacePoint) !void {
        var l: Loop = .empty;
        errdefer l.deinit(gpa);
        for (parts) |p| if (p.len > 0) try l.appendSlice(gpa, p[0 .. p.len - 1]);
        try b.loops.append(gpa, l);
    }

    fn build(gpa: Allocator, pieces: []Loop, s: *const Surface, tol: f64) !Boundary {
        var b: Boundary = .{};
        errdefer b.deinit(gpa);
        var open: std.ArrayList(Loop) = .empty;
        defer {
            for (open.items) |*l| l.deinit(gpa);
            open.deinit(gpa);
        }
        for (pieces) |*piece| {
            const it = piece.items;
            if (math.length(it[0].uv - it[it.len - 1].uv) < 1e-3) {
                _ = piece.pop();
                try b.loops.append(gpa, piece.*);
            } else try open.append(gpa, piece.*);
            piece.* = .empty;
        }
        const rg = s.range();
        const ur = finite(rg[0]);
        const vr = finite(rg[1]);
        const SP = struct {
            fn at(sf: *const Surface, u: f64, v: f64) SurfacePoint {
                return .{ .uv = .{ u, v }, .p = sf.subs(u, v) };
            }
        };
        if (open.items.len == 1 and ur != null and vr != null) {
            // 一条跨接缝的开曲线：沿参数域的边补成闭合环
            var curve = open.pop().?;
            defer curve.deinit(gpa);
            const u = ur.?;
            const v = vr.?;
            const p0 = curve.items[0].uv;
            const q0 = curve.items[curve.items.len - 1].uv;
            const k: usize, const x0: [2]f64, const y0: [2]f64 = if (p0[0] < q0[0] - base.tolerance)
                .{ 0, .{ u[0], v[1] }, .{ u[1], v[1] } }
            else if (q0[0] < p0[0] - base.tolerance)
                .{ 0, .{ u[1], v[0] }, .{ u[0], v[0] } }
            else if (p0[1] < q0[1] - base.tolerance)
                .{ 1, .{ u[0], v[0] }, .{ u[0], v[1] } }
            else if (q0[1] < p0[1] - base.tolerance)
                .{ 1, .{ u[1], v[1] }, .{ u[1], v[0] } }
            else
                return b;
            if (k == 0) try normalizeRange(gpa, &curve, 0, u) else try normalizeRange(gpa, &curve, 1, v);
            const p = curve.items[0];
            const q = curve.items[curve.items.len - 1];
            const x = SP.at(s, x0[0], x0[1]);
            const y = SP.at(s, y0[0], y0[1]);
            var a0 = try polylineOnSurface(gpa, s, q, y, tol);
            defer a0.deinit(gpa);
            var a1 = try polylineOnSurface(gpa, s, y, x, tol);
            defer a1.deinit(gpa);
            var a2 = try polylineOnSurface(gpa, s, x, p, tol);
            defer a2.deinit(gpa);
            try b.pushJoined(gpa, &.{ a0.items, a1.items, a2.items, curve.items });
        } else if (open.items.len == 2) {
            // 两条开曲线（圆柱侧面这种带孔的周期面）：用参数域里的直线段连成一个环
            var c1 = open.pop().?;
            defer c1.deinit(gpa);
            var c0 = open.pop().?;
            defer c0.deinit(gpa);
            const p0 = c0.items[0].uv;
            const p1 = c0.items[c0.items.len - 1].uv;
            const q0 = c1.items[0].uv;
            const q1 = c1.items[c1.items.len - 1].uv;
            if (!base.near(p0[0], p1[0]) and !base.near(q0[0], q1[0])) {
                if (ur) |u| {
                    try normalizeRange(gpa, &c0, 0, u);
                    try normalizeRange(gpa, &c1, 0, u);
                }
            } else if (!base.near(p0[1], p1[1]) and !base.near(q0[1], q1[1])) {
                if (vr) |v| {
                    try normalizeRange(gpa, &c0, 1, v);
                    try normalizeRange(gpa, &c1, 1, v);
                }
            }
            var l0 = try polylineOnSurface(gpa, s, c0.items[c0.items.len - 1], c1.items[0], tol);
            defer l0.deinit(gpa);
            var l1 = try polylineOnSurface(gpa, s, c1.items[c1.items.len - 1], c0.items[0], tol);
            defer l1.deinit(gpa);
            try b.pushJoined(gpa, &.{ c0.items, l0.items, c1.items, l1.items });
        }
        // 没有逆时针的环（都是洞，如整个球面去掉几个孔）：加上整个参数域的边框
        const any_ccw = for (b.loops.items) |l| {
            if (loopOrientation(l.items)) break true;
        } else false;
        if (!any_ccw and ur != null and vr != null) {
            const u = ur.?;
            const v = vr.?;
            const c = [_]SurfacePoint{ SP.at(s, u[0], v[0]), SP.at(s, u[1], v[0]), SP.at(s, u[1], v[1]), SP.at(s, u[0], v[1]) };
            var parts: [4]Loop = undefined;
            var made: usize = 0;
            defer for (parts[0..made]) |*x| x.deinit(gpa);
            for (0..4) |i| {
                parts[i] = try polylineOnSurface(gpa, s, c[i], c[(i + 1) % 4], tol);
                made += 1;
            }
            try b.pushJoined(gpa, &.{ parts[0].items, parts[1].items, parts[2].items, parts[3].items });
        }
        try b.buildIndex(gpa);
        return b;
    }

    /// 点在不在边界围成的区域里：绕数 > 0（外边界逆时针 +1、洞顺时针 -1），正好在边上算不在。
    /// 往 +v 方向射线，只看点所在 u 桶里的线段；线段的 u 区间按半开 [min, max) 算（射线正好过顶点时不重复数）
    fn includes(b: *const Boundary, c: Vec2) bool {
        if (b.start.items.len < 2) return b.includesSlow(c);
        const k = b.start.items.len - 1;
        const j = b.bucket(c[0], k);
        var counter: i32 = 0;
        for (b.segs.items[b.start.items[j]..b.start.items[j + 1]]) |s| {
            const p = s[0];
            const q = s[1];
            if ((p[0] <= c[0]) == (q[0] <= c[0])) {
                // 竖直的线段：点正好在它上面时算在边上
                if (@abs(p[0] - c[0]) < base.tolerance and @abs(q[0] - c[0]) < base.tolerance and (c[1] - p[1]) * (c[1] - q[1]) <= 0) return false;
                continue;
            }
            const vc = p[1] + (c[0] - p[0]) * (q[1] - p[1]) / (q[0] - p[0]);
            if (@abs(vc - c[1]) < base.tolerance) return false;
            if (vc > c[1]) counter += if (q[0] < p[0]) 1 else -1;
        }
        return counter > 0;
    }

    /// 没建分桶时：沿一个由点哈希出的方向射线数全部线段的穿越（移植自 truck 的做法）
    fn includesSlow(b: *const Boundary, c: Vec2) bool {
        const t = std.math.tau * base.hash1(c);
        const r = Vec2{ @cos(t), @sin(t) };
        var counter: i32 = 0;
        for (b.loops.items) |l| for (l.items, 0..) |p0, i| {
            const p1 = l.items[(i + 1) % l.items.len];
            const a = p0.uv - c;
            const bb = p1.uv - c;
            const s0 = r[0] * a[1] - r[1] * a[0];
            const s1 = r[0] * bb[1] - r[1] * bb[0];
            const s2 = a[0] * bb[1] - a[1] * bb[0];
            const x = s2 / (s1 - s0);
            if (base.soSmall(x) and s0 * s1 < 0) return false;
            if (x > 0 and s0 <= 0 and s1 > 0) counter += 1 else if (x > 0 and s0 >= 0 and s1 < 0) counter -= 1;
        };
        return counter > 0;
    }

    fn bounds(b: *const Boundary) [2]Vec2 {
        var lo: Vec2 = @splat(std.math.inf(f64));
        var hi: Vec2 = @splat(-std.math.inf(f64));
        for (b.loops.items) |l| for (l.items) |p| {
            lo = @min(lo, p.uv);
            hi = @max(hi, p.uv);
        };
        return .{ lo, hi };
    }
};

/// 参数域的各向异性：曲面在 bb 里 3×3 个点上 v 向偏导长度的平均 ÷ u 向的（夹在 1e-4～1e4，退化时 1）。
/// 参数域里两个方向对应的三维长度差很多时（弹簧侧面：u 是截面圆、v 是 5 圈螺旋，都在 [0, 1]），采样点列距比行距大几十倍，
/// 参数域里的 Delaunay 三角形极细长、每插一个点连锁翻很多条边（弹簧一个面 10 秒）；按它缩放成大致各向同性再剖分，
/// 三角形在三维里的形状也好
fn anisotropy(s: *const Surface, bb: [2]Vec2) f64 {
    var su: f64 = 0;
    var sv: f64 = 0;
    for (0..3) |i| for (0..3) |j| {
        const u = bb[0][0] + (bb[1][0] - bb[0][0]) * (@as(f64, @floatFromInt(i)) + 0.5) / 3;
        const v = bb[0][1] + (bb[1][1] - bb[0][1]) * (@as(f64, @floatFromInt(j)) + 0.5) / 3;
        su += math.length(s.uder(u, v));
        sv += math.length(s.vder(u, v));
    };
    if (!(su > 1e-12) or !(sv > 1e-12)) return 1;
    return std.math.clamp(sv / su, 1e-4, 1e4);
}

/// 一个面的网格化；边界投不到曲面上时 null
fn tessellateFace(m: *Model, f: topo.Face, tol: f64, mode: Mode, cache: *EdgeCache) !?FaceMesh {
    const gpa = m.gpa;
    const s = m.surface(f);
    // 绝对边界（曲面按绝对方向），最后按面的朝向翻转三角形
    var pieces: std.ArrayList(Loop) = .empty;
    defer {
        for (pieces.items) |*l| l.deinit(gpa);
        pieces.deinit(gpa);
    }
    var pts: std.ArrayList(Vec3) = .empty;
    defer pts.deinit(gpa);
    for (m.absoluteBoundaries(f)) |w| {
        pts.clearRetainingCapacity();
        for (w.items) |e| {
            const poly = try cache.polyline(e);
            if (e.reversed) {
                var i = poly.len;
                while (i > 1) {
                    i -= 1;
                    try pts.append(gpa, poly[i]);
                }
            } else try pts.appendSlice(gpa, poly[0 .. poly.len - 1]);
        }
        try pts.append(gpa, pts.items[0]);
        const piece = (try boundaryPiece(gpa, s, pts.items, mode)) orelse return null;
        try pieces.append(gpa, piece);
    }
    var bnd = try Boundary.build(gpa, pieces.items, s, tol);
    defer bnd.deinit(gpa);
    if (bnd.loops.items.len == 0) return null;
    const bb = bnd.bounds();
    // 三角剖分在缩放过的参数域里做（v 乘 sc[1]），输出时换回来
    const sc: Vec2 = .{ 1, anisotropy(s, bb) };
    var cdt = try Cdt.init(gpa, bb[0] * sc, bb[1] * sc);
    defer cdt.deinit();
    // 边界点和约束；记下边界点的三维坐标（和边的折线完全一致）
    var bmap: std.AutoHashMapUnmanaged(u32, Vec3) = .empty;
    defer bmap.deinit(gpa);
    for (bnd.loops.items) |l| {
        const idx = try gpa.alloc(?u32, l.items.len);
        defer gpa.free(idx);
        for (l.items, idx) |p, *x| {
            x.* = try cdt.insert(p.uv * sc);
            if (x.*) |i| try bmap.put(gpa, i, p.p);
        }
        // 加不上的约束（和已有约束相交）先记下起点，等下一点再试
        var prev: ?usize = null;
        for (0..idx.len) |i| {
            const j = (i + 1) % idx.len;
            const vj = idx[j] orelse continue;
            if (prev) |p| {
                const v = idx[p] orelse continue;
                if (try cdt.addConstraint(v, vj)) prev = null;
            } else {
                const vi = idx[i] orelse continue;
                if (!try cdt.addConstraint(vi, vj)) prev = i;
            }
        }
    }
    // 参数域里的采样点（在边界里的），相邻采样点之间加约束
    {
        var div = try s.parameterDivision(gpa, .{ .{ bb[0][0], bb[1][0] }, .{ bb[0][1], bb[1][1] } }, tol);
        defer div.deinit(gpa);
        const nu = div.u.items.len;
        const nv = div.v.items.len;
        const grid = try gpa.alloc(?u32, nu * nv);
        defer gpa.free(grid);
        for (div.u.items, 0..) |u, i| for (div.v.items, 0..) |v, j| {
            grid[i * nv + j] = if (bnd.includes(.{ u, v })) try cdt.insert(Vec2{ u, v } * sc) else null;
        };
        for (0..nu) |i| for (0..nv) |j| {
            const x = grid[i * nv + j] orelse continue;
            if (j + 1 < nv) if (grid[i * nv + j + 1]) |y| {
                _ = try cdt.addConstraint(x, y);
            };
            if (i + 1 < nu) if (grid[(i + 1) * nv + j]) |z| {
                _ = try cdt.addConstraint(x, z);
            };
        };
    }
    // 输出
    const tris = try cdt.triangles(gpa);
    defer gpa.free(tris);
    var fm: FaceMesh = .{};
    errdefer fm.deinit(gpa);
    var vmap: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer vmap.deinit(gpa);
    for (tris) |t| {
        const a = cdt.point(t[0]) / sc;
        const b = cdt.point(t[1]) / sc;
        const c = cdt.point(t[2]) / sc;
        const ab = b - a;
        const ac = c - a;
        const area = ab[0] * ac[1] - ab[1] * ac[0];
        if (base.soSmall2(area) or !bnd.includes(a + (ab + ac) / @as(Vec2, @splat(3)))) continue;
        var out: [3]u32 = undefined;
        for (t, &out) |vi, *o| {
            const e = try vmap.getOrPut(gpa, vi);
            if (!e.found_existing) {
                const uv = cdt.point(vi) / sc;
                e.value_ptr.* = @intCast(fm.positions.items.len);
                try fm.positions.append(gpa, bmap.get(vi) orelse s.subs(uv[0], uv[1]));
                try fm.uvs.append(gpa, uv);
                try fm.normals.append(gpa, s.normal(uv[0], uv[1]));
            }
            o.* = e.value_ptr.*;
        }
        try fm.triangles.append(gpa, out);
    }
    // 三角形的绕向和法线一致（参数域里的逆时针未必对应曲面的法向）
    for (fm.triangles.items) |*t| {
        const p0: Vec3 = fm.positions.items[t[0]];
        const p1: Vec3 = fm.positions.items[t[1]];
        const p2: Vec3 = fm.positions.items[t[2]];
        const ng = math.cross(p1 - p0, p2 - p0);
        const nv: Vec3 = @as(Vec3, fm.normals.items[t[0]]) + @as(Vec3, fm.normals.items[t[1]]) + @as(Vec3, fm.normals.items[t[2]]);
        if (@reduce(.Add, ng * nv) < 0) std.mem.swap(u32, &t[1], &t[2]);
    }
    if (f.reversed) {
        for (fm.triangles.items) |*t| std.mem.swap(u32, &t[1], &t[2]);
        for (fm.normals.items) |*n| n.* = -@as(Vec3, n.*);
    }
    return fm;
}

/// 壳里的「棱」：两侧的面在边的折线中间那个点上法向夹角超过 min_angle（弧度）的边，和只属于一个面的边；
/// 光滑相接的边（圆柱的接缝、相切的面之间）不算。画线框、选边用。
/// mesh 是这个壳用 cache 网格化的结果（面和 shell 一一对应）：边界点是折线上的同一个值，法线直接取面网格里那个点的（已按面的朝向翻好）；
/// 原来每条边在两个面上不带提示搜参数（整张曲面先采 51×51 个格点），66 齿内齿圈调试构建 8 秒。
/// 面网格里找不到这个点时（面网格化失败）才搜。结果用 m.gpa，调用方 deinit
pub fn featureEdges(m: *Model, shell: []const topo.Face, mesh: *const ShellMesh, cache: *EdgeCache, min_angle: f64) !std.ArrayList(topo.Edge) {
    std.debug.assert(mesh.faces.items.len == shell.len);
    const gpa = m.gpa;
    // 边 → 用它的面（在 shell 里的序号，最多记两个）
    const Use = struct { faces: [2]u32, n: u8 = 0, edge: topo.Edge };
    var uses: std.array_hash_map.Auto(u64, Use) = .empty;
    defer uses.deinit(gpa);
    for (shell, 0..) |f, fi| {
        var it = m.faceEdges(f);
        while (it.next()) |e| {
            const r = try uses.getOrPut(gpa, topo.key(e.id));
            if (!r.found_existing) r.value_ptr.* = .{ .faces = undefined, .edge = .{ .id = e.id } };
            if (r.value_ptr.n < 2) r.value_ptr.faces[r.value_ptr.n] = @intCast(fi);
            r.value_ptr.n +|= 1;
        }
    }
    var out: std.ArrayList(topo.Edge) = .empty;
    errdefer out.deinit(gpa);
    const cos_min = @cos(min_angle);
    for (uses.values()) |u| {
        if (u.n != 2) {
            try out.append(gpa, u.edge);
            continue;
        }
        const poly = try cache.polyline(u.edge);
        const p = poly[poly.len / 2];
        var normals: [2]Vec3 = undefined;
        const ok = for (u.faces, &normals) |fi, *n| {
            n.* = meshNormalAt(mesh.faces.items[fi], p) orelse blk: {
                const f = shell[fi];
                const s = m.surface(f);
                const uv = s.searchNearestParameter(p, .none, 100) orelse break false;
                const raw = s.normal(uv[0], uv[1]);
                break :blk if (f.reversed) -raw else raw;
            };
        } else true;
        if (!ok or @reduce(.Add, normals[0] * normals[1]) < cos_min) try out.append(gpa, u.edge);
    }
    return out;
}

/// 面网格里位置正好是 p 的点的法线
fn meshNormalAt(fm: ?FaceMesh, p: Vec3) ?Vec3 {
    const x = fm orelse return null;
    for (x.positions.items, x.normals.items) |q, n| if (@reduce(.And, @as(Vec3, q) == p)) return n;
    return null;
}

/// 实体网格化、焊接后的体积；有面网格化不了或焊接后不封闭时 null（检查建模 / 布尔结果用）
pub fn solidVolume(m: *Model, s: *const topo.Solid, tol: f64) !?f64 {
    return solidVolumeWith(m, s, tol, .exact);
}

/// 同上，指定边界点投到曲面上的方式（读入的 STEP 边不一定严格在面上，用 robust）
pub fn solidVolumeWith(m: *Model, s: *const topo.Solid, tol: f64, mode: Mode) !?f64 {
    const gpa = m.gpa;
    var sm = try tessellateSolid(m, s, tol, mode);
    defer sm.deinit(gpa);
    for (sm.faces.items) |f| if (f == null) return null;
    const tm = try sm.toTriMesh(gpa);
    defer tm.mesh.free(gpa);
    defer gpa.free(tm.normals);
    const w = try weld(gpa, tm.mesh);
    defer w.free(gpa);
    return analyze.closedVolume(gpa, .{ .vertices = w.vertices, .triangles = w.triangles });
}

// ─── 测试 ───

const testing = std.testing;
const builder = model.builder;
const primitive = model.primitive;

fn expectVolume(m: *Model, s: *const topo.Solid, tol: f64) !f64 {
    return (try solidVolume(m, s, tol)) orelse error.TestUnexpectedResult;
}

test "网格化：立方体封闭、体积 1，每个面的法线朝外" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const v = try builder.vertex(&m, .{ 0, 0, 0 });
    const e = try builder.tsweep(&m, v, .{ 1, 0, 0 });
    const f = try builder.tsweep(&m, e, .{ 0, 1, 0 });
    var cube = try builder.tsweep(&m, f, .{ 0, 0, 1 });
    defer cube.deinit(testing.allocator);
    try testing.expect(@abs(try expectVolume(&m, &cube, 0.01) - 1) < 1e-9);
    var sm = try tessellateSolid(&m, &cube, 0.01, .exact);
    defer sm.deinit(testing.allocator);
    for (sm.faces.items) |fm| {
        const x = fm.?;
        for (x.positions.items, x.normals.items) |p, n| {
            const c = @as(Vec3, p) - Vec3{ 0.5, 0.5, 0.5 };
            try testing.expect(@reduce(.Add, c * @as(Vec3, n)) > 0);
        }
    }
}

test "网格化：球心在各种位置的球都封闭（极点附近搜参数不走到范围外那组）" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    // 一圈钢球（轴承 6204 的节圆）：原来有 5 个网格不封闭
    for (0..9) |i| {
        const t = std.math.tau * @as(f64, @floatFromInt(i)) / 9.0;
        var sp = try primitive.sphere(&m, .{ 16.75 * @cos(t), 7, -16.75 * @sin(t) }, 4.05);
        defer sp.deinit(testing.allocator);
        const v = try expectVolume(&m, &sp, 0.005);
        try testing.expectApproxEqRel(4.0 / 3.0 * std.math.pi * 4.05 * 4.05 * 4.05, v, 2e-3);
    }
}

test "网格化：圆柱、球、环体封闭，体积接近解析值" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const pi = std.math.pi;
    var cyl = try primitive.cylinder(&m, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 1, 2);
    defer cyl.deinit(testing.allocator);
    const vc = try expectVolume(&m, &cyl, 0.005);
    try testing.expect(@abs(vc - 2 * pi) / (2 * pi) < 0.01);
    var sph = try primitive.sphere(&m, .{ 0, 0, 0 }, 1);
    defer sph.deinit(testing.allocator);
    const vs = try expectVolume(&m, &sph, 0.005);
    try testing.expect(@abs(vs - 4.0 / 3.0 * pi) / (4.0 / 3.0 * pi) < 0.02);
    var tor = try primitive.torus(&m, .{ 0, 0, 0 }, 3, 1);
    defer tor.deinit(testing.allocator);
    const vt = try expectVolume(&m, &tor, 0.01);
    try testing.expect(@abs(vt - 2 * pi * pi * 3) / (2 * pi * pi * 3) < 0.02);
}
