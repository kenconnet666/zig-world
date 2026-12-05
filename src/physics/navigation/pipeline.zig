//! 从三角形建导航网格的整个流程（上游 RecastDemo 的 Sample_TileMesh::buildTileMesh 加 dtCreateNavMeshData）：
//! 按坡度标可走三角形 → 每个瓦片（带边框）光栅化、过滤、紧凑高度场、腐蚀、中值、分区、轮廓、多边形网格、细节网格 →
//! Detour 瓦片数据。`TiledBuild.buildAll` 把瓦片放到 `core.TaskPool` 上并行建（瓦片之间互不相干），再按瓦片顺序加进网格。
//!
//! 自己定的：
//! - 参数用 `Settings`（世界单位和角色尺寸，和 RecastDemo 的面板一样），换算成 Recast 的格单位；
//! - 三角形先按瓦片分桶（三角形的 xz 包围盒和瓦片含边框的范围相交就进桶，桶里保持原来的顺序），光栅化时只看桶里的。
//!   不相交的三角形本来就会被光栅化跳过，所以结果和把全部三角形喂给每个瓦片逐位一样（对照里和 C++ 版比过）；
//! - 多边形标志：区域不是 null 的都是 1（要按区域分标志时，调用方拿到瓦片数据前用 `TiledBuild.buildTileWith` 自己填）。
const std = @import("std");
const core = @import("core");
const rc = @import("recast/root.zig");
const dt = @import("detour/root.zig");
const tc = @import("tile_cache/root.zig");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const Vec3d = math.Vec3d;

pub const Error = Allocator.Error || dt.Error || error{ RegionIdOverflow, TooManyVertices, TooManyPolygons, LayerOverflow };

pub const Partition = enum { watershed, monotone, layers };

/// 建网格的参数（世界单位；默认值和 RecastDemo 一样，中值过滤默认开）
pub const Settings = struct {
    cs: f64 = 0.3,
    ch: f64 = 0.2,
    walkable_slope_angle: f64 = 45,
    agent_height: f64 = 2.0,
    agent_radius: f64 = 0.6,
    agent_climb: f64 = 0.9,
    /// 网格边界上轮廓边的最大长度（世界单位）
    max_edge_len: f64 = 12,
    max_simplification_error: f64 = 1.3,
    /// 孤岛区域至少多少格见方
    min_region_size: i32 = 8,
    /// 小于多少格见方的区域尽量合并
    merge_region_size: i32 = 20,
    max_verts_per_poly: i32 = 6,
    /// 细节网格的采样间距（格的倍数；< 0.9 时不采样）
    detail_sample_dist: f64 = 6,
    /// 细节网格的最大偏差（格高的倍数）
    detail_sample_max_error: f64 = 1,
    partition: Partition = .watershed,
    median_filter: bool = true,
    /// 瓦片边长（格）
    tile_size: i32 = 32,

    /// 换算成 Recast 的参数（瓦片大小、边框都填好，包围盒由调用方按瓦片填）
    pub fn recastConfig(s: Settings) rc.Config {
        const walkable_radius: i32 = @intFromFloat(@ceil(s.agent_radius / s.cs));
        const border = walkable_radius + 3;
        return .{
            .width = s.tile_size + border * 2,
            .height = s.tile_size + border * 2,
            .tile_size = s.tile_size,
            .border_size = border,
            .cs = s.cs,
            .ch = s.ch,
            .walkable_slope_angle = s.walkable_slope_angle,
            .walkable_height = @intFromFloat(@ceil(s.agent_height / s.ch)),
            .walkable_climb = @intFromFloat(@floor(s.agent_climb / s.ch)),
            .walkable_radius = walkable_radius,
            .max_edge_len = @intFromFloat(s.max_edge_len / s.cs),
            .max_simplification_error = s.max_simplification_error,
            .min_region_area = s.min_region_size * s.min_region_size,
            .merge_region_area = s.merge_region_size * s.merge_region_size,
            .max_verts_per_poly = s.max_verts_per_poly,
            .detail_sample_dist = if (s.detail_sample_dist < 0.9) 0 else s.cs * s.detail_sample_dist,
            .detail_sample_max_error = s.ch * s.detail_sample_max_error,
        };
    }
};

