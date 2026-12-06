//! 二维约束 Delaunay 三角剖分：曲面网格化在参数域里用它把边界折线（约束边）和内部采样点连成三角形。
//!
//! - 逐点插入：从上一个三角形走到点所在的三角形，分裂（在边上就拆边），再按 Lawson 翻边恢复 Delaunay；
//!   重合的点返回已有的下标。开始时用一个包住所有点的大三角形，输出时去掉带它的顶点的三角形。
//! - 约束边：已经是边就标记；否则沿线段收集穿过的三角形，删掉后把两侧的伪多边形分别重新三角化
//!   （Anglada 的做法）；线段穿过已有的点就拆成两段；会和已有的约束边相交时不加、返回 false
//!   （同 spade 的 `can_add_constraint`）。
//! - 谓词：先用 f64 算并按 Shewchuk 的误差界判断符号是否可信，不可信时用 f128 重算（坐标量级相近时 orient 是精确的）。
//!
//! 自己写的（参考 spade 2.x 的算法和接口，Apache-2.0 / MIT）；不移植 spade 的全部（双向边结构、层次定位、插值等），
//! 网格化只要插点、加约束、取三角形（自己定的）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Vec2 = @Vector(2, f64);

const none: u32 = std.math.maxInt(u32);

// ─── 谓词 ───

const eps = std.math.floatEps(f64) / 2;
const orient_bound = (3 + 16 * eps) * eps;
const incircle_bound = (10 + 96 * eps) * eps;

/// > 0：a、b、c 逆时针；< 0 顺时针；0 共线
pub fn orient(a: Vec2, b: Vec2, c: Vec2) f64 {
    const l = (a[0] - c[0]) * (b[1] - c[1]);
    const r = (a[1] - c[1]) * (b[0] - c[0]);
    const det = l - r;
    if (@abs(det) > orient_bound * (@abs(l) + @abs(r))) return det;
    const ax: f128 = a[0];
    const ay: f128 = a[1];
    const bx: f128 = b[0];
    const by: f128 = b[1];
    const cx: f128 = c[0];
    const cy: f128 = c[1];
    return @floatCast((ax - cx) * (by - cy) - (ay - cy) * (bx - cx));
}

/// > 0：d 在逆时针三角形 abc 的外接圆里
pub fn inCircle(a: Vec2, b: Vec2, c: Vec2, d: Vec2) f64 {
    const adx = a[0] - d[0];
    const ady = a[1] - d[1];
    const bdx = b[0] - d[0];
    const bdy = b[1] - d[1];
    const cdx = c[0] - d[0];
    const cdy = c[1] - d[1];
    const alift = adx * adx + ady * ady;
    const blift = bdx * bdx + bdy * bdy;
    const clift = cdx * cdx + cdy * cdy;
    const bc = bdx * cdy - cdx * bdy;
    const ca = cdx * ady - adx * cdy;
    const ab = adx * bdy - bdx * ady;
    const det = alift * bc + blift * ca + clift * ab;
    const perm = (@abs(bdx * cdy) + @abs(cdx * bdy)) * alift + (@abs(cdx * ady) + @abs(adx * cdy)) * blift + (@abs(adx * bdy) + @abs(bdx * ady)) * clift;
    if (@abs(det) > incircle_bound * perm) return det;
    const P = struct {
        fn f(x: f64, y: f64) f128 {
            return @as(f128, x) - @as(f128, y);
        }
    };
    const ax = P.f(a[0], d[0]);
    const ay = P.f(a[1], d[1]);
    const bx = P.f(b[0], d[0]);
    const by = P.f(b[1], d[1]);
    const cx = P.f(c[0], d[0]);
    const cy = P.f(c[1], d[1]);
    const r = (ax * ax + ay * ay) * (bx * cy - cx * by) + (bx * bx + by * by) * (cx * ay - ax * cy) + (cx * cx + cy * cy) * (ax * by - bx * ay);
    return @floatCast(r);
}

// ─── 三角剖分 ───

/// 三角形：顶点逆时针；边 i = (v[i], v[i+1])，n[i] 是隔着这条边的邻居，c[i] 这条边是不是约束边
const Tri = struct {
    v: [3]u32,
    n: [3]u32 = .{ none, none, none },
    c: [3]bool = .{ false, false, false },
    alive: bool = true,
};

