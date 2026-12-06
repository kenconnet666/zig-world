//! 三角网格的分析：两个网格的干涉线（布尔求交线的初值）、把线段串成折线、射线带符号的穿越次数（点在封闭网格里不在）、
//! 封闭网格的体积（顺便检查每条边恰好被两个三角形反向共用）。
//!
//! 移植自 truck 94a2088 truck-meshalgo/src/analyzers/{collision,in_out_judge}.rs 和
//! truck-shapeops/src/transversal/polyline_construction（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const base = @import("../geom/base.zig");
const Vec3 = @Vector(3, f64);

/// 网格就是 physics 里统一的 core.math.TriMesh（和 csg、刚体、导航一样）
const TriMesh = math.TriMesh;

fn dot(a: Vec3, b: Vec3) f64 {
    return @reduce(.Add, a * b);
}

fn degenerate(t: [3]Vec3) bool {
    return base.soSmall(math.cross(t[1] - t[0], t[2] - t[0]));
}

/// 线段和三角形的交点（三角形边上的算交上）
fn segTriangle(seg: [2]Vec3, t: [3]Vec3) ?Vec3 {
    const ab = t[1] - t[0];
    const bc = t[2] - t[1];
    const ca = t[0] - t[2];
    const nor = math.cross(ab, ca);
    if (base.soSmall(nor)) return null;
    const dp = dot(seg[0] - t[0], nor);
    const dq = dot(seg[1] - t[0], nor);
    if (dp * dq > 0) return null;
    if (dp == dq) return null;
    const h = seg[0] + base.mulS(seg[1] - seg[0], dp / (dp - dq));
    // 三条边的符号之和 ≥ 2（std.math.sign 对浮点返回 i2，相加会溢出，自己数）
    var s: i32 = 0;
    for ([_]f64{
        dot(math.cross(ab, nor), h - t[0]),
        dot(math.cross(bc, nor), h - t[1]),
        dot(math.cross(ca, nor), h - t[2]),
    }) |x| {
        const y = x + base.tolerance2;
        s += @as(i32, @intFromBool(y > 0)) - @intFromBool(y < 0);
    }
    return if (s >= 2) h else null;
}

/// 两个三角形的交线段：六条边各和对方求交，留相距最远的两个交点
fn triangles(t0: [3]Vec3, t1: [3]Vec3) ?[2]Vec3 {
    var p: ?Vec3 = null;
    var q: ?Vec3 = null;
    const hits = [_]?Vec3{
        segTriangle(.{ t0[0], t0[1] }, t1), segTriangle(.{ t0[1], t0[2] }, t1), segTriangle(.{ t0[2], t0[0] }, t1),
        segTriangle(.{ t1[0], t1[1] }, t0), segTriangle(.{ t1[1], t1[2] }, t0), segTriangle(.{ t1[2], t1[0] }, t0),
    };
    for (hits) |h| {
        if (p == null) {
            p = h;
        } else if (q == null) {
            q = h;
        } else if (h) |x| {
            const d0 = base.dist2(x, p.?);
            const d1 = base.dist2(x, q.?);
            const d2 = base.dist2(p.?, q.?);
            if (d2 < d0) q = x else if (d2 < d1) p = x;
        }
    }
    return if (p != null and q != null) .{ p.?, q.? } else null;
}

/// 盒子 [lo, hi] 和中心 c、半长 ext 的盒子在某个轴上都是扁平的（厚度在容差内）、而且贴在同一个坐标上
fn coplanarFlat(lo: Vec3, hi: Vec3, c: Vec3, ext: Vec3) bool {
    const eps = base.tolerance;
    inline for (0..3) |k| {
        if (hi[k] - lo[k] <= eps and ext[k] <= eps and @abs((lo[k] + hi[k]) / 2 - c[k]) <= eps) return true;
    }
    return false;
}

