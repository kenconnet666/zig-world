//! 对照层的公共部分：Recast 的 C 接口（和 oracle.cpp 的 rco_* 一一对应）、读演示网格、RecastDemo 的默认参数、
//! 瓦片的划分、Zig 版的 Recast 流程（和 rco_build 一步一步对应）、逐位比较的小工具。
const std = @import("std");
const nav = @import("navigation");
const rc = nav.recast;
const Allocator = std.mem.Allocator;

// ─── Recast 的 C 接口 ───

pub const Config = extern struct {
    bmin: [3]f32,
    bmax: [3]f32,
    width: c_int,
    height: c_int,
    border_size: c_int,
    cs: f32,
    ch: f32,
    walkable_slope_angle: f32,
    walkable_height: c_int,
    walkable_climb: c_int,
    walkable_radius: c_int,
    max_edge_len: c_int,
    max_simplification_error: f32,
    min_region_area: c_int,
    merge_region_area: c_int,
    max_verts_per_poly: c_int,
    detail_sample_dist: f32,
    detail_sample_max_error: f32,
    partition: c_int,
    median_filter: c_int,
};
pub const Result = opaque {};
pub const ChfView = extern struct { width: c_int, height: c_int, span_count: c_int, border_size: c_int, max_distance: c_int, max_regions: c_int, areas: [*]const u8, dist: ?[*]const u16 };
pub const ContourView = extern struct { verts: [*]const c_int, nverts: c_int, rverts: [*]const c_int, nrverts: c_int, reg: c_int, area: c_int };
pub const PmeshView = extern struct { verts: [*]const u16, polys: [*]const u16, regs: [*]const u16, flags: [*]const u16, areas: [*]const u8, nverts: c_int, npolys: c_int, maxpolys: c_int, nvp: c_int };
pub const DmeshView = extern struct { meshes: ?[*]const u32, verts: ?[*]const f32, tris: ?[*]const u8, nmeshes: c_int, nverts: c_int, ntris: c_int };
pub const LayerView = extern struct { bmin: [3]f32, bmax: [3]f32, width: c_int, height: c_int, minx: c_int, maxx: c_int, miny: c_int, maxy: c_int, hmin: c_int, hmax: c_int, heights: [*]const u8, areas: [*]const u8, cons: [*]const u8 };

pub extern fn rco_build(verts: [*]const f32, nverts: c_int, tris: [*]const c_int, ntris: c_int, cfg: *const Config) *Result;
pub extern fn rco_free(r: *Result) void;
pub extern fn rco_stage(r: *const Result) c_int;
pub extern fn rco_hf_spans(r: *const Result, out: ?[*]u32) c_int;
pub extern fn rco_chf(r: *const Result, v: *ChfView) void;
pub extern fn rco_chf_cells(r: *const Result, index: [*]u32, count: [*]u8) void;
pub extern fn rco_chf_spans(r: *const Result, y: [*]u16, reg: [*]u16, con: [*]u32, h: [*]u8) void;
pub extern fn rco_ncontours(r: *const Result) c_int;
pub extern fn rco_contour(r: *const Result, i: c_int, v: *ContourView) void;
pub extern fn rco_pmesh(r: *const Result, v: *PmeshView) void;
pub extern fn rco_dmesh(r: *const Result, v: *DmeshView) void;
pub extern fn rco_nlayers(r: *const Result) c_int;
pub extern fn rco_layer(r: *const Result, i: c_int, v: *LayerView) void;

pub fn n(x: c_int) usize {
    return @intCast(x);
}

// ─── 网格 ───

pub const Mesh = struct {
    verts: std.ArrayList(f32) = .empty,
    tris: std.ArrayList(i32) = .empty,

    pub fn deinit(m: *Mesh, gpa: Allocator) void {
        m.verts.deinit(gpa);
        m.tris.deinit(gpa);
    }
};

