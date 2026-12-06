//! 壳（有向面的集合）和实体的算法：壳的条件（不规则 / 规则 / 定向 / 封闭）、提取边界、邻接、连通分量、
//! 奇异点、在壳里切边 / 拼边；实体的构造检查和取反。
//!
//! 移植自 truck 94a2088 truck-topology/src/{shell,solid}.rs（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const topo = @import("store.zig");
const wire_ops = @import("wire.zig");
const Edge = topo.Edge;
const EdgeId = topo.EdgeId;
const Face = topo.Face;
const VertexId = topo.VertexId;
const Wire = topo.Wire;
const Shell = topo.Shell;
const Solid = topo.Solid;
const key = topo.key;

/// 壳的条件（半边模型意义下），从弱到强
pub const Condition = enum(u8) {
    /// 有边被三个以上的面共用
    irregular,
    /// 每条边最多被两个面共用
    regular,
    /// 规则，且共用边两侧的面朝向相容（两个面里这条边方向相反）
    oriented,
    /// 定向，且每条边都恰好被两个面共用
    closed,

    fn meet(a: Condition, b: Condition) Condition {
        return @enumFromInt(@min(@intFromEnum(a), @intFromEnum(b)));
    }
};

/// 壳里所有的有向边（按面的朝向）
fn forEachEdge(store: anytype, shell: []const Face, ctx: anytype) !void {
    for (shell) |f| {
        var it = store.faceEdges(f);
        while (it.next()) |e| try ctx.visit(e);
    }
}

/// 只出现一次的边（边界）和条件
const Boundaries = struct {
    gpa: Allocator,
    checked: std.AutoHashMapUnmanaged(u64, void) = .empty,
    open: std.AutoHashMapUnmanaged(u64, bool) = .empty,
    condition: Condition = .oriented,

    fn deinit(b: *Boundaries) void {
        b.checked.deinit(b.gpa);
        b.open.deinit(b.gpa);
    }

    pub fn visit(b: *Boundaries, e: Edge) Allocator.Error!void {
        const k = key(e.id);
        const first = !(try b.checked.getOrPut(b.gpa, k)).found_existing;
        const c: Condition = if (b.open.fetchRemove(k)) |kv| blk: {
            break :blk if (kv.value == e.reversed) .regular else .oriented;
        } else if (first) blk: {
            try b.open.put(b.gpa, k, e.reversed);
            break :blk .oriented;
        } else .irregular;
        b.condition = b.condition.meet(c);
    }

    fn result(b: *const Boundaries) Condition {
        return if (b.condition == .oriented and b.open.count() == 0) .closed else b.condition;
    }
};

/// 壳的条件（复杂度和边数成正比）
pub fn condition(store: anytype, shell: []const Face) Allocator.Error!Condition {
    var b: Boundaries = .{ .gpa = store.gpa };
    defer b.deinit();
    try forEachEdge(store, shell, &b);
    return b.result();
}

/// 壳的边界（只属于一个面的边），连成环。壳定向时每个连通的边界是一个环
pub fn extractBoundaries(store: anytype, shell: []const Face) Allocator.Error!std.ArrayList(Wire) {
    const gpa = store.gpa;
    var b: Boundaries = .{ .gpa = gpa };
    defer b.deinit();
    try forEachEdge(store, shell, &b);
    // 起点 → 边（按壳里出现的顺序，结果确定）
    var vemap: std.AutoArrayHashMapUnmanaged(u64, Edge) = .empty;
    defer vemap.deinit(gpa);
    for (shell) |f| {
        var it = store.faceEdges(f);
        while (it.next()) |e| if (b.open.contains(key(e.id))) try vemap.put(gpa, key(store.front(e)), e);
    }
    var res: std.ArrayList(Wire) = .empty;
    errdefer {
        for (res.items) |*w| w.deinit(gpa);
        res.deinit(gpa);
    }
    while (vemap.count() > 0) {
        var w: Wire = .empty;
        errdefer w.deinit(gpa);
        var cur = vemap.values()[0];
        vemap.orderedRemoveAt(0);
        try w.append(gpa, cur);
        while (vemap.fetchOrderedRemove(key(store.back(cur)))) |kv| {
            try w.append(gpa, kv.value);
            cur = kv.value;
        }
        try res.append(gpa, w);
    }
    return res;
}