/// q 的三个顶点都严格在 p 所在平面的同一侧（超过容差）：不可能相交（Möller 的三角形求交的第一步，先排除大多数）；
/// 三个顶点都在平面上（共面）也算分开：共面接触不算干涉（同 triangles 的结论），齿轮的端面全都共面、三角形又细又长，
/// 原来每一对都走完六次线段求交
fn separatedByPlane(p: [3]Vec3, q: [3]Vec3) bool {
    const n = math.cross(p[1] - p[0], p[2] - p[0]);
    const len = math.length(n);
    if (!(len > 0)) return false;
    const eps = base.tolerance * len;
    const d0 = dot(q[0] - p[0], n);
    const d1 = dot(q[1] - p[0], n);
    const d2 = dot(q[2] - p[0], n);
    if (@abs(d0) <= eps and @abs(d1) <= eps and @abs(d2) <= eps) return true;
    return (d0 > eps and d1 > eps and d2 > eps) or (d0 < -eps and d1 < -eps and d2 < -eps);
}

fn disjointBoxes(a: [3]Vec3, b: [3]Vec3) bool {
    const amin = @min(a[0], @min(a[1], a[2]));
    const amax = @max(a[0], @max(a[1], a[2]));
    const bmin = @min(b[0], @min(b[1], b[2]));
    const bmax = @max(b[0], @max(b[1], b[2]));
    return @reduce(.Or, amax < bmin) or @reduce(.Or, bmax < amin);
}

/// 两个网格的全部干涉线段（无序，用 `chain` 串起来）。三角形投到一个由网格哈希出的方向上成区间，
/// 端点排序后扫一遍只测区间重叠的对（扫描修剪）；共面接触的不算干涉。
pub fn interference(gpa: Allocator, a: TriMesh, b: TriMesh) Allocator.Error!std.ArrayList([2]Vec3) {
    var res: std.ArrayList([2]Vec3) = .empty;
    errdefer res.deinit(gpa);
    if (a.vertices.len == 0 or b.vertices.len == 0) return res;
    const unit = base.takeOneUnit(@as(Vec3, a.vertices[0]));
    const End = struct {
        x: f64,
        back: bool,
        side: u1,
        index: u32,
        fn less(_: void, p: @This(), q: @This()) bool {
            if (p.x != q.x) return p.x < q.x;
            return !p.back and q.back;
        }
    };
    var ends: std.ArrayList(End) = .empty;
    defer ends.deinit(gpa);
    inline for (.{ a, b }, 0..) |m, side| {
        for (0..m.triangles.len) |i| {
            const t = m.corners(i);
            if (degenerate(t)) continue;
            const x = Vec3{ dot(t[0], unit), dot(t[1], unit), dot(t[2], unit) };
            try ends.append(gpa, .{ .x = @reduce(.Min, x), .back = false, .side = side, .index = @intCast(i) });
            try ends.append(gpa, .{ .x = @reduce(.Max, x), .back = true, .side = side, .index = @intCast(i) });
        }
    }
    std.mem.sort(End, ends.items, {}, End.less);
    var current: [2]std.ArrayList(u32) = .{ .empty, .empty };
    defer for (&current) |*c| c.deinit(gpa);
    for (ends.items) |e| {
        if (e.back) {
            const list = &current[e.side];
            const k = std.mem.findScalar(u32, list.items, e.index).?;
            _ = list.swapRemove(k);
            continue;
        }
        try current[e.side].append(gpa, e.index);
        for (current[1 - e.side].items) |o| {
            const ia = if (e.side == 0) e.index else o;
            const ib = if (e.side == 0) o else e.index;
            const ta = a.corners(ia);
            const tb = b.corners(ib);
            if (disjointBoxes(ta, tb)) continue;
            if (triangles(ta, tb)) |seg| try res.append(gpa, seg);
        }
    }
    return res;
}

