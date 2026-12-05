//! 导航的基准：三个演示网格上建瓦片网格（串行 / 并行）、找路、群体、TileCache，各跑 5 次取中位数（毫秒），用 C 的 malloc。
//! `zig build bench-navigation -Doptimize=ReleaseFast`；`-- <名字里的一段>` 只跑匹配的。
//! 删对照层前和 C++ 版同输入比过的数字记在 docs/design/physics/navigation.md。
const std = @import("std");
const nav = @import("physics").navigation;
const core = @import("core");
const dt = nav.detour;
const dc = nav.crowd;
const tc = nav.tile_cache;
const util = nav.testing;
const V3 = dt.V3;
const Real = nav.Real;

const runs = 5;
const gpa = std.heap.c_allocator;

var meshes: [util.demo_meshes.len]util.Mesh = undefined;
/// 查询和群体用 nav_test 的 32 格瓦片网格
var query_nav: dt.NavMesh = undefined;
var pairs: [10_000][2]dt.RandomPoint = undefined;
var crowd_starts: [100][2]dt.RandomPoint = undefined;
var pool: ?*core.TaskPool = null;

fn setup() !void {
    for (&meshes, util.demo_meshes) |*m, e| m.* = try util.loadObj(gpa, e.text);
    var build = try nav.pipeline.TiledBuild.init(gpa, .{ .verts = meshes[1].verts.items, .tris = meshes[1].tris.items }, .{});
    defer build.deinit();
    query_nav = try dt.NavMesh.init(gpa, build.navMeshParams(1));
    _ = try build.buildAll(gpa, null, &query_nav);
    var q = try dt.Query.init(gpa, &query_nav, 2048);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    var rng: util.Lcg = .{ .state = 4321 };
    for (&pairs) |*p| p.* = .{ try q.findRandomPoint(&filter, &rng), try q.findRandomPoint(&filter, &rng) };
    for (&crowd_starts) |*p| p.* = .{ try q.findRandomPoint(&filter, &rng), try q.findRandomPoint(&filter, &rng) };
    var bytes: usize = 0;
    var coord_bytes: usize = 0;
    for (query_nav.tiles) |*t| {
        if (t.header == null) continue;
        bytes += t.data.len;
        coord_bytes += (t.verts.len + t.detail_verts.len) * @sizeOf(Real);
    }
    std.debug.print("nav_test 的瓦片数据 {d} KB（其中顶点和细节顶点 {d} KB）\n", .{ bytes / 1024, coord_bytes / 1024 });
}

fn tiles(parallel: bool) !usize {
    var n: usize = 0;
    for (&meshes) |*m| {
        var build = try nav.pipeline.TiledBuild.init(gpa, .{ .verts = m.verts.items, .tris = m.tris.items }, .{});
        defer build.deinit();
        var navmesh = try dt.NavMesh.init(gpa, build.navMeshParams(1));
        defer navmesh.deinit();
        n += try build.buildAll(gpa, if (parallel) pool else null, &navmesh);
    }
    return n;
}

fn tilesSerial() !usize {
    return tiles(false);
}

fn tilesParallel() !usize {
    return tiles(true);
}

fn paths() !usize {
    var q = try dt.Query.init(gpa, &query_nav, 2048);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    var path: [256]dt.PolyRef = undefined;
    var pts: [256]V3 = undefined;
    var total: usize = 0;
    for (&pairs) |p| {
        const r = q.findPath(p[0].ref, p[1].ref, p[0].pt, p[1].pt, &filter, &path) catch continue;
        total += (try q.findStraightPath(p[0].pt, p[1].pt, path[0..r.count], .{ .points = &pts }, 0)).count;
    }
    return total;
}

