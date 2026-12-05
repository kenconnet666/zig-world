//! 从物理世界取静态几何建导航网格（导航和刚体在同一个包 physics 里，用户 2026-12-05 定）：
//! 物理世界里在场的静态物体（可按对象层筛）的形状三角形 → pipeline 按瓦片建网格；
//! 之后每次 `update` 和上次比较哪些物体加了、删了、挪了、换了形状，只重建它们前后包围盒（加上瓦片边框）盖到的瓦片。
//!
//! 自己定的：
//! - 导航和物理的世界位置都是双精度（docs/design/precision.md）：形状的三角形先在形状本地（只旋转）用单精度算，
//!   再加上双精度的质心位置，大世界里不丢精度；
//! - 每次 update 重新取全部静态三角形（比起建瓦片很便宜），瓦片网格（原点、行列数）变了就整个重建；
//! - 区域按坡度标（pipeline 的默认），多边形标志都是 1。
const std = @import("std");
const math = @import("core").math;
const core = @import("core");
const physics = @import("../root.zig");
const dt = @import("detour/root.zig");
const pipeline = @import("pipeline.zig");
const real = @import("real.zig");
const Allocator = std.mem.Allocator;
const Real = real.Real;
const V3 = real.V3;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;

/// 世界坐标的包围盒（双精度）
const Bounds = struct {
    min: V3 = @splat(std.math.floatMax(Real)),
    max: V3 = @splat(-std.math.floatMax(Real)),
};
const Bodies = physics.body.Bodies;
const BodyId = physics.BodyId;
const Shape = physics.shape.Shape;
const ObjectLayer = physics.broadphase.ObjectLayer;

pub const Error = pipeline.Error;

pub const Options = struct {
    settings: pipeline.Settings = .{},
    /// 只取这些对象层的静态物体；null 是全部静态物体
    layers: ?[]const ObjectLayer = null,
};

/// 一个静态物体上次的样子（比较有没有变）和它的三角形的包围盒
const Entry = struct {
    shape: *const Shape,
    position_com: Vec3d,
    rotation: Quat,
    bounds: Bounds,
};