/// 三角网格的包围盒层次（干涉检查用）：按三角形重心在最长轴上取中位数切分，叶子不超过 4 个三角形。
/// 网格不拷贝（节点存三角形下标），建一次、体换了位置也接着用：查询时把另一个网格的节点按相对变换放过来
pub const Bvh = struct {
    nodes: std.ArrayList(Node) = .empty,
    /// 三角形下标：叶子是其中连续的一段
    order: std.ArrayList(u32) = .empty,

    /// count > 0 是叶子（order[first..][0..count]），否则两个孩子是 nodes[first] 和 nodes[first + 1]
    const Node = struct { lo: Vec3, hi: Vec3, first: u32, count: u32 };
    const leaf_size = 4;

    pub fn deinit(b: *Bvh, gpa: Allocator) void {
        b.nodes.deinit(gpa);
        b.order.deinit(gpa);
    }

    pub fn build(gpa: Allocator, m: TriMesh) Allocator.Error!Bvh {
        var b: Bvh = .{};
        errdefer b.deinit(gpa);
        const n = m.triangles.len;
        if (n == 0) return b;
        try b.order.resize(gpa, n);
        for (b.order.items, 0..) |*o, i| o.* = @intCast(i);
        const centers = try gpa.alloc(Vec3, n);
        defer gpa.free(centers);
        for (centers, 0..) |*c, i| {
            const t = m.corners(i);
            c.* = (t[0] + t[1] + t[2]) / @as(Vec3, @splat(3));
        }
        try b.nodes.append(gpa, .{ .lo = undefined, .hi = undefined, .first = 0, .count = @intCast(n) });
        // 广度优先切：孩子成对放在末尾
        var i: usize = 0;
        while (i < b.nodes.items.len) : (i += 1) {
            const nd = b.nodes.items[i];
            const tris = b.order.items[nd.first..][0..nd.count];
            var lo: Vec3 = @splat(std.math.inf(f64));
            var hi: Vec3 = @splat(-std.math.inf(f64));
            for (tris) |t| for (m.corners(t)) |p| {
                lo = @min(lo, p);
                hi = @max(hi, p);
            };
            b.nodes.items[i].lo = lo;
            b.nodes.items[i].hi = hi;
            if (nd.count <= leaf_size) continue;
            // 按重心在最长轴上取中位数
            const ext = hi - lo;
            const axis: usize = if (ext[0] >= ext[1] and ext[0] >= ext[2]) 0 else if (ext[1] >= ext[2]) 1 else 2;
            const Ctx = struct {
                c: []const Vec3,
                k: usize,
                fn less(x: @This(), p: u32, q: u32) bool {
                    // 向量的下标要编译期已知：转成数组再取
                    const cp: [3]f64 = x.c[p];
                    const cq: [3]f64 = x.c[q];
                    return cp[x.k] < cq[x.k];
                }
            };
            std.mem.sort(u32, tris, Ctx{ .c = centers, .k = axis }, Ctx.less);
            const half: u32 = nd.count / 2;
            const first: u32 = @intCast(b.nodes.items.len);
            try b.nodes.append(gpa, .{ .lo = undefined, .hi = undefined, .first = nd.first, .count = half });
            try b.nodes.append(gpa, .{ .lo = undefined, .hi = undefined, .first = nd.first + half, .count = nd.count - half });
            b.nodes.items[i].first = first;
            b.nodes.items[i].count = 0;
        }
        return b;
    }
};

