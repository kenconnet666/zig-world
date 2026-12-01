//! DetourTileCache 的对照（C++ 版是 oracle.cpp 的 rcd_fastlz_* / rcd_tc_*，压缩器和建瓦片的回调同 Sample_TempObstacles）：
//! - FastLZ：几种长度（含走 2 级的 64 KB 以上）的数据压出来逐字节一样；
//! - 三个演示网格按 48 格瓦片分层（两边的层已经逐位一致），每层压缩后的数据逐字节一样、加进两边的缓存，编号一样；
//!   全部瓦片建好后两边导航网格的瓦片数据逐字节一样；
//! - 随机位置加圆柱 / 盒子 / 转过的盒子障碍，update 每走一步两边的「做完了吗」和导航网格逐字节一样；再去掉一半、加新的。
const std = @import("std");
const nav = @import("navigation");
const c = @import("common.zig");
const detour = @import("detour.zig");
const rc = nav.recast;
const dt = nav.detour;
const tc = nav.tile_cache;
const testing = std.testing;
const V3 = dt.V3;
const n = c.n;
const same = c.same;
const sameValue = c.sameValue;

// ─── C 接口 ───

pub const CTileCache = opaque {};
const Status = u32;

pub const CParams = extern struct {
    orig: V3,
    cs: f32,
    ch: f32,
    width: c_int,
    height: c_int,
    walkable_height: f32,
    walkable_radius: f32,
    walkable_climb: f32,
    max_simplification_error: f32,
    max_tiles: c_int,
    max_obstacles: c_int,
};

pub extern fn rcd_fastlz_compress(in: [*]const u8, len: c_int, out: [*]u8) c_int;
pub extern fn rcd_tc_build_layer(h: *const tc.LayerHeader, heights: [*]const u8, areas: [*]const u8, cons: [*]const u8, data: *?[*]u8, size: *c_int) Status;
pub extern fn rcd_tc_new(p: *const CParams) ?*CTileCache;
pub extern fn rcd_tc_free(t: *CTileCache) void;
pub extern fn rcd_tc_add_tile(t: *CTileCache, data: [*]u8, size: c_int) u32;
pub extern fn rcd_tc_build_at(t: *CTileCache, tx: c_int, ty: c_int, nav: *detour.CNav) Status;
pub extern fn rcd_tc_add_cylinder(t: *CTileCache, pos: *const V3, r: f32, h: f32, ref: *u32) Status;
pub extern fn rcd_tc_add_box(t: *CTileCache, bmin: *const V3, bmax: *const V3, ref: *u32) Status;
pub extern fn rcd_tc_add_obox(t: *CTileCache, center: *const V3, half: *const V3, yrad: f32, ref: *u32) Status;
pub extern fn rcd_tc_remove_obstacle(t: *CTileCache, ref: u32) Status;
pub extern fn rcd_tc_update(t: *CTileCache, nav: *detour.CNav, up_to_date: *c_int) Status;

fn failed(s: Status) bool {
    return s & (1 << 31) != 0;
}

/// 两边成败一样
fn sameOutcome(what: []const u8, zig: anytype, s: Status) !void {
    const ok = if (zig) |_| true else |_| false;
    if (ok == failed(s)) {
        std.debug.print("{s}：Zig {s} / C++ 状态 0x{x}\n", .{ what, if (ok) "成功" else "失败", s });
        return error.Mismatch;
    }
}

// ─── FastLZ ───

test "FastLZ：几种长度的数据压出来和 C 版逐字节一样" {
    const gpa = testing.allocator;
    const sizes = [_]usize{ 1, 3, 4, 13, 100, 4000, 65535, 65536, 150_000 };
    const buf = try gpa.alloc(u8, 150_000);
    defer gpa.free(buf);
    var rng: detour.Lcg = .{ .state = 5 };
    // 像层数据：大片重复夹着少量变化，偶尔一段全随机
    for (buf, 0..) |*b, i| {
        const r = rng.next();
        b.* = if (r < 0.05) @intFromFloat(r * 5100) else if ((i / 7000) % 5 == 3) @truncate((i *% 2654435761) >> 13) else @truncate(i / 250);
    }
    const zout = try gpa.alloc(u8, tc.fastlz.maxCompressedSize(buf.len));
    defer gpa.free(zout);
    const cout = try gpa.alloc(u8, tc.fastlz.maxCompressedSize(buf.len));
    defer gpa.free(cout);
    for (sizes) |size| {
        const zn = tc.fastlz.compress(buf[0..size], zout);
        const cn = rcd_fastlz_compress(buf.ptr, @intCast(size), cout.ptr);
        same(u8, "FastLZ", zout[0..zn], cout[0..n(cn)]) catch |err| {
            std.debug.print("长度 {d}\n", .{size});
            return err;
        };
    }
}

