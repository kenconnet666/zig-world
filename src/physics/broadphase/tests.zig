//! 宽相的测试：四叉树的加、删、移动、重建、查询和找物体对都和暴力算的结果比；多线程同时加物体。
const std = @import("std");
const math = @import("math");
const root = @import("root.zig");
const BodyId = @import("../body_id.zig").BodyId;
const query = @import("../shape/query.zig");
const QuadTree = root.QuadTree;
const Tracking = root.Tracking;
const Vec3 = math.Vec3;
const Aabb = math.Aabb;
const testing = std.testing;
const gpa = testing.allocator;

/// 测试用的物体视图：包围盒、对象层；静态物体（下标 < static_count）之间不配对，动态对动态按编号只算一次
const Bodies = struct {
    bounds: []Aabb,
    layer: []root.ObjectLayer,
    static_count: u32,

    pub fn worldBounds(b: *const Bodies, i: u32) Aabb {
        return b.bounds[i];
    }
    pub fn objectLayer(b: *const Bodies, i: u32) root.ObjectLayer {
        return b.layer[i];
    }
    pub fn canCollidePair(b: *const Bodies, first: u32, second: u32) bool {
        // 活动物体 first 是动态的；对方是静态的总要，动态的只在 first < second 时要
        return second < b.static_count or first < second;
    }
};

fn randomBox(rnd: std.Random, extent: f32) Aabb {
    const c = Vec3{ rnd.float(f32) * extent - extent / 2, rnd.float(f32) * extent - extent / 2, rnd.float(f32) * extent - extent / 2 };
    const h = Vec3{ rnd.float(f32) * 2 + 0.1, rnd.float(f32) * 2 + 0.1, rnd.float(f32) * 2 + 0.1 };
    return .fromCenterHalf(c, h);
}

fn sortIds(ids: []u32) void {
    std.mem.sort(u32, ids, {}, std.sort.asc(u32));
}

const Fixture = struct {
    nodes: root.NodeAllocator,
    tree: QuadTree,
    tracking: []Tracking,
    bodies: Bodies,
    ids: []BodyId,

    fn init(self: *Fixture, n: u32, extent: f32, rnd: std.Random) !void {
        self.nodes = try .init(gpa, 4 * n + 256, 128);
        self.tree = .init(&self.nodes);
        self.tracking = try gpa.alloc(Tracking, n);
        for (self.tracking) |*t| t.* = .{};
        self.bodies = .{ .bounds = try gpa.alloc(Aabb, n), .layer = try gpa.alloc(root.ObjectLayer, n), .static_count = n / 2 };
        self.ids = try gpa.alloc(BodyId, n);
        for (0..n) |i| {
            self.bodies.bounds[i] = randomBox(rnd, extent);
            self.bodies.layer[i] = @intCast(i % 3);
            self.ids[i] = .init(@intCast(i), 1);
            self.tracking[i].object_layer.store(self.bodies.layer[i], .monotonic);
        }
    }
    fn deinit(self: *Fixture) void {
        self.tree.deinit();
        self.nodes.deinit();
        gpa.free(self.tracking);
        gpa.free(self.bodies.bounds);
        gpa.free(self.bodies.layer);
        gpa.free(self.ids);
    }

    /// 分几批加进树
    fn addAll(self: *Fixture, batch: usize) !void {
        const order = try gpa.dupe(BodyId, self.ids);
        defer gpa.free(order);
        var i: usize = 0;
        while (i < order.len) : (i += batch) {
            const part = order[i..@min(i + batch, order.len)];
            const s = try self.tree.addBodiesPrepare(gpa, &self.bodies, self.tracking, part);
            self.tree.addBodiesFinalize(self.tracking, @intCast(part.len), s);
        }
    }

    fn rebuild(self: *Fixture, full: bool) !void {
        const s = try self.tree.updatePrepare(gpa, &self.bodies, self.tracking, full);
        self.tree.updateFinalize(s);
        self.tree.discardOldTree();
    }

    /// 在树里的物体（tracking 有位置的）
    fn inTree(self: *const Fixture, i: usize) bool {
        return self.tracking[i].body_location.load(.monotonic) != Tracking.invalid_body_location;
    }

    /// 和包围盒重叠的物体，按编号排序：树查到的、暴力算的
    fn checkAabb(self: *Fixture, box: Aabb) !void {
        var col: query.AllHits(root.BodyHit) = .init(gpa);
        defer col.deinit();
        self.tree.collideAabb(box, &col, root.layers.allow_all, self.tracking);
        var got: std.ArrayList(u32) = .empty;
        defer got.deinit(gpa);
        for (col.hits.items) |h| try got.append(gpa, h.body.index);
        var want: std.ArrayList(u32) = .empty;
        defer want.deinit(gpa);
        for (self.bodies.bounds, 0..) |b, i| if (self.inTree(i) and b.overlaps(box)) try want.append(gpa, @intCast(i));
        sortIds(got.items);
        sortIds(want.items);
        try testing.expectEqualSlices(u32, want.items, got.items);
    }
};