/// 两个网格有没有相交的三角形（共面接触不算，同 interference）；b 的坐标经 t 换到 a 的坐标。
/// 两棵树同时往下走：b 的节点包围盒按 t 放过来（中心变换、半长乘 |L|，保守），不重叠的整对跳过，叶子对叶子才算三角形；
/// 碰上一处就返回。装配算例每帧的干涉检查用它（原来每帧把两个网格都变换到世界、全量扫描修剪）
pub fn intersects(gpa: Allocator, a: TriMesh, ba: *const Bvh, b: TriMesh, bb: *const Bvh, t: math.Mat3x4d) Allocator.Error!bool {
    if (ba.nodes.items.len == 0 or bb.nodes.items.len == 0) return false;
    // b 的顶点按需换到 a 的坐标里（每个只换一次：齿轮贴着转时叶子对很多，原来每对叶子重新变换）
    const moved = try gpa.alloc(Vec3, b.vertices.len);
    defer gpa.free(moved);
    const done = try gpa.alloc(bool, b.vertices.len);
    defer gpa.free(done);
    @memset(done, false);
    const l = t.linear();
    const abs_cols: [3]Vec3 = .{ @abs(l.cols[0]), @abs(l.cols[1]), @abs(l.cols[2]) };
    const half: Vec3 = @splat(0.5);
    var stack: std.ArrayList([2]u32) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, .{ 0, 0 });
    while (stack.pop()) |pair| {
        const na = ba.nodes.items[pair[0]];
        const nb = bb.nodes.items[pair[1]];
        // b 的节点放到 a 的坐标里
        const c = t.mulPoint((nb.lo + nb.hi) * half);
        const e = (nb.hi - nb.lo) * half;
        const ext = abs_cols[0] * @as(Vec3, @splat(e[0])) + abs_cols[1] * @as(Vec3, @splat(e[1])) + abs_cols[2] * @as(Vec3, @splat(e[2]));
        if (@reduce(.Or, c + ext < na.lo) or @reduce(.Or, c - ext > na.hi)) continue;
        // 两边都是同一个轴上扁平、贴在同一个高度的盒子（共面的面上的三角形）：共面接触不算干涉，整对跳过。
        // 齿轮绕 z 转、端面都在 z = 0 / 齿宽上，端面的三角形又细又长、盒子很大：行星示例里大部分叶子对是它们
        if (coplanarFlat(na.lo, na.hi, c, ext)) continue;
        if (na.count > 0 and nb.count > 0) {
            for (ba.order.items[na.first..][0..na.count]) |ta_i| {
                const ta = a.corners(ta_i);
                for (bb.order.items[nb.first..][0..nb.count]) |tb_i| {
                    var tb: [3]Vec3 = undefined;
                    for (b.triangles[tb_i], &tb) |vi, *p| {
                        if (!done[vi]) {
                            moved[vi] = t.mulPoint(b.vertices[vi]);
                            done[vi] = true;
                        }
                        p.* = moved[vi];
                    }
                    if (disjointBoxes(ta, tb) or separatedByPlane(ta, tb) or separatedByPlane(tb, ta)) continue;
                    if (degenerate(ta) or degenerate(tb)) continue;
                    if (triangles(ta, tb) != null) return true;
                }
            }
            continue;
        }
        // 大的那边往下拆（叶子不拆）
        const split_a = nb.count > 0 or (na.count == 0 and @reduce(.Add, na.hi - na.lo) >= @reduce(.Add, ext) * 2);
        if (split_a) {
            try stack.append(gpa, .{ na.first, pair[1] });
            try stack.append(gpa, .{ na.first + 1, pair[1] });
        } else {
            try stack.append(gpa, .{ pair[0], nb.first });
            try stack.append(gpa, .{ pair[0], nb.first + 1 });
        }
    }
    return false;
}