// ─── 瓦片缓存 ───

/// 建瓦片前按区域填标志（和 oracle.cpp 的 WalkFlags 一样）
pub const WalkFlags = struct {
    pub fn process(_: *WalkFlags, _: *dt.CreateParams, areas: []u8, flags: []u16) void {
        for (areas, flags) |a, *f| f.* = if (a == tc.walkable_area) 1 else 0;
    }
};
pub const Cache = tc.TileCache(tc.fastlz.Compressor, WalkFlags);

const tile_size = 48;
const layers_per_tile = 4;

const Sim = struct {
    ct: *CTileCache,
    zc: Cache,
    pair: detour.Pair,
    /// 两边都还在的障碍
    obstacles: std.ArrayList(u32) = .empty,

    /// update 到两边都做完，每一步都比
    fn settle(s: *Sim) !void {
        for (0..4096) |step| {
            var cup: c_int = 0;
            const cs = rcd_tc_update(s.ct, s.pair.cnav, &cup);
            const z = s.zc.update(&s.pair.znav);
            try sameOutcome("update", z, cs);
            const zup = try z;
            try sameValue("update 做完了吗", zup, cup != 0);
            detour.sameNavMesh("update 后的网格", &s.pair) catch |err| {
                std.debug.print("第 {d} 步\n", .{step});
                return err;
            };
            if (zup) return;
        }
        return error.TooManySteps;
    }
};