/// Recast 的三角形下标是 i32（同上游）：把三角网格的 u32 下标原样看成 i32（顶点数小于 2³¹），不复制
fn recastTris(m: math.TriMesh) []const i32 {
    return @as([*]const i32, @ptrCast(m.triangles.ptr))[0 .. m.triangles.len * 3];
}

/// 按瓦片建网格：初始化时标区域、三角形分桶；之后每个瓦片可以单独建，也可以一起并行建。
/// 输入是三角网格（借来的，建完之前要活着）：标记是每个三角形的区域，没有标记时按坡度标（可走的 rc.walkable_area，其余 null_area）
pub const TiledBuild = struct {
    gpa: Allocator,
    geom: math.TriMesh,
    settings: Settings,
    cfg: rc.Config,
    bmin: Vec3d,
    bmax: Vec3d,
    /// 每个三角形的区域
    areas: []u8,
    tw: i32,
    th: i32,
    /// 桶：tile_tris[bucket_start[i]..bucket_start[i+1]] 是瓦片 i（按行）的三角形序号
    bucket_start: []u32,
    tile_tris: []u32,

    pub fn init(gpa: Allocator, geom: math.TriMesh, settings: Settings) Allocator.Error!TiledBuild {
        const b = rc.calcBounds(geom.flatVertices());
        const cfg = settings.recastConfig();
        const g = rc.calcGridSize(b.bmin, b.bmax, cfg.cs);
        const ts = settings.tile_size;
        const tw = @divTrunc(g.x + ts - 1, ts);
        const th = @divTrunc(g.z + ts - 1, ts);
        const areas = try gpa.alloc(u8, geom.triangles.len);
        errdefer gpa.free(areas);
        if (geom.tags.len > 0) {
            for (areas, geom.tags) |*a, t| a.* = @intCast(t);
        } else {
            @memset(areas, 0);
            rc.markWalkableTriangles(cfg.walkable_slope_angle, geom.flatVertices(), recastTris(geom), areas);
        }
        var self: TiledBuild = .{ .gpa = gpa, .geom = geom, .settings = settings, .cfg = cfg, .bmin = b.bmin, .bmax = b.bmax, .areas = areas, .tw = tw, .th = th, .bucket_start = &.{}, .tile_tris = &.{} };
        try self.bucketTriangles();
        return self;
    }

    pub fn deinit(self: *TiledBuild) void {
        self.gpa.free(self.areas);
        self.gpa.free(self.bucket_start);
        self.gpa.free(self.tile_tris);
        self.* = undefined;
    }

    pub fn tileCount(self: *const TiledBuild) usize {
        return @intCast(self.tw * self.th);
    }

    /// 导航网格的参数（瓦片和多边形编号的位数和 Sample_TileMesh / Sample_TempObstacles 一样）。
    /// layers_per_tile：每个瓦片预计几层（直接建瓦片是 1；TileCache 按层建，上游示例用 4）
    pub fn navMeshParams(self: *const TiledBuild, layers_per_tile: u32) dt.Params {
        const tile_bits: u32 = @min(dt.common.ilog2(dt.common.nextPow2(@as(u32, @intCast(self.tileCount())) * layers_per_tile)), 14);
        const tcs = @as(f64, @floatFromInt(self.settings.tile_size)) * self.cfg.cs;
        return .{ .orig = self.bmin, .tile_width = tcs, .tile_height = tcs, .max_tiles = @as(u32, 1) << @intCast(tile_bits), .max_polys = @as(u32, 1) << @intCast(22 - tile_bits) };
    }

    /// 瓦片 (tx, ty) 含边框的包围盒（y 是整个输入的范围）
    pub fn tileBounds(self: *const TiledBuild, tx: i32, ty: i32) [2]Vec3d {
        const tcs = @as(f64, @floatFromInt(self.settings.tile_size)) * self.cfg.cs;
        const border_w = @as(f64, @floatFromInt(self.cfg.border_size)) * self.cfg.cs;
        return .{
            .{ self.bmin[0] + @as(f64, @floatFromInt(tx)) * tcs - border_w, self.bmin[1], self.bmin[2] + @as(f64, @floatFromInt(ty)) * tcs - border_w },
            .{ self.bmin[0] + @as(f64, @floatFromInt(tx + 1)) * tcs + border_w, self.bmax[1], self.bmin[2] + @as(f64, @floatFromInt(ty + 1)) * tcs + border_w },
        };
    }

    /// 三角形按瓦片分桶（两遍：先数再填，桶里保持三角形的原顺序）
    fn bucketTriangles(self: *TiledBuild) Allocator.Error!void {
        const gpa = self.gpa;
        const ntiles = self.tileCount();
        const counts = try gpa.alloc(u32, ntiles + 1);
        errdefer gpa.free(counts);
        @memset(counts, 0);
        for (0..2) |pass| {
            for (0..self.geom.triangles.len) |t| {
                const r = self.tileRange(t);
                var ty = r[2];
                while (ty <= r[3]) : (ty += 1) {
                    var tx = r[0];
                    while (tx <= r[1]) : (tx += 1) {
                        const i: usize = @intCast(tx + ty * self.tw);
                        if (pass == 0) {
                            counts[i + 1] += 1;
                        } else {
                            self.tile_tris[counts[i]] = @intCast(t);
                            counts[i] += 1;
                        }
                    }
                }
            }
            if (pass == 0) {
                for (1..ntiles + 1) |i| counts[i] += counts[i - 1];
                self.tile_tris = try gpa.alloc(u32, counts[ntiles]);
                self.bucket_start = try gpa.dupe(u32, counts);
            }
        }
        gpa.free(counts);
    }

    /// 三角形的 xz 包围盒碰到哪些瓦片（含边框；和光栅化的相交判断同样用闭区间）：[x0, x1, y0, y1]，碰不到时空范围
    fn tileRange(self: *const TiledBuild, t: usize) [4]i32 {
        var tmin: Vec3d = undefined;
        var tmax: Vec3d = undefined;
        for (0..3) |k| {
            const v: Vec3d = self.geom.vertices[self.geom.triangles[t][k]];
            if (k == 0) {
                tmin = v;
                tmax = v;
            } else inline for (0..3) |a| {
                tmin[a] = @min(tmin[a], v[a]);
                tmax[a] = @max(tmax[a], v[a]);
            }
        }
        // 先按格估一个范围（多算一格），再逐个用和光栅化同样的浮点比较筛
        const tcs = @as(f64, @floatFromInt(self.settings.tile_size)) * self.cfg.cs;
        // 类型写明：@max(0, x) 会把结果收窄成无符号数，下面要减一
        const x0: i32 = @max(0, @as(i32, @intFromFloat(@floor((tmin[0] - self.bmin[0]) / tcs))) - 1);
        const x1: i32 = @min(self.tw - 1, @as(i32, @intFromFloat(@floor((tmax[0] - self.bmin[0]) / tcs))) + 1);
        const y0: i32 = @max(0, @as(i32, @intFromFloat(@floor((tmin[2] - self.bmin[2]) / tcs))) - 1);
        const y1: i32 = @min(self.th - 1, @as(i32, @intFromFloat(@floor((tmax[2] - self.bmin[2]) / tcs))) + 1);
        // 收紧到真正相交的瓦片
        var r: [4]i32 = .{ x1 + 1, x0 - 1, y1 + 1, y0 - 1 };
        var ty = y0;
        while (ty <= y1) : (ty += 1) {
            var tx = x0;
            while (tx <= x1) : (tx += 1) {
                const b = self.tileBounds(tx, ty);
                if (tmin[0] > b[1][0] or tmax[0] < b[0][0] or tmin[2] > b[1][2] or tmax[2] < b[0][2]) continue;
                r = .{ @min(r[0], tx), @max(r[1], tx), @min(r[2], ty), @max(r[3], ty) };
            }
        }
        return r;
    }

    /// 建一个瓦片的 Detour 数据；瓦片里没有多边形时 null。gpa 用来放结果和临时数据
    pub fn buildTile(self: *const TiledBuild, gpa: Allocator, tx: i32, ty: i32) Error!?[]align(8) u8 {
        return self.buildTileWith(gpa, tx, ty, {}, struct {
            fn f(_: void, _: []const u8, flags: []u16) void {
                @memset(flags, 1);
            }
        }.f);
    }

    /// TileCache 的参数（瓦片大小、角色尺寸和这里一样；每个瓦片预计 layers_per_tile 层）
    pub fn tileCacheParams(self: *const TiledBuild, layers_per_tile: u32, max_obstacles: usize) tc.Params {
        const s = &self.settings;
        return .{ .orig = self.bmin, .cs = s.cs, .ch = s.ch, .width = s.tile_size, .height = s.tile_size, .walkable_height = s.agent_height, .walkable_radius = s.agent_radius, .walkable_climb = s.agent_climb, .max_simplification_error = s.max_simplification_error, .max_tiles = self.tileCount() * layers_per_tile, .max_obstacles = max_obstacles };
    }

    /// 一个瓦片的高度场分层，每层压缩成 TileCache 的层数据追加到 out（最多 max_layers 层；
    /// 上游 Sample_TempObstacles::rasterizeTileLayers）。comp 是压缩器，见 tile_cache/layer.zig
    pub fn buildTileLayers(self: *const TiledBuild, gpa: Allocator, tx: i32, ty: i32, comp: anytype, max_layers: usize, out: *std.ArrayList([]align(8) u8)) Error!void {
        var t = (try self.compactTile(gpa, tx, ty)) orelse return;
        defer t.chf.deinit(gpa);
        var lset = try rc.buildHeightfieldLayers(gpa, &t.chf, t.cfg.border_size, t.cfg.walkable_height);
        defer lset.deinit(gpa);
        for (lset.layers[0..@min(lset.layers.len, max_layers)], 0..) |l, i| {
            const header: tc.LayerHeader = .{
                .tx = tx,
                .ty = ty,
                .tlayer = @intCast(i),
                .bmin = l.bmin,
                .bmax = l.bmax,
                .hmin = @intCast(l.hmin),
                .hmax = @intCast(l.hmax),
                .width = @intCast(l.width),
                .height = @intCast(l.height),
                .minx = @intCast(l.minx),
                .maxx = @intCast(l.maxx),
                .miny = @intCast(l.miny),
                .maxy = @intCast(l.maxy),
            };
            const data = try tc.buildCompressedLayer(gpa, comp, header, l.heights, l.areas, l.cons);
            out.append(gpa, data) catch |err| {
                gpa.free(data);
                return err;
            };
        }
    }

    /// 光栅化到腐蚀、中值为止（建瓦片和分层共用）；桶是空的时 null
    fn compactTile(self: *const TiledBuild, gpa: Allocator, tx: i32, ty: i32) Error!?struct { cfg: rc.Config, chf: rc.CompactHeightfield } {
        var cfg = self.cfg;
        const b = self.tileBounds(tx, ty);
        cfg.bmin = b[0];
        cfg.bmax = b[1];
        // 桶里的三角形
        const i: usize = @intCast(tx + ty * self.tw);
        const bucket = self.tile_tris[self.bucket_start[i]..self.bucket_start[i + 1]];
        if (bucket.len == 0) return null;
        const tris = try gpa.alloc(i32, bucket.len * 3);
        defer gpa.free(tris);
        const areas = try gpa.alloc(u8, bucket.len);
        defer gpa.free(areas);
        for (bucket, 0..) |t, k| {
            @memcpy(tris[k * 3 ..][0..3], recastTris(self.geom)[@as(usize, t) * 3 ..][0..3]);
            areas[k] = self.areas[t];
        }

        var hf = try rc.Heightfield.init(gpa, cfg.width, cfg.height, cfg.bmin, cfg.bmax, cfg.cs, cfg.ch);
        defer hf.deinit(gpa);
        try rc.rasterizeTriangles(gpa, self.geom.flatVertices(), tris, areas, &hf, cfg.walkable_climb);
        rc.filterLowHangingWalkableObstacles(cfg.walkable_climb, &hf);
        rc.filterLedgeSpans(cfg.walkable_height, cfg.walkable_climb, &hf);
        rc.filterWalkableLowHeightSpans(cfg.walkable_height, &hf);
        var chf = try rc.CompactHeightfield.build(gpa, cfg.walkable_height, cfg.walkable_climb, &hf);
        errdefer chf.deinit(gpa);
        try rc.erodeWalkableArea(gpa, cfg.walkable_radius, &chf);
        if (self.settings.median_filter) try rc.medianFilterWalkableArea(gpa, &chf);
        return .{ .cfg = cfg, .chf = chf };
    }

    /// 同 buildTile，多边形标志由 setFlags(ctx, areas, flags) 填（areas 可以改）
    pub fn buildTileWith(self: *const TiledBuild, gpa: Allocator, tx: i32, ty: i32, ctx: anytype, comptime setFlags: fn (@TypeOf(ctx), []u8, []u16) void) Error!?[]align(8) u8 {
        var t = (try self.compactTile(gpa, tx, ty)) orelse return null;
        const cfg = t.cfg;
        const chf = &t.chf;
        defer chf.deinit(gpa);
        switch (self.settings.partition) {
            .watershed => {
                try rc.buildDistanceField(gpa, chf);
                try rc.buildRegions(gpa, chf, cfg.border_size, cfg.min_region_area, cfg.merge_region_area);
            },
            .monotone => try rc.buildRegionsMonotone(gpa, chf, cfg.border_size, cfg.min_region_area, cfg.merge_region_area),
            .layers => try rc.buildLayerRegions(gpa, chf, cfg.border_size, cfg.min_region_area),
        }
        var cset = try rc.buildContours(gpa, chf, cfg.max_simplification_error, cfg.max_edge_len, rc.contour_tess_wall_edges);
        defer cset.deinit(gpa);
        var pmesh = try rc.buildPolyMesh(gpa, &cset, @intCast(cfg.max_verts_per_poly));
        defer pmesh.deinit(gpa);
        if (pmesh.npolys == 0) return null;
        var dmesh = try rc.buildPolyMeshDetail(gpa, &pmesh, chf, cfg.detail_sample_dist, cfg.detail_sample_max_error);
        defer dmesh.deinit(gpa);

        setFlags(ctx, pmesh.areas[0..pmesh.npolys], pmesh.flags[0..pmesh.npolys]);
        return try dt.createNavMeshData(gpa, .{
            .verts = pmesh.verts[0 .. pmesh.nverts * 3],
            .polys = pmesh.polys[0 .. pmesh.npolys * 2 * pmesh.nvp],
            .poly_flags = pmesh.flags[0..pmesh.npolys],
            .poly_areas = pmesh.areas[0..pmesh.npolys],
            .nvp = pmesh.nvp,
            .detail_meshes = dmesh.meshes,
            .detail_verts = dmesh.verts,
            .detail_tris = dmesh.tris,
            .tile_x = tx,
            .tile_y = ty,
            .bmin = pmesh.bmin,
            .bmax = pmesh.bmax,
            .walkable_height = self.settings.agent_height,
            .walkable_radius = self.settings.agent_radius,
            .walkable_climb = self.settings.agent_climb,
            .cs = cfg.cs,
            .ch = cfg.ch,
        });
    }

    /// 建全部瓦片、按瓦片顺序加进 nav（瓦片数据归网格管）；返回加了几个。
    /// pool 不是 null 时并行建，这时 gpa 要能多线程同时用（smp_allocator、c_allocator）
    pub fn buildAll(self: *const TiledBuild, gpa: Allocator, pool: ?*core.TaskPool, nav: *dt.NavMesh) Error!usize {
        const n = self.tileCount();
        const results = try gpa.alloc(Error!?[]align(8) u8, n);
        defer gpa.free(results);
        const Ctx = struct {
            self: *const TiledBuild,
            gpa: Allocator,
            results: []Error!?[]align(8) u8,
            fn run(c: @This(), begin: usize, end: usize, _: u32) void {
                for (begin..end) |i| {
                    const tx: i32 = @intCast(i % @as(usize, @intCast(c.self.tw)));
                    const ty: i32 = @intCast(i / @as(usize, @intCast(c.self.tw)));
                    c.results[i] = c.self.buildTile(c.gpa, tx, ty);
                }
            }
        };
        const ctx: Ctx = .{ .self = self, .gpa = gpa, .results = results };
        if (pool) |p| p.parallelFor(n, 1, ctx, Ctx.run) else ctx.run(0, n, 0);
        // 按顺序加；出错时剩下的数据都放掉
        var added: usize = 0;
        var first_err: ?Error = null;
        for (results) |r| {
            const data = (r catch |err| {
                if (first_err == null) first_err = err;
                continue;
            }) orelse continue;
            if (first_err != null) {
                gpa.free(data);
                continue;
            }
            _ = nav.addTile(data, true, 0) catch |err| {
                gpa.free(data);
                first_err = err;
                continue;
            };
            added += 1;
        }
        if (first_err) |err| return err;
        return added;
    }
};