/// 把线段按公共端点（容差内）串成折线；封闭的折线首尾是同一个点。调用方用 `freeChains` 释放
pub fn chain(gpa: Allocator, segs: []const [2]Vec3) Allocator.Error!std.ArrayList(std.ArrayList(Vec3)) {
    const Key = [3]i64;
    const Node = struct { coord: Vec3, adj: std.ArrayList(Key) = .empty };
    const G = struct {
        map: std.array_hash_map.Auto(Key, Node) = .empty,
        gpa: Allocator,

        fn key(p: Vec3) Key {
            const k = (p + @as(Vec3, @splat(base.tolerance))) / @as(Vec3, @splat(2 * base.tolerance));
            return .{ @intFromFloat(k[0]), @intFromFloat(k[1]), @intFromFloat(k[2]) };
        }
        fn addHalf(g: *@This(), p: Vec3, q: Vec3) !void {
            const r = try g.map.getOrPut(g.gpa, key(p));
            if (!r.found_existing) r.value_ptr.* = .{ .coord = p };
            const kq = key(q);
            for (r.value_ptr.adj.items) |x| if (std.mem.eql(i64, &x, &kq)) return;
            try r.value_ptr.adj.append(g.gpa, kq);
        }
        fn remove(g: *@This(), k: Key) void {
            var kv = g.map.fetchSwapRemove(k) orelse return;
            kv.value.adj.deinit(g.gpa);
        }
        /// 从 k 走一条还没走过的边：两端都删掉这条邻接，没有邻接的点删掉
        fn next(g: *@This(), k: Key) ?struct { Key, Vec3 } {
            const n = g.map.getPtr(k) orelse return null;
            const k0 = n.adj.pop() orelse return null;
            if (n.adj.items.len == 0) g.remove(k);
            const n0 = g.map.getPtr(k0) orelse return null;
            for (n0.adj.items, 0..) |x, i| if (std.mem.eql(i64, &x, &k)) {
                _ = n0.adj.swapRemove(i);
                break;
            };
            const pt = n0.coord;
            if (n0.adj.items.len == 0) g.remove(k0);
            return .{ k0, pt };
        }
    };
    var g: G = .{ .gpa = gpa };
    defer {
        for (g.map.values()) |*n| n.adj.deinit(gpa);
        g.map.deinit(gpa);
    }
    for (segs) |s| {
        if (base.near(s[0], s[1])) continue;
        try g.addHalf(s[0], s[1]);
        try g.addHalf(s[1], s[0]);
    }
    var res: std.ArrayList(std.ArrayList(Vec3)) = .empty;
    errdefer freeChains(gpa, &res);
    var head: std.ArrayList(Vec3) = .empty;
    defer head.deinit(gpa);
    while (g.map.count() > 0) {
        var k = g.map.keys()[0];
        var wire: std.ArrayList(Vec3) = .empty;
        errdefer wire.deinit(gpa);
        try wire.append(gpa, g.map.values()[0].coord);
        while (g.next(k)) |x| {
            k = x[0];
            try wire.append(gpa, x[1]);
        }
        // 再从起点往反方向走（起点在折线中间时）
        head.clearRetainingCapacity();
        k = G.key(wire.items[0]);
        while (g.next(k)) |x| {
            k = x[0];
            try head.append(gpa, x[1]);
        }
        std.mem.reverse(Vec3, head.items);
        try wire.insertSlice(gpa, 0, head.items);
        try res.append(gpa, wire);
    }
    return res;
}

pub fn freeChains(gpa: Allocator, chains: *std.ArrayList(std.ArrayList(Vec3))) void {
    for (chains.items) |*c| c.deinit(gpa);
    chains.deinit(gpa);
}

/// 从 point 沿 dir 的射线穿过的三角形数：法向和射线同向（从里往外穿）记 +1，反向记 -1。
/// 对外法向的封闭网格，点在里面时和是 1、在外面时是 0
pub fn signedCrossings(m: TriMesh, point: Vec3, dir: Vec3) i32 {
    var counter: i32 = 0;
    for (0..m.triangles.len) |i| {
        const t = m.corners(i);
        const uvt = base.solveLinear(Vec3, .{ t[0] - t[1], t[0] - t[2], dir }, t[0] - point) orelse continue;
        if (uvt[0] > 0 and uvt[1] > 0 and uvt[0] + uvt[1] < 1 and uvt[2] > 0) {
            counter += if (dot(math.cross(t[1] - t[0], t[2] - t[0]), dir) > 0) 1 else -1;
        }
    }
    return counter;
}

