//! 回归快照：三个演示网格上建瓦片、查询、群体、TileCache 的结果记成哈希。最早的一组值是删 C++ 对照层前算的
//!（当时和 C++ 版逐位一致，见 docs/design/navigation.md），之后改了算法、结果一变就会失败。
//! 有意改变结果时（修上游的问题等）重算：失败时会打印实际值，确认改动是对的再抄进 `expected`，原因写进提交说明。
const std = @import("std");
const dt = @import("../detour/root.zig");
const dc = @import("../crowd/root.zig");
const tc = @import("../tile_cache/root.zig");
const pipeline = @import("../pipeline.zig");
const util = @import("testutil.zig");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const V3 = dt.V3;

const Snapshot = struct {
    /// 32 格瓦片建出的全部瓦片数据（连好之后）
    tiles: u64,
    /// 随机起终点上的最近多边形、找路、拉直、射线、沿表面移动、到墙距离
    queries: u64,
    /// 48 个角色走 300 帧每帧的位置和速度
    crowd: u64,
    /// 48 格分层、建全部瓦片、加 16 个障碍、再去一半后的网格
    tile_cache: u64,
};

/// 2026-12-01 删对照层前算的（各部分当时都和 C++ 版逐位一致）。
/// 同日 BV 树不再多留一个节点：只有 tiles 变了（数据少 16 字节），查询、群体、TileCache（不建 BV 树）的结果没变
const expected = [_]Snapshot{
    .{ .tiles = 0x5aae4ba56e8515d, .queries = 0xc44da1461b834d60, .crowd = 0x7eb560699b9446aa, .tile_cache = 0xd60ff9789da147b2 }, // dungeon
    .{ .tiles = 0xc787125e8922d263, .queries = 0xf187b91f2c465017, .crowd = 0xc9f5e835280bec4c, .tile_cache = 0xb57e85074522ae32 }, // nav_test
    .{ .tiles = 0xdd6a3a8373c43862, .queries = 0xa37768ea0d604e50, .crowd = 0x2ce37655f55d7952, .tile_cache = 0xe6e663cdad2c60ab }, // undulating
};

/// 按值的字节累进哈希（数、数组、向量、它们的切片）。向量先转成数组：`@Vector(3, f32)` 占 16 字节，多出的 4 字节内容不定
const Hasher = struct {
    h: std.hash.Wyhash = .init(0),

    fn add(s: *Hasher, v: anytype) void {
        const T = @TypeOf(v);
        switch (@typeInfo(T)) {
            .pointer => |p| {
                if (p.size != .slice) @compileError("只接切片");
                if (@typeInfo(p.child) == .vector) {
                    for (v) |e| s.add(e);
                } else s.h.update(std.mem.sliceAsBytes(v));
            },
            .vector => |vi| {
                const a: [vi.len]vi.child = v;
                s.h.update(std.mem.asBytes(&a));
            },
            else => s.h.update(std.mem.asBytes(&v)),
        }
    }

    fn final(s: *Hasher) u64 {
        return s.h.final();
    }
};

fn hashNavMesh(s: *Hasher, nav: *const dt.NavMesh) void {
    for (nav.tiles) |*t| {
        if (t.header != null) s.add(t.data);
    }
}

fn hashQueries(gpa: Allocator, nav: *const dt.NavMesh) !u64 {
    var s: Hasher = .{};
    var q = try dt.Query.init(gpa, nav, 2048);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    var rng: util.Lcg = .{ .state = 7 };
    var path: [256]dt.PolyRef = undefined;
    var pts: [64]V3 = undefined;
    var flags: [64]u8 = undefined;
    var visited: [32]dt.PolyRef = undefined;
    for (0..100) |_| {
        const a = try q.findRandomPoint(&filter, &rng);
        const b = try q.findRandomPoint(&filter, &rng);
        s.add(a.ref);
        s.add(a.pt);
        s.add(b.ref);
        s.add(b.pt);
        const near = try q.findNearestPoly(.{ a.pt[0] + 0.3, a.pt[1] + 0.5, a.pt[2] - 0.2 }, .{ 2, 4, 2 }, &filter);
        s.add(near.ref);
        s.add(near.pt);
        if (q.findPath(a.ref, b.ref, a.pt, b.pt, &filter, &path)) |pr| {
            s.add(path[0..pr.count]);
            const sp = try q.findStraightPath(a.pt, b.pt, path[0..pr.count], .{ .points = &pts, .flags = &flags }, 0);
            s.add(pts[0..sp.count]);
            s.add(flags[0..sp.count]);
        } else |_| s.add(@as(u32, 0xdead));
        const hit = try q.raycast(a.ref, a.pt, b.pt, &filter, 0, &path, 0);
        s.add(hit.t);
        s.add(hit.hit_normal);
        s.add(path[0..hit.path_count]);
        const mv = try q.moveAlongSurface(a.ref, a.pt, b.pt, &filter, &visited);
        s.add(mv.pos);
        s.add(visited[0..mv.visited_count]);
        const wall = try q.findDistanceToWall(a.ref, a.pt, 5, &filter);
        s.add(wall.dist);
        s.add(wall.pos);
        s.add(wall.normal);
    }
    return s.final();
}

