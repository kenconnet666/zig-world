//! 导航的基准：Zig 版和 C++ 版（oracle.cpp 的包装）同样的输入各跑 5 次取中位数（毫秒），两边都单线程、都用 C 的 malloc。
//! `zig build bench-navigation -Doptimize=ReleaseFast`；`-- <名字里的一段>` 只跑匹配的。数字记在 docs/design/navigation.md。
//! 对照层删掉时 Zig 这一半挪到 src/navigation/bench.zig。
const std = @import("std");
const nav = @import("navigation");
const core = @import("core");
const c = @import("common.zig");
const detour = @import("detour.zig");
const crowd_o = @import("crowd.zig");
const tc_o = @import("tile_cache.zig");
const rc = nav.recast;
const dt = nav.detour;
const dc = nav.crowd;
const tc = nav.tile_cache;
const V3 = dt.V3;
const Allocator = std.mem.Allocator;

const runs = 5;
const gpa = std.heap.c_allocator;

// ─── 输入（启动时准备一次） ───

const path_pairs = 10_000;
const crowd_agents = 100;
const crowd_frames = 600;
const tc_tile_size = 48;
const tc_obstacles = 32;

/// 一个网格的 TileCache 输入：每层压缩好的数据（两边逐字节一样，对照测试验过）和障碍的位置
const TcInput = struct {
    tiling: c.Tiling,
    bmin: V3,
    layers: std.ArrayList([]align(4) u8) = .empty,
    obstacles: [tc_obstacles]V3 = undefined,
};

var meshes: [c.meshes.len]c.Mesh = undefined;
var pair: detour.Pair = undefined;
var pairs: [path_pairs][2]dt.RandomPoint = undefined;
var crowd_starts: [crowd_agents][2]dt.RandomPoint = undefined;
var tc_inputs: [c.meshes.len]TcInput = undefined;

fn setup() !void {
    for (&meshes, c.meshes) |*m, e| m.* = try c.loadObj(gpa, e.text);
    // 查询和群体用 nav_test 的 32 格瓦片网格（带离网连接）
    var off = try detour.OffMesh.pick(gpa, &meshes[1]);
    defer off.deinit(gpa);
    pair = try detour.buildPair(gpa, &meshes[1], &off);
    var q = try dt.Query.init(gpa, &pair.znav, 2048);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    var rng: detour.Lcg = .{ .state = 4321 };
    for (&pairs) |*p| p.* = .{ try q.findRandomPoint(&filter, &rng), try q.findRandomPoint(&filter, &rng) };
    for (&crowd_starts) |*p| p.* = .{ try q.findRandomPoint(&filter, &rng), try q.findRandomPoint(&filter, &rng) };
    // TileCache：每个网格按 48 格分层压缩
    for (&tc_inputs, &meshes) |*in, *m| {
        const b = rc.calcBounds(m.verts.items);
        in.* = .{ .tiling = c.Tiling.init(b.bmin, b.bmax, 0, tc_tile_size), .bmin = b.bmin };
        var ty: i32 = 0;
        while (ty < in.tiling.th) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < in.tiling.tw) : (tx += 1) {
                var z = try c.zigBuild(gpa, m, in.tiling.config(tx, ty));
                defer z.deinit(gpa);
                for (z.lset.layers[0..@min(z.lset.layers.len, 4)], 0..) |l, i| {
                    var h = std.mem.zeroes(tc.LayerHeader);
                    h.magic = tc.layer_magic;
                    h.version = tc.layer_version;
                    h.tx = tx;
                    h.ty = ty;
                    h.tlayer = @intCast(i);
                    h.bmin = l.bmin;
                    h.bmax = l.bmax;
                    h.hmin = @intCast(l.hmin);
                    h.hmax = @intCast(l.hmax);
                    h.width = @intCast(l.width);
                    h.height = @intCast(l.height);
                    h.minx = @intCast(l.minx);
                    h.maxx = @intCast(l.maxx);
                    h.miny = @intCast(l.miny);
                    h.maxy = @intCast(l.maxy);
                    try in.layers.append(gpa, try tc.buildCompressedLayer(gpa, tc.fastlz.Compressor{}, h, l.heights, l.areas, l.cons));
                }
            }
        }
        // 障碍放在随机一层的范围里（盖到就要重建，在不在可走的地方都一样有活干）
        for (&in.obstacles) |*o| {
            const data = in.layers.items[@intFromFloat(rng.next() * @as(f32, @floatFromInt(in.layers.items.len - 1)))];
            // 安全：压缩数据按 4 对齐，开头是 extern 的层头
            const lh: *const tc.LayerHeader = @ptrCast(data.ptr);
            o.* = .{ lh.bmin[0] + rng.next() * (lh.bmax[0] - lh.bmin[0]), lh.bmin[1], lh.bmin[2] + rng.next() * (lh.bmax[2] - lh.bmin[2]) };
        }
    }
}

