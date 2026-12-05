//! 布尔运算的相交部分（上游 boolean3.cpp）：P 的边和 Q 的面、Q 的边和 P 的面的交点和穿过方向（x12 / x21），
//! 以及两边每个顶点相对另一个网格的缠绕数（w03 / w30）。结果组装在 boolean_result.zig。
//! 移植自 Manifold v3.5.2 src/boolean3.h / .cpp、shared.h（符号扰动的部分）（Apache-2.0）。
//!
//! 记号照上游：输入 P、Q，输出 R；数字是维数（0 顶点、1 边、2 面、3 实体），x 是缠绕数一类的量，
//! s 是其中「在影子里」的部分。所有判断都是沿 z（或 y）投影的「阴影」测试，相等时按顶点法线方向做符号扰动
//! （并：P、Q 都往外推；差和交：P 往里收、Q 往外推），所以没有退化情况。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("../mesh/impl.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Vec2 = math.Vec2d;
const Vec3 = math.Vec3d;
const Vec4 = math.Vec4d;
const Box = math.Aabbd;

pub const OpType = enum(u8) { add, subtract, intersect };

/// 正向：P 的边和 Q 的面的交点；反向：P 的面和 Q 的边（p1q2 → p2q1，x12 → x21，v12 → v21）
pub const Intersections = struct {
    p1q2: std.ArrayList([2]i32) = .empty,
    x12: std.ArrayList(i32) = .empty,
    v12: std.ArrayList(Vec3) = .empty,

    pub fn deinit(x: *Intersections, gpa: Allocator) void {
        x.p1q2.deinit(gpa);
        x.x12.deinit(gpa);
        x.v12.deinit(gpa);
    }
};

fn withSign(pos: bool, v: f64) f64 {
    return if (pos) v else -v;
}

/// 带符号扰动的 p < q：正好相等时 dir < 0 算小（上游 Shadows）
fn shadows(p: f64, q: f64, dir: f64) bool {
    return if (p == q) dir < 0 else p < q;
}

/// 线段 aL-aR 在 x 处的 (y, z)；用离 x 近的那个端点算，误差小（上游 Interpolate）
pub fn interpolate(aL: Vec3, aR: Vec3, x: f64) Vec2 {
    const dxL = x - aL[0];
    const dxR = x - aR[0];
    const use_l = @abs(dxL) < @abs(dxR);
    const dLR = aR - aL;
    const lambda = (if (use_l) dxL else dxR) / dLR[0];
    if (!std.math.isFinite(lambda) or !std.math.isFinite(dLR[1]) or !std.math.isFinite(dLR[2])) return .{ aL[1], aL[2] };
    return .{ lambda * dLR[1] + (if (use_l) aL[1] else aR[1]), lambda * dLR[2] + (if (use_l) aL[2] else aR[2]) };
}

/// 两条线段（xy 平面里）的交点：x、y，和两条线段在交点处的 z（上游 Intersect）
fn intersect(aL: Vec3, aR: Vec3, bL: Vec3, bR: Vec3) Vec4 {
    const dyL = bL[1] - aL[1];
    const dyR = bR[1] - aR[1];
    const use_l = @abs(dyL) < @abs(dyR);
    const dx = aR[0] - aL[0];
    var lambda = (if (use_l) dyL else dyR) / (dyL - dyR);
    if (!std.math.isFinite(lambda)) lambda = 0;
    const a_dy = aR[1] - aL[1];
    const b_dy = bR[1] - bL[1];
    const use_a = @abs(a_dy) < @abs(b_dy);
    return .{
        lambda * dx + (if (use_l) aL[0] else aR[0]),
        lambda * (if (use_a) a_dy else b_dy) + (if (use_l) (if (use_a) aL[1] else bL[1]) else (if (use_a) aR[1] else bR[1])),
        lambda * (aR[2] - aL[2]) + (if (use_l) aL[2] else aR[2]),
        lambda * (bR[2] - bL[2]) + (if (use_l) bL[2] else bR[2]),
    };
}

const FaceEdge = struct { edge: i32, start: i32, end: i32, is_forward: bool };

