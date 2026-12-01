//! 对照测试：同一个网格、同样的参数，C++ 版 Recast（recast.cpp 包装）和 Zig 版各跑一遍整个流程，
//! 每一步的结果逐位比（f32 也是：两边都不合并乘加）。网格是上游 RecastDemo 的三个示例。
//! 移植完成后和 C++ 版一起删（docs/design/navigation.md）。
const std = @import("std");
const nav = @import("navigation");
const rc = nav.recast;
const testing = std.testing;
const Allocator = std.mem.Allocator;

// ─── C 接口（和 recast.cpp 一一对应） ───

const Config = extern struct {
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
const Result = opaque {};
const ChfView = extern struct { width: c_int, height: c_int, span_count: c_int, border_size: c_int, max_distance: c_int, max_regions: c_int, areas: [*]const u8, dist: ?[*]const u16 };
const ContourView = extern struct { verts: [*]const c_int, nverts: c_int, rverts: [*]const c_int, nrverts: c_int, reg: c_int, area: c_int };
const PmeshView = extern struct { verts: [*]const u16, polys: [*]const u16, regs: [*]const u16, flags: [*]const u16, areas: [*]const u8, nverts: c_int, npolys: c_int, maxpolys: c_int, nvp: c_int };
const DmeshView = extern struct { meshes: ?[*]const u32, verts: ?[*]const f32, tris: ?[*]const u8, nmeshes: c_int, nverts: c_int, ntris: c_int };
const LayerView = extern struct { bmin: [3]f32, bmax: [3]f32, width: c_int, height: c_int, minx: c_int, maxx: c_int, miny: c_int, maxy: c_int, hmin: c_int, hmax: c_int, heights: [*]const u8, areas: [*]const u8, cons: [*]const u8 };

extern fn rco_build(verts: [*]const f32, nverts: c_int, tris: [*]const c_int, ntris: c_int, cfg: *const Config) *Result;
extern fn rco_free(r: *Result) void;
extern fn rco_stage(r: *const Result) c_int;
extern fn rco_hf_spans(r: *const Result, out: ?[*]u32) c_int;
extern fn rco_chf(r: *const Result, v: *ChfView) void;
extern fn rco_chf_cells(r: *const Result, index: [*]u32, count: [*]u8) void;
extern fn rco_chf_spans(r: *const Result, y: [*]u16, reg: [*]u16, con: [*]u32, h: [*]u8) void;
extern fn rco_ncontours(r: *const Result) c_int;
extern fn rco_contour(r: *const Result, i: c_int, v: *ContourView) void;
extern fn rco_pmesh(r: *const Result, v: *PmeshView) void;
extern fn rco_dmesh(r: *const Result, v: *DmeshView) void;
extern fn rco_nlayers(r: *const Result) c_int;
extern fn rco_layer(r: *const Result, i: c_int, v: *LayerView) void;

fn n(x: c_int) usize {
    return @intCast(x);
}

// ─── 网格 ───

const Mesh = struct {
    verts: std.ArrayList(f32) = .empty,
    tris: std.ArrayList(i32) = .empty,

    fn deinit(m: *Mesh, gpa: Allocator) void {
        m.verts.deinit(gpa);
        m.tris.deinit(gpa);
    }
};

/// 读 OBJ 的顶点和面（多边形按扇形切三角形，和上游 rcMeshLoaderObj 一样）
fn loadObj(gpa: Allocator, text: []const u8) !Mesh {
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

const meshes = [_]struct { name: []const u8, text: []const u8 }{
    .{ .name = "dungeon", .text = @embedFile("dungeon.obj") },
    .{ .name = "nav_test", .text = @embedFile("nav_test.obj") },
    .{ .name = "undulating", .text = @embedFile("undulating.obj") },
};

/// RecastDemo 的默认参数（人高 2、半径 0.6、台阶 0.9、坡 45°）
fn defaultConfig(bmin: [3]f32, bmax: [3]f32, partition: c_int) Config {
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
        .walkable_height = @intFromFloat(@ceil(2.0 / ch)),
        .walkable_climb = @intFromFloat(@floor(0.9 / ch)),
        .walkable_radius = @intFromFloat(@ceil(0.6 / cs)),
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

// ─── Zig 版的流程（和 recast.cpp 的 rco_build 一步一步对应） ───

const ZigResult = struct {
    hf: rc.Heightfield,
    chf: rc.CompactHeightfield,
    cset: rc.ContourSet,
    pmesh: rc.PolyMesh,
    dmesh: rc.PolyMeshDetail,
    lset: rc.HeightfieldLayerSet,

    fn deinit(r: *ZigResult, gpa: Allocator) void {
        r.hf.deinit(gpa);
        r.chf.deinit(gpa);
        r.cset.deinit(gpa);
        r.pmesh.deinit(gpa);
        r.dmesh.deinit(gpa);
        r.lset.deinit(gpa);
    }
};

fn zigBuild(gpa: Allocator, m: *const Mesh, cfg: Config) !ZigResult {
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
fn same(comptime T: type, what: []const u8, zig: []const T, cpp: []const T) !void {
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

fn sameValue(what: []const u8, zig: anytype, cpp: @TypeOf(zig)) !void {
    if (zig != cpp) {
        std.debug.print("{s}：Zig {any} / C++ {any}\n", .{ what, zig, cpp });
        return error.Mismatch;
    }
}

fn compareAll(gpa: Allocator, z: *const ZigResult, c: *const Result) !void {
    try sameValue("做到的步骤", rco_stage(c), 6);
    // 实心高度场
    {
        const cn = n(rco_hf_spans(c, null));
        const cbuf = try gpa.alloc(u32, cn * 4);
        defer gpa.free(cbuf);
        _ = rco_hf_spans(c, cbuf.ptr);
        var zbuf: std.ArrayList(u32) = .empty;
        defer zbuf.deinit(gpa);
        for (z.hf.spans, 0..) |first, i| {
            var s = first;
            while (s) |sp| : (s = sp.next) try zbuf.appendSlice(gpa, &.{ @intCast(i), sp.smin, sp.smax, sp.area });
        }
        try same(u32, "高度场区间（列, smin, smax, area）", zbuf.items, cbuf);
    }
    // 紧凑高度场
    {
        var v: ChfView = undefined;
        rco_chf(c, &v);
        const chf = &z.chf;
        try sameValue("chf.width", chf.width, v.width);
        try sameValue("chf.height", chf.height, v.height);
        try sameValue("chf.span_count", chf.span_count, v.span_count);
        try sameValue("chf.border_size", chf.border_size, v.border_size);
        try sameValue("chf.max_distance", @as(c_int, chf.max_distance), v.max_distance);
        try sameValue("chf.max_regions", @as(c_int, chf.max_regions), v.max_regions);
        const ncell = n(v.width * v.height);
        const nspan = n(v.span_count);
        const index = try gpa.alloc(u32, ncell);
        defer gpa.free(index);
        const count = try gpa.alloc(u8, ncell);
        defer gpa.free(count);
        rco_chf_cells(c, index.ptr, count.ptr);
        const y = try gpa.alloc(u16, nspan);
        defer gpa.free(y);
        const reg = try gpa.alloc(u16, nspan);
        defer gpa.free(reg);
        const con = try gpa.alloc(u32, nspan);
        defer gpa.free(con);
        const h = try gpa.alloc(u8, nspan);
        defer gpa.free(h);
        rco_chf_spans(c, y.ptr, reg.ptr, con.ptr, h.ptr);
        for (chf.cells, 0..) |cell, i| {
            try sameValue("chf.cells.index", cell.index, index[i]);
            try sameValue("chf.cells.count", cell.count, count[i]);
        }
        for (chf.spans, 0..) |s, i| {
            try sameValue("chf.spans.y", s.y, y[i]);
            try sameValue("chf.spans.con", s.con, con[i]);
            try sameValue("chf.spans.h", s.h, h[i]);
        }
        try same(u8, "chf.areas", chf.areas, v.areas[0..nspan]);
        if (v.dist) |d| try same(u16, "chf.dist", chf.dist, d[0..nspan]);
        for (chf.spans, 0..) |s, i| {
            if (s.reg != reg[i]) {
                std.debug.print("chf.spans.reg[{d}]：Zig {d} / C++ {d}\n", .{ i, s.reg, reg[i] });
                return error.Mismatch;
            }
        }
    }
    // 轮廓
    {
        try sameValue("轮廓数", z.cset.conts.items.len, n(rco_ncontours(c)));
        for (z.cset.conts.items, 0..) |zc, i| {
            var v: ContourView = undefined;
            rco_contour(c, @intCast(i), &v);
            try sameValue("轮廓.reg", @as(c_int, zc.reg), v.reg);
            try sameValue("轮廓.area", @as(c_int, zc.area), v.area);
            try same(i32, "轮廓.verts", zc.verts, v.verts[0 .. n(v.nverts) * 4]);
            try same(i32, "轮廓.rverts", zc.rverts, v.rverts[0 .. n(v.nrverts) * 4]);
        }
    }
    // 多边形网格
    {
        var v: PmeshView = undefined;
        rco_pmesh(c, &v);
        const m = &z.pmesh;
        try sameValue("pmesh.nverts", m.nverts, n(v.nverts));
        try sameValue("pmesh.npolys", m.npolys, n(v.npolys));
        try sameValue("pmesh.maxpolys", m.maxpolys, n(v.maxpolys));
        try sameValue("pmesh.nvp", m.nvp, n(v.nvp));
        try same(u16, "pmesh.verts", m.verts[0 .. m.nverts * 3], v.verts[0 .. m.nverts * 3]);
        try same(u16, "pmesh.polys", m.polys[0 .. m.npolys * 2 * m.nvp], v.polys[0 .. m.npolys * 2 * m.nvp]);
        try same(u16, "pmesh.regs", m.regs[0..m.npolys], v.regs[0..m.npolys]);
        try same(u8, "pmesh.areas", m.areas[0..m.npolys], v.areas[0..m.npolys]);
        try same(u16, "pmesh.flags", m.flags[0..m.npolys], v.flags[0..m.npolys]);
    }
    // 细节网格
    {
        var v: DmeshView = undefined;
        rco_dmesh(c, &v);
        const d = &z.dmesh;
        try sameValue("dmesh.nmeshes", d.nmeshes(), n(v.nmeshes));
        try sameValue("dmesh.nverts", d.nverts(), n(v.nverts));
        try sameValue("dmesh.ntris", d.ntris(), n(v.ntris));
        if (v.nmeshes > 0) {
            try same(u32, "dmesh.meshes", d.meshes, v.meshes.?[0 .. d.meshes.len]);
            try same(f32, "dmesh.verts", d.verts, v.verts.?[0..d.verts.len]);
            try same(u8, "dmesh.tris", d.tris, v.tris.?[0..d.tris.len]);
        }
    }
    // 分层
    {
        try sameValue("层数", z.lset.layers.len, n(rco_nlayers(c)));
        for (z.lset.layers, 0..) |l, i| {
            var v: LayerView = undefined;
            rco_layer(c, @intCast(i), &v);
            try same(f32, "层.bmin", &l.bmin, &v.bmin);
            try same(f32, "层.bmax", &l.bmax, &v.bmax);
            try same(i32, "层的整数字段", &.{ l.width, l.height, l.minx, l.maxx, l.miny, l.maxy, l.hmin, l.hmax }, &.{ v.width, v.height, v.minx, v.maxx, v.miny, v.maxy, v.hmin, v.hmax });
            const gs = n(v.width * v.height);
            try same(u8, "层.heights", l.heights, v.heights[0..gs]);
            try same(u8, "层.areas", l.areas, v.areas[0..gs]);
            try same(u8, "层.cons", l.cons, v.cons[0..gs]);
        }
    }
}

fn runCase(gpa: Allocator, m: *const Mesh, cfg: Config, label: []const u8) !void {
    const c = rco_build(m.verts.items.ptr, @intCast(m.verts.items.len / 3), m.tris.items.ptr, @intCast(m.tris.items.len / 3), &cfg);
    defer rco_free(c);
    var z = try zigBuild(gpa, m, cfg);
    defer z.deinit(gpa);
    compareAll(gpa, &z, c) catch |err| {
        std.debug.print("不一致：{s}\n", .{label});
        return err;
    };
}

const partition_names = [_][]const u8{ "分水岭", "单调", "分层" };

test "整个网格：三个示例 × 三种分区和 C++ 版逐位一致" {
    const gpa = testing.allocator;
    for (meshes) |entry| {
        var m = try loadObj(gpa, entry.text);
        defer m.deinit(gpa);
        const b = rc.calcBounds(m.verts.items);
        for (0..3) |p| {
            var label_buf: [64]u8 = undefined;
            const label = try std.fmt.bufPrint(&label_buf, "{s} {s}", .{ entry.name, partition_names[p] });
            try runCase(gpa, &m, defaultConfig(b.bmin, b.bmax, @intCast(p)), label);
        }
    }
}

test "分块：每个瓦片（带边框）和 C++ 版逐位一致" {
    const gpa = testing.allocator;
    const tile_size = 32;
    for (meshes) |entry| {
        var m = try loadObj(gpa, entry.text);
        defer m.deinit(gpa);
        const b = rc.calcBounds(m.verts.items);
        for (0..3) |p| {
            var cfg = defaultConfig(b.bmin, b.bmax, @intCast(p));
            const g = rc.calcGridSize(b.bmin, b.bmax, cfg.cs);
            const tw = @divTrunc(g.x + tile_size - 1, tile_size);
            const th = @divTrunc(g.z + tile_size - 1, tile_size);
            // 和 Sample_TileMesh 一样：边框 = 半径 + 3，瓦片包围盒向外扩边框
            cfg.border_size = cfg.walkable_radius + 3;
            cfg.width = tile_size + cfg.border_size * 2;
            cfg.height = cfg.width;
            const tcs = @as(f32, tile_size) * cfg.cs;
            const border_w = @as(f32, @floatFromInt(cfg.border_size)) * cfg.cs;
            var ty: i32 = 0;
            while (ty < th) : (ty += 1) {
                var tx: i32 = 0;
                while (tx < tw) : (tx += 1) {
                    cfg.bmin[0] = b.bmin[0] + @as(f32, @floatFromInt(tx)) * tcs - border_w;
                    cfg.bmin[2] = b.bmin[2] + @as(f32, @floatFromInt(ty)) * tcs - border_w;
                    cfg.bmax[0] = b.bmin[0] + @as(f32, @floatFromInt(tx + 1)) * tcs + border_w;
                    cfg.bmax[2] = b.bmin[2] + @as(f32, @floatFromInt(ty + 1)) * tcs + border_w;
                    var label_buf: [64]u8 = undefined;
                    const label = try std.fmt.bufPrint(&label_buf, "{s} {s} 瓦片 ({d},{d})", .{ entry.name, partition_names[p], tx, ty });
                    try runCase(gpa, &m, cfg, label);
                }
            }
        }
    }
}