/// 由物理世界的静态几何建、按变化局部重建的导航网格
pub const PhysicsNavMesh = struct {
    gpa: Allocator,
    options: Options,
    nav: ?dt.NavMesh = null,
    build: ?pipeline.TiledBuild = null,
    verts: std.ArrayList(Real) = .empty,
    tris: std.ArrayList(i32) = .empty,
    entries: std.AutoHashMapUnmanaged(BodyId, Entry) = .empty,

    pub fn init(gpa: Allocator, options: Options) PhysicsNavMesh {
        return .{ .gpa = gpa, .options = options };
    }

    pub fn deinit(self: *PhysicsNavMesh) void {
        if (self.nav) |*n| n.deinit();
        if (self.build) |*b| b.deinit();
        self.verts.deinit(self.gpa);
        self.tris.deinit(self.gpa);
        self.entries.deinit(self.gpa);
        self.* = undefined;
    }

    /// 当前的导航网格（还没建过是 null）
    pub fn navMesh(self: *const PhysicsNavMesh) ?*const dt.NavMesh {
        return if (self.nav) |*n| n else null;
    }

    fn wanted(self: *const PhysicsNavMesh, v: Bodies.View) bool {
        if (v.motion_type != .static) return false;
        const ls = self.options.layers orelse return true;
        return std.mem.findScalar(ObjectLayer, ls, v.object_layer) != null;
    }

    /// 重新取全部静态三角形，记下每个物体的样子和包围盒（new_entries 由调用方释放）
    fn collect(self: *PhysicsNavMesh, bodies: *const Bodies, new_entries: *std.AutoHashMapUnmanaged(BodyId, Entry)) Allocator.Error!void {
        const gpa = self.gpa;
        self.verts.clearRetainingCapacity();
        self.tris.clearRetainingCapacity();
        var tri_buf: std.ArrayList(Vec3) = .empty;
        defer tri_buf.deinit(gpa);
        for (0..bodies.slotCount()) |i| {
            const v = bodies.view(@intCast(i)) orelse continue;
            if (!self.wanted(v)) continue;
            tri_buf.clearRetainingCapacity();
            // 形状本地只旋转（单精度的相对量），再加双精度的质心位置
            try v.shape.triangles(gpa, math.Mat4.fromTrs(@splat(0), v.rotation, @splat(1)), @splat(1), &tri_buf);
            var bounds: Bounds = .{};
            const base: i32 = @intCast(self.verts.items.len / 3);
            try self.verts.ensureUnusedCapacity(gpa, tri_buf.items.len * 3);
            try self.tris.ensureUnusedCapacity(gpa, tri_buf.items.len);
            for (tri_buf.items, 0..) |local, k| {
                const p: V3 = v.position_com + math.cast(f64, local);
                const a: [3]Real = p;
                self.verts.appendSliceAssumeCapacity(&a);
                self.tris.appendAssumeCapacity(base + @as(i32, @intCast(k)));
                bounds.min = @min(bounds.min, p);
                bounds.max = @max(bounds.max, p);
            }
            try new_entries.put(gpa, v.id, .{ .shape = v.shape, .position_com = v.position_com, .rotation = v.rotation, .bounds = bounds });
        }
    }

    /// 整个重建
    pub fn rebuild(self: *PhysicsNavMesh, bodies: *const Bodies, pool: ?*core.TaskPool) Error!void {
        var fresh: std.AutoHashMapUnmanaged(BodyId, Entry) = .empty;
        errdefer fresh.deinit(self.gpa);
        try self.collect(bodies, &fresh);
        try self.rebuildAll(pool);
        self.entries.deinit(self.gpa);
        self.entries = fresh;
    }

    fn rebuildAll(self: *PhysicsNavMesh, pool: ?*core.TaskPool) Error!void {
        if (self.nav) |*n| n.deinit();
        self.nav = null;
        if (self.build) |*b| b.deinit();
        self.build = null;
        if (self.tris.items.len == 0) return;
        self.build = try pipeline.TiledBuild.init(self.gpa, .{ .verts = self.verts.items, .tris = self.tris.items }, self.options.settings);
        self.nav = try dt.NavMesh.init(self.gpa, self.build.?.navMeshParams(1));
        _ = try self.build.?.buildAll(self.gpa, pool, &self.nav.?);
    }

    /// 只重建变了的物体盖到的瓦片；返回重建了几个瓦片（整个重建时是全部瓦片数，没变化是 0）
    pub fn update(self: *PhysicsNavMesh, bodies: *const Bodies, pool: ?*core.TaskPool) Error!usize {
        const gpa = self.gpa;
        var fresh: std.AutoHashMapUnmanaged(BodyId, Entry) = .empty;
        defer fresh.deinit(gpa);
        // 先看有没有变（不取三角形）
        var changed: std.ArrayList(Bounds) = .empty;
        defer changed.deinit(gpa);
        var any = false;
        var seen: usize = 0;
        for (0..bodies.slotCount()) |i| {
            const v = bodies.view(@intCast(i)) orelse continue;
            if (!self.wanted(v)) continue;
            seen += 1;
            const old = self.entries.get(v.id) orelse {
                any = true;
                continue;
            };
            if (old.shape != v.shape or @reduce(.Or, old.position_com != v.position_com) or !std.meta.eql(old.rotation, v.rotation)) any = true;
        }
        if (!any and seen == self.entries.count()) return 0;

        // 重新取三角形，对比出变了的物体，收集它们前后的包围盒
        const old_build = self.build;
        try self.collect(bodies, &fresh);
        var it = self.entries.iterator();
        while (it.next()) |e| {
            const now = fresh.get(e.key_ptr.*) orelse {
                try changed.append(gpa, e.value_ptr.bounds); // 删了
                continue;
            };
            if (now.shape != e.value_ptr.shape or @reduce(.Or, now.position_com != e.value_ptr.position_com) or !std.meta.eql(now.rotation, e.value_ptr.rotation)) {
                try changed.append(gpa, e.value_ptr.bounds);
                try changed.append(gpa, now.bounds);
            }
        }
        var fit = fresh.iterator();
        while (fit.next()) |e| {
            if (!self.entries.contains(e.key_ptr.*)) try changed.append(gpa, e.value_ptr.bounds); // 加了
        }
        std.mem.swap(std.AutoHashMapUnmanaged(BodyId, Entry), &self.entries, &fresh);

        // 瓦片网格变了（或者以前没有）：整个重建
        const new_build = if (self.tris.items.len == 0) null else try pipeline.TiledBuild.init(gpa, .{ .verts = self.verts.items, .tris = self.tris.items }, self.options.settings);
        if (old_build == null or new_build == null or self.nav == null or !sameGrid(&old_build.?, &new_build.?)) {
            if (new_build) |b| {
                var nb = b;
                nb.deinit();
            }
            try self.rebuildAll(pool);
            return if (self.build) |*b| b.tileCount() else 0;
        }
        // 换成新的几何，只重建脏瓦片
        self.build.?.deinit();
        self.build = new_build;
        const b = &self.build.?;
        const border = @as(Real, @floatFromInt(b.cfg.border_size)) * b.cfg.cs;
        const tcs = @as(Real, @floatFromInt(b.settings.tile_size)) * b.cfg.cs;
        var dirty = try gpa.alloc(bool, b.tileCount());
        defer gpa.free(dirty);
        @memset(dirty, false);
        for (changed.items) |bb| {
            if (bb.min[0] > bb.max[0]) continue; // 没有三角形的形状
            const x0: i32 = @max(0, @as(i32, @intFromFloat(@floor((bb.min[0] - border - b.bmin[0]) / tcs))));
            const x1: i32 = @min(b.tw - 1, @as(i32, @intFromFloat(@floor((bb.max[0] + border - b.bmin[0]) / tcs))));
            const z0: i32 = @max(0, @as(i32, @intFromFloat(@floor((bb.min[2] - border - b.bmin[2]) / tcs))));
            const z1: i32 = @min(b.th - 1, @as(i32, @intFromFloat(@floor((bb.max[2] + border - b.bmin[2]) / tcs))));
            var z = z0;
            while (z <= z1) : (z += 1) {
                var x = x0;
                while (x <= x1) : (x += 1) dirty[@intCast(x + z * b.tw)] = true;
            }
        }
        var list: std.ArrayList(u32) = .empty;
        defer list.deinit(gpa);
        for (dirty, 0..) |d, i| if (d) try list.append(gpa, @intCast(i));
        try self.rebuildTiles(list.items, pool);
        return list.items.len;
    }

    fn rebuildTiles(self: *PhysicsNavMesh, tiles: []const u32, pool: ?*core.TaskPool) Error!void {
        const gpa = self.gpa;
        const b = &self.build.?;
        const results = try gpa.alloc(Error!?[]align(8) u8, tiles.len);
        defer gpa.free(results);
        const Ctx = struct {
            b: *const pipeline.TiledBuild,
            gpa: Allocator,
            tiles: []const u32,
            results: []Error!?[]align(8) u8,
            fn run(c: @This(), begin: usize, end: usize, _: u32) void {
                for (begin..end) |k| {
                    const i = c.tiles[k];
                    const tw: u32 = @intCast(c.b.tw);
                    c.results[k] = c.b.buildTile(c.gpa, @intCast(i % tw), @intCast(i / tw));
                }
            }
        };
        const ctx: Ctx = .{ .b = b, .gpa = gpa, .tiles = tiles, .results = results };
        if (pool) |p| p.parallelFor(tiles.len, 1, ctx, Ctx.run) else ctx.run(0, tiles.len, 0);
        // 换进网格；出错时剩下的数据都放掉
        const nav = &self.nav.?;
        var first_err: ?Error = null;
        for (tiles, results) |i, r| {
            const data = r catch |err| {
                if (first_err == null) first_err = err;
                continue;
            };
            if (first_err != null) {
                if (data) |d| gpa.free(d);
                continue;
            }
            const tw: u32 = @intCast(b.tw);
            const old = nav.tileRefAt(@intCast(i % tw), @intCast(i / tw), 0);
            if (old != 0) _ = nav.removeTile(old) catch |err| {
                first_err = err;
            };
            if (data) |d| _ = nav.addTile(d, true, 0) catch |err| {
                gpa.free(d);
                if (first_err == null) first_err = err;
            };
        }
        if (first_err) |err| return err;
    }
};