fn nx(i: usize) usize {
    return if (i == 2) 0 else i + 1;
}
fn pv(i: usize) usize {
    return if (i == 0) 2 else i - 1;
}

pub const Cdt = struct {
    gpa: Allocator,
    /// 前三个是大三角形的顶点
    points: std.ArrayList(Vec2) = .empty,
    tris: std.ArrayList(Tri) = .empty,
    /// 每个点所在的某个三角形
    vtri: std.ArrayList(u32) = .empty,
    last: u32 = 0,
    /// 重合判定的距离平方
    merge2: f64,

    /// 包住 [lo, hi] 的大三角形开始（之后插的点都要在这个范围里）
    pub fn init(gpa: Allocator, lo: Vec2, hi: Vec2) Allocator.Error!Cdt {
        const size = @max(hi[0] - lo[0], hi[1] - lo[1], 1e-9);
        const c = (lo + hi) * @as(Vec2, @splat(0.5));
        const r = size * 100;
        var t: Cdt = .{ .gpa = gpa, .merge2 = (size * 1e-10) * (size * 1e-10) };
        errdefer t.deinit();
        try t.points.appendSlice(gpa, &.{ c + Vec2{ -r, -r }, c + Vec2{ r, -r }, c + Vec2{ 0, r } });
        try t.tris.append(gpa, .{ .v = .{ 0, 1, 2 } });
        try t.vtri.appendSlice(gpa, &.{ 0, 0, 0 });
        return t;
    }

    pub fn deinit(t: *Cdt) void {
        t.points.deinit(t.gpa);
        t.tris.deinit(t.gpa);
        t.vtri.deinit(t.gpa);
    }

    pub fn point(t: *const Cdt, i: u32) Vec2 {
        return t.points.items[i];
    }

    fn tp(t: *const Cdt, ti: u32, k: usize) Vec2 {
        return t.points.items[t.tris.items[ti].v[k]];
    }

    /// 三角形 ti 里的边 (a, b) 的下标
    fn edgeOf(t: *const Cdt, ti: u32, a: u32, b: u32) ?usize {
        const v = t.tris.items[ti].v;
        for (0..3) |i| if (v[i] == a and v[nx(i)] == b) return i;
        return null;
    }

    /// 邻居里指向 old 的那条边改指 new
    fn relink(t: *Cdt, nb: u32, old: u32, new: u32) void {
        if (nb == none) return;
        for (&t.tris.items[nb].n) |*x| if (x.* == old) {
            x.* = new;
            return;
        };
    }

    fn touch(t: *Cdt, ti: u32) void {
        for (t.tris.items[ti].v) |v| t.vtri.items[v] = ti;
    }

    const Location = union(enum) { inside: u32, edge: struct { u32, usize }, vertex: u32, outside };

    fn locate(t: *Cdt, p: Vec2) Location {
        var ti = t.last;
        if (!t.tris.items[ti].alive) ti = for (t.tris.items, 0..) |tri, i| {
            if (tri.alive) break @intCast(i);
        } else return .outside;
        var steps: usize = 0;
        walk: while (steps < 4 * t.tris.items.len + 16) : (steps += 1) {
            const tri = t.tris.items[ti];
            var zero: ?usize = null;
            for (0..3) |i| {
                const o = orient(t.points.items[tri.v[i]], t.points.items[tri.v[nx(i)]], p);
                if (o < 0) {
                    if (tri.n[i] == none) return .outside;
                    ti = tri.n[i];
                    continue :walk;
                }
                if (o == 0) zero = i;
            }
            for (tri.v) |v| if (sqDist(t.points.items[v], p) <= t.merge2) return .{ .vertex = v };
            if (zero) |i| return .{ .edge = .{ ti, i } };
            return .{ .inside = ti };
        }
        // 走不到（退化情况）：逐个试
        for (t.tris.items, 0..) |tri, i| {
            if (!tri.alive) continue;
            var ok = true;
            for (0..3) |k| if (orient(t.points.items[tri.v[k]], t.points.items[tri.v[nx(k)]], p) < 0) {
                ok = false;
            };
            if (ok) {
                for (tri.v) |v| if (sqDist(t.points.items[v], p) <= t.merge2) return .{ .vertex = v };
                return .{ .inside = @intCast(i) };
            }
        }
        return .outside;
    }

    fn sqDist(a: Vec2, b: Vec2) f64 {
        const d = a - b;
        return d[0] * d[0] + d[1] * d[1];
    }

    /// 插入一个点，返回它的下标（和已有的点重合就返回那个）；在大三角形外返回 null
    pub fn insert(t: *Cdt, p: Vec2) Allocator.Error!?u32 {
        const loc = t.locate(p);
        switch (loc) {
            .outside => return null,
            .vertex => |v| return v,
            else => {},
        }
        const pi: u32 = @intCast(t.points.items.len);
        try t.points.append(t.gpa, p);
        try t.vtri.append(t.gpa, none);
        try t.tris.ensureUnusedCapacity(t.gpa, 3);
        var stack: std.ArrayList([2]u32) = .empty;
        defer stack.deinit(t.gpa);
        switch (loc) {
            .inside => |ti| try t.splitInside(ti, pi, &stack),
            .edge => |e| try t.splitEdge(e[0], e[1], pi, &stack),
            else => unreachable,
        }
        try t.legalize(&stack);
        return pi;
    }

    fn newTri(t: *Cdt, tri: Tri) u32 {
        const i: u32 = @intCast(t.tris.items.len);
        t.tris.appendAssumeCapacity(tri);
        return i;
    }

    fn splitInside(t: *Cdt, ti: u32, p: u32, stack: *std.ArrayList([2]u32)) Allocator.Error!void {
        const o = t.tris.items[ti];
        const a = o.v[0];
        const b = o.v[1];
        const c = o.v[2];
        const t1 = t.newTri(.{ .v = .{ b, c, p } });
        const t2 = t.newTri(.{ .v = .{ c, a, p } });
        t.tris.items[ti] = .{ .v = .{ a, b, p }, .n = .{ o.n[0], t1, t2 }, .c = .{ o.c[0], false, false } };
        t.tris.items[t1].n = .{ o.n[1], t2, ti };
        t.tris.items[t1].c[0] = o.c[1];
        t.tris.items[t2].n = .{ o.n[2], ti, t1 };
        t.tris.items[t2].c[0] = o.c[2];
        t.relink(o.n[1], ti, t1);
        t.relink(o.n[2], ti, t2);
        for ([_]u32{ ti, t1, t2 }) |x| t.touch(x);
        t.last = ti;
        try stack.appendSlice(t.gpa, &.{ .{ ti, 0 }, .{ t1, 0 }, .{ t2, 0 } });
    }

    fn splitEdge(t: *Cdt, ti: u32, i: usize, p: u32, stack: *std.ArrayList([2]u32)) Allocator.Error!void {
        const o = t.tris.items[ti];
        const a = o.v[i];
        const b = o.v[nx(i)];
        const c = o.v[pv(i)];
        const cons = o.c[i];
        const u = o.n[i];
        const n_bc = o.n[nx(i)];
        const n_ca = o.n[pv(i)];
        const c_bc = o.c[nx(i)];
        const c_ca = o.c[pv(i)];
        // t → (a, p, c) 和 (p, b, c)
        const t2 = t.newTri(.{ .v = .{ p, b, c } });
        t.tris.items[ti] = .{ .v = .{ a, p, c } };
        if (u == none) {
            t.tris.items[ti].n = .{ none, t2, n_ca };
            t.tris.items[ti].c = .{ cons, false, c_ca };
            t.tris.items[t2].n = .{ none, n_bc, ti };
            t.tris.items[t2].c = .{ cons, c_bc, false };
            t.relink(n_bc, ti, t2);
            for ([_]u32{ ti, t2 }) |x| t.touch(x);
            t.last = ti;
            try stack.appendSlice(t.gpa, &.{ .{ ti, 2 }, .{ t2, 1 } });
            return;
        }
        const uo = t.tris.items[u];
        const j = t.edgeOf(u, b, a).?;
        const d = uo.v[pv(j)];
        const n_ad = uo.n[nx(j)];
        const n_db = uo.n[pv(j)];
        const c_ad = uo.c[nx(j)];
        const c_db = uo.c[pv(j)];
        // u → (b, p, d) 和 (p, a, d)
        const uu = t.newTri(.{ .v = .{ p, a, d } });
        t.tris.items[u] = .{ .v = .{ b, p, d } };
        t.tris.items[ti].n = .{ uu, t2, n_ca };
        t.tris.items[ti].c = .{ cons, false, c_ca };
        t.tris.items[t2].n = .{ u, n_bc, ti };
        t.tris.items[t2].c = .{ cons, c_bc, false };
        t.tris.items[u].n = .{ t2, uu, n_db };
        t.tris.items[u].c = .{ cons, false, c_db };
        t.tris.items[uu].n = .{ ti, n_ad, u };
        t.tris.items[uu].c = .{ cons, c_ad, false };
        t.relink(n_bc, ti, t2);
        t.relink(n_ad, u, uu);
        for ([_]u32{ ti, t2, u, uu }) |x| t.touch(x);
        t.last = ti;
        try stack.appendSlice(t.gpa, &.{ .{ ti, 2 }, .{ t2, 1 }, .{ u, 2 }, .{ uu, 1 } });
    }

    /// 三角形 ti 的边 i 不满足 Delaunay（对面的点在外接圆里）且不是约束边就翻，翻出的两条新外边继续检查
    fn legalize(t: *Cdt, stack: *std.ArrayList([2]u32)) Allocator.Error!void {
        while (stack.pop()) |item| {
            const ti = item[0];
            const i: usize = item[1];
            const tri = t.tris.items[ti];
            if (tri.c[i] or tri.n[i] == none) continue;
            const u = tri.n[i];
            const j = t.edgeOf(u, tri.v[nx(i)], tri.v[i]) orelse continue;
            const d = t.tris.items[u].v[pv(j)];
            if (inCircle(t.tp(ti, 0), t.tp(ti, 1), t.tp(ti, 2), t.points.items[d]) <= 0) continue;
            const r = t.flip(ti, i);
            try stack.appendSlice(t.gpa, &.{ .{ r[0], 0 }, .{ r[1], 0 } });
        }
    }

    /// 翻转三角形 ti 的边 i：(a,b,c) + (b,a,d) → (a,d,c) + (d,b,c)。返回两个新三角形；它们的边 0（(a,d)、(d,b)）对着 c
    fn flip(t: *Cdt, ti: u32, i: usize) [2]u32 {
        const o = t.tris.items[ti];
        const a = o.v[i];
        const b = o.v[nx(i)];
        const c = o.v[pv(i)];
        const u = o.n[i];
        const uo = t.tris.items[u];
        const j = t.edgeOf(u, b, a).?;
        const d = uo.v[pv(j)];
        const n_bc = o.n[nx(i)];
        const n_ca = o.n[pv(i)];
        const n_ad = uo.n[nx(j)];
        const n_db = uo.n[pv(j)];
        t.tris.items[ti] = .{ .v = .{ a, d, c }, .n = .{ n_ad, u, n_ca }, .c = .{ uo.c[nx(j)], false, o.c[pv(i)] } };
        t.tris.items[u] = .{ .v = .{ d, b, c }, .n = .{ n_db, n_bc, ti }, .c = .{ uo.c[pv(j)], o.c[nx(i)], false } };
        t.relink(n_ad, u, ti);
        t.relink(n_bc, ti, u);
        t.touch(ti);
        t.touch(u);
        return .{ ti, u };
    }

    // ─── 约束边 ───

    /// 加约束边 a-b。会和已有的约束边相交时不加、返回 false
    pub fn addConstraint(t: *Cdt, a: u32, b: u32) Allocator.Error!bool {
        if (a == b) return true;
        const pa = t.points.items[a];
        const pb = t.points.items[b];
        // 绕 a 转一圈：已经是边、穿过某个点、或找到线段穿出的那个三角形
        var start = t.vtri.items[a];
        var guard: usize = 0;
        const first = start;
        var found: ?struct { u32, usize } = null;
        while (guard < 4096) : (guard += 1) {
            const tri = t.tris.items[start];
            const i = for (0..3) |k| {
                if (tri.v[k] == a) break k;
            } else unreachable;
            const p = tri.v[nx(i)];
            const q = tri.v[pv(i)];
            if (p == b or q == b) {
                const e = if (p == b) i else pv(i);
                t.markConstraint(start, e);
                return true;
            }
            const pp = t.points.items[p];
            const pq = t.points.items[q];
            const op = orient(pa, pb, pp);
            const oq = orient(pa, pb, pq);
            if (op == 0 and onSegment(pa, pb, pp)) return try t.addConstraint(a, p) and try t.addConstraint(p, b);
            if (oq == 0 and onSegment(pa, pb, pq)) return try t.addConstraint(a, q) and try t.addConstraint(q, b);
            if (op < 0 and oq > 0) {
                found = .{ start, nx(i) };
                break;
            }
            // 转到共用边 (q, a) 的邻居
            const nb = tri.n[pv(i)];
            if (nb == none or nb == first) break;
            start = nb;
        }
        const f = found orelse return false;
        // 沿线段走，收集穿过的三角形和左右两侧的点
        var crossed: std.ArrayList(u32) = .empty;
        defer crossed.deinit(t.gpa);
        var left: std.ArrayList(u32) = .empty;
        defer left.deinit(t.gpa);
        var right: std.ArrayList(u32) = .empty;
        defer right.deinit(t.gpa);
        try left.append(t.gpa, a);
        try right.append(t.gpa, a);
        var ti = f[0];
        var ei = f[1];
        while (true) {
            const tri = t.tris.items[ti];
            if (tri.c[ei]) return false; // 和已有的约束边相交
            try crossed.append(t.gpa, ti);
            const r = tri.v[ei]; // 右侧端点
            const l = tri.v[nx(ei)]; // 左侧端点
            if (right.items[right.items.len - 1] != r) try right.append(t.gpa, r);
            if (left.items[left.items.len - 1] != l) try left.append(t.gpa, l);
            const u = tri.n[ei];
            if (u == none) return false;
            const j = t.edgeOf(u, l, r).?;
            const o = t.tris.items[u].v[pv(j)];
            if (o == b) {
                try crossed.append(t.gpa, u);
                break;
            }
            const so = orient(pa, pb, t.points.items[o]);
            if (so == 0) {
                // 线段穿过点 o：拆成 a-o、o-b 两段（先按已有的结构加 a-o）
                return try t.addConstraint(a, o) and try t.addConstraint(o, b);
            }
            ti = u;
            // o 在右侧：下一条穿过的边是 (o, l)；在左侧：(r, o)
            ei = if (so < 0) t.edgeOf(u, o, l).? else t.edgeOf(u, r, o).?;
        }
        try left.append(t.gpa, b);
        try right.append(t.gpa, b);
        try t.retriangulate(crossed.items, left.items, right.items, a, b);
        return true;
    }

    fn onSegment(a: Vec2, b: Vec2, p: Vec2) bool {
        const ab = b - a;
        const ap = p - a;
        const d = ap[0] * ab[0] + ap[1] * ab[1];
        return d > 0 and d < ab[0] * ab[0] + ab[1] * ab[1];
    }

    fn markConstraint(t: *Cdt, ti: u32, e: usize) void {
        const tri = &t.tris.items[ti];
        tri.c[e] = true;
        const u = tri.n[e];
        if (u == none) return;
        if (t.edgeOf(u, tri.v[nx(e)], tri.v[e])) |j| t.tris.items[u].c[j] = true;
    }

    /// 删掉线段穿过的三角形，把左右两个伪多边形分别三角化，重建邻接（新三角形用删掉的槽位，个数相同）
    fn retriangulate(t: *Cdt, crossed: []const u32, left: []const u32, right: []const u32, a: u32, b: u32) Allocator.Error!void {
        const gpa = t.gpa;
        // 空腔的外边：有向边 → （外面的三角形、约束标记）
        var in_set: std.AutoHashMapUnmanaged(u32, void) = .empty;
        defer in_set.deinit(gpa);
        for (crossed) |c| try in_set.put(gpa, c, {});
        const Outer = struct { nb: u32, cons: bool };
        var outer: std.AutoHashMapUnmanaged([2]u32, Outer) = .empty;
        defer outer.deinit(gpa);
        for (crossed) |c| {
            const tri = t.tris.items[c];
            for (0..3) |k| if (tri.n[k] == none or !in_set.contains(tri.n[k])) {
                try outer.put(gpa, .{ tri.v[k], tri.v[nx(k)] }, .{ .nb = tri.n[k], .cons = tri.c[k] });
            };
        }
        var new_tris: std.ArrayList([3]u32) = .empty;
        defer new_tris.deinit(gpa);
        try t.fillPseudo(left, &new_tris);
        try t.fillPseudo(right, &new_tris);
        std.debug.assert(new_tris.items.len == crossed.len);
        // 写入槽位、建内部邻接
        var inner: std.AutoHashMapUnmanaged([2]u32, struct { u32, usize }) = .empty;
        defer inner.deinit(gpa);
        for (new_tris.items, crossed) |v, slot| {
            t.tris.items[slot] = .{ .v = v };
            for (0..3) |k| try inner.put(gpa, .{ v[k], v[nx(k)] }, .{ slot, k });
        }
        for (crossed) |slot| {
            const tri = &t.tris.items[slot];
            for (0..3) |k| {
                const e = [2]u32{ tri.v[k], tri.v[nx(k)] };
                if (inner.get(.{ e[1], e[0] })) |o| {
                    tri.n[k] = o[0];
                    tri.c[k] = (e[0] == a and e[1] == b) or (e[0] == b and e[1] == a);
                } else if (outer.get(e)) |o| {
                    tri.n[k] = o.nb;
                    tri.c[k] = o.cons;
                    if (o.nb != none) {
                        if (t.edgeOf(o.nb, e[1], e[0])) |j| t.tris.items[o.nb].n[j] = slot;
                    }
                } else unreachable;
            }
            t.touch(slot);
        }
        t.last = crossed[0];
    }

    /// 三角化伪多边形 chain（首尾是约束边的两端）：挑一个外接圆里没有别的点的 c，递归两边（Anglada）
    fn fillPseudo(t: *Cdt, chain: []const u32, out: *std.ArrayList([3]u32)) Allocator.Error!void {
        if (chain.len < 3) return;
        const u = chain[0];
        const w = chain[chain.len - 1];
        var ci: usize = 1;
        for (2..chain.len - 1) |k| {
            const tri = ccw(t, u, w, chain[ci]);
            if (inCircle(t.points.items[tri[0]], t.points.items[tri[1]], t.points.items[tri[2]], t.points.items[chain[k]]) > 0) ci = k;
        }
        try out.append(t.gpa, ccw(t, u, w, chain[ci]));
        try t.fillPseudo(chain[0 .. ci + 1], out);
        try t.fillPseudo(chain[ci..], out);
    }

    fn ccw(t: *const Cdt, a: u32, b: u32, c: u32) [3]u32 {
        return if (orient(t.points.items[a], t.points.items[b], t.points.items[c]) > 0) .{ a, b, c } else .{ b, a, c };
    }

    // ─── 输出 ───

    /// 不含大三角形顶点的三角形（逆时针，点的下标；调用方释放）
    pub fn triangles(t: *const Cdt, gpa: Allocator) Allocator.Error![][3]u32 {
        var out: std.ArrayList([3]u32) = .empty;
        errdefer out.deinit(gpa);
        for (t.tris.items) |tri| {
            if (!tri.alive or tri.v[0] < 3 or tri.v[1] < 3 or tri.v[2] < 3) continue;
            try out.append(gpa, tri.v);
        }
        return out.toOwnedSlice(gpa);
    }

    /// 边 a-b 是不是约束边
    pub fn isConstraint(t: *const Cdt, a: u32, b: u32) bool {
        for (t.tris.items, 0..) |tri, i| {
            if (!tri.alive) continue;
            if (t.edgeOf(@intCast(i), a, b)) |k| return tri.c[k];
        }
        return false;
    }
};