/// 读 OBJ 的顶点和面（多边形按扇形切三角形，和上游 rcMeshLoaderObj 一样）
pub fn loadObj(gpa: Allocator, text: []const u8) !Mesh {
    var m: Mesh = .{};
    errdefer m.deinit(gpa);
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        var it = std.mem.tokenizeAny(u8, line, " \t");
        const head = it.next() orelse continue;
        if (std.mem.eql(u8, head, "v")) {
            for (0..3) |_| try m.verts.append(gpa, try std.fmt.parseFloat(f32, it.next().?));
        } else if (std.mem.eql(u8, head, "f")) {
            var face: [32]i32 = undefined;
            var nf: usize = 0;
            while (it.next()) |tok| {
                const end = std.mem.indexOfScalar(u8, tok, '/') orelse tok.len;
                var vi = try std.fmt.parseInt(i32, tok[0..end], 10);
                const nv: i32 = @intCast(m.verts.items.len / 3);
                vi = if (vi < 0) vi + nv else vi - 1;
                face[nf] = vi;
                nf += 1;
            }
            for (2..nf) |i| try m.tris.appendSlice(gpa, &.{ face[0], face[i - 1], face[i] });
        }
    }
    return m;
}

pub const meshes = [_]struct { name: []const u8, text: []const u8 }{
    .{ .name = "dungeon", .text = @embedFile("dungeon.obj") },
    .{ .name = "nav_test", .text = @embedFile("nav_test.obj") },
    .{ .name = "undulating", .text = @embedFile("undulating.obj") },
};

pub const partition_names = [_][]const u8{ "分水岭", "单调", "分层" };

/// RecastDemo 的默认参数（人高 2、半径 0.6、台阶 0.9、坡 45°）
pub const agent_height: f32 = 2.0;
pub const agent_radius: f32 = 0.6;
pub const agent_climb: f32 = 0.9;

pub fn defaultConfig(bmin: [3]f32, bmax: [3]f32, partition: c_int) Config {
    const cs: f32 = 0.3;
    const ch: f32 = 0.2;
    const g = rc.calcGridSize(bmin, bmax, cs);
    return .{
        .bmin = bmin,
        .bmax = bmax,
        .width = g.x,
        .height = g.z,
        .border_size = 0,
        .cs = cs,
        .ch = ch,
        .walkable_slope_angle = 45,
        .walkable_height = @intFromFloat(@ceil(agent_height / ch)),
        .walkable_climb = @intFromFloat(@floor(agent_climb / ch)),
        .walkable_radius = @intFromFloat(@ceil(agent_radius / cs)),
        .max_edge_len = @intFromFloat(12.0 / cs),
        .max_simplification_error = 1.3,
        .min_region_area = 8 * 8,
        .merge_region_area = 20 * 20,
        .max_verts_per_poly = 6,
        .detail_sample_dist = cs * 6,
        .detail_sample_max_error = ch * 1,
        .partition = partition,
        .median_filter = 1,
    };
}

/// 按瓦片划分（和 Sample_TileMesh 一样：边框 = 半径 + 3，瓦片包围盒向外扩边框）
pub const Tiling = struct {
    bmin: [3]f32,
    base: Config,
    tile_size: i32,
    tw: i32,
    th: i32,

    pub fn init(bmin: [3]f32, bmax: [3]f32, partition: c_int, tile_size: i32) Tiling {
        var cfg = defaultConfig(bmin, bmax, partition);
        const g = rc.calcGridSize(bmin, bmax, cfg.cs);
        cfg.border_size = cfg.walkable_radius + 3;
        cfg.width = tile_size + cfg.border_size * 2;
        cfg.height = cfg.width;
        return .{ .bmin = bmin, .base = cfg, .tile_size = tile_size, .tw = @divTrunc(g.x + tile_size - 1, tile_size), .th = @divTrunc(g.z + tile_size - 1, tile_size) };
    }

    /// 瓦片的世界边长
    pub fn tileWorldSize(t: Tiling) f32 {
        return @as(f32, @floatFromInt(t.tile_size)) * t.base.cs;
    }

    pub fn config(t: Tiling, tx: i32, ty: i32) Config {
        var cfg = t.base;
        const tcs = t.tileWorldSize();
        const border_w = @as(f32, @floatFromInt(cfg.border_size)) * cfg.cs;
        cfg.bmin[0] = t.bmin[0] + @as(f32, @floatFromInt(tx)) * tcs - border_w;
        cfg.bmin[2] = t.bmin[2] + @as(f32, @floatFromInt(ty)) * tcs - border_w;
        cfg.bmax[0] = t.bmin[0] + @as(f32, @floatFromInt(tx + 1)) * tcs + border_w;
        cfg.bmax[2] = t.bmin[2] + @as(f32, @floatFromInt(ty + 1)) * tcs + border_w;
        return cfg;
    }
};

// ─── Zig 版的 Recast 流程（和 oracle.cpp 的 rco_build 一步一步对应） ───