fn sameGrid(a: *const pipeline.TiledBuild, b: *const pipeline.TiledBuild) bool {
    return a.tw == b.tw and a.th == b.th and a.bmin[0] == b.bmin[0] and a.bmin[2] == b.bmin[2] and a.bmin[1] == b.bmin[1] and a.bmax[1] == b.bmax[1];
}

const testing = std.testing;

const Layers = struct {
    pub fn broadPhaseLayer(_: Layers, l: u16) u8 {
        return @intCast(l);
    }
};
const AllPairs = struct {
    pub fn shouldCollide(_: AllPairs, _: u16, _: u16) bool {
        return true;
    }
};
const AllOvb = struct {
    pub fn shouldCollide(_: AllOvb, _: u16, _: u8) bool {
        return true;
    }
};

test "从物理世界建导航网格：静态地面和箱子建出网格，动态物体不算；挪箱子只重建附近的瓦片，路径跟着变" {
    const gpa = testing.allocator;
    var world: physics.World(Layers, AllOvb, AllPairs) = undefined;
    try world.init(gpa, testing.io, .{ .max_bodies = 16, .max_body_pairs = 64, .max_contact_constraints = 64 }, .{}, .{}, .{});
    defer world.deinit();
    // 60 × 60 的地面，中间一道墙（x -1..1，z -30..10），墙北边留了口子
    const ground = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 30, 0.5, 30 } } });
    defer ground.release();
    const wall = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 1, 2, 20 } } });
    defer wall.release();
    const crate = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(1) } });
    defer crate.release();
    _ = try world.createAndAddBody(.{ .shape = ground, .position = .{ 0, -0.5, 0 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    const wall_id = try world.createAndAddBody(.{ .shape = wall, .position = .{ 0, 2, -10 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    // 动态箱子：不进导航
    _ = try world.createAndAddBody(.{ .shape = crate, .position = .{ -20, 1, 20 }, .object_layer = 1 }, .dont_activate);

    var pnm = PhysicsNavMesh.init(gpa, .{});
    defer pnm.deinit();
    try pnm.rebuild(&world.bodies, null);
    const nav = pnm.navMesh().?;
    try testing.expectEqual(@as(usize, 2), pnm.entries.count());
    var q = try dt.Query.init(gpa, nav, 2048);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    // 动态箱子的位置是可走的地面（没被当成障碍）
    const near_crate = try q.findNearestPoly(.{ -20, 0, 20 }, .{ 0.5, 1, 0.5 }, &filter);
    try testing.expect(near_crate.ref != 0);
    // 墙两边：要绕到北边的口子
    const len_before = try pathLength(&q, .{ -10, 0, -20 }, .{ 10, 0, -20 });

    // 墙往北挪 20（z -10..30）：口子换到南边，还在地面范围里（瓦片网格不变）。没变化时 update 什么都不做
    try testing.expectEqual(@as(usize, 0), try pnm.update(&world.bodies, null));
    world.setPositionAndRotation(wall_id, .{ 0, 2, 10 }, .identity, .dont_activate);
    const rebuilt = try pnm.update(&world.bodies, null);
    try testing.expect(rebuilt > 0 and rebuilt < pnm.build.?.tileCount());
    q.deinit();
    q = try dt.Query.init(gpa, pnm.navMesh().?, 2048);
    const len_after = try pathLength(&q, .{ -10, 0, -20 }, .{ 10, 0, -20 });
    // 挪走后两点之间没墙了，差不多直线
    try testing.expect(len_before > 40);
    try testing.expect(len_after < 21);

    // 局部重建的和整个重建的每个瓦片的几何一样（连接的顺序和编号的 salt 会不同）
    var full = PhysicsNavMesh.init(gpa, .{});
    defer full.deinit();
    try full.rebuild(&world.bodies, null);
    var tx: i32 = 0;
    while (tx < pnm.build.?.tw) : (tx += 1) {
        var ty: i32 = 0;
        while (ty < pnm.build.?.th) : (ty += 1) {
            const a = pnm.navMesh().?.tileAt(tx, ty, 0);
            const b = full.navMesh().?.tileAt(tx, ty, 0);
            try testing.expectEqual(a == null, b == null);
            if (a) |ta| {
                try testing.expectEqualSlices(Real, ta.verts, b.?.verts);
                try testing.expectEqual(ta.polys.len, b.?.polys.len);
            }
        }
    }
}

fn pathLength(q: *dt.Query, a: V3, b: V3) !Real {
    const filter: dt.QueryFilter = .{};
    const ext: V3 = .{ 1, 2, 1 };
    const na = try q.findNearestPoly(a, ext, &filter);
    const nb = try q.findNearestPoly(b, ext, &filter);
    try testing.expect(na.ref != 0 and nb.ref != 0);
    var path: [256]dt.PolyRef = undefined;
    const pr = try q.findPath(na.ref, nb.ref, na.pt, nb.pt, &filter, &path);
    try testing.expect(!pr.detail.partial_result);
    var pts: [64]V3 = undefined;
    const sp = try q.findStraightPath(na.pt, nb.pt, path[0..pr.count], .{ .points = &pts }, 0);
    var len: Real = 0;
    for (1..sp.count) |i| len += dt.common.vdist(pts[i - 1], pts[i]);
    return len;
}