// ─── 测试 ───

const testing = std.testing;

fn checkDelaunay(t: *const Cdt) !void {
    // 非约束边两侧满足空外接圆；邻接互相指向
    for (t.tris.items, 0..) |tri, i| {
        if (!tri.alive) continue;
        try testing.expect(orient(t.points.items[tri.v[0]], t.points.items[tri.v[1]], t.points.items[tri.v[2]]) > 0);
        for (0..3) |k| {
            const u = tri.n[k];
            if (u == none) continue;
            const j = t.edgeOf(u, tri.v[nx(k)], tri.v[k]).?;
            try testing.expectEqual(@as(u32, @intCast(i)), t.tris.items[u].n[j]);
            try testing.expectEqual(tri.c[k], t.tris.items[u].c[j]);
            if (tri.c[k]) continue;
            const d = t.tris.items[u].v[pv(j)];
            if (d < 3 or tri.v[0] < 3 or tri.v[1] < 3 or tri.v[2] < 3) continue;
            try testing.expect(inCircle(t.tp(@intCast(i), 0), t.tp(@intCast(i), 1), t.tp(@intCast(i), 2), t.points.items[d]) <= 1e-12);
        }
    }
}

test "约束 Delaunay：随机点满足空外接圆、重合点合并、三角形个数 = 2n - 2 - 凸包点数" {
    var t = try Cdt.init(testing.allocator, .{ 0, 0 }, .{ 1, 1 });
    defer t.deinit();
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    var idx: [200]u32 = undefined;
    for (&idx) |*x| x.* = (try t.insert(.{ r.float(f64), r.float(f64) })).?;
    try testing.expectEqual(idx[5], (try t.insert(t.point(idx[5]))).?);
    try checkDelaunay(&t);
    // 在网格上（大量共线、共圆）
    var g = try Cdt.init(testing.allocator, .{ 0, 0 }, .{ 1, 1 });
    defer g.deinit();
    for (0..11) |i| for (0..11) |j| {
        _ = try g.insert(.{ @as(f64, @floatFromInt(i)) / 10, @as(f64, @floatFromInt(j)) / 10 });
    };
    try checkDelaunay(&g);
    const tris = try g.triangles(testing.allocator);
    defer testing.allocator.free(tris);
    try testing.expectEqual(200, tris.len);
}