/// 点的邻接表：点 → 由边相连的点（调用方 deinit）
pub const Adjacency = struct {
    map: std.AutoArrayHashMapUnmanaged(u64, std.ArrayList(u64)) = .empty,

    pub fn deinit(a: *Adjacency, gpa: Allocator) void {
        for (a.map.values()) |*l| l.deinit(gpa);
        a.map.deinit(gpa);
    }

    fn link(a: *Adjacency, gpa: Allocator, x: u64, y: u64) Allocator.Error!void {
        const ex = try a.map.getOrPut(gpa, x);
        if (!ex.found_existing) ex.value_ptr.* = .empty;
        try ex.value_ptr.append(gpa, y);
        const ey = try a.map.getOrPut(gpa, y);
        if (!ey.found_existing) ey.value_ptr.* = .empty;
        try ey.value_ptr.append(gpa, x);
    }

    fn ensure(a: *Adjacency, gpa: Allocator, x: u64) Allocator.Error!void {
        const e = try a.map.getOrPut(gpa, x);
        if (!e.found_existing) e.value_ptr.* = .empty;
    }

    /// 从任一个点出发弹出一个连通分量（从表里删掉），表空了返回空
    fn popComponent(a: *Adjacency, gpa: Allocator, out: *std.ArrayList(u64)) Allocator.Error!void {
        if (a.map.count() == 0) return;
        var stack: std.ArrayList(u64) = .empty;
        defer stack.deinit(gpa);
        try stack.append(gpa, a.map.keys()[0]);
        while (stack.pop()) |k| {
            if (a.map.fetchSwapRemove(k)) |kv| {
                var l = kv.value;
                defer l.deinit(gpa);
                try out.append(gpa, k);
                try stack.appendSlice(gpa, l.items);
            }
        }
    }
};

pub fn vertexAdjacency(store: anytype, shell: []const Face) Allocator.Error!Adjacency {
    const gpa = store.gpa;
    var adj: Adjacency = .{};
    errdefer adj.deinit(gpa);
    var done: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer done.deinit(gpa);
    for (shell) |f| {
        var it = store.faceEdges(f);
        while (it.next()) |e| {
            if ((try done.getOrPut(gpa, key(e.id))).found_existing) continue;
            try adj.link(gpa, key(store.front(e)), key(store.back(e)));
        }
    }
    return adj;
}

/// 壳连通（同一个面的几个边界环也算连着）
pub fn isConnected(store: anytype, shell: []const Face) Allocator.Error!bool {
    const gpa = store.gpa;
    var adj = try vertexAdjacency(store, shell);
    defer adj.deinit(gpa);
    for (shell) |f| {
        const bs = store.absoluteBoundaries(f);
        for (1..@max(bs.len, 1)) |i| try adj.link(gpa, key(store.front(bs[i - 1].items[0])), key(store.front(bs[i].items[0])));
    }
    var comp: std.ArrayList(u64) = .empty;
    defer comp.deinit(gpa);
    try adj.popComponent(gpa, &comp);
    return adj.map.count() == 0;
}