// ─── 用例 ───

const Case = struct {
    name: []const u8,
    zig: *const fn () anyerror!usize,
    cpp: *const fn () anyerror!usize,
};

fn recastSoloZig() !usize {
    var polys: usize = 0;
    for (&meshes) |*m| {
        const b = rc.calcBounds(m.verts.items);
        var z = try c.zigBuild(gpa, m, c.defaultConfig(b.bmin, b.bmax, 0));
        defer z.deinit(gpa);
        polys += z.pmesh.npolys;
    }
    return polys;
}

fn recastSoloCpp() !usize {
    var polys: usize = 0;
    for (&meshes) |*m| {
        const b = rc.calcBounds(m.verts.items);
        const cfg = c.defaultConfig(b.bmin, b.bmax, 0);
        const r = c.rco_build(m.verts.items.ptr, @intCast(m.verts.items.len / 3), m.tris.items.ptr, @intCast(m.tris.items.len / 3), &cfg);
        defer c.rco_free(r);
        var v: c.PmeshView = undefined;
        c.rco_pmesh(r, &v);
        polys += @intCast(v.npolys);
    }
    return polys;
}

/// 并行用的任务池（main 里建）
var pool: ?*core.TaskPool = null;

fn pipelineZig(parallel: bool) !usize {
    var tiles: usize = 0;
    for (&meshes) |*m| {
        var build = try nav.pipeline.TiledBuild.init(gpa, .{ .verts = m.verts.items, .tris = m.tris.items }, .{});
        defer build.deinit();
        var znav = try dt.NavMesh.init(gpa, build.navMeshParams(1));
        defer znav.deinit();
        tiles += try build.buildAll(gpa, if (parallel) pool else null, &znav);
    }
    return tiles;
}

fn pipelineSerialZig() !usize {
    return pipelineZig(false);
}

fn pipelineParallelZig() !usize {
    return pipelineZig(true);
}

/// 和 pipeline 同样的步骤、同样的导航网格参数，逐个瓦片建好加进网格
fn pipelineCpp() !usize {
    const dummy_f = [_]f32{0};
    const dummy_u16 = [_]u16{0};
    const dummy_u8 = [_]u8{0};
    const dummy_u32 = [_]u32{0};
    var tiles: usize = 0;
    for (&meshes) |*m| {
        const b = rc.calcBounds(m.verts.items);
        const tiling = c.Tiling.init(b.bmin, b.bmax, 0, 32);
        const tile_bits: u32 = @min(dt.common.ilog2(dt.common.nextPow2(@intCast(tiling.tw * tiling.th))), 14);
        const tcs = tiling.tileWorldSize();
        const cnav = detour.rcd_navmesh_new(&b.bmin, tcs, tcs, @as(c_int, 1) << @intCast(tile_bits), @as(c_int, 1) << @intCast(22 - tile_bits)).?;
        defer detour.rcd_navmesh_free(cnav);
        var ty: i32 = 0;
        while (ty < tiling.th) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < tiling.tw) : (tx += 1) {
                const cfg = tiling.config(tx, ty);
                const tp: detour.TileParams = .{ .tile_x = tx, .tile_y = ty, .walkable_height = c.agent_height, .walkable_radius = c.agent_radius, .walkable_climb = c.agent_climb, .off_verts = &dummy_f, .off_rad = &dummy_f, .off_flags = &dummy_u16, .off_areas = &dummy_u8, .off_dir = &dummy_u8, .off_user_id = &dummy_u32, .off_count = 0 };
                var data: ?[*]u8 = null;
                var size: c_int = 0;
                if (detour.rcd_tile_from_tris(m.verts.items.ptr, @intCast(m.verts.items.len / 3), m.tris.items.ptr, @intCast(m.tris.items.len / 3), &cfg, &tp, &data, &size) == 0) continue;
                if (detour.rcd_add_tile(cnav, data.?, size) != 0) tiles += 1 else detour.rcd_free_data(data.?);
            }
        }
    }
    return tiles;
}

