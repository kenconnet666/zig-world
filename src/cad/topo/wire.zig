//! 环（首尾相接的有向边列表）的算法：连续、封闭、简单、互不相交、反向、把一条边换成一串边。
//! 只用到边的端点，`store` 是任何有 `front` / `back` / `gpa` 的拓扑存储。
//!
//! 移植自 truck 94a2088 truck-topology/src/wire.rs（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const topo = @import("store.zig");
const Edge = topo.Edge;
const VertexId = topo.VertexId;
const Wire = topo.Wire;
const key = topo.key;

pub fn frontVertex(store: anytype, w: []const Edge) ?VertexId {
    return if (w.len == 0) null else store.front(w[0]);
}

pub fn backVertex(store: anytype, w: []const Edge) ?VertexId {
    return if (w.len == 0) null else store.back(w[w.len - 1]);
}

/// 相邻的边首尾相接（空环也算）
pub fn isContinuous(store: anytype, w: []const Edge) bool {
    for (1..@max(w.len, 1)) |i| if (!store.back(w[i - 1]).eql(store.front(w[i]))) return false;
    return true;
}

/// 起点和终点是同一个点（空环也算）
pub fn isCyclic(store: anytype, w: []const Edge) bool {
    if (w.len == 0) return true;
    return store.front(w[0]).eql(store.back(w[w.len - 1]));
}

pub fn isClosed(store: anytype, w: []const Edge) bool {
    return isContinuous(store, w) and isCyclic(store, w);
}

/// 环上的点：每条边的起点；和下一条边不相接时补上这条边的终点，不闭合的环末尾补上终点（同 truck 的 `VertexIter`）
pub fn VertexIter(comptime StorePtr: type) type {
    return struct {
        store: StorePtr,
        w: []const Edge,
        cyclic: bool,
        i: usize = 0,
        pending: ?VertexId = null,

        pub fn next(it: *@This()) ?VertexId {
            if (it.pending) |v| {
                it.pending = null;
                return v;
            }
            if (it.i >= it.w.len) return null;
            const e = it.w[it.i];
            it.i += 1;
            if (it.i < it.w.len) {
                if (!it.store.back(e).eql(it.store.front(it.w[it.i]))) it.pending = it.store.back(e);
            } else if (!it.cyclic) it.pending = it.store.back(e);
            return it.store.front(e);
        }
    };
}

pub fn vertexIter(store: anytype, w: []const Edge) VertexIter(@TypeOf(store)) {
    return .{ .store = store, .w = w, .cyclic = isCyclic(store, w) };
}

/// 每个点最多出现一次（即最多被两条边共用；空环也算）
pub fn isSimple(store: anytype, w: []const Edge) Allocator.Error!bool {
    var set: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer set.deinit(store.gpa);
    var it = vertexIter(store, w);
    while (it.next()) |v| {
        if ((try set.getOrPut(store.gpa, key(v))).found_existing) return false;
    }
    return true;
}

/// 几个环两两没有公共点
pub fn disjointWires(store: anytype, wires: []const []const Edge) Allocator.Error!bool {
    var set: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer set.deinit(store.gpa);
    for (wires) |w| {
        var it = vertexIter(store, w);
        while (it.next()) |v| if (set.contains(key(v))) return false;
        it = vertexIter(store, w);
        while (it.next()) |v| try set.put(store.gpa, key(v), {});
    }
    return true;
}

/// 做面的边界的条件：非空、封闭、简单
pub fn checkBoundary(store: anytype, w: []const Edge) topo.Error!void {
    if (w.len == 0) return error.EmptyWire;
    if (!isClosed(store, w)) return error.NotClosedWire;
    if (!try isSimple(store, w)) return error.NotSimpleWire;
}

/// 原地反向：顺序倒过来、每条边反向
pub fn invert(w: *Wire) void {
    std.mem.reverse(Edge, w.items);
    for (w.items) |*e| e.* = e.inverse();
}

/// 反向的新环
pub fn inverse(gpa: Allocator, w: []const Edge) Allocator.Error!Wire {
    var r: Wire = .empty;
    try r.ensureTotalCapacity(gpa, w.len);
    var i = w.len;
    while (i > 0) {
        i -= 1;
        r.appendAssumeCapacity(w[i].inverse());
    }
    return r;
}