test "TileCache：分层压缩、建瓦片、加减障碍后的导航网格和 C++ 版逐字节一致" {
    const gpa = testing.allocator;
    var obstacle_count: usize = 0;
    for (c.meshes) |entry| {
        errdefer std.debug.print("{s}\n", .{entry.name});
        var m = try c.loadObj(gpa, entry.text);
        defer m.deinit(gpa);
        const b = rc.calcBounds(m.verts.items);
        // Zig 这边用 pipeline 分层、取参数；C++ 这边用 rco_build 自己的分层、按 Sample_TempObstacles 的写法算参数
        var build = try nav.pipeline.TiledBuild.init(gpa, .{ .verts = m.verts.items, .tris = m.tris.items }, .{ .tile_size = tile_size });
        defer build.deinit();
        const tiling = c.Tiling.init(b.bmin, b.bmax, 0, tile_size);
        try sameValue("瓦片列数", build.tw, tiling.tw);
        const nav_params = build.navMeshParams(layers_per_tile);
        const params = build.tileCacheParams(layers_per_tile, 128);
        const tile_bits: u32 = @min(dt.common.ilog2(dt.common.nextPow2(@intCast(tiling.tw * tiling.th * layers_per_tile))), 14);
        const tcs = tiling.tileWorldSize();
        try sameValue("网格的最多瓦片数", nav_params.max_tiles, @as(u32, 1) << @intCast(tile_bits));
        try sameValue("瓦片边长", nav_params.tile_width, tcs);
        const cparams: CParams = .{ .orig = params.orig, .cs = params.cs, .ch = params.ch, .width = params.width, .height = params.height, .walkable_height = params.walkable_height, .walkable_radius = params.walkable_radius, .walkable_climb = params.walkable_climb, .max_simplification_error = params.max_simplification_error, .max_tiles = @intCast(params.max_tiles), .max_obstacles = @intCast(params.max_obstacles) };
        var sim: Sim = .{
            .ct = rcd_tc_new(&cparams).?,
            .zc = try Cache.init(gpa, params, .{}, .{}),
            .pair = .{
                .cnav = detour.rcd_navmesh_new(&b.bmin, tcs, tcs, @intCast(@as(u32, 1) << @intCast(tile_bits)), @intCast(@as(u32, 1) << @intCast(22 - tile_bits))).?,
                .znav = try dt.NavMesh.init(gpa, nav_params),
            },
        };
        defer {
            rcd_tc_free(sim.ct);
            sim.zc.deinit();
            sim.pair.deinit(gpa);
            sim.obstacles.deinit(gpa);
        }

        // 每个瓦片的每一层压缩后加进两边的缓存
        var layer_count: usize = 0;
        var zlayers: std.ArrayList([]align(4) u8) = .empty;
        defer {
            for (zlayers.items) |l| gpa.free(l);
            zlayers.deinit(gpa);
        }
        var ty: i32 = 0;
        while (ty < tiling.th) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < tiling.tw) : (tx += 1) {
                try build.buildTileLayers(gpa, tx, ty, tc.fastlz.Compressor{}, layers_per_tile, &zlayers);
                const cfg = tiling.config(tx, ty);
                const cr = c.rco_build(m.verts.items.ptr, @intCast(m.verts.items.len / 3), m.tris.items.ptr, @intCast(m.tris.items.len / 3), &cfg);
                defer c.rco_free(cr);
                const nl = @min(n(c.rco_nlayers(cr)), layers_per_tile);
                try sameValue("层数", zlayers.items.len, nl);
                for (0..nl) |i| {
                    var v: c.LayerView = undefined;
                    c.rco_layer(cr, @intCast(i), &v);
                    // 填充字节是 0（C++ 版按 sizeof 整个拷头）
                    var h = std.mem.zeroes(tc.LayerHeader);
                    h.magic = tc.layer_magic;
                    h.version = tc.layer_version;
                    h.tx = tx;
                    h.ty = ty;
                    h.tlayer = @intCast(i);
                    h.bmin = v.bmin;
                    h.bmax = v.bmax;
                    h.hmin = @intCast(v.hmin);
                    h.hmax = @intCast(v.hmax);
                    h.width = @intCast(v.width);
                    h.height = @intCast(v.height);
                    h.minx = @intCast(v.minx);
                    h.maxx = @intCast(v.maxx);
                    h.miny = @intCast(v.miny);
                    h.maxy = @intCast(v.maxy);
                    var cdata: ?[*]u8 = null;
                    var csize: c_int = 0;
                    try testing.expect(!failed(rcd_tc_build_layer(&h, v.heights, v.areas, v.cons, &cdata, &csize)));
                    same(u8, "压缩的层", zlayers.items[i], cdata.?[0..n(csize)]) catch |err| {
                        std.debug.print("瓦片 ({d},{d}) 第 {d} 层\n", .{ tx, ty, i });
                        return err;
                    };
                    // 数据交给缓存
                    const zref = try sim.zc.addTile(zlayers.items[i], true);
                    zlayers.items[i] = &.{};
                    try sameValue("缓存的瓦片编号", zref, rcd_tc_add_tile(sim.ct, cdata.?, csize));
                    layer_count += 1;
                }
                zlayers.clearRetainingCapacity();
            }
        }
        try testing.expect(layer_count > 0);

        // 建全部瓦片
        ty = 0;
        while (ty < tiling.th) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < tiling.tw) : (tx += 1) {
                const cs = rcd_tc_build_at(sim.ct, tx, ty, sim.pair.cnav);
                try sameOutcome("建瓦片", sim.zc.buildNavMeshTilesAt(tx, ty, &sim.pair.znav), cs);
            }
        }
        try detour.sameNavMesh("建好的网格", &sim.pair);

        // 障碍：三轮，每轮加 8 个、再去掉一半
        var zq = try dt.Query.init(gpa, &sim.pair.znav, 2048);
        defer zq.deinit();
        const filter: dt.QueryFilter = .{};
        var rng: detour.Lcg = .{ .state = 99 };
        for (0..3) |round| {
            for (0..8) |k| {
                const p = (zq.findRandomPoint(&filter, &rng) catch continue).pt;
                const r = 0.5 + rng.next() * 1.5;
                var cref: u32 = 0;
                var cs: Status = undefined;
                var z: tc.Error!tc.ObstacleRef = undefined;
                switch ((k + round) % 3) {
                    0 => {
                        const pos: V3 = .{ p[0], p[1] - 0.5, p[2] };
                        cs = rcd_tc_add_cylinder(sim.ct, &pos, r, 2.5, &cref);
                        z = sim.zc.addObstacle(pos, r, 2.5);
                    },
                    1 => {
                        const bmin: V3 = .{ p[0] - r, p[1] - 0.5, p[2] - r * 0.6 };
                        const bmax: V3 = .{ p[0] + r, p[1] + 2, p[2] + r * 0.6 };
                        cs = rcd_tc_add_box(sim.ct, &bmin, &bmax, &cref);
                        z = sim.zc.addBoxObstacle(bmin, bmax);
                    },
                    else => {
                        const center: V3 = .{ p[0], p[1] + 1, p[2] };
                        const half: V3 = .{ r, 1.5, r * 0.5 };
                        const yaw = rng.next() * std.math.pi;
                        cs = rcd_tc_add_obox(sim.ct, &center, &half, yaw, &cref);
                        z = sim.zc.addOrientedBoxObstacle(center, half, yaw);
                    },
                }
                try sameOutcome("加障碍", z, cs);
                try sameValue("障碍编号", try z, cref);
                try sim.obstacles.append(gpa, cref);
                obstacle_count += 1;
            }
            try sim.settle();
            // 去掉一半（隔一个去一个）
            var i: usize = 0;
            while (i < sim.obstacles.items.len) : (i += 1) {
                const ref = sim.obstacles.items[i];
                try testing.expect(!failed(rcd_tc_remove_obstacle(sim.ct, ref)));
                try sim.zc.removeObstacle(ref);
                _ = sim.obstacles.orderedRemove(i);
            }
            try sim.settle();
        }
    }
    try testing.expect(obstacle_count > 40);
}