fn pathsZig() !usize {
    var q = try dt.Query.init(gpa, &pair.znav, 2048);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    var path: [256]dt.PolyRef = undefined;
    var pts: [256]V3 = undefined;
    var total: usize = 0;
    for (&pairs) |p| {
        const r = q.findPath(p[0].ref, p[1].ref, p[0].pt, p[1].pt, &filter, &path) catch continue;
        const sp = try q.findStraightPath(p[0].pt, p[1].pt, path[0..r.count], .{ .points = &pts }, 0);
        total += sp.count;
    }
    return total;
}

fn pathsCpp() !usize {
    const q = detour.rcd_query_new(pair.cnav, 2048).?;
    defer detour.rcd_query_free(q);
    var path: [256]u32 = undefined;
    var pts: [256]V3 = undefined;
    var flags: [256]u8 = undefined;
    var refs: [256]u32 = undefined;
    var total: usize = 0;
    for (&pairs) |p| {
        var n: c_int = 0;
        if (detour.rcd_find_path(q, p[0].ref, p[1].ref, &p[0].pt, &p[1].pt, &path, &n, 256) & (1 << 31) != 0) continue;
        var ns: c_int = 0;
        _ = detour.rcd_straight(q, &p[0].pt, &p[1].pt, &path, n, &pts, &flags, &refs, &ns, 256, 0);
        total += @intCast(ns);
    }
    return total;
}

const crowd_dt: f32 = 1.0 / 30.0;

fn crowdZig() !usize {
    var crowd = try dc.Crowd.init(gpa, crowd_agents, c.agent_radius * 1.2, &pair.znav);
    defer crowd.deinit();
    for (&crowd_starts, 0..) |s, i| {
        const idx = crowd.addAgent(s[0].pt, crowd_o.agentParams(i)).?;
        _ = crowd.requestMoveTarget(idx, s[1].ref, s[1].pt);
    }
    var samples: usize = 0;
    for (0..crowd_frames) |_| {
        crowd.update(crowd_dt, null);
        samples += crowd.velocity_sample_count;
    }
    return samples;
}

fn crowdCpp() !usize {
    const cr = crowd_o.rcd_crowd_new(crowd_agents, c.agent_radius * 1.2, pair.cnav).?;
    defer crowd_o.rcd_crowd_free(cr);
    for (&crowd_starts, 0..) |s, i| {
        const cp = crowd_o.CAgentParams.of(crowd_o.agentParams(i));
        const idx = crowd_o.rcd_crowd_add(cr, &s[0].pt, &cp);
        _ = crowd_o.rcd_crowd_request_target(cr, idx, s[1].ref, &s[1].pt);
    }
    var samples: usize = 0;
    for (0..crowd_frames) |_| {
        crowd_o.rcd_crowd_update(cr, crowd_dt);
        samples += @intCast(crowd_o.rcd_crowd_sample_count(cr));
    }
    return samples;
}

fn tcParams(in: *const TcInput) struct { tc: tc.Params, nav: dt.Params } {
    const max_tiles: u32 = @intCast(in.tiling.tw * in.tiling.th * 4);
    const tile_bits: u32 = @min(dt.common.ilog2(dt.common.nextPow2(max_tiles)), 14);
    const tcs = in.tiling.tileWorldSize();
    return .{
        .tc = .{ .orig = in.bmin, .cs = in.tiling.base.cs, .ch = in.tiling.base.ch, .width = tc_tile_size, .height = tc_tile_size, .walkable_height = c.agent_height, .walkable_radius = c.agent_radius, .walkable_climb = c.agent_climb, .max_simplification_error = in.tiling.base.max_simplification_error, .max_tiles = max_tiles, .max_obstacles = 128 },
        .nav = .{ .orig = in.bmin, .tile_width = tcs, .tile_height = tcs, .max_tiles = @as(u32, 1) << @intCast(tile_bits), .max_polys = @as(u32, 1) << @intCast(22 - tile_bits) },
    };
}

fn tileCacheZig() !usize {
    var steps: usize = 0;
    for (&tc_inputs) |*in| {
        const p = tcParams(in);
        var znav = try dt.NavMesh.init(gpa, p.nav);
        defer znav.deinit();
        var cache = try tc_o.Cache.init(gpa, p.tc, .{}, .{});
        defer cache.deinit();
        for (in.layers.items) |l| {
            const copy = try gpa.alignedAlloc(u8, .@"4", l.len);
            @memcpy(copy, l);
            _ = try cache.addTile(copy, true);
        }
        var ty: i32 = 0;
        while (ty < in.tiling.th) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < in.tiling.tw) : (tx += 1) try cache.buildNavMeshTilesAt(tx, ty, &znav);
        }
        for (in.obstacles) |o| _ = try cache.addObstacle(o, 1.0, 2.0);
        while (!try cache.update(&znav)) steps += 1;
    }
    return steps;
}