test "四叉树：批量加、查询、移动后放大、重建、删除，结果和暴力算的一样，树一直一致" {
    var prng = std.Random.DefaultPrng.init(1);
    const rnd = prng.random();
    var f: Fixture = undefined;
    try f.init(500, 100, rnd);
    defer f.deinit();
    try f.addAll(37);
    try testing.expect(f.tree.isDirty());
    try f.tree.validate(&f.bodies, f.tracking);
    for (0..50) |_| try f.checkAabb(randomBox(rnd, 100));

    // 重建一次（增量），再查
    try f.rebuild(false);
    try testing.expect(!f.tree.isDirty());
    try f.tree.validate(&f.bodies, f.tracking);
    for (0..50) |_| try f.checkAabb(randomBox(rnd, 100));

    // 移动一部分物体：树里的包围盒只放大，查询结果要多不能少——这里和真实包围盒比要精确，用重建后的树
    var moved: std.ArrayList(BodyId) = .empty;
    defer moved.deinit(gpa);
    for (0..100) |k| {
        const i = rnd.uintLessThan(usize, 500);
        _ = k;
        f.bodies.bounds[i] = randomBox(rnd, 100);
        try moved.append(gpa, f.ids[i]);
    }
    f.tree.notifyBodiesAabbChanged(&f.bodies, f.tracking, moved.items);
    try f.tree.validate(&f.bodies, f.tracking);
    try f.rebuild(true);
    try f.tree.validate(&f.bodies, f.tracking);
    for (0..50) |_| try f.checkAabb(randomBox(rnd, 100));

    // 删掉一半
    var removed: std.ArrayList(BodyId) = .empty;
    defer removed.deinit(gpa);
    for (f.ids, 0..) |id, i| if (i % 2 == 0) try removed.append(gpa, id);
    f.tree.removeBodies(f.tracking, removed.items);
    try testing.expectEqual(250, f.tree.num_bodies.load(.monotonic));
    try f.tree.validate(&f.bodies, f.tracking);
    for (0..50) |_| try f.checkAabb(randomBox(rnd, 100));
    try f.rebuild(false);
    try f.tree.validate(&f.bodies, f.tracking);
    for (0..50) |_| try f.checkAabb(randomBox(rnd, 100));
}

test "四叉树：射线、扫盒子、球、点、对象层过滤和暴力算的一样" {
    var prng = std.Random.DefaultPrng.init(2);
    const rnd = prng.random();
    var f: Fixture = undefined;
    try f.init(300, 100, rnd);
    defer f.deinit();
    try f.addAll(300);
    try f.rebuild(true);
    const geometry = @import("../geometry/root.zig");
    for (0..100) |_| {
        const o = Vec3{ rnd.float(f32) * 120 - 60, rnd.float(f32) * 120 - 60, rnd.float(f32) * 120 - 60 };
        const d = Vec3{ rnd.float(f32) * 120 - 60, rnd.float(f32) * 120 - 60, rnd.float(f32) * 120 - 60 };
        // 射线：全部命中，fraction 是进入包围盒的位置；只要对象层 1
        var col: query.AllHits(root.RayCastBodyResult) = .init(gpa);
        defer col.deinit();
        f.tree.castRay(.{ .origin = o, .direction = d }, &col, root.layers.SpecifiedObjectLayerFilter{ .layer = 1 }, f.tracking);
        var n: usize = 0;
        const inv: geometry.ray.InvDirection = .init(d);
        for (f.bodies.bounds, 0..) |b, i| {
            if (f.bodies.layer[i] != 1) continue;
            const t = geometry.ray.rayAabb(o, inv, b.min, b.max);
            if (t <= 1) {
                n += 1;
                const hit = for (col.hits.items) |h| {
                    if (h.body.index == i) break h;
                } else return error.MissingHit;
                try testing.expectApproxEqAbs(t, hit.fraction, 1e-5);
            }
        }
        try testing.expectEqual(n, col.hits.items.len);

        // 最近的命中
        var closest: query.ClosestHit(root.RayCastBodyResult) = .{};
        f.tree.castRay(.{ .origin = o, .direction = d }, &closest, root.layers.allow_all, f.tracking);
        var best: f32 = 1 + std.math.floatEps(f32);
        for (f.bodies.bounds) |b| best = @min(best, geometry.ray.rayAabb(o, inv, b.min, b.max));
        if (closest.hit) |h| try testing.expectApproxEqAbs(best, h.fraction, 1e-5) else try testing.expect(best > 1);

        // 扫盒子：等于射线测扩大了的盒子
        const box = Aabb.fromCenterHalf(o, .{ 1, 2, 0.5 });
        var cc: query.AllHits(root.ShapeCastBodyResult) = .init(gpa);
        defer cc.deinit();
        f.tree.castAabb(.{ .box = box, .direction = d }, &cc, root.layers.allow_all, f.tracking);
        var m: usize = 0;
        for (f.bodies.bounds) |b| {
            if (geometry.ray.rayAabb(o, inv, b.min - box.halfExtents(), b.max + box.halfExtents()) <= 1) m += 1;
        }
        try testing.expectEqual(m, cc.hits.items.len);

        // 球、点
        var sc: query.AllHits(root.BodyHit) = .init(gpa);
        defer sc.deinit();
        f.tree.collideSphere(o, 8, &sc, root.layers.allow_all, f.tracking);
        var k: usize = 0;
        for (f.bodies.bounds) |b| {
            if (b.sqDistanceTo(o) <= 64) k += 1;
        }
        try testing.expectEqual(k, sc.hits.items.len);
        var pc: query.AllHits(root.BodyHit) = .init(gpa);
        defer pc.deinit();
        f.tree.collidePoint(o, &pc, root.layers.allow_all, f.tracking);
        var p: usize = 0;
        for (f.bodies.bounds) |b| p += @intFromBool(b.contains(o));
        try testing.expectEqual(p, pc.hits.items.len);
    }
}

