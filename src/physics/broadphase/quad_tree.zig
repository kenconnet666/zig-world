//! 宽相的四叉 AABB 树。改树不加锁（除了 updatePrepare / updateFinalize）：物体移动只把父节点的包围盒放大，
//! 定期重建一棵紧的新树，新旧两棵树轮换，旧树留到 discardOldTree 让正在跑的查询用完。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/BroadPhase/QuadTree.h / .cpp（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 树不认识物体：物体的包围盒、对象层、"能不能配对"都从调用方给的 bodies 视图读（鸭子类型：
//!   `worldBounds(index) Aabb`、`objectLayer(index) ObjectLayer`、`canCollidePair(index1, index2) bool`），物体怎么存由 P4 定；
//! - 节点包围盒是普通的 f32 数组，写用 @atomicStore / @atomicRmw(.Min/.Max)，查询时按 SIMD 直接读（和上游一样有意不加锁：
//!   写的顺序保证读到的要么是对的盒子、要么是空盒子）；
//! - 遍历栈满了不扩容，直接断言（上游退回堆分配并警告）：批量加物体、定期 update 时树不会这么深；
//! - 节点用完时 panic（上游 abort）。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const free_list = @import("free_list.zig");
const layers = @import("layers.zig");
const BodyId = @import("../body/id.zig").BodyId;
const query = @import("../shape/query.zig");
const Box4 = geometry.Box4;
const aabox4 = geometry.aabox4;
const OrientedBox = geometry.OrientedBox;
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;
const Vec3 = math.Vec3;
const Aabb = math.Aabb;
const ObjectLayer = layers.ObjectLayer;
const BroadPhaseLayer = layers.BroadPhaseLayer;

pub const stack_size = 128;
const large_float: f32 = 1.0e15;
const invalid_node_index: u32 = 0xffffffff;
const invalid_bounds: Aabb = .{ .min = @splat(large_float), .max = @splat(-large_float) };

/// 指向一个物体或一个树节点：最高位为 1 是节点下标，否则是物体编号；全 1 是无效
pub const NodeId = struct {
    v: u32,

    const is_node: u32 = 0x8000_0000;
    pub const invalid: NodeId = .{ .v = invalid_node_index };

    pub fn fromBody(id: BodyId) NodeId {
        std.debug.assert(id.broad_phase_bit == 0);
        return .{ .v = id.raw() };
    }
    pub fn fromNode(index: u32) NodeId {
        std.debug.assert(index & is_node == 0);
        return .{ .v = index | is_node };
    }
    pub fn isValid(n: NodeId) bool {
        return n.v != invalid_node_index;
    }
    pub fn isBody(n: NodeId) bool {
        return n.v & is_node == 0;
    }
    pub fn isNode(n: NodeId) bool {
        return n.v & is_node != 0;
    }
    pub fn body(n: NodeId) BodyId {
        std.debug.assert(n.isBody());
        return .fromRaw(n.v);
    }
    pub fn nodeIndex(n: NodeId) u32 {
        std.debug.assert(n.isNode());
        return n.v & ~is_node;
    }
};