test "按瓦片建：桶里的三角形就是和瓦片相交的；串行和并行建出的网格逐字节一样" {
    const gpa = std.testing.allocator;
    // 40 × 40 的地面，切成 8 × 8 = 64 块；中间一个台子
    var mb: math.TriMesh.Builder = .{};
    defer mb.deinit(gpa);
    const n = 8;
    for (0..n + 1) |z| for (0..n + 1) |x| {
        _ = try mb.addVertex(gpa, .{ @floatFromInt(x * 5), 0, @floatFromInt(z * 5) });
    };
    for (0..n) |z| for (0..n) |x| {
        const a: u32 = @intCast(z * (n + 1) + x);
        try mb.addTriangle(gpa, .{ a, a + n + 1, a + 1 }, null);
        try mb.addTriangle(gpa, .{ a + 1, a + n + 1, a + n + 2 }, null);
    };
    const base: u32 = @intCast(mb.vertices.items.len);
    for ([_]Vec3d{ .{ 15, 2, 15 }, .{ 25, 2, 15 }, .{ 25, 2, 25 }, .{ 15, 2, 25 } }) |p| _ = try mb.addVertex(gpa, p);
    try mb.addTriangle(gpa, .{ base, base + 2, base + 1 }, null);
    try mb.addTriangle(gpa, .{ base, base + 3, base + 2 }, null);
    const mesh = mb.mesh();

    var build = try TiledBuild.init(gpa, mesh, .{});
    defer build.deinit();
    try std.testing.expectEqual(@as(i32, 5), build.tw);
    // 每个桶里正好是 xz 包围盒和瓦片（含边框）相交的三角形（逐个暴力比），按原顺序
    for (0..build.tileCount()) |i| {
        const b = build.tileBounds(@intCast(i % 5), @intCast(i / 5));
        var expected: std.ArrayList(u32) = .empty;
        defer expected.deinit(gpa);
        for (0..mesh.triangles.len) |t| {
            var lo: Vec3d = @splat(std.math.floatMax(f64));
            var hi: Vec3d = @splat(-std.math.floatMax(f64));
            for (mesh.corners(t)) |p| {
                lo = @min(lo, p);
                hi = @max(hi, p);
            }
            if (lo[0] > b[1][0] or hi[0] < b[0][0] or lo[2] > b[1][2] or hi[2] < b[0][2]) continue;
            try expected.append(gpa, @intCast(t));
        }
        try std.testing.expectEqualSlices(u32, expected.items, build.tile_tris[build.bucket_start[i]..build.bucket_start[i + 1]]);
    }

    var serial = try dt.NavMesh.init(gpa, build.navMeshParams(1));
    defer serial.deinit();
    const added = try build.buildAll(gpa, null, &serial);
    try std.testing.expect(added >= 20);

    const pool = try core.TaskPool.create(gpa, std.testing.io, .{ .workers = 3 });
    defer pool.destroy();
    var parallel = try dt.NavMesh.init(gpa, build.navMeshParams(1));
    defer parallel.deinit();
    try std.testing.expectEqual(added, try build.buildAll(gpa, pool, &parallel));
    for (serial.tiles, parallel.tiles) |*a, *b| try std.testing.expectEqualSlices(u8, a.data, b.data);
}