/// 三角形的三条边，都用正向（起点 < 终点）的那条半边表示
fn loadFaceEdges(h: *const impl_mod.Halfedges, tri: i32) [3]FaceEdge {
    var out: [3]FaceEdge = undefined;
    for (0..3) |i| {
        const he = 3 * tri + @as(i32, @intCast(i));
        const start = h.startOf(he);
        const end = h.startOf(3 * tri + @as(i32, @intCast((i + 1) % 3)));
        out[i] = if (start < end) .{ .edge = he, .start = start, .end = end, .is_forward = true } else .{ .edge = h.pair(he), .start = end, .end = start, .is_forward = false };
    }
    return out;
}

fn nan2() Vec2 {
    return @splat(std.math.nan(f64));
}

/// A 的顶点 a0 在 B 的边 b1（b1s → b1e）的影子里吗（沿 x 方向比，再沿 y 方向）；不重叠时 yz 是 NaN（上游 Shadow01）
fn shadow01(comptime expand_p: bool, comptime forward: bool, a0: i32, b1: i32, b1s: i32, b1e: i32, in_a: *const Impl, in_b: *const Impl) struct { s: i32, yz: Vec2 } {
    const pa = in_a.vert_pos.items;
    const pb = in_b.vert_pos.items;
    const na = in_a.vert_normal.items;
    const nb = in_b.vert_normal.items;
    const a0x = pa[@intCast(a0)][0];
    const b1sx = pb[@intCast(b1s)][0];
    const b1ex = pb[@intCast(b1e)][0];
    const a0xp = na[@intCast(a0)][0];
    const b1sxp = nb[@intCast(b1s)][0];
    const b1exp = nb[@intCast(b1e)][0];
    var s01: i32 = if (forward)
        @as(i32, @intFromBool(shadows(a0x, b1ex, withSign(expand_p, a0xp) - b1exp))) - @intFromBool(shadows(a0x, b1sx, withSign(expand_p, a0xp) - b1sxp))
    else
        @as(i32, @intFromBool(shadows(b1sx, a0x, withSign(expand_p, b1sxp) - a0xp))) - @intFromBool(shadows(b1ex, a0x, withSign(expand_p, b1exp) - a0xp));
    var yz01 = nan2();
    if (s01 != 0) {
        yz01 = interpolate(pb[@intCast(b1s)], pb[@intCast(b1e)], pa[@intCast(a0)][0]);
        const b1pair = in_b.halfedge.pair(b1);
        const fn_b = in_b.face_normal.items;
        const dir = fn_b[@intCast(@divTrunc(b1, 3))][1] + fn_b[@intCast(@divTrunc(b1pair, 3))][1];
        if (forward) {
            if (!shadows(pa[@intCast(a0)][1], yz01[0], -dir)) s01 = 0;
        } else {
            if (!shadows(yz01[0], pa[@intCast(a0)][1], withSign(expand_p, dir))) s01 = 0;
        }
    }
    return .{ .s = s01, .yz = yz01 };
}

/// 边对边（沿 z 投影的交点）：P 的边 p1 和 Q 的边 q1（上游 Kernel11）
fn kernel11(comptime expand_p: bool, in_p: *const Impl, in_q: *const Impl, p1: i32, p1s: i32, p1e: i32, q1: i32, q1s: i32, q1e: i32) struct { s: i32, xyzz: Vec4 } {
    var s11: i32 = 0;
    // k == 0 是左、k == 1 是右；左右必须恰好一个在影子里，交点才在两者之间
    var k: usize = 0;
    var pRL: [2]Vec3 = undefined;
    var qRL: [2]Vec3 = undefined;
    var shadowing = false;
    const p0 = [2]i32{ p1s, p1e };
    for (0..2) |i| {
        const r = shadow01(expand_p, true, p0[i], q1, q1s, q1e, in_p, in_q);
        // NaN 表示不重叠
        if (std.math.isFinite(r.yz[0])) {
            s11 += r.s * (if (i == 0) @as(i32, -1) else 1);
            if (k < 2 and (k == 0 or (r.s != 0) != shadowing)) {
                shadowing = r.s != 0;
                pRL[k] = in_p.vert_pos.items[@intCast(p0[i])];
                qRL[k] = .{ pRL[k][0], r.yz[0], r.yz[1] };
                k += 1;
            }
        }
    }
    const q0 = [2]i32{ q1s, q1e };
    for (0..2) |i| {
        const r = shadow01(expand_p, false, q0[i], p1, p1s, p1e, in_q, in_p);
        if (std.math.isFinite(r.yz[0])) {
            s11 += r.s * (if (i == 0) @as(i32, -1) else 1);
            if (k < 2 and (k == 0 or (r.s != 0) != shadowing)) {
                shadowing = r.s != 0;
                qRL[k] = in_q.vert_pos.items[@intCast(q0[i])];
                pRL[k] = .{ qRL[k][0], r.yz[0], r.yz[1] };
                k += 1;
            }
        }
    }
    if (s11 == 0) return .{ .s = 0, .xyzz = @splat(std.math.nan(f64)) };
    std.debug.assert(k == 2);
    const xyzz = intersect(pRL[0], pRL[1], qRL[0], qRL[1]);
    const fp = in_p.face_normal.items;
    const fq = in_q.face_normal.items;
    const dir_p = fp[@intCast(@divTrunc(p1, 3))][2] + fp[@intCast(@divTrunc(in_p.halfedge.pair(p1), 3))][2];
    const dir_q = fq[@intCast(@divTrunc(q1, 3))][2] + fq[@intCast(@divTrunc(in_q.halfedge.pair(q1), 3))][2];
    if (!shadows(xyzz[2], xyzz[3], withSign(expand_p, dir_p) - dir_q)) s11 = 0;
    return .{ .s = s11, .xyzz = xyzz };
}