/// 树节点：4 个子节点的包围盒（SoA）和编号。正好 124 字节，加上池的 4 字节是 128（两条缓存行）。
pub const Node = extern struct {
    min_x: [4]f32,
    min_y: [4]f32,
    min_z: [4]f32,
    max_x: [4]f32,
    max_y: [4]f32,
    max_z: [4]f32,
    /// 子节点或物体（NodeId.v）
    children: [4]u32,
    /// 父节点；updatePrepare / Finalize 期间不可靠（节点可能被接到新树上）
    parent: u32 = invalid_node_index,
    /// 这棵子树改过：没改过的子树重建时当成一个整体
    changed: u32,
    padding: u32 = 0,

    fn init(changed: bool) Node {
        return .{
            .min_x = @splat(large_float),
            .min_y = @splat(large_float),
            .min_z = @splat(large_float),
            .max_x = @splat(-large_float),
            .max_y = @splat(-large_float),
            .max_z = @splat(-large_float),
            .children = @splat(invalid_node_index),
            .changed = @intFromBool(changed),
        };
    }

    fn child(n: *const Node, i: usize) NodeId {
        return .{ .v = @atomicLoad(u32, &n.children[i], .seq_cst) };
    }
    fn setChild(n: *Node, i: usize, id: NodeId) void {
        @atomicStore(u32, &n.children[i], id.v, .seq_cst);
    }

    fn childBounds(n: *const Node, i: usize) Aabb {
        // 先读 min 再读 max（和写的顺序配合）
        const mn: Vec3 = .{ @atomicLoad(f32, &n.min_x[i], .seq_cst), @atomicLoad(f32, &n.min_y[i], .seq_cst), @atomicLoad(f32, &n.min_z[i], .seq_cst) };
        const mx: Vec3 = .{ @atomicLoad(f32, &n.max_x[i], .seq_cst), @atomicLoad(f32, &n.max_y[i], .seq_cst), @atomicLoad(f32, &n.max_z[i], .seq_cst) };
        return .{ .min = mn, .max = mx };
    }

    /// 写的顺序让别的线程要么读到完整的盒子、要么读到没有体积的盒子。
    /// 自己定的：用 release（上游是 seq_cst）——只要写的先后被看到，release 就够；x86 上 seq_cst 的存是加锁的 xchg，
    /// 建树时每个子节点六次，VTune 量出来每步近 1 毫秒
    fn setChildBounds(n: *Node, i: usize, b: Aabb) void {
        // 超过 large_float 的盒子可能在算球的重叠时平方溢出
        std.debug.assert(@reduce(.And, @abs(b.min) <= @as(Vec3, @splat(large_float))) and @reduce(.And, @abs(b.max) <= @as(Vec3, @splat(large_float))));
        @atomicStore(f32, &n.max_z[i], b.max[2], .release);
        @atomicStore(f32, &n.max_y[i], b.max[1], .release);
        @atomicStore(f32, &n.max_x[i], b.max[0], .release);
        @atomicStore(f32, &n.min_z[i], b.min[2], .release);
        @atomicStore(f32, &n.min_y[i], b.min[1], .release);
        @atomicStore(f32, &n.min_x[i], b.min[0], .release); // min x 最后变有效
    }

    /// 让别的线程不会短暂看到很大的盒子
    fn invalidateChildBounds(n: *Node, i: usize) void {
        @atomicStore(f32, &n.min_x[i], large_float, .release); // min x 最先变无效
        @atomicStore(f32, &n.min_y[i], large_float, .release);
        @atomicStore(f32, &n.min_z[i], large_float, .release);
        @atomicStore(f32, &n.max_x[i], -large_float, .release);
        @atomicStore(f32, &n.max_y[i], -large_float, .release);
        @atomicStore(f32, &n.max_z[i], -large_float, .release);
    }

    fn nodeBounds(n: *const Node) Aabb {
        var b = n.childBounds(0);
        for (1..4) |i| b = b.merge(n.childBounds(i));
        return b;
    }

    /// 放大到包住 b，有变化返回 true
    fn encapsulateChildBounds(n: *Node, i: usize, b: Aabb) bool {
        var changed = false;
        changed = atomicMin(&n.min_x[i], b.min[0]) or changed;
        changed = atomicMin(&n.min_y[i], b.min[1]) or changed;
        changed = atomicMin(&n.min_z[i], b.min[2]) or changed;
        changed = atomicMax(&n.max_x[i], b.max[0]) or changed;
        changed = atomicMax(&n.max_y[i], b.max[1]) or changed;
        changed = atomicMax(&n.max_z[i], b.max[2]) or changed;
        return changed;
    }

    /// 变小才写（上游 AtomicMin：先普通地读，多数时候不用变，就没有加锁的指令去抢缓存行；
    /// @atomicRmw .Min 每次都是一次比较交换，多线程更新同一个节点时 VTune 量出来比上游慢 6 倍）
    fn atomicMin(p: *f32, v: f32) bool {
        return atomicReplace(p, v, .lt);
    }

    fn atomicMax(p: *f32, v: f32) bool {
        return atomicReplace(p, v, .gt);
    }

    /// v 比现在的值更 op 时换成 v（@cmpxchgWeak 不接受浮点，按位交换）
    fn atomicReplace(p: *f32, v: f32, comptime op: std.math.CompareOperator) bool {
        const bits: *u32 = @ptrCast(p);
        const new: u32 = @bitCast(v);
        var cur = @atomicLoad(u32, bits, .monotonic);
        while (std.math.compare(v, op, @as(f32, @bitCast(cur)))) {
            cur = @cmpxchgWeak(u32, bits, cur, new, .seq_cst, .monotonic) orelse return true;
        }
        return false;
    }

    /// 4 个子节点的包围盒（不加锁的 SIMD 读，见文件头）
    fn loadBounds(n: *const Node) Box4 {
        return .{ .min_x = n.min_x, .min_y = n.min_y, .min_z = n.min_z, .max_x = n.max_x, .max_y = n.max_y, .max_z = n.max_z };
    }

    fn isChanged(n: *const Node) bool {
        return @atomicLoad(u32, &n.changed, .seq_cst) != 0;
    }
    fn setChanged(n: *Node) void {
        @atomicStore(u32, &n.changed, 1, .seq_cst);
    }
    fn parentIndex(n: *const Node) u32 {
        return @atomicLoad(u32, &n.parent, .seq_cst);
    }
    fn setParent(n: *Node, p: u32) void {
        @atomicStore(u32, &n.parent, p, .seq_cst);
    }
};

comptime {
    std.debug.assert(@sizeOf(Node) == 124);
}

/// 节点池，几棵树可以共用
pub const NodeAllocator = free_list.FixedFreeList(Node);

/// 物体在树里的位置（按物体下标存）
pub const Tracking = struct {
    broad_phase_layer: Atomic(BroadPhaseLayer) = .init(layers.broad_phase_layer_invalid),
    object_layer: Atomic(ObjectLayer) = .init(layers.object_layer_invalid),
    /// 节点下标 | 子节点序号 << 30
    body_location: Atomic(u32) = .init(invalid_body_location),

    pub const invalid_body_location: u32 = 0xffffffff;
};

/// 宽相射线 / 扫掠找到的物体和进入它包围盒的位置
pub const RayCastBodyResult = struct {
    body: BodyId,
    fraction: f32,
    pub const initial_early_out: f32 = 1 + std.math.floatEps(f32);
    pub const should_early_out: f32 = 0;
};