test "四叉树：找物体对和暴力算的一样（静态不和静态配对、动态对动态只算一次、对象层过滤）" {
    var prng = std.Random.DefaultPrng.init(3);
    const rnd = prng.random();
    var f: Fixture = undefined;
    try f.init(400, 30, rnd);
    defer f.deinit();
    try f.addAll(50);
    try f.rebuild(false);
    const active = f.ids[f.bodies.static_count..];
    const Pairs = struct {
        list: std.ArrayList(u64) = .empty,
        pub fn addHit(p: *@This(), pair: root.BodyPair) void {
            p.list.append(gpa, (@as(u64, pair.a.index) << 32) | pair.b.index) catch unreachable;
        }
    };
    var pairs: Pairs = .{};
    defer pairs.list.deinit(gpa);
    // 对象层 0 不和 2 碰
    const Filter = struct {
        pub fn shouldCollide(_: @This(), a: root.ObjectLayer, b: root.ObjectLayer) bool {
            return !((a == 0 and b == 2) or (a == 2 and b == 0));
        }
    };
    f.tree.findCollidingPairs(&f.bodies, active, 0.5, &pairs, Filter{});
    var want: std.ArrayList(u64) = .empty;
    defer want.deinit(gpa);
    for (active) |a| for (0..400) |j| {
        const i = a.index;
        if (i == j) continue;
        if (!(Filter{}).shouldCollide(f.bodies.layer[i], f.bodies.layer[j])) continue;
        if (!f.bodies.canCollidePair(i, @intCast(j))) continue;
        if (!f.bodies.bounds[i].expanded(@splat(0.5)).overlaps(f.bodies.bounds[j])) continue;
        try want.append(gpa, (@as(u64, i) << 32) | j);
    };
    std.mem.sort(u64, pairs.list.items, {}, std.sort.asc(u64));
    std.mem.sort(u64, want.items, {}, std.sort.asc(u64));
    try testing.expect(want.items.len > 50);
    try testing.expectEqualSlices(u64, want.items, pairs.list.items);
}

test "四叉树：放弃准备好的一批、多个线程同时加物体" {
    var prng = std.Random.DefaultPrng.init(4);
    const rnd = prng.random();
    var f: Fixture = undefined;
    try f.init(800, 100, rnd);
    defer f.deinit();
    // 准备了又放弃：物体不在树里，节点都还回去
    const s = try f.tree.addBodiesPrepare(gpa, &f.bodies, f.tracking, f.ids[0..100]);
    f.tree.addBodiesAbort(f.tracking, s);
    for (0..100) |i| try testing.expect(!f.inTree(i));

    // 8 个线程各准备一批、同时接到树上
    const Worker = struct {
        fn run(fx: *Fixture, part: []BodyId) void {
            var i: usize = 0;
            while (i < part.len) : (i += 10) {
                const p = part[i..@min(i + 10, part.len)];
                const st = fx.tree.addBodiesPrepare(gpa, &fx.bodies, fx.tracking, p) catch unreachable;
                fx.tree.addBodiesFinalize(fx.tracking, @intCast(p.len), st);
            }
        }
    };
    var threads: [8]std.Thread = undefined;
    for (&threads, 0..) |*t, k| t.* = try std.Thread.spawn(.{}, Worker.run, .{ &f, f.ids[k * 100 ..][0..100] });
    for (threads) |t| t.join();
    try testing.expectEqual(800, f.tree.num_bodies.load(.monotonic));
    try f.tree.validate(&f.bodies, f.tracking);
    for (0..30) |_| try f.checkAabb(randomBox(rnd, 100));
    try f.rebuild(true);
    try f.tree.validate(&f.bodies, f.tracking);
    for (0..30) |_| try f.checkAabb(randomBox(rnd, 100));
}