fn hashCrowd(gpa: Allocator, nav: *const dt.NavMesh) !u64 {
    var s: Hasher = .{};
    var q = try dt.Query.init(gpa, nav, 2048);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    var rng: util.Lcg = .{ .state = 11 };
    var crowd = try dc.Crowd.init(gpa, 48, 0.72, nav);
    defer crowd.deinit();
    for (0..48) |i| {
        const start = try q.findRandomPoint(&filter, &rng);
        const goal = try q.findRandomPoint(&filter, &rng);
        const fi: f32 = @floatFromInt(i % 3);
        const radius = 0.6 * (0.8 + 0.2 * fi);
        const idx = crowd.addAgent(start.pt, .{
            .radius = radius,
            .height = 2,
            .max_acceleration = 8,
            .max_speed = 3 + 0.5 * fi,
            .collision_query_range = radius * 12,
            .path_optimization_range = radius * 30,
            .separation_weight = 2,
            .update_flags = .{ .anticipate_turns = true, .obstacle_avoidance = i % 4 != 1, .separation = i % 2 == 0, .optimize_vis = true, .optimize_topo = i % 3 != 2 },
            .obstacle_avoidance_type = @intCast(i % 2),
        }).?;
        _ = crowd.requestMoveTarget(idx, goal.ref, goal.pt);
    }
    for (0..300) |_| {
        crowd.update(1.0 / 30.0, null);
        for (crowd.agents) |*a| {
            s.add(a.npos);
            s.add(a.vel);
        }
    }
    return s.final();
}

fn hashTileCache(gpa: Allocator, m: *const util.Mesh) !u64 {
    var s: Hasher = .{};
    var build = try pipeline.TiledBuild.init(gpa, .{ .verts = m.verts.items, .tris = m.tris.items }, .{ .tile_size = 48 });
    defer build.deinit();
    var nav = try dt.NavMesh.init(gpa, build.navMeshParams(4));
    defer nav.deinit();
    const Cache = tc.TileCache(tc.fastlz.Compressor, util.WalkFlags);
    var cache = try Cache.init(gpa, build.tileCacheParams(4, 64), .{}, .{});
    defer cache.deinit();
    var layers: std.ArrayList([]align(4) u8) = .empty;
    defer {
        for (layers.items) |l| gpa.free(l);
        layers.deinit(gpa);
    }
    var ty: i32 = 0;
    while (ty < build.th) : (ty += 1) {
        var tx: i32 = 0;
        while (tx < build.tw) : (tx += 1) {
            try build.buildTileLayers(gpa, tx, ty, tc.fastlz.Compressor{}, 4, &layers);
            for (layers.items) |*l| {
                _ = try cache.addTile(l.*, true);
                l.* = &.{};
            }
            layers.clearRetainingCapacity();
            try cache.buildNavMeshTilesAt(tx, ty, &nav);
        }
    }
    hashNavMesh(&s, &nav);
    var q = try dt.Query.init(gpa, &nav, 2048);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    var rng: util.Lcg = .{ .state = 13 };
    var refs: [16]tc.ObstacleRef = undefined;
    for (&refs) |*r| {
        const p = (try q.findRandomPoint(&filter, &rng)).pt;
        r.* = try cache.addObstacle(.{ p[0], p[1] - 0.5, p[2] }, 0.5 + rng.next(), 2.5);
    }
    while (!try cache.update(&nav)) {}
    hashNavMesh(&s, &nav);
    for (refs, 0..) |r, i| {
        if (i % 2 == 0) try cache.removeObstacle(r);
    }
    while (!try cache.update(&nav)) {}
    hashNavMesh(&s, &nav);
    return s.final();
}

test "回归快照：三个演示网格上建瓦片、查询、群体、TileCache 的结果没变" {
    const gpa = testing.allocator;
    var actual: [expected.len]Snapshot = undefined;
    for (util.demo_meshes, &actual) |entry, *out| {
        var m = try util.loadObj(gpa, entry.text);
        defer m.deinit(gpa);
        var build = try pipeline.TiledBuild.init(gpa, .{ .verts = m.verts.items, .tris = m.tris.items }, .{});
        defer build.deinit();
        var nav = try dt.NavMesh.init(gpa, build.navMeshParams(1));
        defer nav.deinit();
        _ = try build.buildAll(gpa, null, &nav);
        var s: Hasher = .{};
        hashNavMesh(&s, &nav);
        out.* = .{ .tiles = s.final(), .queries = try hashQueries(gpa, &nav), .crowd = try hashCrowd(gpa, &nav), .tile_cache = try hashTileCache(gpa, &m) };
    }
    if (!std.meta.eql(actual, expected)) {
        std.debug.print("回归快照变了；确认改动正确后把下面的值抄进 tests/snapshot.zig 的 expected：\n", .{});
        for (actual, util.demo_meshes) |a, e| std.debug.print("    .{{ .tiles = 0x{x}, .queries = 0x{x}, .crowd = 0x{x}, .tile_cache = 0x{x} }}, // {s}\n", .{ a.tiles, a.queries, a.crowd, a.tile_cache, e.name });
        return error.SnapshotChanged;
    }
}