pub const ZigResult = struct {
    hf: rc.Heightfield,
    chf: rc.CompactHeightfield,
    cset: rc.ContourSet,
    pmesh: rc.PolyMesh,
    dmesh: rc.PolyMeshDetail,
    lset: rc.HeightfieldLayerSet,

    pub fn deinit(r: *ZigResult, gpa: Allocator) void {
        r.hf.deinit(gpa);
        r.chf.deinit(gpa);
        r.cset.deinit(gpa);
        r.pmesh.deinit(gpa);
        r.dmesh.deinit(gpa);
        r.lset.deinit(gpa);
    }
};

pub fn zigBuild(gpa: Allocator, m: *const Mesh, cfg: Config) !ZigResult {
    var hf = try rc.Heightfield.init(gpa, cfg.width, cfg.height, cfg.bmin, cfg.bmax, cfg.cs, cfg.ch);
    errdefer hf.deinit(gpa);
    const areas = try gpa.alloc(u8, m.tris.items.len / 3);
    defer gpa.free(areas);
    @memset(areas, 0);
    rc.markWalkableTriangles(cfg.walkable_slope_angle, m.verts.items, m.tris.items, areas);
    try rc.rasterizeTriangles(gpa, m.verts.items, m.tris.items, areas, &hf, cfg.walkable_climb);
    rc.filterLowHangingWalkableObstacles(cfg.walkable_climb, &hf);
    rc.filterLedgeSpans(cfg.walkable_height, cfg.walkable_climb, &hf);
    rc.filterWalkableLowHeightSpans(cfg.walkable_height, &hf);

    var chf = try rc.CompactHeightfield.build(gpa, cfg.walkable_height, cfg.walkable_climb, &hf);
    errdefer chf.deinit(gpa);
    try rc.erodeWalkableArea(gpa, cfg.walkable_radius, &chf);
    if (cfg.median_filter != 0) try rc.medianFilterWalkableArea(gpa, &chf);
    switch (cfg.partition) {
        0 => {
            try rc.buildDistanceField(gpa, &chf);
            try rc.buildRegions(gpa, &chf, cfg.border_size, cfg.min_region_area, cfg.merge_region_area);
        },
        1 => try rc.buildRegionsMonotone(gpa, &chf, cfg.border_size, cfg.min_region_area, cfg.merge_region_area),
        else => try rc.buildLayerRegions(gpa, &chf, cfg.border_size, cfg.min_region_area),
    }
    var cset = try rc.buildContours(gpa, &chf, cfg.max_simplification_error, cfg.max_edge_len, rc.contour_tess_wall_edges);
    errdefer cset.deinit(gpa);
    var pmesh = try rc.buildPolyMesh(gpa, &cset, @intCast(cfg.max_verts_per_poly));
    errdefer pmesh.deinit(gpa);
    var dmesh = try rc.buildPolyMeshDetail(gpa, &pmesh, &chf, cfg.detail_sample_dist, cfg.detail_sample_max_error);
    errdefer dmesh.deinit(gpa);
    const lset = try rc.buildHeightfieldLayers(gpa, &chf, cfg.border_size, cfg.walkable_height);
    return .{ .hf = hf, .chf = chf, .cset = cset, .pmesh = pmesh, .dmesh = dmesh, .lset = lset };
}

// ─── 比较 ───

/// 两个数组逐个比（f32 按位比），不一样时打印第一处
pub fn same(comptime T: type, what: []const u8, zig: []const T, cpp: []const T) !void {
    if (zig.len != cpp.len) {
        std.debug.print("{s}：长度不同 Zig {d} / C++ {d}\n", .{ what, zig.len, cpp.len });
        return error.Mismatch;
    }
    for (zig, cpp, 0..) |a, b, i| {
        const eq = if (T == f32) @as(u32, @bitCast(a)) == @as(u32, @bitCast(b)) else a == b;
        if (!eq) {
            std.debug.print("{s}[{d}]：Zig {any} / C++ {any}\n", .{ what, i, a, b });
            return error.Mismatch;
        }
    }
}

pub fn sameValue(what: []const u8, zig: anytype, cpp: @TypeOf(zig)) !void {
    const eq = if (@TypeOf(zig) == f32) @as(u32, @bitCast(zig)) == @as(u32, @bitCast(cpp)) else zig == cpp;
    if (!eq) {
        std.debug.print("{s}：Zig {any} / C++ {any}\n", .{ what, zig, cpp });
        return error.Mismatch;
    }
}
