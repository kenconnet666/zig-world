//! 寻路的节点池（按多边形编号 + 状态散列）和开放表（按 total 的二叉堆）（上游 DetourNode）。
//! 移植自 recastnavigation 9f4ce64 Detour/Include/DetourNode.h、Detour/Source/DetourNode.cpp（zlib）。
//!
//! 和上游不同（自己定的）：位域拆成普通字段；节点池和队列显式传分配器、初始化会失败（上游用断言）。
const std = @import("std");
const Real = @import("../real.zig").Real;
const common = @import("common.zig");
const Allocator = std.mem.Allocator;
const V3 = common.V3;
const PolyRef = u32;

pub const flag_open: u8 = 0x01;
pub const flag_closed: u8 = 0x02;
/// 父节点不相邻（任意角度寻路时用射线找到的）
pub const flag_parent_detached: u8 = 0x04;

pub const NodeIndex = u16;
pub const null_idx: NodeIndex = 0xffff;
/// 父节点序号的位数（上游存在 24 位的位域里）
pub const parent_bits = 24;
/// 一个多边形最多几个不同状态的节点
pub const max_states_per_node = 4;

pub const Node = struct {
    pos: V3 = .{ 0, 0, 0 },
    /// 从上一个节点到这里的代价
    cost: Real = 0,
    /// 到这里的总代价
    total: Real = 0,
    /// 父节点序号（0 是没有，1 是第一个节点）
    pidx: u32 = 0,
    /// 附加状态（同一个多边形可以有几个不同状态的节点）
    state: u8 = 0,
    flags: u8 = 0,
    id: PolyRef = 0,
};

fn hashRef(a_in: PolyRef) u32 {
    var a = a_in;
    a +%= ~(a << 15);
    a ^= (a >> 10);
    a +%= (a << 3);
    a ^= (a >> 6);
    a +%= ~(a << 11);
    a ^= (a >> 16);
    return a;
}

pub const NodePool = struct {
    nodes: []Node,
    first: []NodeIndex,
    next: []NodeIndex,
    node_count: usize = 0,

    /// hash_size 要是 2 的幂；max_nodes 不超过 0xfffe（序号 0 留作「没有」）
    pub fn init(gpa: Allocator, max_nodes: usize, hash_size: usize) Allocator.Error!NodePool {
        std.debug.assert(std.math.isPowerOfTwo(hash_size));
        std.debug.assert(max_nodes > 0 and max_nodes < null_idx and max_nodes <= (1 << parent_bits) - 1);
        const nodes = try gpa.alloc(Node, max_nodes);
        errdefer gpa.free(nodes);
        const next = try gpa.alloc(NodeIndex, max_nodes);
        errdefer gpa.free(next);
        const first = try gpa.alloc(NodeIndex, hash_size);
        @memset(first, null_idx);
        @memset(next, null_idx);
        return .{ .nodes = nodes, .first = first, .next = next };
    }

    pub fn deinit(p: *NodePool, gpa: Allocator) void {
        gpa.free(p.nodes);
        gpa.free(p.next);
        gpa.free(p.first);
        p.* = undefined;
    }

    pub fn clear(p: *NodePool) void {
        @memset(p.first, null_idx);
        p.node_count = 0;
    }

    fn bucket(p: *const NodePool, id: PolyRef) usize {
        return hashRef(id) & (p.first.len - 1);
    }

    /// 这个多边形的所有节点（不同状态）
    pub fn findNodes(p: *NodePool, id: PolyRef, out: []*Node) usize {
        var n: usize = 0;
        var i = p.first[p.bucket(id)];
        while (i != null_idx) : (i = p.next[i]) {
            if (p.nodes[i].id == id) {
                if (n >= out.len) return n;
                out[n] = &p.nodes[i];
                n += 1;
            }
        }
        return n;
    }

    pub fn findNode(p: *NodePool, id: PolyRef, state: u8) ?*Node {
        var i = p.first[p.bucket(id)];
        while (i != null_idx) : (i = p.next[i]) {
            if (p.nodes[i].id == id and p.nodes[i].state == state) return &p.nodes[i];
        }
        return null;
    }

    /// 找节点，没有就新分配一个；池满了返回 null
    pub fn getNode(p: *NodePool, id: PolyRef, state: u8) ?*Node {
        const b = p.bucket(id);
        if (p.findNode(id, state)) |node| return node;
        if (p.node_count >= p.nodes.len) return null;
        const i: NodeIndex = @intCast(p.node_count);
        p.node_count += 1;
        const node = &p.nodes[i];
        node.pidx = 0;
        node.cost = 0;
        node.total = 0;
        node.id = id;
        node.state = state;
        node.flags = 0;
        p.next[i] = p.first[b];
        p.first[b] = i;
        return node;
    }

    /// 节点的序号（从 1 起；null 是 0）
    pub fn nodeIdx(p: *const NodePool, node: ?*const Node) u32 {
        const n = node orelse return 0;
        return @as(u32, @intCast((@intFromPtr(n) - @intFromPtr(p.nodes.ptr)) / @sizeOf(Node))) + 1;
    }

    pub fn nodeAtIdx(p: *NodePool, idx: u32) ?*Node {
        if (idx == 0) return null;
        return &p.nodes[idx - 1];
    }
};