test "约束 Delaunay：约束边会出现、相交的约束加不进去、穿过点时拆成两段" {
    var t = try Cdt.init(testing.allocator, .{ 0, 0 }, .{ 1, 1 });
    defer t.deinit();
    var prng = std.Random.DefaultPrng.init(11);
    const r = prng.random();
    for (0..100) |_| _ = try t.insert(.{ 0.1 + 0.8 * r.float(f64), 0.1 + 0.8 * r.float(f64) });
    const a = (try t.insert(.{ 0.02, 0.5 })).?;
    const b = (try t.insert(.{ 0.98, 0.51 })).?;
    try testing.expect(try t.addConstraint(a, b));
    try testing.expect(t.isConstraint(a, b) and t.isConstraint(b, a));
    try checkDelaunay(&t);
    const c = (try t.insert(.{ 0.5, 0.02 })).?;
    const d = (try t.insert(.{ 0.52, 0.98 })).?;
    try testing.expect(!try t.addConstraint(c, d));
    try checkDelaunay(&t);
    // 穿过已有的点
    const e = (try t.insert(.{ 0.05, 0.05 })).?;
    const m = (try t.insert(.{ 0.25, 0.25 })).?;
    const f = (try t.insert(.{ 0.45, 0.45 })).?;
    try testing.expect(try t.addConstraint(e, f));
    try testing.expect(t.isConstraint(e, m) and t.isConstraint(m, f));
    try checkDelaunay(&t);
}

