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

/// 三角网格的只读视图
pub const Tris = struct {
    positions: []const [3]f64,
    triangles: []const [3]u32,

    pub fn at(m: Tris, i: usize) [3]Vec3 {
        const t = m.triangles[i];
        return .{ m.positions[t[0]], m.positions[t[1]], m.positions[t[2]] };
    }
};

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

fn disjointBoxes(a: [3]Vec3, b: [3]Vec3) bool {
    const amin = @min(a[0], @min(a[1], a[2]));
    const amax = @max(a[0], @max(a[1], a[2]));
    const bmin = @min(b[0], @min(b[1], b[2]));
    const bmax = @max(b[0], @max(b[1], b[2]));
    return @reduce(.Or, amax < bmin) or @reduce(.Or, bmax < amin);
}

/// 两个网格的全部干涉线段（无序，用 `chain` 串起来）。三角形投到一个由网格哈希出的方向上成区间，
/// 端点排序后扫一遍只测区间重叠的对（扫描修剪）；共面接触的不算干涉。
pub fn interference(gpa: Allocator, a: Tris, b: Tris) Allocator.Error!std.ArrayList([2]Vec3) {
    var res: std.ArrayList([2]Vec3) = .empty;
    errdefer res.deinit(gpa);
    if (a.positions.len == 0 or b.positions.len == 0) return res;
    const unit = base.takeOneUnit(@as(Vec3, a.positions[0]));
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
            const t = m.at(i);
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
            const ta = a.at(ia);
            const tb = b.at(ib);
            if (disjointBoxes(ta, tb)) continue;
            if (triangles(ta, tb)) |seg| try res.append(gpa, seg);
        }
    }
    return res;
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
pub fn signedCrossings(m: Tris, point: Vec3, dir: Vec3) i32 {
    var counter: i32 = 0;
    for (0..m.triangles.len) |i| {
        const t = m.at(i);
        const uvt = base.solveLinear(Vec3, .{ t[0] - t[1], t[0] - t[2], dir }, t[0] - point) orelse continue;
        if (uvt[0] > 0 and uvt[1] > 0 and uvt[0] + uvt[1] < 1 and uvt[2] > 0) {
            counter += if (dot(math.cross(t[1] - t[0], t[2] - t[0]), dir) > 0) 1 else -1;
        }
    }
    return counter;
}

/// 不是恰好被两个三角形反向共用的边（不封闭、T 形接缝、绕向乱）：顶点下标对，调用方 deinit
pub fn openEdges(gpa: Allocator, m: Tris) Allocator.Error!std.ArrayList([2]u32) {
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
pub fn signedVolume(m: Tris) f64 {
    var vol: f64 = 0;
    for (0..m.triangles.len) |i| {
        const p = m.at(i);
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
pub fn massProperties(m: Tris) MassProperties {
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
        const p = m.at(i);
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
pub fn closedVolume(gpa: Allocator, m: Tris) Allocator.Error!?f64 {
    var edges: std.AutoHashMapUnmanaged([2]u32, i32) = .empty;
    defer edges.deinit(gpa);
    var vol: f64 = 0;
    for (m.triangles, 0..) |t, i| {
        const p = m.at(i);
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
    const mp = massProperties(.{ .positions = &p, .triangles = &t });
    try testing.expectApproxEqAbs(@as(f64, 1), mp.volume, 1e-12);
    for (mp.centroid) |c| try testing.expectApproxEqAbs(@as(f64, 0.5), c, 1e-12);
    for (0..3) |i| for (0..3) |j| try testing.expectApproxEqAbs(@as(f64, if (i == j) 1.0 / 6.0 else 0), mp.inertia[i][j], 1e-12);
    const pos = [_][3]f64{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    const tri = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 } };
    const mt = massProperties(.{ .positions = &pos, .triangles = &tri });
    try testing.expectApproxEqAbs(@as(f64, 1.0 / 6.0), mt.volume, 1e-12);
    for (mt.centroid) |c| try testing.expectApproxEqAbs(@as(f64, 0.25), c, 1e-12);
}

test "网格分析：三角形求交、串折线、射线内外、体积" {
    const gpa = testing.allocator;
    try testing.expect(triangles(.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } }, .{ .{ 0, 0, -1 }, .{ -1, -1, 1 }, .{ 1, 1, 1 } }) != null);
    try testing.expect(triangles(.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } }, .{ .{ 0, 0, 0.5 }, .{ 1, 0, 1 }, .{ 1, 1, 1 } }) == null);
    // 四面体
    const pos = [_][3]f64{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    const tri = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 } };
    const m: Tris = .{ .positions = &pos, .triangles = &tri };
    const dir = base.takeOneUnit(Vec3{ 0.1, 0.1, 0.1 });
    try testing.expectEqual(@as(i32, 1), signedCrossings(m, .{ 0.1, 0.1, 0.1 }, dir));
    try testing.expectEqual(@as(i32, 0), signedCrossings(m, .{ -0.1, 0.1, 0.1 }, dir));
    try testing.expectApproxEqAbs(@as(f64, 1.0 / 6.0), (try closedVolume(gpa, m)).?, 1e-12);
    try testing.expect(try closedVolume(gpa, .{ .positions = &pos, .triangles = tri[0..3] }) == null);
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
