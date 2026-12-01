//! 宽相：每个宽相层一棵四叉树，记录每个物体在哪棵树、哪个节点。增删改物体、定期增量重建脏的树、查询、找物体对。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/BroadPhase/BroadPhase.h、BroadPhaseQuadTree.h / .cpp（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 物体从调用方的 bodies 视图读（鸭子类型，见 quad_tree.zig，另加 `broadPhaseLayer(index) BroadPhaseLayer`、
//!   `setInBroadPhase(index, bool)`），宽相不认识 BodyManager；
//! - 锁用 std.Io.RwLock（要 io，init 时给）；
//! - 只有一种宽相实现（上游有虚基类和暴力实现），编译期选定。
const std = @import("std");
const math = @import("math");
const geometry = @import("../geometry/root.zig");
const layers = @import("layers.zig");
const qt = @import("quad_tree.zig");
const BodyId = @import("../body/id.zig").BodyId;
const quick_sort = @import("../quick_sort.zig");
const query = @import("../shape/query.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Atomic = std.atomic.Value;
const Vec3 = math.Vec3;
const Aabb = math.Aabb;
const QuadTree = qt.QuadTree;
const Tracking = qt.Tracking;
const BroadPhaseLayer = layers.BroadPhaseLayer;
const ObjectLayer = layers.ObjectLayer;

pub const BroadPhase = struct {
    gpa: Allocator,
    io: Io,
    tracking: []Tracking,
    /// 所有树共用的节点池
    nodes: qt.NodeAllocator,
    /// 每个宽相层一棵
    trees: []QuadTree,
    /// updatePrepare / Finalize 期间不能改物体
    update_lock: Io.RwLock = .init,
    /// 两棵树轮换：frameSync 独占旧的那把锁，等用旧树的查询结束
    query_locks: [2]Io.RwLock = .{ .init, .init },
    query_lock_index: Atomic(u32) = .init(0),
    /// 下次 updatePrepare 从哪棵树开始找
    next_tree_to_update: u32 = 0,

    /// 在原地初始化（树指向自己的节点池，初始化后不能移动）
    pub fn init(self: *BroadPhase, gpa: Allocator, io: Io, max_bodies: u32, num_broad_phase_layers: u32) Allocator.Error!void {
        std.debug.assert(num_broad_phase_layers > 0 and num_broad_phase_layers < layers.broad_phase_layer_invalid);
        const tracking = try gpa.alloc(Tracking, max_bodies);
        errdefer gpa.free(tracking);
        for (tracking) |*t| t.* = .{};
        // 估计节点数：叶子按半满算，加上内部节点（Σ 叶子数 · 4^-i）；重建时新旧两棵树同时在，要两倍
        const num_leaves = (max_bodies + 1) / 2;
        const leaves_plus_internal = num_leaves + (num_leaves + 2) / 3;
        self.* = .{ .gpa = gpa, .io = io, .tracking = tracking, .nodes = try .init(gpa, 2 * leaves_plus_internal + 2 * num_broad_phase_layers, 256), .trees = &.{} };
        errdefer self.nodes.deinit();
        self.trees = try gpa.alloc(QuadTree, num_broad_phase_layers);
        for (self.trees) |*t| t.* = .init(&self.nodes);
    }

    pub fn deinit(self: *BroadPhase) void {
        for (self.trees) |*t| t.deinit();
        self.gpa.free(self.trees);
        self.nodes.deinit();
        self.gpa.free(self.tracking);
        self.* = undefined;
    }

    fn numLayers(self: *const BroadPhase) u32 {
        return @intCast(self.trees.len);
    }

    /// 物理更新前调（这时不能拿着任何物体锁）：等用旧树的查询结束，还掉旧树的节点
    pub fn frameSync(self: *BroadPhase) void {
        const lock = &self.query_locks[self.query_lock_index.load(.seq_cst) ^ 1];
        lock.lockUncancelable(self.io);
        defer lock.unlock(self.io);
        for (self.trees) |*t| t.discardOldTree();
    }

    /// 加了很多物体后调一次（一般只在启动时）：所有树完整重建
    pub fn optimize(self: *BroadPhase, bodies: anytype) Allocator.Error!void {
        self.frameSync();
        self.lockModifications();
        defer {
            self.unlockModifications();
            self.frameSync();
            self.next_tree_to_update = 0;
        }
        for (self.trees) |*t| {
            if (t.hasBodies() or t.isDirty()) {
                const s = try t.updatePrepare(self.gpa, bodies, self.tracking, true);
                t.updateFinalize(s);
            }
        }
    }

    /// updatePrepare 之前调：从现在起不能改树
    pub fn lockModifications(self: *BroadPhase) void {
        self.update_lock.lockUncancelable(self.io);
    }
    pub fn unlockModifications(self: *BroadPhase) void {
        self.update_lock.unlock(self.io);
    }

    pub const UpdateState = struct {
        tree: ?*QuadTree = null,
        state: QuadTree.UpdateState = undefined,
    };

    /// 每次重建一棵脏的树（轮流），可以在后台做
    pub fn updatePrepare(self: *BroadPhase, bodies: anytype) Allocator.Error!UpdateState {
        for (0..self.trees.len) |_| {
            const t = &self.trees[self.next_tree_to_update];
            self.next_tree_to_update = (self.next_tree_to_update + 1) % self.numLayers();
            if (t.hasBodies() and t.isDirty() and t.canBeUpdated()) {
                return .{ .tree = t, .state = try t.updatePrepare(self.gpa, bodies, self.tracking, false) };
            }
        }
        return .{};
    }

    pub fn updateFinalize(self: *BroadPhase, s: UpdateState) void {
        const t = s.tree orelse return;
        t.updateFinalize(s.state);
        // 从现在起的查询用另一把锁
        _ = self.query_lock_index.fetchXor(1, .seq_cst);
    }

    const LayerState = struct {
        start: usize = 0,
        end: usize = 0,
        used: bool = false,
        add: QuadTree.AddState = .{},
    };

    pub const AddState = struct {
        layers: []LayerState = &.{},
    };

    /// 准备加一批物体（可以在后台做，不影响宽相）；ids 会按宽相层重排，到 Finalize / Abort 前别动它。
    pub fn addBodiesPrepare(self: *BroadPhase, bodies: anytype, ids: []BodyId) Allocator.Error!AddState {
        if (ids.len == 0) return .{};
        const states = try self.gpa.alloc(LayerState, self.trees.len);
        errdefer self.gpa.free(states);
        @memset(states, .{});
        sortBy(bodies, ids, struct {
            fn key(b: anytype, id: BodyId) u32 {
                return b.broadPhaseLayer(id.index);
            }
        }.key);
        var start: usize = 0;
        while (start < ids.len) {
            const layer = bodies.broadPhaseLayer(ids[start].index);
            std.debug.assert(layer < self.numLayers());
            var end = start + 1;
            while (end < ids.len and bodies.broadPhaseLayer(ids[end].index) == layer) end += 1;
            const ls = &states[layer];
            ls.* = .{ .start = start, .end = end, .used = true };
            ls.add = try self.trees[layer].addBodiesPrepare(self.gpa, bodies, self.tracking, ids[start..end]);
            // 记下物体在哪棵树
            for (ids[start..end]) |id| {
                const t = &self.tracking[id.index];
                std.debug.assert(t.broad_phase_layer.load(.monotonic) == layers.broad_phase_layer_invalid);
                std.debug.assert(t.object_layer.load(.monotonic) == layers.object_layer_invalid);
                t.broad_phase_layer.store(layer, .seq_cst);
                t.object_layer.store(bodies.objectLayer(id.index), .seq_cst);
            }
            start = end;
        }
        return .{ .layers = states };
    }

    pub fn addBodiesFinalize(self: *BroadPhase, bodies: anytype, ids: []BodyId, state: AddState) void {
        if (ids.len == 0) return;
        // 不能和 updatePrepare / Finalize 同时跑
        self.update_lock.lockSharedUncancelable(self.io);
        defer self.update_lock.unlockShared(self.io);
        for (state.layers, 0..) |l, layer| {
            if (!l.used) continue;
            self.trees[layer].addBodiesFinalize(self.tracking, @intCast(l.end - l.start), l.add);
            for (ids[l.start..l.end]) |id| bodies.setInBroadPhase(id.index, true);
        }
        self.gpa.free(state.layers);
    }

    /// 放弃准备好的一批（可以在后台做）
    pub fn addBodiesAbort(self: *BroadPhase, ids: []BodyId, state: AddState) void {
        if (ids.len == 0) return;
        for (state.layers, 0..) |l, layer| {
            if (!l.used) continue;
            self.trees[layer].addBodiesAbort(self.tracking, l.add);
            for (ids[l.start..l.end]) |id| {
                const t = &self.tracking[id.index];
                t.broad_phase_layer.store(layers.broad_phase_layer_invalid, .seq_cst);
                t.object_layer.store(layers.object_layer_invalid, .seq_cst);
            }
        }
        self.gpa.free(state.layers);
    }

    /// ids 按宽相层排好后，每一段调一次 f(树, 这段)
    fn forEachLayerRun(self: *BroadPhase, ids: []BodyId, comptime f: anytype, ctx: anytype) void {
        sortBy(self, ids, struct {
            fn key(bp: *BroadPhase, id: BodyId) u32 {
                return bp.tracking[id.index].broad_phase_layer.load(.monotonic);
            }
        }.key);
        var start: usize = 0;
        while (start < ids.len) {
            const layer = self.tracking[ids[start].index].broad_phase_layer.load(.monotonic);
            std.debug.assert(layer != layers.broad_phase_layer_invalid);
            var end = start + 1;
            while (end < ids.len and self.tracking[ids[end].index].broad_phase_layer.load(.monotonic) == layer) end += 1;
            f(self, &self.trees[layer], ids[start..end], ctx);
            start = end;
        }
    }

    /// 从宽相里删掉；ids 会被重排
    pub fn removeBodies(self: *BroadPhase, bodies: anytype, ids: []BodyId) void {
        if (ids.len == 0) return;
        self.update_lock.lockSharedUncancelable(self.io);
        defer self.update_lock.unlockShared(self.io);
        self.forEachLayerRun(ids, struct {
            fn run(bp: *BroadPhase, tree: *QuadTree, run_ids: []BodyId, b: anytype) void {
                tree.removeBodies(bp.tracking, run_ids);
                for (run_ids) |id| {
                    const t = &bp.tracking[id.index];
                    t.broad_phase_layer.store(layers.broad_phase_layer_invalid, .seq_cst);
                    t.object_layer.store(layers.object_layer_invalid, .seq_cst);
                    b.setInBroadPhase(id.index, false);
                }
            }
        }.run, bodies);
    }

    /// 物体的包围盒变了；take_lock 为假时调用方在 lockModifications / unlockModifications 之间（但不在 updatePrepare / Finalize 之间）
    pub fn notifyBodiesAabbChanged(self: *BroadPhase, bodies: anytype, ids: []BodyId, take_lock: bool) void {
        if (ids.len == 0) return;
        if (take_lock) self.update_lock.lockSharedUncancelable(self.io);
        defer if (take_lock) self.update_lock.unlockShared(self.io);
        self.forEachLayerRun(ids, struct {
            fn run(bp: *BroadPhase, tree: *QuadTree, run_ids: []BodyId, b: anytype) void {
                tree.notifyBodiesAabbChanged(b, bp.tracking, run_ids);
            }
        }.run, bodies);
    }

    /// 物体的对象层（可能连带包围盒）变了；宽相层变了的要从一棵树挪到另一棵
    pub fn notifyBodiesLayerChanged(self: *BroadPhase, bodies: anytype, ids_in: []BodyId) Allocator.Error!void {
        var ids = ids_in;
        // 宽相层没变的挪到末尾，只更新对象层
        var i = ids.len;
        while (i > 0) {
            i -= 1;
            const index = ids[i].index;
            const layer = bodies.broadPhaseLayer(index);
            std.debug.assert(layer < self.numLayers());
            if (self.tracking[index].broad_phase_layer.load(.monotonic) == layer) {
                self.tracking[index].object_layer.store(bodies.objectLayer(index), .seq_cst);
                std.mem.swap(BodyId, &ids[i], &ids[ids.len - 1]);
                ids = ids[0 .. ids.len - 1];
            }
        }
        if (ids.len == 0) return;
        // 换宽相层等于先删再加
        self.removeBodies(bodies, ids);
        const s = try self.addBodiesPrepare(bodies, ids);
        self.addBodiesFinalize(bodies, ids, s);
    }

    // ─── 查询 ───

    /// 每棵 bp_filter 通过、有物体的树调一次 f(树)，收集器要提前结束就停。拿着当前的查询锁（防止 frameSync 还掉节点）。
    fn eachTree(self: *const BroadPhase, bp_filter: anytype, collector: anytype, comptime take_lock: bool, ctx: anytype, comptime f: anytype) void {
        const lock: *Io.RwLock = @constCast(&self.query_locks[self.query_lock_index.load(.seq_cst)]);
        if (take_lock) lock.lockSharedUncancelable(self.io);
        defer if (take_lock) lock.unlockShared(self.io);
        for (self.trees, 0..) |*t, l| {
            if (t.hasBodies() and bp_filter.shouldCollide(@as(BroadPhaseLayer, @intCast(l)))) {
                f(t, ctx);
                if (collector.shouldEarlyOut()) break;
            }
        }
    }

    pub fn castRay(self: *const BroadPhase, ray: query.RayCast, collector: anytype, bp_filter: anytype, object_filter: anytype) void {
        const Ctx = struct { ray: query.RayCast, c: @TypeOf(collector), of: @TypeOf(object_filter), tracking: []const Tracking };
        self.eachTree(bp_filter, collector, true, Ctx{ .ray = ray, .c = collector, .of = object_filter, .tracking = self.tracking }, struct {
            fn f(t: *const QuadTree, c: Ctx) void {
                t.castRay(c.ray, c.c, c.of, c.tracking);
            }
        }.f);
    }

    pub fn collideAabb(self: *const BroadPhase, box: Aabb, collector: anytype, bp_filter: anytype, object_filter: anytype) void {
        const Ctx = struct { box: Aabb, c: @TypeOf(collector), of: @TypeOf(object_filter), tracking: []const Tracking };
        self.eachTree(bp_filter, collector, true, Ctx{ .box = box, .c = collector, .of = object_filter, .tracking = self.tracking }, struct {
            fn f(t: *const QuadTree, c: Ctx) void {
                t.collideAabb(c.box, c.c, c.of, c.tracking);
            }
        }.f);
    }

    pub fn collideSphere(self: *const BroadPhase, center: Vec3, radius: f32, collector: anytype, bp_filter: anytype, object_filter: anytype) void {
        const Ctx = struct { center: Vec3, radius: f32, c: @TypeOf(collector), of: @TypeOf(object_filter), tracking: []const Tracking };
        self.eachTree(bp_filter, collector, true, Ctx{ .center = center, .radius = radius, .c = collector, .of = object_filter, .tracking = self.tracking }, struct {
            fn f(t: *const QuadTree, c: Ctx) void {
                t.collideSphere(c.center, c.radius, c.c, c.of, c.tracking);
            }
        }.f);
    }

    pub fn collidePoint(self: *const BroadPhase, point: Vec3, collector: anytype, bp_filter: anytype, object_filter: anytype) void {
        const Ctx = struct { point: Vec3, c: @TypeOf(collector), of: @TypeOf(object_filter), tracking: []const Tracking };
        self.eachTree(bp_filter, collector, true, Ctx{ .point = point, .c = collector, .of = object_filter, .tracking = self.tracking }, struct {
            fn f(t: *const QuadTree, c: Ctx) void {
                t.collidePoint(c.point, c.c, c.of, c.tracking);
            }
        }.f);
    }

    pub fn collideOrientedBox(self: *const BroadPhase, box: geometry.OrientedBox, collector: anytype, bp_filter: anytype, object_filter: anytype) void {
        const Ctx = struct { box: geometry.OrientedBox, c: @TypeOf(collector), of: @TypeOf(object_filter), tracking: []const Tracking };
        self.eachTree(bp_filter, collector, true, Ctx{ .box = box, .c = collector, .of = object_filter, .tracking = self.tracking }, struct {
            fn f(t: *const QuadTree, c: Ctx) void {
                t.collideOrientedBox(c.box, c.c, c.of, c.tracking);
            }
        }.f);
    }

    pub fn castAabb(self: *const BroadPhase, cast: qt.AabbCast, collector: anytype, bp_filter: anytype, object_filter: anytype) void {
        self.castAabbImpl(true, cast, collector, bp_filter, object_filter);
    }

    /// 同 castAabb 但不拿查询锁（物理更新里用，任务安排保证树不会被还掉）
    pub fn castAabbNoLock(self: *const BroadPhase, cast: qt.AabbCast, collector: anytype, bp_filter: anytype, object_filter: anytype) void {
        self.castAabbImpl(false, cast, collector, bp_filter, object_filter);
    }

    fn castAabbImpl(self: *const BroadPhase, comptime take_lock: bool, cast: qt.AabbCast, collector: anytype, bp_filter: anytype, object_filter: anytype) void {
        const Ctx = struct { cast: qt.AabbCast, c: @TypeOf(collector), of: @TypeOf(object_filter), tracking: []const Tracking };
        self.eachTree(bp_filter, collector, take_lock, Ctx{ .cast = cast, .c = collector, .of = object_filter, .tracking = self.tracking }, struct {
            fn f(t: *const QuadTree, c: Ctx) void {
                t.castAabb(c.cast, c.c, c.of, c.tracking);
            }
        }.f);
    }

    /// 找活动物体可能碰撞的对（只在物理更新里特定的阶段调，不加锁）。active 会按对象层重排。
    /// ovb_filter：对象层对宽相层；pair_filter：对象层对。
    pub fn findCollidingPairs(self: *const BroadPhase, bodies: anytype, active: []BodyId, speculative_distance: f32, ovb_filter: anytype, pair_filter: anytype, pair_collector: anytype) void {
        sortBy(self, active, struct {
            fn key(bp: *const BroadPhase, id: BodyId) u32 {
                return bp.tracking[id.index].object_layer.load(.monotonic);
            }
        }.key);
        var start: usize = 0;
        while (start < active.len) {
            const layer = self.tracking[active[start].index].object_layer.load(.monotonic);
            std.debug.assert(layer != layers.object_layer_invalid);
            var end = start + 1;
            while (end < active.len and self.tracking[active[end].index].object_layer.load(.monotonic) == layer) end += 1;
            for (self.trees, 0..) |*t, l| {
                if (t.hasBodies() and ovb_filter.shouldCollide(layer, @as(BroadPhaseLayer, @intCast(l))))
                    t.findCollidingPairs(bodies, active[start..end], speculative_distance, pair_collector, pair_filter);
            }
            start = end;
        }
    }

    pub fn bounds(self: *BroadPhase) Aabb {
        const lock = &self.query_locks[self.query_lock_index.load(.seq_cst)];
        lock.lockSharedUncancelable(self.io);
        defer lock.unlockShared(self.io);
        var b: Aabb = .empty;
        for (self.trees) |*t| b = b.merge(t.bounds());
        return b;
    }
};

/// 按 key(ctx, id) 排序（用上游的 QuickSort：等值元素排完的顺序也和上游一样）
fn sortBy(ctx: anytype, ids: []BodyId, comptime key: anytype) void {
    const C = @TypeOf(ctx);
    quick_sort.quickSort(BodyId, ids, ctx, struct {
        fn lt(c: C, a: BodyId, b: BodyId) bool {
            return key(c, a) < key(c, b);
        }
    }.lt);
}