/// 点对面：A 的顶点 a0 沿 z 投影到 B 的三角形 b2 上（上游 Kernel02）
fn kernel02(comptime expand_p: bool, comptime forward: bool, in_a: *const Impl, in_b: *const Impl, a0: i32, b2: i32, edge_b: [3]FaceEdge) struct { s: i32, z: f64 } {
    var s02: i32 = 0;
    var k: usize = 0;
    var yzzRL: [2]Vec3 = undefined;
    var shadowing = false;
    for (edge_b) |e| {
        const r = shadow01(expand_p, forward, a0, e.edge, e.start, e.end, in_a, in_b);
        if (std.math.isFinite(r.yz[0])) {
            s02 += r.s * (if (forward == e.is_forward) @as(i32, -1) else 1);
            if (k < 2 and (k == 0 or (r.s != 0) != shadowing)) {
                shadowing = r.s != 0;
                yzzRL[k] = .{ r.yz[0], r.yz[1], r.yz[1] };
                k += 1;
            }
        }
    }
    if (s02 == 0) return .{ .s = 0, .z = std.math.nan(f64) };
    std.debug.assert(k == 2);
    const pos_a = in_a.vert_pos.items[@intCast(a0)];
    const z02 = interpolate(yzzRL[0], yzzRL[1], pos_a[1])[1];
    const nz = in_b.face_normal.items[@intCast(b2)][2];
    if (forward) {
        if (!shadows(pos_a[2], z02, -nz)) s02 = 0;
    } else {
        if (!shadows(z02, pos_a[2], withSign(expand_p, nz))) s02 = 0;
    }
    return .{ .s = s02, .z = z02 };
}

/// 边对面：A 的边 a1 穿过 B 的三角形 b2 的交点和方向（上游 Kernel12）。in_p、in_q 是原始顺序（给边对边用）
fn kernel12(comptime expand_p: bool, comptime forward: bool, in_a: *const Impl, in_b: *const Impl, in_p: *const Impl, in_q: *const Impl, a1: i32, b2: i32) struct { x: i32, v: Vec3 } {
    var x12: i32 = 0;
    var k: usize = 0;
    var xzyLR0: [2][3]f64 = undefined;
    var xzyLR1: [2][3]f64 = undefined;
    var shadowing = false;
    const a_start = in_a.halfedge.startOf(a1);
    const a_end = in_a.halfedge.endOf(a1);
    const edge_b = loadFaceEdges(&in_b.halfedge, b2);
    for ([2]i32{ a_start, a_end }) |vert_a| {
        const r = kernel02(expand_p, forward, in_a, in_b, vert_a, b2, edge_b);
        if (std.math.isFinite(r.z)) {
            x12 += r.s * (if ((vert_a == a_start) == forward) @as(i32, 1) else -1);
            if (k < 2 and (k == 0 or (r.s != 0) != shadowing)) {
                shadowing = r.s != 0;
                const p = in_a.vert_pos.items[@intCast(vert_a)];
                xzyLR0[k] = .{ p[0], p[2], p[1] };
                xzyLR1[k] = xzyLR0[k];
                xzyLR1[k][1] = r.z;
                k += 1;
            }
        }
    }
    for (edge_b) |e| {
        const r = if (forward)
            kernel11(expand_p, in_p, in_q, a1, a_start, a_end, e.edge, e.start, e.end)
        else
            kernel11(expand_p, in_p, in_q, e.edge, e.start, e.end, a1, a_start, a_end);
        if (std.math.isFinite(r.xyzz[0])) {
            x12 -= r.s * (if (e.is_forward) @as(i32, 1) else -1);
            if (k < 2 and (k == 0 or (r.s != 0) != shadowing)) {
                shadowing = r.s != 0;
                xzyLR0[k] = .{ r.xyzz[0], r.xyzz[2], r.xyzz[1] };
                xzyLR1[k] = xzyLR0[k];
                xzyLR1[k][1] = r.xyzz[3];
                if (!forward) std.mem.swap(f64, &xzyLR0[k][1], &xzyLR1[k][1]);
                k += 1;
            }
        }
    }
    if (x12 == 0) return .{ .x = 0, .v = math.splat(math.Vec3d, std.math.nan(f64)) };
    std.debug.assert(k == 2);
    const xzyy = intersect(xzyLR0[0], xzyLR0[1], xzyLR1[0], xzyLR1[1]);
    return .{ .x = x12, .v = .{ xzyy[0], xzyy[2], xzyy[1] } };
}