/// 按「有公共边」分的连通分量（只共用点的两个面算不同分量）。结果用 store.gpa 分配
pub fn connectedComponents(store: anytype, shell: []const Face) Allocator.Error!std.ArrayList(Shell) {
    const gpa = store.gpa;
    // 面的邻接：边 → 第一个遇到它的面
    var adj: Adjacency = .{};
    defer adj.deinit(gpa);
    var edge_face: std.AutoHashMapUnmanaged(u64, usize) = .empty;
    defer edge_face.deinit(gpa);
    for (shell, 0..) |f, i| {
        try adj.ensure(gpa, i);
        var it = store.faceEdges(f);
        while (it.next()) |e| {
            const r = try edge_face.getOrPut(gpa, key(e.id));
            if (r.found_existing) {
                if (r.value_ptr.* != i) try adj.link(gpa, r.value_ptr.*, i);
            } else r.value_ptr.* = i;
        }
    }
    var res: std.ArrayList(Shell) = .empty;
    errdefer {
        for (res.items) |*s| s.deinit(gpa);
        res.deinit(gpa);
    }
    var comp: std.ArrayList(u64) = .empty;
    defer comp.deinit(gpa);
    while (adj.map.count() > 0) {
        comp.clearRetainingCapacity();
        try adj.popComponent(gpa, &comp);
        std.mem.sort(u64, comp.items, {}, std.sort.asc(u64));
        var sh: Shell = .empty;
        errdefer sh.deinit(gpa);
        for (comp.items) |i| try sh.append(gpa, shell[i]);
        try res.append(gpa, sh);
    }
    return res;
}

/// 奇异点：去掉这个点后它的小邻域不连通（规则 / 定向 / 封闭的壳是流形 ⇔ 没有奇异点）。结果用 store.gpa 分配
pub fn singularVertices(store: anytype, shell: []const Face) Allocator.Error!std.ArrayList(VertexId) {
    const gpa = store.gpa;
    // 点 →（边的邻接：同一个环里在这个点相接的两条边）
    var per_vertex: std.AutoArrayHashMapUnmanaged(u64, Adjacency) = .empty;
    defer {
        for (per_vertex.values()) |*a| a.deinit(gpa);
        per_vertex.deinit(gpa);
    }
    for (shell) |f| for (store.absoluteBoundaries(f)) |w| {
        const es = w.items;
        for (es, 0..) |e, i| {
            const next = es[(i + 1) % es.len];
            const r = try per_vertex.getOrPut(gpa, key(store.back(e)));
            if (!r.found_existing) r.value_ptr.* = .{};
            try r.value_ptr.link(gpa, key(e.id), key(next.id));
        }
    };
    var res: std.ArrayList(VertexId) = .empty;
    errdefer res.deinit(gpa);
    var comp: std.ArrayList(u64) = .empty;
    defer comp.deinit(gpa);
    for (per_vertex.keys(), per_vertex.values()) |v, *a| {
        comp.clearRetainingCapacity();
        try a.popComponent(gpa, &comp);
        if (a.map.count() != 0) try res.append(gpa, @bitCast(v));
    }
    return res;
}

/// 在壳里把边 edge_id 在点 v 处切开：所有用到它的面的边界都换成两条新边（接缝边在同一个环里正反出现两次，两处都换）。
/// v 已经在壳里、壳里没有这条边、或切不开时 null（不改）
pub fn cutEdge(store: anytype, shell: []const Face, edge_id: EdgeId, v: VertexId) !?[2]Edge {
    for (shell) |f| {
        var it = store.faceEdges(f);
        while (it.next()) |e| if (store.front(e).eql(v) or store.back(e).eql(v)) return null;
    }
    var cut: ?[2]Edge = null;
    for (shell) |f| {
        const rec = store.faces.get(f.id).?;
        for (rec.boundaries.items) |*w| {
            while (true) {
                const idx = for (w.items, 0..) |e, i| {
                    if (e.id.eql(edge_id)) break i;
                } else break;
                const e = w.items[idx];
                if (cut == null) cut = (try store.cutEdge(.{ .id = edge_id }, v)) orelse return null;
                const c = cut.?;
                const sub: [2]Edge = if (e.reversed) .{ c[1].inverse(), c[0].inverse() } else c;
                const ok = try wire_ops.swapEdgeIntoWire(store, w, idx, &sub);
                std.debug.assert(ok);
            }
        }
    }
    return cut;
}