test "约束 Delaunay：带洞的正方形边界都在" {
    var t = try Cdt.init(testing.allocator, .{ 0, 0 }, .{ 1, 1 });
    defer t.deinit();
    const outer = [_]Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const hole = [_]Vec2{ .{ 0.4, 0.4 }, .{ 0.4, 0.6 }, .{ 0.6, 0.6 }, .{ 0.6, 0.4 } };
    var oi: [4]u32 = undefined;
    var hi: [4]u32 = undefined;
    for (outer, &oi) |p, *x| x.* = (try t.insert(p)).?;
    for (hole, &hi) |p, *x| x.* = (try t.insert(p)).?;
    for (0..9) |i| for (0..9) |j| {
        _ = try t.insert(.{ (@as(f64, @floatFromInt(i)) + 0.5) / 9, (@as(f64, @floatFromInt(j)) + 0.5) / 9 });
    };
    for (0..4) |k| {
        try testing.expect(try t.addConstraint(oi[k], oi[(k + 1) % 4]));
        try testing.expect(try t.addConstraint(hi[k], hi[(k + 1) % 4]));
    }
    for (0..4) |k| {
        try testing.expect(t.isConstraint(oi[k], oi[(k + 1) % 4]));
        try testing.expect(t.isConstraint(hi[k], hi[(k + 1) % 4]));
    }
    try checkDelaunay(&t);
}