fn tileCacheCpp() !usize {
    var steps: usize = 0;
    for (&tc_inputs) |*in| {
        const p = tcParams(in);
        const cnav = detour.rcd_navmesh_new(&in.bmin, p.nav.tile_width, p.nav.tile_height, @intCast(p.nav.max_tiles), @intCast(p.nav.max_polys)).?;
        defer detour.rcd_navmesh_free(cnav);
        const cp: tc_o.CParams = .{ .orig = p.tc.orig, .cs = p.tc.cs, .ch = p.tc.ch, .width = p.tc.width, .height = p.tc.height, .walkable_height = p.tc.walkable_height, .walkable_radius = p.tc.walkable_radius, .walkable_climb = p.tc.walkable_climb, .max_simplification_error = p.tc.max_simplification_error, .max_tiles = @intCast(p.tc.max_tiles), .max_obstacles = @intCast(p.tc.max_obstacles) };
        const ct = tc_o.rcd_tc_new(&cp).?;
        defer tc_o.rcd_tc_free(ct);
        for (in.layers.items) |l| {
            // 缓存用 free 释放
            const copy: [*]u8 = @ptrCast(std.c.malloc(l.len).?);
            @memcpy(copy[0..l.len], l);
            _ = tc_o.rcd_tc_add_tile(ct, copy, @intCast(l.len));
        }
        var ty: i32 = 0;
        while (ty < in.tiling.th) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < in.tiling.tw) : (tx += 1) _ = tc_o.rcd_tc_build_at(ct, tx, ty, cnav);
        }
        for (in.obstacles) |o| {
            var ref: u32 = 0;
            _ = tc_o.rcd_tc_add_cylinder(ct, &o, 1.0, 2.0, &ref);
        }
        while (true) {
            var up: c_int = 0;
            _ = tc_o.rcd_tc_update(ct, cnav, &up);
            if (up != 0) break;
            steps += 1;
        }
    }
    return steps;
}

const cases = [_]Case{
    .{ .name = "Recast 整网格 ×3（分水岭）", .zig = recastSoloZig, .cpp = recastSoloCpp },
    .{ .name = "建瓦片网格 ×3（32 格，串行）", .zig = pipelineSerialZig, .cpp = pipelineCpp },
    .{ .name = "建瓦片网格 ×3（Zig 并行 / C++ 串行）", .zig = pipelineParallelZig, .cpp = pipelineCpp },
    .{ .name = "找路 + 拉直 1 万对", .zig = pathsZig, .cpp = pathsCpp },
    .{ .name = "群体 100 个 600 帧", .zig = crowdZig, .cpp = crowdCpp },
    .{ .name = "TileCache 建全部 + 32 个障碍 ×3", .zig = tileCacheZig, .cpp = tileCacheCpp },
};

fn median(io: std.Io, f: *const fn () anyerror!usize, out: *usize) !f64 {
    var t: [runs]u64 = undefined;
    for (&t) |*x| {
        const t0 = std.Io.Clock.awake.now(io);
        out.* = try f();
        x.* = @intCast(t0.untilNow(io, .awake).nanoseconds);
    }
    std.mem.sort(u64, &t, {}, std.sort.asc(u64));
    return @as(f64, @floatFromInt(t[runs / 2])) / 1e6;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const filter: ?[]const u8 = if (args.len > 1) args[1] else null;
    try setup();
    pool = try core.TaskPool.create(gpa, io, .{});
    defer pool.?.destroy();
    std.debug.print("并行的线程数：{d}\n", .{pool.?.threads()});
    std.debug.print("{s:<34} {s:>9} {s:>9} {s:>7} {s:>10}\n", .{ "用例（中位数，毫秒）", "Zig", "C++", "Zig/C++", "结果" });
    for (cases) |cs| {
        if (filter) |f| {
            if (std.mem.indexOf(u8, cs.name, f) == null) continue;
        }
        var zn: usize = 0;
        var cn: usize = 0;
        const zt = try median(io, cs.zig, &zn);
        const ct = try median(io, cs.cpp, &cn);
        std.debug.print("{s:<34} {d:>9.2} {d:>9.2} {d:>7.2} {d:>10}{s}\n", .{ cs.name, zt, ct, zt / ct, zn, if (zn == cn) "" else " （结果不同！）" });
    }
}