/// 开放表：按 total 的最小堆
pub const NodeQueue = struct {
    heap: []*Node,
    size: usize = 0,

    pub fn init(gpa: Allocator, capacity: usize) Allocator.Error!NodeQueue {
        std.debug.assert(capacity > 0);
        return .{ .heap = try gpa.alloc(*Node, capacity + 1) };
    }

    pub fn deinit(q: *NodeQueue, gpa: Allocator) void {
        gpa.free(q.heap);
        q.* = undefined;
    }

    pub fn clear(q: *NodeQueue) void {
        q.size = 0;
    }

    pub fn top(q: *const NodeQueue) *Node {
        return q.heap[0];
    }

    pub fn pop(q: *NodeQueue) *Node {
        const result = q.heap[0];
        q.size -= 1;
        q.trickleDown(0, q.heap[q.size]);
        return result;
    }

    pub fn push(q: *NodeQueue, node: *Node) void {
        q.size += 1;
        q.bubbleUp(q.size - 1, node);
    }

    /// 节点的 total 变小了，往上调
    pub fn modify(q: *NodeQueue, node: *Node) void {
        for (q.heap[0..q.size], 0..) |n, i| {
            if (n == node) {
                q.bubbleUp(i, node);
                return;
            }
        }
    }

    pub fn empty(q: *const NodeQueue) bool {
        return q.size == 0;
    }

    fn bubbleUp(q: *NodeQueue, i_in: usize, node: *Node) void {
        var i = i_in;
        while (i > 0) {
            const parent = (i - 1) / 2;
            if (!(q.heap[parent].total > node.total)) break;
            q.heap[i] = q.heap[parent];
            i = parent;
        }
        q.heap[i] = node;
    }

    fn trickleDown(q: *NodeQueue, i_in: usize, node: *Node) void {
        var i = i_in;
        var child = i * 2 + 1;
        while (child < q.size) {
            if (child + 1 < q.size and q.heap[child].total > q.heap[child + 1].total) child += 1;
            q.heap[i] = q.heap[child];
            i = child;
            child = i * 2 + 1;
        }
        q.bubbleUp(i, node);
    }
};

test "节点池和开放表：同一个多边形不同状态各一个节点，堆按 total 出" {
    const gpa = std.testing.allocator;
    var pool = try NodePool.init(gpa, 16, 8);
    defer pool.deinit(gpa);
    var q = try NodeQueue.init(gpa, 16);
    defer q.deinit(gpa);
    const a = pool.getNode(7, 0).?;
    const b = pool.getNode(7, 1).?;
    try std.testing.expect(a != b);
    try std.testing.expectEqual(a, pool.getNode(7, 0).?);
    try std.testing.expectEqual(@as(u32, 1), pool.nodeIdx(a));
    for ([_]Real{ 5, 1, 3, 2, 4 }, 0..) |t, i| {
        const n = pool.getNode(@intCast(100 + i), 0).?;
        n.total = t;
        q.push(n);
    }
    var last: Real = 0;
    while (!q.empty()) {
        const n = q.pop();
        try std.testing.expect(n.total >= last);
        last = n.total;
    }
}