/// 去掉只被两条边共用的点：把两侧的边拼成一条新边（曲线要能拼接）。不满足条件时 null
pub fn removeVertexByConcatEdges(store: anytype, shell: []const Face, v: VertexId) !?Edge {
    const Hit = struct { w: *Wire, idx: usize };
    var hits: [3]Hit = undefined;
    var n: usize = 0;
    for (shell) |f| {
        const rec = store.faces.get(f.id).?;
        for (rec.boundaries.items) |*w| {
            for (w.items, 0..) |e, i| if (store.back(e).eql(v)) {
                if (n == 2) return null;
                hits[n] = .{ .w = w, .idx = i };
                n += 1;
                break;
            };
        }
    }
    if (n == 0) return null;
    const h0 = hits[0];
    const a = h0.w.items[h0.idx];
    const b = h0.w.items[(h0.idx + 1) % h0.w.items.len];
    if (n == 2) {
        const h1 = hits[1];
        const c = h1.w.items[h1.idx];
        const d = h1.w.items[(h1.idx + 1) % h1.w.items.len];
        if (!a.sameAs(d) or !b.sameAs(c)) return null;
    }
    const edge = store.concatEdges(a, b) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    wire_ops.swapSubwireIntoEdge(h0.w, h0.idx, edge);
    if (n == 2) wire_ops.swapSubwireIntoEdge(hits[1].w, hits[1].idx, edge.inverse());
    return edge;
}

// ─── 实体 ───

/// 做实体边界的条件：每个壳非空、封闭、连通、没有奇异点
pub fn checkSolid(store: anytype, shells: []const []const Face) topo.Error!void {
    for (shells) |sh| {
        if (sh.len == 0) return error.EmptyShell;
        if (!try isConnected(store, sh)) return error.NotConnected;
        if (try condition(store, sh) != .closed) return error.NotClosedShell;
        var sing = try singularVertices(store, sh);
        defer sing.deinit(store.gpa);
        if (sing.items.len != 0) return error.NotManifold;
    }
}

/// 由壳构造实体（拷一份壳的列表，用 store.gpa）
pub fn makeSolid(store: anytype, shells: []const []const Face) topo.Error!Solid {
    try checkSolid(store, shells);
    var s: Solid = .{};
    errdefer s.deinit(store.gpa);
    for (shells) |sh| {
        var copy: Shell = .empty;
        errdefer copy.deinit(store.gpa);
        try copy.appendSlice(store.gpa, sh);
        try s.shells.append(store.gpa, copy);
    }
    return s;
}

/// 取反（里外互换）：所有面反向
pub fn notSolid(s: *Solid) void {
    for (s.shells.items) |sh| for (sh.items) |*f| {
        f.* = f.inverse();
    };
}

// ─── 测试（truck 的文档示例） ───

const testing = std.testing;
const St = topo.Store(u32, u32, u32);

fn verts(s: *St, comptime n: usize) ![n]VertexId {
    var v: [n]VertexId = undefined;
    for (&v, 0..) |*x, i| x.* = try s.addVertex(@intCast(i));
    return v;
}

fn edges(s: *St, v: []const VertexId, pairs: []const [2]usize, out: []Edge) !void {
    for (pairs, out) |p, *o| o.* = try s.addEdge(v[p[0]], v[p[1]], 0);
}

fn faces(s: *St, wires: []const []const Edge, out: []Face) !void {
    for (wires, out) |w, *o| o.* = try s.addFace(&.{w}, 0);
}