fn crowd() !usize {
    var cr = try dc.Crowd.init(gpa, crowd_starts.len, 0.72, &query_nav);
    defer cr.deinit();
    for (&crowd_starts, 0..) |s, i| {
        const fi: Real = @floatFromInt(i % 3);
        const radius = 0.6 * (0.8 + 0.2 * fi);
        const idx = cr.addAgent(s[0].pt, .{
            .radius = radius,
            .height = 2,
            .max_acceleration = 8,
            .max_speed = 3 + 0.5 * fi,
            .collision_query_range = radius * 12,
            .path_optimization_range = radius * 30,
            .separation_weight = 2,
            .update_flags = .{ .anticipate_turns = i % 4 != 2, .obstacle_avoidance = i % 4 != 1, .separation = i % 4 == 0 or i % 4 == 2, .optimize_vis = i % 4 < 2, .optimize_topo = i % 4 != 2 },
            .obstacle_avoidance_type = @intCast(i % 2),
        }).?;
        _ = cr.requestMoveTarget(idx, s[1].ref, s[1].pt);
    }
    var samples: usize = 0;
    for (0..600) |_| {
        cr.update(1.0 / 30.0, null);
        samples += cr.velocity_sample_count;
    }
    return samples;
}

/// 每个网格：48 格分层压缩、建全部瓦片、加 32 个障碍并更新到做完（都计时间）
fn tileCache() !usize {
    var steps: usize = 0;
    for (&meshes) |*m| {
        var build = try nav.pipeline.TiledBuild.init(gpa, .{ .verts = m.verts.items, .tris = m.tris.items }, .{ .tile_size = 48 });
        defer build.deinit();
        var navmesh = try dt.NavMesh.init(gpa, build.navMeshParams(4));
        defer navmesh.deinit();
        var cache = try tc.TileCache(tc.fastlz.Compressor, util.WalkFlags).init(gpa, build.tileCacheParams(4, 128), .{}, .{});
        defer cache.deinit();
        var layers: std.ArrayList([]align(8) u8) = .empty;
        defer layers.deinit(gpa);
        var ty: i32 = 0;
        while (ty < build.th) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < build.tw) : (tx += 1) try build.buildTileLayers(gpa, tx, ty, tc.fastlz.Compressor{}, 4, &layers);
        }
        for (layers.items) |l| _ = try cache.addTile(l, true);
        ty = 0;
        while (ty < build.th) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < build.tw) : (tx += 1) try cache.buildNavMeshTilesAt(tx, ty, &navmesh);
        }
        var q = try dt.Query.init(gpa, &navmesh, 2048);
        defer q.deinit();
        const filter: dt.QueryFilter = .{};
        var rng: util.Lcg = .{ .state = 99 };
        for (0..32) |_| {
            const p = (try q.findRandomPoint(&filter, &rng)).pt;
            _ = try cache.addObstacle(.{ p[0], p[1] - 0.5, p[2] }, 1.0, 2.0);
        }
        while (!try cache.update(&navmesh)) steps += 1;
    }
    return steps;
}

const Case = struct { name: []const u8, run: *const fn () anyerror!usize };

const cases = [_]Case{
    .{ .name = "建瓦片网格 ×3（32 格，串行）", .run = tilesSerial },
    .{ .name = "建瓦片网格 ×3（32 格，并行）", .run = tilesParallel },
    .{ .name = "找路 + 拉直 1 万对", .run = paths },
    .{ .name = "群体 100 个 600 帧", .run = crowd },
    .{ .name = "TileCache 分层 + 建全部 + 32 个障碍 ×3", .run = tileCache },
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const filter: ?[]const u8 = if (args.len > 1) args[1] else null;
    try setup();
    pool = try core.TaskPool.create(gpa, io, .{});
    defer pool.?.destroy();
    std.debug.print("并行的线程数：{d}\n{s:<40} {s:>9} {s:>10}\n", .{ pool.?.threads(), "用例（中位数，毫秒）", "Zig", "结果" });
    for (cases) |cs| {
        if (filter) |f| {
            if (std.mem.find(u8, cs.name, f) == null) continue;
        }
        var t: [runs]u64 = undefined;
        var n: usize = 0;
        for (&t) |*x| {
            const t0 = std.Io.Clock.awake.now(io);
            n = try cs.run();
            x.* = @intCast(t0.untilNow(io, .awake).nanoseconds);
        }
        std.mem.sort(u64, &t, {}, std.sort.asc(u64));
        std.debug.print("{s:<40} {d:>9.2} {d:>10}\n", .{ cs.name, @as(f64, @floatFromInt(t[runs / 2])) / 1e6, n });
    }
}