/// 环上的点（见 `VertexIter`）
pub fn vertices(store: anytype, gpa: Allocator, w: []const Edge) Allocator.Error!std.ArrayList(VertexId) {
    var r: std.ArrayList(VertexId) = .empty;
    errdefer r.deinit(gpa);
    var it = vertexIter(store, w);
    while (it.next()) |v| try r.append(gpa, v);
    return r;
}

/// 把第 idx 条边换成一串两端相同的边；两端对不上就不改、返回 false
pub fn swapEdgeIntoWire(store: anytype, w: *Wire, idx: usize, sub: []const Edge) Allocator.Error!bool {
    if (sub.len == 0) return false;
    const e = store.ends(w.items[idx]);
    if (!e[0].eql(store.front(sub[0])) or !e[1].eql(store.back(sub[sub.len - 1]))) return false;
    try w.replaceRange(store.gpa, idx, 1, sub);
    return true;
}

/// 把第 idx、idx+1（循环）两条边换成拼好的一条边
pub fn swapSubwireIntoEdge(w: *Wire, idx0: usize, edge: Edge) void {
    var idx = idx0;
    if (idx + 1 == w.items.len) {
        std.mem.rotate(Edge, w.items, 1);
        idx -= 1;
    }
    w.replaceRangeAssumeCapacity(idx, 2, &.{edge});
}

// ─── 测试 ───

const testing = std.testing;
const St = topo.Store(u32, u32, u32);

fn verts(s: *St, comptime n: usize) ![n]VertexId {
    var v: [n]VertexId = undefined;
    for (&v, 0..) |*x, i| x.* = try s.addVertex(@intCast(i));
    return v;
}

test "环：连续、闭合、简单、互不相交" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    const v = try verts(&s, 5);
    const e0 = try s.addEdge(v[0], v[1], 0);
    const e1 = try s.addEdge(v[1], v[2], 0);
    const e2 = try s.addEdge(v[2], v[3], 0);
    const e3 = try s.addEdge(v[3], v[1], 0);
    const e4 = try s.addEdge(v[3], v[0], 0);
    try testing.expectError(error.SameVertex, s.addEdge(v[0], v[0], 0));

    try testing.expect(!isContinuous(&s, &.{ e0, e2 }));
    try testing.expect(isContinuous(&s, &.{ e0, e1, e2 }));
    try testing.expect(isContinuous(&s, &.{}));
    try testing.expect(!isCyclic(&s, &.{ e0, e2 }));
    try testing.expect(isCyclic(&s, &.{ e0, e2, e4 }));
    try testing.expect(isClosed(&s, &.{ e0, e1, e2, e4 }));
    try testing.expect(!try isSimple(&s, &.{ e0, e1, e2, e3 }));
    try testing.expect(try isSimple(&s, &.{ e0, e1, e2, e4 }));

    const f0 = try s.addEdge(v[3], v[4], 0);
    try testing.expect(try disjointWires(&s, &.{ &.{ e0, e1 }, &.{f0} }));
    try testing.expect(!try disjointWires(&s, &.{ &.{ e0, e1 }, &.{e2} }));

    // 反向
    var w: Wire = .empty;
    defer w.deinit(testing.allocator);
    try w.appendSlice(testing.allocator, &.{ e0, e1, e2 });
    invert(&w);
    try testing.expect(w.items[0].eql(e2.inverse()));
    try testing.expect(s.front(w.items[0]).eql(v[3]));
    try testing.expect(s.back(w.items[2]).eql(v[0]));
}

test "环：把一条边换成一串边（两端对不上时不改）" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    const v = try verts(&s, 5);
    const e0 = try s.addEdge(v[0], v[1], 0);
    const e1 = try s.addEdge(v[1], v[3], 1);
    const e2 = try s.addEdge(v[3], v[4], 2);
    const e3 = try s.addEdge(v[1], v[2], 3);
    const e4 = try s.addEdge(v[2], v[3], 4);
    const bad = try s.addEdge(v[2], v[1], 4);
    var w: Wire = .empty;
    defer w.deinit(testing.allocator);
    try w.appendSlice(testing.allocator, &.{ e0, e1, e2 });
    try testing.expect(!try swapEdgeIntoWire(&s, &w, 1, &.{ e3, bad }));
    try testing.expectEqual(3, w.items.len);
    try testing.expect(try swapEdgeIntoWire(&s, &w, 1, &.{ e3, e4 }));
    try testing.expectEqual(4, w.items.len);
    try testing.expect(w.items[1].eql(e3) and w.items[2].eql(e4) and w.items[3].eql(e2));
}