/// 不是恰好被两个三角形反向共用的边（不封闭、T 形接缝、绕向乱）：顶点下标对，调用方 deinit
pub fn openEdges(gpa: Allocator, m: TriMesh) Allocator.Error!std.ArrayList([2]u32) {
    var edges: std.AutoHashMapUnmanaged([2]u32, i32) = .empty;
    defer edges.deinit(gpa);
    for (m.triangles) |t| for (0..3) |k| {
        const e = [2]u32{ t[k], t[(k + 1) % 3] };
        const r = try edges.getOrPut(gpa, if (e[0] < e[1]) e else .{ e[1], e[0] });
        if (!r.found_existing) r.value_ptr.* = 0;
        r.value_ptr.* += if (e[0] < e[1]) 1 else -1;
    };
    var out: std.ArrayList([2]u32) = .empty;
    errdefer out.deinit(gpa);
    var it = edges.iterator();
    while (it.next()) |e| if (e.value_ptr.* != 0) try out.append(gpa, e.key_ptr.*);
    return out;
}

/// 三角形按散度定理累加的带符号体积（不查封闭：一个壳各面分开的网格也能分别算了加起来）；法向朝外为正
pub fn signedVolume(m: TriMesh) f64 {
    var vol: f64 = 0;
    for (0..m.triangles.len) |i| {
        const p = m.corners(i);
        vol += dot(p[0], math.cross(p[1], p[2])) / 6;
    }
    return vol;
}

/// 质量属性（密度 1）：体积、质心、对质心的惯量张量（网格的坐标轴）
pub const MassProperties = struct {
    volume: f64,
    centroid: [3]f64,
    inertia: [3][3]f64,
};

/// 封闭网格（法向朝外）的质量属性：按散度定理把体积分换成三角形上的面积分
/// （D. Eberly《Polyhedral Mass Properties》的子表达式；不查封闭，各面分开的网格也行）
pub fn massProperties(m: TriMesh) MassProperties {
    var in: [10]f64 = @splat(0);
    const Sub = struct {
        f1: f64,
        f2: f64,
        f3: f64,
        g0: f64,
        g1: f64,
        g2: f64,
        fn of(w0: f64, w1: f64, w2: f64) @This() {
            const t0 = w0 + w1;
            const f1 = t0 + w2;
            const t1 = w0 * w0;
            const t2 = t1 + w1 * t0;
            const f2 = t2 + w2 * f1;
            return .{ .f1 = f1, .f2 = f2, .f3 = w0 * t1 + w1 * t2 + w2 * f2, .g0 = f2 + w0 * (f1 + w0), .g1 = f2 + w1 * (f1 + w1), .g2 = f2 + w2 * (f1 + w2) };
        }
    };
    for (0..m.triangles.len) |i| {
        const p = m.corners(i);
        const d = math.cross(p[1] - p[0], p[2] - p[0]);
        const sx = Sub.of(p[0][0], p[1][0], p[2][0]);
        const sy = Sub.of(p[0][1], p[1][1], p[2][1]);
        const sz = Sub.of(p[0][2], p[1][2], p[2][2]);
        in[0] += d[0] * sx.f1;
        in[1] += d[0] * sx.f2;
        in[2] += d[1] * sy.f2;
        in[3] += d[2] * sz.f2;
        in[4] += d[0] * sx.f3;
        in[5] += d[1] * sy.f3;
        in[6] += d[2] * sz.f3;
        in[7] += d[0] * (p[0][1] * sx.g0 + p[1][1] * sx.g1 + p[2][1] * sx.g2);
        in[8] += d[1] * (p[0][2] * sy.g0 + p[1][2] * sy.g1 + p[2][2] * sy.g2);
        in[9] += d[2] * (p[0][0] * sz.g0 + p[1][0] * sz.g1 + p[2][0] * sz.g2);
    }
    in[0] /= 6;
    for (in[1..4]) |*x| x.* /= 24;
    for (in[4..7]) |*x| x.* /= 60;
    for (in[7..10]) |*x| x.* /= 120;
    const v = in[0];
    if (v == 0) return .{ .volume = 0, .centroid = .{ 0, 0, 0 }, .inertia = .{ .{ 0, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 0 } } };
    const c: [3]f64 = .{ in[1] / v, in[2] / v, in[3] / v };
    // 对原点的惯量，再平移到质心
    const xx = in[5] + in[6] - v * (c[1] * c[1] + c[2] * c[2]);
    const yy = in[4] + in[6] - v * (c[2] * c[2] + c[0] * c[0]);
    const zz = in[4] + in[5] - v * (c[0] * c[0] + c[1] * c[1]);
    const xy = -(in[7] - v * c[0] * c[1]);
    const yz = -(in[8] - v * c[1] * c[2]);
    const xz = -(in[9] - v * c[2] * c[0]);
    return .{ .volume = v, .centroid = c, .inertia = .{ .{ xx, xy, xz }, .{ xy, yy, yz }, .{ xz, yz, zz } } };
}