pub const ShapeCastBodyResult = struct {
    body: BodyId,
    fraction: f32,
    pub const initial_early_out: f32 = 1 + std.math.floatEps(f32);
    pub const should_early_out: f32 = -std.math.floatMax(f32);
};

/// 宽相重叠查询找到的物体
pub const BodyHit = struct {
    body: BodyId,
};

/// 两个可能碰撞的物体
pub const BodyPair = struct {
    a: BodyId,
    b: BodyId,
};

/// 包围盒扫掠（宽相的形状扫掠先用它）
pub const AabbCast = struct {
    box: Aabb,
    direction: Vec3,
};

pub const QuadTree = struct {
    allocator: *NodeAllocator,
    /// 树换了之后才能还的旧节点
    free_batch: NodeAllocator.Batch = .{},
    num_bodies: Atomic(u32) align(std.atomic.cache_line) = .init(0),
    /// 两个根轮换：update 时换到新树，旧树留给还在跑的查询，到 discardOldTree 再还
    roots: [2]Atomic(u32) = .{ .init(invalid_node_index), .init(invalid_node_index) },
    root_index: Atomic(u32) = .init(0),
    /// 改过：要 updatePrepare / Finalize
    dirty: Atomic(bool) = .init(false),

    pub fn init(allocator: *NodeAllocator) QuadTree {
        var t: QuadTree = .{ .allocator = allocator };
        t.roots[0].store(t.allocateNode(false), .monotonic);
        return t;
    }

    pub fn deinit(t: *QuadTree) void {
        t.discardOldTree();
        // 还掉当前树的所有节点
        var batch: NodeAllocator.Batch = .{};
        var stack: [stack_size]NodeId = undefined;
        stack[0] = t.rootId();
        var top: usize = 1;
        while (top > 0) {
            top -= 1;
            const id = stack[top];
            const idx = id.nodeIndex();
            const node = t.allocator.get(idx);
            for (0..4) |i| {
                const c = node.child(i);
                if (c.isValid() and c.isNode()) {
                    stack[top] = c;
                    top += 1;
                }
            }
            t.allocator.addToBatch(&batch, idx);
        }
        t.allocator.destructBatch(&batch);
        t.* = undefined;
    }

    pub fn hasBodies(t: *const QuadTree) bool {
        return t.num_bodies.load(.monotonic) != 0;
    }
    pub fn isDirty(t: *const QuadTree) bool {
        return t.dirty.load(.monotonic);
    }
    /// 还有旧树没还时不能 update（先 discardOldTree）
    pub fn canBeUpdated(t: *const QuadTree) bool {
        return t.free_batch.count == 0;
    }

    fn currentRoot(t: *QuadTree) *Atomic(u32) {
        return &t.roots[t.root_index.load(.seq_cst)];
    }
    fn rootId(t: *const QuadTree) NodeId {
        return .fromNode(t.roots[t.root_index.load(.seq_cst)].load(.seq_cst));
    }

    fn allocateNode(t: *QuadTree, changed: bool) u32 {
        const index = t.allocator.construct(.init(changed));
        // 节点用完多半是一个个地加了很多物体：每个都加在根上，树会很深、用掉很多节点。
        // 批量加（addBodiesPrepare / Finalize），或者定期 update 让树变回高效。
        if (index == free_list.invalid_index) std.debug.panic("QuadTree: out of nodes", .{});
        return index;
    }

    fn bodyLocation(t: *const QuadTree, tracking: []const Tracking, id: BodyId) struct { node: u32, child: u32 } {
        const loc = tracking[id.index].body_location.load(.seq_cst);
        std.debug.assert(loc != Tracking.invalid_body_location);
        const r: @TypeOf(t.bodyLocation(tracking, id)) = .{ .node = loc & 0x3fffffff, .child = loc >> 30 };
        std.debug.assert(t.allocator.get(r.node).child(r.child).v == id.raw());
        return r;
    }

    fn setBodyLocation(t: *const QuadTree, tracking: []Tracking, id: BodyId, node: u32, child: u32) void {
        std.debug.assert(node <= 0x3fffffff and child < 4);
        std.debug.assert(t.allocator.get(node).child(child).v == id.raw());
        tracking[id.index].body_location.store(node + (child << 30), .seq_cst);
    }

    fn invalidateBodyLocation(tracking: []Tracking, id: BodyId) void {
        tracking[id.index].body_location.store(Tracking.invalid_body_location, .seq_cst);
    }

    /// 扔掉上次 update 换下来的旧树
    pub fn discardOldTree(t: *QuadTree) void {
        const old = &t.roots[t.root_index.load(.seq_cst) ^ 1];
        if (old.load(.seq_cst) != invalid_node_index) {
            old.store(invalid_node_index, .seq_cst);
            t.allocator.destructBatch(&t.free_batch);
        }
    }

    pub fn bounds(t: *QuadTree) Aabb {
        const idx = t.currentRoot().load(.seq_cst);
        std.debug.assert(idx != invalid_node_index);
        return t.allocator.get(idx).nodeBounds();
    }

    pub const UpdateState = struct { root: NodeId };

    /// 重建紧的树（可以在后台做）；full_rebuild 为假时没改过的子树整体搬过去。
    pub fn updatePrepare(t: *QuadTree, gpa: Allocator, bodies: anytype, tracking: []Tracking, full_rebuild: bool) Allocator.Error!UpdateState {
        std.debug.assert(t.free_batch.count == 0); // 还没 discardOldTree
        t.dirty.store(false, .seq_cst);
        const num = t.num_bodies.load(.seq_cst);
        const ids = try gpa.alloc(NodeId, num);
        defer gpa.free(ids);
        var n: usize = 0;

        var stack: std.ArrayList(NodeId) = try .initCapacity(gpa, stack_size);
        defer stack.deinit(gpa);
        stack.appendAssumeCapacity(t.rootId());
        while (stack.pop()) |id| {
            if (id.isBody()) {
                std.debug.assert(tracking[id.body().index].object_layer.load(.monotonic) == bodies.objectLayer(id.body().index));
                ids[n] = id;
                n += 1;
            } else {
                const idx = id.nodeIndex();
                const node = t.allocator.get(idx);
                if (!node.isChanged() and !full_rebuild) {
                    // 没改过：整体搬过去
                    ids[n] = id;
                    n += 1;
                } else {
                    for (0..4) |i| {
                        const c = node.child(i);
                        if (c.isValid()) try stack.append(gpa, c);
                    }
                    t.allocator.addToBatch(&t.free_batch, idx);
                }
            }
        }
        std.debug.assert(if (full_rebuild) n == num else n <= num);

        if (n == 0) return .{ .root = .fromNode(t.allocateNode(false)) };
        // 新树的前 5 层（最多 1024 个节点）标成改过：每次重建都重新建这几层，在重建时间和树的质量之间折中
        const max_depth_mark_changed = 5;
        var root_bounds: Aabb = undefined;
        var root = try t.buildTree(gpa, bodies, tracking, ids[0..n], max_depth_mark_changed, &root_bounds);
        if (root.isBody()) {
            // 只有一个物体：要分配一个根节点
            const ri = t.allocateNode(false);
            const r = t.allocator.get(ri);
            r.setChildBounds(0, root_bounds);
            r.setChild(0, root);
            t.setBodyLocation(tracking, root.body(), ri, 0);
            root = .fromNode(ri);
        }
        return .{ .root = root };
    }

    /// 换上新树（查询从现在起用新树，旧树留到 discardOldTree）
    pub fn updateFinalize(t: *QuadTree, state: UpdateState) void {
        const new_index = t.root_index.load(.seq_cst) ^ 1;
        std.debug.assert(t.roots[new_index].load(.seq_cst) == invalid_node_index);
        t.roots[new_index].store(state.root.nodeIndex(), .seq_cst);
        t.root_index.store(new_index, .seq_cst);
    }

    /// 把 ids 按中心分成两半（第二半从返回值开始），不行就对半分
    fn partition(ids: []NodeId, centers: []Vec3) usize {
        const n = ids.len;
        if (n <= 4) return n / 2;
        var cmin: Vec3 = @splat(large_float);
        var cmax: Vec3 = @splat(-large_float);
        for (centers) |c| {
            cmin = @min(cmin, c);
            cmax = @max(cmax, c);
        }
        const dim = math.maxComponentIndex(cmax - cmin);
        const lo: [3]f32 = cmin;
        const hi: [3]f32 = cmax;
        const split = 0.5 * (lo[dim] + hi[dim]);
        var s: usize = 0;
        var e: usize = n;
        while (s < e) {
            while (s < e and comp(centers[s], dim) < split) s += 1;
            while (s < e and comp(centers[e - 1], dim) >= split) e -= 1;
            if (s < e) {
                std.mem.swap(NodeId, &ids[s], &ids[e - 1]);
                std.mem.swap(Vec3, &centers[s], &centers[e - 1]);
                s += 1;
                e -= 1;
            }
        }
        return if (s > 0 and s < n) s else n / 2;
    }

    fn comp(v: Vec3, dim: usize) f32 {
        const a: [3]f32 = v;
        return a[dim];
    }

    /// [begin, end) 分成 4 组，split[i]..split[i + 1] 是第 i 组
    fn partition4(ids: []NodeId, centers: []Vec3, begin: usize, end: usize) [5]usize {
        const sub_ids = ids[begin..end];
        const sub_c = centers[begin..end];
        const mid = partition(sub_ids, sub_c);
        const q1 = partition(sub_ids[0..mid], sub_c[0..mid]);
        const q3 = partition(sub_ids[mid..], sub_c[mid..]);
        return .{ begin, begin + q1, begin + mid, begin + mid + q3, end };
    }

    fn nodeOrBodyBounds(t: *const QuadTree, bodies: anytype, id: NodeId) Aabb {
        if (id.isNode()) return t.allocator.get(id.nodeIndex()).nodeBounds();
        return bodies.worldBounds(id.body().index);
    }

    /// 给 ids 建一棵树，返回根（只有一个时就是它本身）。前 max_depth_mark_changed 层标成改过。
    fn buildTree(t: *QuadTree, gpa: Allocator, bodies: anytype, tracking: []Tracking, ids: []NodeId, max_depth_mark_changed: u32, out_bounds: *Aabb) Allocator.Error!NodeId {
        if (ids.len == 0) {
            out_bounds.* = invalid_bounds;
            return .invalid;
        }
        if (ids.len == 1) {
            // 已有的节点当根：它不能还挂着父节点
            if (ids[0].isNode()) t.allocator.get(ids[0].nodeIndex()).setParent(invalid_node_index);
            out_bounds.* = t.nodeOrBodyBounds(bodies, ids[0]);
            return ids[0];
        }
        const centers = try gpa.alloc(Vec3, ids.len);
        defer gpa.free(centers);
        for (ids, centers) |id, *c| c.* = t.nodeOrBodyBounds(bodies, id).center();

        const Entry = struct {
            node: u32,
            child: i32,
            split: [5]usize,
            depth: u32,
            bmin: Vec3,
            bmax: Vec3,
        };
        // 一次处理一个而不是 4 个，栈可以小 4 倍
        var stack: [stack_size / 4]Entry = undefined;
        var top: usize = 0;
        stack[0] = .{ .node = t.allocateNode(max_depth_mark_changed > 0), .child = -1, .split = partition4(ids, centers, 0, ids.len), .depth = 0, .bmin = @splat(large_float), .bmax = @splat(-large_float) };
        while (true) {
            const cur = &stack[top];
            cur.child += 1;
            if (cur.child >= 4) {
                if (top == 0) break;
                // 包围盒并到父节点，自己挂到父节点下
                const prev = &stack[top - 1];
                prev.bmin = @min(prev.bmin, cur.bmin);
                prev.bmax = @max(prev.bmax, cur.bmax);
                t.allocator.get(cur.node).setParent(prev.node);
                const parent = t.allocator.get(prev.node);
                const pc: usize = @intCast(prev.child);
                parent.setChild(pc, .fromNode(cur.node));
                parent.setChildBounds(pc, .{ .min = cur.bmin, .max = cur.bmax });
                top -= 1;
                continue;
            }
            const ci: usize = @intCast(cur.child);
            const low = cur.split[ci];
            const high = cur.split[ci + 1];
            if (high - low == 1) {
                const child = ids[low];
                const b = t.nodeOrBodyBounds(bodies, child);
                const node = t.allocator.get(cur.node);
                node.setChild(ci, child);
                node.setChildBounds(ci, b);
                if (child.isNode()) {
                    t.allocator.get(child.nodeIndex()).setParent(cur.node);
                } else {
                    t.setBodyLocation(tracking, child.body(), cur.node, @intCast(ci));
                }
                cur.bmin = @min(cur.bmin, b.min);
                cur.bmax = @max(cur.bmax, b.max);
            } else if (high - low > 1) {
                top += 1;
                std.debug.assert(top < stack.len);
                const depth = cur.depth + 1;
                stack[top] = .{ .node = t.allocateNode(max_depth_mark_changed > depth), .child = -1, .split = partition4(ids, centers, low, high), .depth = depth, .bmin = @splat(large_float), .bmax = @splat(-large_float) };
            }
        }
        out_bounds.* = .{ .min = stack[0].bmin, .max = stack[0].bmax };
        return .fromNode(stack[0].node);
    }

    fn markNodeAndParentsChanged(t: *QuadTree, start: u32) void {
        var idx = start;
        while (true) {
            const node = t.allocator.get(idx);
            // 节点改过，父节点也一定改过
            if (node.isChanged()) break;
            node.setChanged();
            idx = node.parentIndex();
            if (idx == invalid_node_index) break;
        }
    }

    /// 把父节点的包围盒放大到包住 new_bounds，一路标成改过
    fn widenAndMarkNodeAndParentsChanged(t: *QuadTree, start: u32, new_bounds: Aabb) void {
        var idx = start;
        while (true) {
            const node = t.allocator.get(idx);
            node.setChanged();
            const parent_idx = node.parentIndex();
            if (parent_idx == invalid_node_index) break;
            const parent = t.allocator.get(parent_idx);
            const me = NodeId.fromNode(idx);
            const child_idx = for (0..4) |i| {
                if (parent.child(i).v == me.v) break i;
            } else unreachable; // 节点不会从树里删掉，一定找得到
            // 和别的线程不冲突：只放大不缩小
            if (!parent.encapsulateChildBounds(child_idx, new_bounds)) {
                if (!parent.isChanged()) t.markNodeAndParentsChanged(parent_idx);
                break;
            }
            idx = parent_idx;
        }
    }

    fn tryInsertLeaf(t: *QuadTree, tracking: []Tracking, node_index: u32, leaf: NodeId, leaf_bounds: Aabb, leaf_num_bodies: u32) bool {
        // 先假定挂到这个节点下
        if (leaf.isNode()) t.allocator.get(leaf.nodeIndex()).setParent(node_index);
        const node = t.allocator.get(node_index);
        for (0..4) |i| {
            // 抢一个空的子节点
            if (@cmpxchgStrong(u32, &node.children[i], invalid_node_index, leaf.v, .seq_cst, .seq_cst) == null) {
                if (leaf.isBody()) t.setBodyLocation(tracking, leaf.body(), node_index, @intCast(i));
                node.setChildBounds(i, leaf_bounds); // 现在查询能看到它了
                t.widenAndMarkNodeAndParentsChanged(node_index, leaf_bounds);
                _ = t.num_bodies.fetchAdd(leaf_num_bodies, .seq_cst);
                return true;
            }
        }
        return false;
    }

    fn tryCreateNewRoot(t: *QuadTree, tracking: []Tracking, root_ptr: *Atomic(u32), leaf: NodeId, leaf_bounds: Aabb, leaf_num_bodies: u32) bool {
        const root_idx = root_ptr.load(.seq_cst);
        // 新根标成改过：这时建的树不高效
        const new_idx = t.allocateNode(true);
        const new_root = t.allocator.get(new_idx);
        // 第一个子节点是旧根；树可能正被并发修改，它的包围盒不一定对，给一个很大的
        new_root.setChild(0, .fromNode(root_idx));
        new_root.setChildBounds(0, .{ .min = @splat(-large_float), .max = @splat(large_float) });
        new_root.setChild(1, leaf);
        new_root.setChildBounds(1, leaf_bounds);
        if (leaf.isNode()) t.allocator.get(leaf.nodeIndex()).setParent(new_idx);
        if (root_ptr.cmpxchgStrong(root_idx, new_idx, .seq_cst, .seq_cst) == null) {
            if (leaf.isBody()) t.setBodyLocation(tracking, leaf.body(), new_idx, 1);
            t.allocator.get(root_idx).setParent(new_idx);
            _ = t.num_bodies.fetchAdd(leaf_num_bodies, .seq_cst);
            return true;
        }
        // 别的线程先换了根，重试
        t.allocator.destruct(new_idx);
        return false;
    }

    pub const AddState = struct {
        leaf: NodeId = .invalid,
        leaf_bounds: Aabb = invalid_bounds,
    };

    /// 准备加一批物体（建一棵子树，可以在后台做、不影响宽相）；ids 会被打乱。
    pub fn addBodiesPrepare(t: *QuadTree, gpa: Allocator, bodies: anytype, tracking: []Tracking, ids: []BodyId) Allocator.Error!AddState {
        std.debug.assert(ids.len > 0);
        for (ids) |id| _ = NodeId.fromBody(id); // 断言物体编号能直接当 NodeId 用
        var s: AddState = .{};
        // 节点都标成没改过：这批物体在重建时整体搬，便宜
        // 安全：NodeId 和 BodyId 都是 u32 大小的 extern 编号，上面断言了编号能直接当 NodeId 用
        s.leaf = try t.buildTree(gpa, bodies, tracking, @ptrCast(ids), 0, &s.leaf_bounds);
        return s;
    }

    /// 把准备好的子树接到树上（个数和准备时一样）
    pub fn addBodiesFinalize(t: *QuadTree, tracking: []Tracking, num_bodies: u32, state: AddState) void {
        std.debug.assert(num_bodies > 0);
        t.dirty.store(true, .seq_cst);
        const root = t.currentRoot();
        while (true) {
            if (t.tryInsertLeaf(tracking, root.load(.seq_cst), state.leaf, state.leaf_bounds, num_bodies)) return;
            if (t.tryCreateNewRoot(tracking, root, state.leaf, state.leaf_bounds, num_bodies)) return;
        }
    }

    /// 放弃准备好的子树（可以在后台做）
    pub fn addBodiesAbort(t: *QuadTree, tracking: []Tracking, state: AddState) void {
        var batch: NodeAllocator.Batch = .{};
        var stack: [stack_size]NodeId = undefined;
        std.debug.assert(state.leaf.isValid());
        stack[0] = state.leaf;
        var top: usize = 1;
        while (top > 0) {
            top -= 1;
            const id = stack[top];
            if (id.isBody()) {
                invalidateBodyLocation(tracking, id.body());
            } else {
                const idx = id.nodeIndex();
                const node = t.allocator.get(idx);
                for (0..4) |i| {
                    const c = node.child(i);
                    if (c.isValid()) {
                        std.debug.assert(top < stack_size);
                        stack[top] = c;
                        top += 1;
                    }
                }
                t.allocator.addToBatch(&batch, idx);
            }
        }
        t.allocator.destructBatch(&batch);
    }

    pub fn removeBodies(t: *QuadTree, tracking: []Tracking, ids: []const BodyId) void {
        std.debug.assert(ids.len > 0);
        t.dirty.store(true, .seq_cst);
        for (ids) |id| {
            const loc = t.bodyLocation(tracking, id);
            invalidateBodyLocation(tracking, id);
            // 先让包围盒无效，查询就找不到了；再清掉子节点，空位可以再加
            const node = t.allocator.get(loc.node);
            node.invalidateChildBounds(loc.child);
            node.setChild(loc.child, .invalid);
            // 包围盒只放大不缩小，不用往上传；但要标成改过好重建
            t.markNodeAndParentsChanged(loc.node);
        }
        _ = t.num_bodies.fetchSub(@intCast(ids.len), .seq_cst);
    }

    /// 物体的包围盒变了
    pub fn notifyBodiesAabbChanged(t: *QuadTree, bodies: anytype, tracking: []const Tracking, ids: []const BodyId) void {
        std.debug.assert(ids.len > 0);
        for (ids) |id| {
            const nb = bodies.worldBounds(id.index);
            const loc = t.bodyLocation(tracking, id);
            const node = t.allocator.get(loc.node);
            if (node.encapsulateChildBounds(loc.child, nb)) {
                t.dirty.store(true, .seq_cst);
                t.widenAndMarkNodeAndParentsChanged(loc.node, nb);
            }
        }
    }

    // ─── 查询 ───

    /// 遍历当前树。visitor（指针）：`shouldAbort()`、`shouldVisitNode(top)`、`visitNodes(*const Box4, *[4]u32, top) usize`、
    /// `visitBody(id, top)`。对象层被 filter（`shouldCollide(ObjectLayer) bool`）过滤掉的物体不访问。
    fn walk(t: *const QuadTree, filter: anytype, tracking: []const Tracking, visitor: anytype) void {
        var stack: [stack_size]u32 = undefined;
        stack[0] = t.rootId().v;
        var top: isize = 0;
        while (top >= 0) {
            const ut: usize = @intCast(top);
            const id: NodeId = .{ .v = stack[ut] };
            var pushed: usize = 0;
            if (id.isBody()) {
                const b = id.body();
                // 没锁物体：可能正在删除，对象层无效就跳过
                const layer = tracking[b.index].object_layer.load(.monotonic);
                if (layer != layers.object_layer_invalid and filter.shouldCollide(layer)) {
                    visitor.visitBody(b, ut);
                    if (visitor.shouldAbort()) return;
                }
            } else if (id.isValid()) {
                std.debug.assert(ut + 4 <= stack_size); // 树太深：批量加物体、定期 update
                const node = t.allocator.get(id.nodeIndex());
                var ids: [4]u32 = node.children;
                const box = node.loadBounds();
                pushed = visitor.visitNodes(&box, &ids, ut);
                @memcpy(stack[ut..][0..pushed], ids[0..pushed]);
            }
            top += @as(isize, @intCast(pushed)) - 1;
            while (top >= 0 and !visitor.shouldVisitNode(@intCast(top))) top -= 1;
        }
    }

    pub fn castRay(t: *const QuadTree, ray: query.RayCast, collector: anytype, filter: anytype, tracking: []const Tracking) void {
        const V = struct {
            origin: Vec3,
            inv: geometry.ray.InvDirection,
            collector: @TypeOf(collector),
            fraction: [stack_size]f32 = undefined,
            pub fn shouldAbort(v: *const @This()) bool {
                return v.collector.shouldEarlyOut();
            }
            pub fn shouldVisitNode(v: *const @This(), top: usize) bool {
                return v.fraction[top] < v.collector.earlyOutFraction();
            }
            pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, top: usize) usize {
                return aabox4.sortReverseAndKeep(b.rayDistance(v.origin, v.inv), v.collector.earlyOutFraction(), ids, v.fraction[top..][0..4]);
            }
            pub fn visitBody(v: *@This(), id: BodyId, top: usize) void {
                v.collector.addHit(RayCastBodyResult{ .body = id, .fraction = v.fraction[top] });
            }
        };
        var v: V = .{ .origin = ray.origin, .inv = .init(ray.direction), .collector = collector };
        v.fraction[0] = -1;
        t.walk(filter, tracking, &v);
    }

    /// 重叠查询的访问者：node_test(访问者, 包围盒) 返回哪些子节点重叠
    fn OverlapVisitor(comptime C: type, comptime Data: type, comptime node_test: fn (*const Data, *const Box4) aabox4.Mask) type {
        return struct {
            collector: C,
            data: Data,
            pub fn shouldAbort(v: *const @This()) bool {
                return v.collector.shouldEarlyOut();
            }
            pub fn shouldVisitNode(_: *const @This(), _: usize) bool {
                return true;
            }
            pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, _: usize) usize {
                return aabox4.compactTrue(node_test(&v.data, b), ids);
            }
            pub fn visitBody(v: *@This(), id: BodyId, _: usize) void {
                v.collector.addHit(BodyHit{ .body = id });
            }
        };
    }

    fn overlap(t: *const QuadTree, comptime Data: type, data: Data, comptime node_test: fn (*const Data, *const Box4) aabox4.Mask, collector: anytype, filter: anytype, tracking: []const Tracking) void {
        var v: OverlapVisitor(@TypeOf(collector), Data, node_test) = .{ .collector = collector, .data = data };
        t.walk(filter, tracking, &v);
    }

    pub fn collideAabb(t: *const QuadTree, box: Aabb, collector: anytype, filter: anytype, tracking: []const Tracking) void {
        t.overlap(Aabb, box, struct {
            fn f(d: *const Aabb, b: *const Box4) aabox4.Mask {
                return b.overlapsBox(d.*);
            }
        }.f, collector, filter, tracking);
    }

    pub fn collideSphere(t: *const QuadTree, center: Vec3, radius: f32, collector: anytype, filter: anytype, tracking: []const Tracking) void {
        const S = struct { c: Vec3, r2: f32 };
        t.overlap(S, .{ .c = center, .r2 = radius * radius }, struct {
            fn f(d: *const S, b: *const Box4) aabox4.Mask {
                return b.overlapsSphere(d.c, d.r2);
            }
        }.f, collector, filter, tracking);
    }

    pub fn collidePoint(t: *const QuadTree, point: Vec3, collector: anytype, filter: anytype, tracking: []const Tracking) void {
        t.overlap(Vec3, point, struct {
            fn f(d: *const Vec3, b: *const Box4) aabox4.Mask {
                return b.containsPoint(d.*);
            }
        }.f, collector, filter, tracking);
    }

    pub fn collideOrientedBox(t: *const QuadTree, box: OrientedBox, collector: anytype, filter: anytype, tracking: []const Tracking) void {
        t.overlap(OrientedBox, box, struct {
            fn f(d: *const OrientedBox, b: *const Box4) aabox4.Mask {
                return b.overlapsOrientedBox(d.orientation, d.half_extents, 1.0e-6);
            }
        }.f, collector, filter, tracking);
    }

    pub fn castAabb(t: *const QuadTree, cast: AabbCast, collector: anytype, filter: anytype, tracking: []const Tracking) void {
        const V = struct {
            origin: Vec3,
            extent: Vec3,
            inv: geometry.ray.InvDirection,
            collector: @TypeOf(collector),
            fraction: [stack_size]f32 = undefined,
            fn positiveEarlyOut(v: *const @This()) f32 {
                return @max(std.math.floatMin(f32), v.collector.earlyOutFraction());
            }
            pub fn shouldAbort(v: *const @This()) bool {
                return v.collector.shouldEarlyOut();
            }
            pub fn shouldVisitNode(v: *const @This(), top: usize) bool {
                return v.fraction[top] < v.positiveEarlyOut();
            }
            pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, top: usize) usize {
                // 子节点按扫掠盒子的半长扩大，再测射线
                const d = b.enlarged(v.extent).rayDistance(v.origin, v.inv);
                return aabox4.sortReverseAndKeep(d, v.positiveEarlyOut(), ids, v.fraction[top..][0..4]);
            }
            pub fn visitBody(v: *@This(), id: BodyId, top: usize) void {
                v.collector.addHit(ShapeCastBodyResult{ .body = id, .fraction = v.fraction[top] });
            }
        };
        var v: V = .{ .origin = cast.box.center(), .extent = cast.box.halfExtents(), .inv = .init(cast.direction), .collector = collector };
        v.fraction[0] = -1;
        t.walk(filter, tracking, &v);
    }

    /// 每个活动物体（不能是静态的）和树里的物体找可能碰撞的对，交给 pair_collector（`addHit(BodyPair)`）。
    /// pair_filter：`shouldCollide(ObjectLayer, ObjectLayer) bool`。
    pub fn findCollidingPairs(t: *const QuadTree, bodies: anytype, active: []const BodyId, speculative_distance: f32, pair_collector: anytype, pair_filter: anytype) void {
        std.debug.assert(active.len > 0);
        // 不锁树：PhysicsSystem 的任务安排保证这期间树不会换（结束时再断言一次）
        const root = t.rootId();
        var stack: [stack_size]u32 = undefined;
        for (active) |b1| {
            const layer1 = bodies.objectLayer(b1.index);
            // 包围盒按推测接触距离扩大
            const bounds1 = bodies.worldBounds(b1.index).expanded(@splat(speculative_distance));
            stack[0] = root.v;
            var top: isize = 0;
            while (top >= 0) {
                const ut: usize = @intCast(top);
                const id: NodeId = .{ .v = stack[ut] };
                if (id.isBody()) {
                    const b2 = id.body();
                    // 不和自己碰；动态对动态的只算一次（canCollidePair 里定）
                    if (!b1.eql(b2) and pair_filter.shouldCollide(layer1, bodies.objectLayer(b2.index)) and bodies.canCollidePair(b1.index, b2.index) and
                        bounds1.overlaps(bodies.worldBounds(b2.index))) // 宽相里移动时包围盒只放大，最后再确认一次真的重叠
                    {
                        pair_collector.addHit(BodyPair{ .a = b1, .b = b2 });
                    }
                    top -= 1;
                } else if (id.isValid()) {
                    const node = t.allocator.get(id.nodeIndex());
                    var ids: [4]u32 = node.children;
                    const n = aabox4.compactTrue(node.loadBounds().overlapsBox(bounds1), &ids);
                    std.debug.assert(ut + 4 <= stack_size);
                    @memcpy(stack[ut..][0..n], ids[0..n]);
                    top += @as(isize, @intCast(n)) - 1;
                } else top -= 1;
            }
        }
        std.debug.assert(t.rootId().v == root.v);
    }

    /// 检查树的一致性（只在树不被修改时用，测试里）
    pub fn validate(t: *const QuadTree, bodies: anytype, tracking: []const Tracking) !void {
        const Entry = struct { node: u32, parent: u32 };
        var stack: std.ArrayList(Entry) = .empty;
        defer stack.deinit(std.testing.allocator);
        try stack.append(std.testing.allocator, .{ .node = t.rootId().nodeIndex(), .parent = invalid_node_index });
        var count: u32 = 0;
        while (stack.pop()) |e| {
            const node = t.allocator.get(e.node);
            try std.testing.expectEqual(e.parent, node.parentIndex());
            // 父节点没改过时子节点也没改过
            try std.testing.expect(e.parent == invalid_node_index or t.allocator.get(e.parent).isChanged() or !node.isChanged());
            for (0..4) |i| {
                const c = node.child(i);
                if (!c.isValid()) continue;
                const cb = node.childBounds(i);
                if (c.isNode()) {
                    try stack.append(std.testing.allocator, .{ .node = c.nodeIndex(), .parent = e.node });
                    const real = t.allocator.get(c.nodeIndex()).nodeBounds();
                    try std.testing.expect(cb.containsBox(real) or !real.isValid());
                } else {
                    count += 1;
                    const loc = t.bodyLocation(tracking, c.body());
                    try std.testing.expectEqual(e.node, loc.node);
                    try std.testing.expectEqual(@as(u32, @intCast(i)), loc.child);
                    try std.testing.expect(cb.containsBox(bodies.worldBounds(c.body().index)));
                }
            }
        }
        try std.testing.expectEqual(t.num_bodies.load(.seq_cst), count);
    }
};