/// 一个网格的边和另一个网格的面的所有交点，按（边，面）排好（上游 Intersect12）
fn intersect12(gpa: Allocator, comptime expand_p: bool, comptime forward: bool, in_p: *const Impl, in_q: *const Impl) Allocator.Error!Intersections {
    const a = if (forward) in_p else in_q;
    const b = if (forward) in_q else in_p;
    // 只查正向的边（反向的给空盒子跳过）
    const boxes = try gpa.alloc(Box, a.halfedge.size());
    defer gpa.free(boxes);
    for (boxes, 0..) |*box, i| {
        const s = a.halfedge.startOf(@intCast(i));
        const e = a.halfedge.endOf(@intCast(i));
        box.* = if (s < e) Box.fromTwoPoints(a.vert_pos.items[@intCast(s)], a.vert_pos.items[@intCast(e)]) else .{};
    }
    var result: Intersections = .{};
    errdefer result.deinit(gpa);
    const Ctx = struct { gpa: Allocator, a: *const Impl, b: *const Impl, p: *const Impl, q: *const Impl, out: *Intersections, err: ?Allocator.Error = null };
    var ctx: Ctx = .{ .gpa = gpa, .a = a, .b = b, .p = in_p, .q = in_q, .out = &result };
    b.collider.collisions(false, boxes, &ctx, struct {
        fn f(c: *Ctx, query: i32, leaf: i32) void {
            if (c.err != null) return;
            const r = kernel12(expand_p, forward, c.a, c.b, c.p, c.q, query, leaf);
            if (!std.math.isFinite(r.v[0])) return;
            c.out.p1q2.append(c.gpa, if (forward) .{ query, leaf } else .{ leaf, query }) catch |e| return fail(c, e);
            c.out.x12.append(c.gpa, r.x) catch |e| return fail(c, e);
            c.out.v12.append(c.gpa, r.v) catch |e| return fail(c, e);
        }
        fn fail(c: *Ctx, e: Allocator.Error) void {
            c.err = e;
        }
    }.f);
    if (ctx.err) |e| return e;

    // 按边排（再按面）
    const n = result.p1q2.items.len;
    const index: usize = if (forward) 0 else 1;
    const order = try gpa.alloc(u64, n);
    defer gpa.free(order);
    for (order, result.p1q2.items) |*o, pq| o.* = (@as(u64, @as(u32, @intCast(pq[index]))) << 32) | @as(u32, @intCast(pq[1 - index]));
    const perm = try gpa.alloc(u32, n);
    defer gpa.free(perm);
    for (perm, 0..) |*p, i| p.* = @intCast(i);
    try @import("../mesh/sort.zig").radixSort(gpa, order, perm);
    try permute([2]i32, gpa, &result.p1q2, perm);
    try permute(i32, gpa, &result.x12, perm);
    try permute(Vec3, gpa, &result.v12, perm);
    return result;
}

fn permute(comptime T: type, gpa: Allocator, list: *std.ArrayList(T), perm: []const u32) Allocator.Error!void {
    const tmp = try gpa.dupe(T, list.items);
    defer gpa.free(tmp);
    for (list.items, perm) |*x, p| x.* = tmp[p];
}