/// 封闭网格的体积（散度定理）；有边不是恰好被两个三角形反向共用（不封闭或绕向乱）时 null
pub fn closedVolume(gpa: Allocator, m: TriMesh) Allocator.Error!?f64 {
    var edges: std.AutoHashMapUnmanaged([2]u32, i32) = .empty;
    defer edges.deinit(gpa);
    var vol: f64 = 0;
    for (m.triangles, 0..) |t, i| {
        const p = m.corners(i);
        vol += dot(p[0], math.cross(p[1], p[2])) / 6;
        for (0..3) |k| {
            const e = [2]u32{ t[k], t[(k + 1) % 3] };
            const r = try edges.getOrPut(gpa, if (e[0] < e[1]) e else .{ e[1], e[0] });
            if (!r.found_existing) r.value_ptr.* = 0;
            r.value_ptr.* += if (e[0] < e[1]) 1 else -1;
        }
    }
    var it = edges.valueIterator();
    while (it.next()) |v| if (v.* != 0) return null;
    return vol;
}

const testing = std.testing;

test "质量属性：立方体（体积 1、质心在中心、对质心 Ixx = 1/6、积为 0）；四面体的质心" {
    // 单位立方体 [0,1]³，12 个外法向的三角形
    const p = [_][3]f64{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 1 }, .{ 1, 1, 1 }, .{ 0, 1, 1 } };
    const t = [_][3]u32{
        .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 4, 5, 6 }, .{ 4, 6, 7 }, .{ 0, 1, 5 }, .{ 0, 5, 4 },
        .{ 1, 2, 6 }, .{ 1, 6, 5 }, .{ 2, 3, 7 }, .{ 2, 7, 6 }, .{ 3, 0, 4 }, .{ 3, 4, 7 },
    };
    const mp = massProperties(.{ .vertices = &p, .triangles = &t });
    try testing.expectApproxEqAbs(@as(f64, 1), mp.volume, 1e-12);
    for (mp.centroid) |c| try testing.expectApproxEqAbs(@as(f64, 0.5), c, 1e-12);
    for (0..3) |i| for (0..3) |j| try testing.expectApproxEqAbs(@as(f64, if (i == j) 1.0 / 6.0 else 0), mp.inertia[i][j], 1e-12);
    const pos = [_][3]f64{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    const tri = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 } };
    const mt = massProperties(.{ .vertices = &pos, .triangles = &tri });
    try testing.expectApproxEqAbs(@as(f64, 1.0 / 6.0), mt.volume, 1e-12);
    for (mt.centroid) |c| try testing.expectApproxEqAbs(@as(f64, 0.25), c, 1e-12);
}