test "壳：四种条件（不规则、规则、定向、封闭）" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    {
        const v = try verts(&s, 5);
        var e: [7]Edge = undefined;
        try edges(&s, &v, &.{ .{ 0, 1 }, .{ 0, 2 }, .{ 0, 3 }, .{ 0, 4 }, .{ 1, 2 }, .{ 1, 3 }, .{ 1, 4 } }, &e);
        var f: [3]Face = undefined;
        try faces(&s, &.{ &.{ e[0], e[4], e[1].inverse() }, &.{ e[0], e[5], e[2].inverse() }, &.{ e[0], e[6], e[3].inverse() } }, &f);
        try testing.expectEqual(Condition.irregular, try condition(&s, &f));
    }
    const v = try verts(&s, 6);
    var e: [9]Edge = undefined;
    try edges(&s, &v, &.{ .{ 0, 1 }, .{ 0, 2 }, .{ 1, 2 }, .{ 1, 3 }, .{ 1, 4 }, .{ 2, 4 }, .{ 2, 5 }, .{ 3, 4 }, .{ 4, 5 } }, &e);
    {
        var f: [4]Face = undefined;
        try faces(&s, &.{ &.{ e[0], e[2], e[1].inverse() }, &.{ e[3], e[7], e[4].inverse() }, &.{ e[5], e[8], e[6].inverse() }, &.{ e[2], e[5], e[4].inverse() } }, &f);
        try testing.expectEqual(Condition.regular, try condition(&s, &f));
    }
    {
        var f: [4]Face = undefined;
        try faces(&s, &.{ &.{ e[0], e[2], e[1].inverse() }, &.{ e[3], e[7], e[4].inverse() }, &.{ e[5], e[8], e[6].inverse() }, &.{ e[2].inverse(), e[4], e[5].inverse() } }, &f);
        try testing.expectEqual(Condition.oriented, try condition(&s, &f));
        // 边界
        var bs = try extractBoundaries(&s, &f);
        defer {
            for (bs.items) |*w| w.deinit(testing.allocator);
            bs.deinit(testing.allocator);
        }
        try testing.expectEqual(1, bs.items.len);
        const want = [_]Edge{ e[0], e[3], e[7], e[8], e[6].inverse(), e[1].inverse() };
        try testing.expectEqual(want.len, bs.items[0].items.len);
        // 从哪条边开始可以不同：转到 e[0] 开头再比
        const items = bs.items[0].items;
        const start = for (items, 0..) |x, i| {
            if (x.eql(e[0])) break i;
        } else unreachable;
        std.mem.rotate(Edge, items, start);
        for (want, items) |a, b| try testing.expect(a.eql(b));
    }
    // 封闭：立方体
    const c = try verts(&s, 8);
    var ce: [12]Edge = undefined;
    try edges(&s, &c, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 }, .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 }, .{ 4, 5 }, .{ 5, 6 }, .{ 6, 7 }, .{ 7, 4 } }, &ce);
    var cf: [6]Face = undefined;
    try faces(&s, &.{
        &.{ ce[0], ce[1], ce[2], ce[3] },
        &.{ ce[0].inverse(), ce[4], ce[8], ce[5].inverse() },
        &.{ ce[1].inverse(), ce[5], ce[9], ce[6].inverse() },
        &.{ ce[2].inverse(), ce[6], ce[10], ce[7].inverse() },
        &.{ ce[3].inverse(), ce[7], ce[11], ce[4].inverse() },
        &.{ ce[8], ce[9], ce[10], ce[11] },
    }, &cf);
    cf[5] = cf[5].inverse();
    try testing.expectEqual(Condition.closed, try condition(&s, &cf));
    try testing.expect(try isConnected(&s, &cf));
    var solid = try makeSolid(&s, &.{&cf});
    defer solid.deinit(testing.allocator);
    notSolid(&solid);
    try testing.expectEqual(Condition.closed, try condition(&s, solid.shells.items[0].items));
    try testing.expectError(error.NotClosedShell, makeSolid(&s, &.{cf[0..5]}));
}