/// 一个网格每个顶点相对另一个网格的缠绕数（上游 Winding03）：没被打断的边连起来的顶点缠绕数一样，
/// 每个连通分量只算一个代表顶点（沿 z 投影数穿过的面），再填给整个分量
fn winding03(gpa: Allocator, comptime expand_p: bool, comptime forward: bool, in_p: *const Impl, in_q: *const Impl, p1q2: []const [2]i32) Allocator.Error![]i32 {
    const a = if (forward) in_p else in_q;
    const b = if (forward) in_q else in_p;
    const index: usize = if (forward) 0 else 1;
    const ua: impl_mod.DisjointSets = try .init(gpa, a.numVert());
    defer ua.deinit(gpa);
    for (0..a.halfedge.size()) |e| {
        const edge: i32 = @intCast(e);
        const start = a.halfedge.startOf(edge);
        const end = a.halfedge.endOf(edge);
        if (start >= end) continue;
        // 和面相交的边是断开的
        const it = std.sort.lowerBound([2]i32, p1q2, edge, struct {
            fn cmp(ctx: i32, x: [2]i32) std.math.Order {
                return std.math.order(ctx, x[index]);
            }
        }.cmp);
        if (it == p1q2.len or p1q2[it][index] != edge) ua.unite(start, end);
    }
    // 每个分量的代表（根）
    var verts: std.ArrayList(i32) = .empty;
    defer verts.deinit(gpa);
    for (0..a.numVert()) |v| {
        if (ua.find(@intCast(v)) == @as(i32, @intCast(v))) try verts.append(gpa, @intCast(v));
    }
    const w03 = try gpa.alloc(i32, a.numVert());
    errdefer gpa.free(w03);
    @memset(w03, 0);
    const points = try gpa.alloc(Vec3, verts.items.len);
    defer gpa.free(points);
    for (points, verts.items) |*p, v| p.* = a.vert_pos.items[@intCast(v)];
    const Ctx = struct { a: *const Impl, b: *const Impl, verts: []const i32, w03: []i32 };
    b.collider.collisions(false, points, Ctx{ .a = a, .b = b, .verts = verts.items, .w03 = w03 }, struct {
        fn f(c: Ctx, query: i32, leaf: i32) void {
            const v = c.verts[@intCast(query)];
            const r = kernel02(expand_p, forward, c.a, c.b, v, leaf, loadFaceEdges(&c.b.halfedge, leaf));
            if (std.math.isFinite(r.z)) c.w03[@intCast(v)] += r.s * (if (forward) @as(i32, 1) else -1);
        }
    }.f);
    // 填给整个分量
    for (w03, 0..) |*w, i| {
        const root = ua.find(@intCast(i));
        if (root != @as(i32, @intCast(i))) w.* = w03[@intCast(root)];
    }
    return w03;
}

/// 射线段和网格的一个交点
pub const RayHit = struct {
    /// 击中的三角形
    face_id: usize,
    /// 沿射线段的参数 [0, 1]（0 是起点、1 是终点，正好在端点上的也算）
    distance: f64,
    position: Vec3,
    /// 三角形的法线
    normal: Vec3,
};