test "网格分析：BVH 干涉和全量扫描修剪的结论一致（两个细分的立方体，平移 + 旋转着靠近、重叠、分开）" {
    const gpa = testing.allocator;
    // 边长 1 的立方体，每个面切成 8×8 个小方格（768 个三角形）
    var verts: std.ArrayList([3]f64) = .empty;
    defer verts.deinit(gpa);
    var tris: std.ArrayList([3]u32) = .empty;
    defer tris.deinit(gpa);
    const k = 8;
    for (0..3) |axis| for ([_]f64{ 0, 1 }) |side| {
        const base_i: u32 = @intCast(verts.items.len);
        for (0..k + 1) |i| for (0..k + 1) |j| {
            var p: [3]f64 = undefined;
            p[axis] = side;
            p[(axis + 1) % 3] = @as(f64, @floatFromInt(i)) / k;
            p[(axis + 2) % 3] = @as(f64, @floatFromInt(j)) / k;
            try verts.append(gpa, p);
        };
        for (0..k) |i| for (0..k) |j| {
            const v0: u32 = base_i + @as(u32, @intCast(i * (k + 1) + j));
            const v1 = v0 + 1;
            const v2 = v0 + k + 1;
            const v3 = v2 + 1;
            try tris.appendSlice(gpa, &.{ .{ v0, v1, v3 }, .{ v0, v3, v2 } });
        };
    };
    const m: TriMesh = .{ .vertices = verts.items, .triangles = tris.items };
    var bvh = try Bvh.build(gpa, m);
    defer bvh.deinit(gpa);
    var moved: std.ArrayList([3]f64) = .empty;
    defer moved.deinit(gpa);
    const rot = math.Mat3x4d.rotation(math.normalize(Vec3{ 1, 2, 3 }), 0.4);
    for ([_]f64{ 0.3, 0.9, 1.6, 3 }) |dx| {
        const t = math.Mat3x4d.translation(.{ dx, 0.2, 0.1 }).mul(rot);
        moved.clearRetainingCapacity();
        for (verts.items) |p| try moved.append(gpa, t.mulPoint(p));
        var segs = try interference(gpa, m, .{ .vertices = moved.items, .triangles = tris.items });
        defer segs.deinit(gpa);
        try testing.expectEqual(segs.items.len > 0, try intersects(gpa, m, &bvh, m, &bvh, t));
    }
    // 离得远的不碰
    try testing.expect(!try intersects(gpa, m, &bvh, m, &bvh, math.Mat3x4d.translation(.{ 3, 0, 0 })));
}

test "网格分析：三角形求交、串折线、射线内外、体积" {
    const gpa = testing.allocator;
    try testing.expect(triangles(.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } }, .{ .{ 0, 0, -1 }, .{ -1, -1, 1 }, .{ 1, 1, 1 } }) != null);
    try testing.expect(triangles(.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } }, .{ .{ 0, 0, 0.5 }, .{ 1, 0, 1 }, .{ 1, 1, 1 } }) == null);
    // 四面体
    const pos = [_][3]f64{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    const tri = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 } };
    const m: TriMesh = .{ .vertices = &pos, .triangles = &tri };
    const dir = base.takeOneUnit(Vec3{ 0.1, 0.1, 0.1 });
    try testing.expectEqual(@as(i32, 1), signedCrossings(m, .{ 0.1, 0.1, 0.1 }, dir));
    try testing.expectEqual(@as(i32, 0), signedCrossings(m, .{ -0.1, 0.1, 0.1 }, dir));
    try testing.expectApproxEqAbs(@as(f64, 1.0 / 6.0), (try closedVolume(gpa, m)).?, 1e-12);
    try testing.expect(try closedVolume(gpa, .{ .vertices = &pos, .triangles = tri[0..3] }) == null);
    // 乱序的线段串成一条开折线和一条闭折线
    const segs = [_][2]Vec3{
        .{ .{ 1, 0, 0 }, .{ 2, 0, 0 } }, .{ .{ 0, 0, 0 }, .{ 1, 0, 0 } }, .{ .{ 2, 0, 0 }, .{ 3, 0, 0 } },
        .{ .{ 0, 5, 0 }, .{ 1, 5, 0 } }, .{ .{ 1, 5, 0 }, .{ 0, 6, 0 } }, .{ .{ 0, 6, 0 }, .{ 0, 5, 0 } },
    };
    var chains = try chain(gpa, &segs);
    defer freeChains(gpa, &chains);
    try testing.expectEqual(@as(usize, 2), chains.items.len);
    var lens = [2]usize{ chains.items[0].items.len, chains.items[1].items.len };
    std.mem.sort(usize, &lens, {}, std.sort.asc(usize));
    try testing.expectEqual([2]usize{ 4, 4 }, lens);
}