test "壳：点邻接、连通性和连通分量" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    const v = try verts(&s, 4);
    var e: [5]Edge = undefined;
    try edges(&s, &v, &.{ .{ 0, 2 }, .{ 0, 3 }, .{ 1, 2 }, .{ 1, 3 }, .{ 2, 3 } }, &e);
    var f: [2]Face = undefined;
    try faces(&s, &.{ &.{ e[0], e[4], e[1].inverse() }, &.{ e[2], e[4], e[3].inverse() } }, &f);
    var adj = try vertexAdjacency(&s, &f);
    defer adj.deinit(testing.allocator);
    const a0 = adj.map.get(key(v[0])).?.items;
    try testing.expectEqual(2, a0.len);
    try testing.expect((a0[0] == key(v[2]) and a0[1] == key(v[3])) or (a0[0] == key(v[3]) and a0[1] == key(v[2])));
    try testing.expect(try isConnected(&s, &f));

    // 不连通
    const w = try verts(&s, 6);
    var g: [6]Edge = undefined;
    try edges(&s, &w, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 0 }, .{ 3, 4 }, .{ 4, 5 }, .{ 5, 3 } }, &g);
    var h: [2]Face = undefined;
    try faces(&s, &.{ &.{ g[0], g[1], g[2] }, &.{ g[3], g[4], g[5] } }, &h);
    try testing.expect(!try isConnected(&s, &h));

    // 只共用点：连通，但按面的邻接是两个分量
    const x = try verts(&s, 5);
    var k: [6]Edge = undefined;
    try edges(&s, &x, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 0 }, .{ 0, 3 }, .{ 3, 4 }, .{ 4, 0 } }, &k);
    var m: [2]Face = undefined;
    try faces(&s, &.{ &.{ k[0], k[1], k[2] }, &.{ k[3], k[4], k[5] } }, &m);
    try testing.expect(try isConnected(&s, &m));
    var comps = try connectedComponents(&s, &m);
    defer {
        for (comps.items) |*c| c.deinit(testing.allocator);
        comps.deinit(testing.allocator);
    }
    try testing.expectEqual(2, comps.items.len);
}

test "壳：奇异点（莫比乌斯带没有；两个四面体共用一个点有）" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    {
        const v = try verts(&s, 4);
        var e: [6]Edge = undefined;
        try edges(&s, &v, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 0 }, .{ 1, 3 }, .{ 3, 2 }, .{ 0, 3 } }, &e);
        var f: [2]Face = undefined;
        try faces(&s, &.{ &.{ e[0], e[3], e[4], e[2] }, &.{ e[1], e[2], e[5], e[3].inverse() } }, &f);
        try testing.expectEqual(Condition.regular, try condition(&s, &f));
        var sv = try singularVertices(&s, &f);
        defer sv.deinit(testing.allocator);
        try testing.expectEqual(0, sv.items.len);
    }
    const v = try verts(&s, 7);
    var e: [12]Edge = undefined;
    try edges(&s, &v, &.{ .{ 0, 1 }, .{ 0, 2 }, .{ 0, 3 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 1 }, .{ 0, 4 }, .{ 0, 5 }, .{ 0, 6 }, .{ 4, 5 }, .{ 5, 6 }, .{ 6, 4 } }, &e);
    var f: [8]Face = undefined;
    try faces(&s, &.{
        &.{ e[0].inverse(), e[1], e[3].inverse() }, &.{ e[1].inverse(), e[2], e[4].inverse() },
        &.{ e[2].inverse(), e[0], e[5].inverse() }, &.{ e[3], e[4], e[5] },
        &.{ e[6].inverse(), e[7], e[9].inverse() }, &.{ e[7].inverse(), e[8], e[10].inverse() },
        &.{ e[8].inverse(), e[6], e[11].inverse() }, &.{ e[9], e[10], e[11] },
    }, &f);
    try testing.expectEqual(Condition.closed, try condition(&s, &f));
    try testing.expect(try isConnected(&s, &f));
    var sv = try singularVertices(&s, &f);
    defer sv.deinit(testing.allocator);
    try testing.expectEqual(1, sv.items.len);
    try testing.expect(sv.items[0].eql(v[0]));
    try testing.expectError(error.NotManifold, makeSolid(&s, &.{&f}));
}