/// 射线段和网格的所有交点，按距离排好（上游 Impl::RayCast）。拿射线当成只有一条边的网格走边对面的核，
/// 射线一侧不做符号扰动（法线是 0），共用的边和顶点上只靠网格自己的法线保证一致。调用方释放
pub fn rayCast(gpa: Allocator, m: *const Impl, origin: Vec3, endpoint: Vec3) Allocator.Error![]RayHit {
    if (m.isEmpty()) return &.{};
    const dir = endpoint - origin;
    if (math.dot(dir, dir) == 0) return &.{};
    // 只有一条边的网格：边 0 是射线、边 1 是反向，边 2 只是补齐三条
    var ray: Impl = .init(gpa);
    defer ray.deinit();
    try ray.vert_pos.appendSlice(gpa, &.{ origin, endpoint });
    try ray.vert_normal.appendSlice(gpa, &.{ math.splat(math.Vec3d, 0), math.splat(math.Vec3d, 0) });
    try ray.halfedge.resize(gpa, 3);
    ray.halfedge.set(0, 0, 1, 0);
    ray.halfedge.set(1, 1, 0, 0);
    ray.halfedge.set(2, -1, -1, 0);
    try ray.face_normal.append(gpa, math.splat(math.Vec3d, 0));
    // 用分量最大的轴算参数，稳
    const ad = @abs(dir);
    const t_axis: usize = if (ad[0] > ad[1] and ad[0] > ad[2]) 0 else if (ad[1] > ad[2]) 1 else 2;
    var hits: std.ArrayList(RayHit) = .empty;
    errdefer hits.deinit(gpa);
    const Ctx = struct { ray: *const Impl, m: *const Impl, origin: Vec3, dir: Vec3, axis: usize, hits: *std.ArrayList(RayHit), gpa: Allocator, err: ?Allocator.Error = null };
    var ctx: Ctx = .{ .ray = &ray, .m = m, .origin = origin, .dir = dir, .axis = t_axis, .hits = &hits, .gpa = gpa };
    m.collider.collisions(false, &[_]Box{Box.fromTwoPoints(origin, endpoint)}, &ctx, struct {
        fn f(c: *Ctx, _: i32, tri: i32) void {
            const r = kernel12(false, true, c.ray, c.m, c.ray, c.m, 0, tri);
            if (r.x == 0 or !std.math.isFinite(r.v[0])) return;
            const v: [3]f64 = r.v;
            const o: [3]f64 = c.origin;
            const d: [3]f64 = c.dir;
            const t = (v[c.axis] - o[c.axis]) / d[c.axis];
            if (t >= 0 and t <= 1) c.hits.append(c.gpa, .{ .face_id = @intCast(tri), .distance = t, .position = r.v, .normal = c.m.face_normal.items[@intCast(tri)] }) catch |e| {
                c.err = e;
            };
        }
    }.f);
    if (ctx.err) |e| return e;
    std.sort.block(RayHit, hits.items, {}, struct {
        fn lt(_: void, a: RayHit, b: RayHit) bool {
            return a.distance < b.distance;
        }
    }.lt);
    return hits.toOwnedSlice(gpa);
}

/// 两个网格的相交信息（上游 Boolean3 的构造），之后由 boolean_result.result 组装结果
pub const Boolean3 = struct {
    gpa: Allocator,
    in_p: *const Impl,
    in_q: *const Impl,
    expand_p: bool,
    xv12: Intersections = .{},
    xv21: Intersections = .{},
    w03: []i32 = &.{},
    w30: []i32 = &.{},

    pub fn init(gpa: Allocator, in_p: *const Impl, in_q: *const Impl, op: OpType) Allocator.Error!Boolean3 {
        // 符号扰动：并时 P、Q 都往外推；差和交时 P 往里收、Q 往外推（交本该收 Q，但这样 Split 快，次优的情况很少）
        var b: Boolean3 = .{ .gpa = gpa, .in_p = in_p, .in_q = in_q, .expand_p = op == .add };
        errdefer b.deinit();
        if (in_p.isEmpty() or in_q.isEmpty() or !in_p.bbox.overlaps(in_q.bbox)) {
            // 不重叠：缠绕数都是 0
            b.w03 = try gpa.alloc(i32, in_p.numVert());
            @memset(b.w03, 0);
            b.w30 = try gpa.alloc(i32, in_q.numVert());
            @memset(b.w30, 0);
            return b;
        }
        if (b.expand_p) {
            b.xv12 = try intersect12(gpa, true, true, in_p, in_q);
            b.xv21 = try intersect12(gpa, true, false, in_p, in_q);
            b.w03 = try winding03(gpa, true, true, in_p, in_q, b.xv12.p1q2.items);
            b.w30 = try winding03(gpa, true, false, in_p, in_q, b.xv21.p1q2.items);
        } else {
            b.xv12 = try intersect12(gpa, false, true, in_p, in_q);
            b.xv21 = try intersect12(gpa, false, false, in_p, in_q);
            b.w03 = try winding03(gpa, false, true, in_p, in_q, b.xv12.p1q2.items);
            b.w30 = try winding03(gpa, false, false, in_p, in_q, b.xv21.p1q2.items);
        }
        return b;
    }

    pub fn deinit(b: *Boolean3) void {
        b.xv12.deinit(b.gpa);
        b.xv21.deinit(b.gpa);
        b.gpa.free(b.w03);
        b.gpa.free(b.w30);
    }

    pub const result = @import("boolean_result.zig").result;
};
