//! Detour 的对照：三个演示网格按瓦片建（两边的 Recast 结果已经逐位一致），C++ 版（oracle.cpp 的 rcd_*）和 Zig 版
//! 各自建瓦片数据、加进多瓦片网格、跑各种查询，逐位比：
//! - 瓦片数据（建好时，和全部瓦片连好之后的连接、离网连接挪过的端点）；去掉一个瓦片再加回来也比；
//! - 查询：同一个随机数序列（LCG）选的随机点上，找最近多边形、A* 找路、拉直路径（三种选项）、射线、沿表面移动、
//!   按圆 / 凸多边形的 Dijkstra 和由它取路径、局部邻域、到墙的距离、墙段、最近点 / 边界点 / 高度、范围查询、
//!   圆内随机点、分片找路（普通和任意角度）。
//! 离网连接：从网格朝上的三角形里挑几对中心点连起来（一半双向）。
const std = @import("std");
const nav = @import("navigation");
const c = @import("common.zig");
const rc = nav.recast;
const dt = nav.detour;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const V3 = dt.V3;
const n = c.n;
const same = c.same;
const sameValue = c.sameValue;

// ─── C 接口（和 oracle.cpp 的 rcd_* 一一对应） ───

pub const TileParams = extern struct {
    tile_x: c_int,
    tile_y: c_int,
    walkable_height: f32,
    walkable_radius: f32,
    walkable_climb: f32,
    off_verts: [*]const f32,
    off_rad: [*]const f32,
    off_flags: [*]const u16,
    off_areas: [*]const u8,
    off_dir: [*]const u8,
    off_user_id: [*]const u32,
    off_count: c_int,
};
pub const CNav = opaque {};
pub const CQuery = opaque {};
const Status = u32;

pub extern fn rcd_create_tile(r: *const c.Result, p: *const TileParams, data: *?[*]u8, size: *c_int) c_int;
pub extern fn rcd_free_data(data: [*]u8) void;
pub extern fn rcd_tile_from_tris(verts: [*]const f32, nverts: c_int, tris: [*]const i32, ntris: c_int, cfg: *const c.Config, p: *const TileParams, data: *?[*]u8, size: *c_int) c_int;
pub extern fn rcd_navmesh_new(orig: *const V3, tile_width: f32, tile_height: f32, max_tiles: c_int, max_polys: c_int) ?*CNav;
pub extern fn rcd_navmesh_free(nav: *CNav) void;
pub extern fn rcd_add_tile(nav: *CNav, data: [*]u8, size: c_int) u32;
pub extern fn rcd_remove_tile(nav: *CNav, ref: u32) Status;
pub extern fn rcd_tile_data(nav: *const CNav, i: c_int, size: *c_int) ?[*]const u8;
pub extern fn rcd_tile_ref_at(nav: *const CNav, x: c_int, y: c_int) u32;
pub extern fn rcd_seed(s: u32) void;
pub extern fn rcd_query_new(nav: *const CNav, max_nodes: c_int) ?*CQuery;
pub extern fn rcd_query_free(q: *CQuery) void;
pub extern fn rcd_random(q: *CQuery, ref: *u32, pt: *V3) Status;
pub extern fn rcd_random_circle(q: *CQuery, start: u32, center: *const V3, r: f32, ref: *u32, pt: *V3) Status;
pub extern fn rcd_nearest(q: *CQuery, center: *const V3, ext: *const V3, ref: *u32, pt: *V3, over: *c_int) Status;
pub extern fn rcd_query_polys(q: *CQuery, center: *const V3, ext: *const V3, polys: [*]u32, count: *c_int, max: c_int) Status;
pub extern fn rcd_closest(q: *CQuery, ref: u32, pos: *const V3, out: *V3, over: *c_int) Status;
pub extern fn rcd_boundary(q: *CQuery, ref: u32, pos: *const V3, out: *V3) Status;
pub extern fn rcd_height(q: *CQuery, ref: u32, pos: *const V3, h: *f32) Status;
pub extern fn rcd_find_path(q: *CQuery, s: u32, e: u32, sp: *const V3, ep: *const V3, path: [*]u32, count: *c_int, max: c_int) Status;
pub extern fn rcd_straight(q: *CQuery, sp: *const V3, ep: *const V3, path: [*]const u32, np: c_int, pts: [*]V3, flags: [*]u8, refs: [*]u32, count: *c_int, max: c_int, options: c_int) Status;
pub extern fn rcd_raycast(q: *CQuery, ref: u32, s: *const V3, e: *const V3, options: u32, path: [*]u32, max_path: c_int, prev: u32, t: *f32, normal: *V3, edge: *c_int, count: *c_int, cost: *f32) Status;
pub extern fn rcd_move(q: *CQuery, ref: u32, s: *const V3, e: *const V3, result: *V3, visited: [*]u32, count: *c_int, max: c_int) Status;
pub extern fn rcd_around_circle(q: *CQuery, ref: u32, center: *const V3, r: f32, refs: [*]u32, parents: [*]u32, costs: [*]f32, count: *c_int, max: c_int) Status;
pub extern fn rcd_around_shape(q: *CQuery, ref: u32, verts: [*]const f32, nverts: c_int, refs: [*]u32, parents: [*]u32, costs: [*]f32, count: *c_int, max: c_int) Status;
pub extern fn rcd_dijkstra_path(q: *CQuery, end: u32, path: [*]u32, count: *c_int, max: c_int) Status;
pub extern fn rcd_local(q: *CQuery, ref: u32, center: *const V3, r: f32, refs: [*]u32, parents: [*]u32, count: *c_int, max: c_int) Status;
pub extern fn rcd_wall_dist(q: *CQuery, ref: u32, center: *const V3, r: f32, dist: *f32, pos: *V3, normal: *V3) Status;
pub extern fn rcd_wall_segs(q: *CQuery, ref: u32, segs: [*][2]V3, refs: [*]u32, count: *c_int, max: c_int) Status;
pub extern fn rcd_sliced(q: *CQuery, s: u32, e: u32, sp: *const V3, ep: *const V3, options: u32, iters: c_int, path: [*]u32, count: *c_int, max: c_int, updates: *c_int) Status;

const st_failure: Status = 1 << 31;
const st_success: Status = 1 << 30;
const st_buffer_too_small: Status = 1 << 4;
const st_out_of_nodes: Status = 1 << 5;
const st_partial_result: Status = 1 << 6;

fn failed(s: Status) bool {
    return s & st_failure != 0;
}

/// 两边的状态一样：C++ 失败对应 Zig 的错误，成功时细节位一样
fn sameStatus(what: []const u8, zig: anytype, s: Status) !void {
    const ok = if (zig) |_| true else |_| false;
    if (ok == failed(s)) {
        std.debug.print("{s}：Zig {s} / C++ 状态 0x{x}\n", .{ what, if (ok) "成功" else "失败", s });
        return error.Mismatch;
    }
}

fn sameDetail(what: []const u8, d: dt.Detail, s: Status) !void {
    try sameValue(what, d.buffer_too_small, s & st_buffer_too_small != 0);
    try sameValue(what, d.out_of_nodes, s & st_out_of_nodes != 0);
    try sameValue(what, d.partial_result, s & st_partial_result != 0);
}

pub fn sameV3(what: []const u8, a: V3, b: V3) !void {
    try same(f32, what, &a, &b);
}

/// 测试用的随机数（LCG，和 oracle.cpp 的 frand 同一个序列）
pub const Lcg = struct {
    state: u32,
    pub fn next(r: *Lcg) f32 {
        r.state = r.state *% 1664525 +% 1013904223;
        return @as(f32, @floatFromInt(r.state >> 8)) / 16777216.0;
    }
};

// ─── 离网连接 ───

pub const OffMesh = struct {
    verts: std.ArrayList(f32) = .empty,
    rad: std.ArrayList(f32) = .empty,
    flags: std.ArrayList(u16) = .empty,
    areas: std.ArrayList(u8) = .empty,
    dir: std.ArrayList(u8) = .empty,
    user_id: std.ArrayList(u32) = .empty,

    pub fn deinit(o: *OffMesh, gpa: Allocator) void {
        o.verts.deinit(gpa);
        o.rad.deinit(gpa);
        o.flags.deinit(gpa);
        o.areas.deinit(gpa);
        o.dir.deinit(gpa);
        o.user_id.deinit(gpa);
    }

    /// 朝上的三角形中心两两挑几对（距离 2～12）连起来，一半双向
    pub fn pick(gpa: Allocator, m: *const c.Mesh) !OffMesh {
        var o: OffMesh = .{};
        errdefer o.deinit(gpa);
        var centers: std.ArrayList(V3) = .empty;
        defer centers.deinit(gpa);
        const v = m.verts.items;
        var t: usize = 0;
        while (t < m.tris.items.len) : (t += 3) {
            const a = dt.common.vert(v, @intCast(m.tris.items[t]));
            const b = dt.common.vert(v, @intCast(m.tris.items[t + 1]));
            const cc = dt.common.vert(v, @intCast(m.tris.items[t + 2]));
            const nrm = dt.common.vnormalize(dt.common.vcross(dt.common.vsub(b, a), dt.common.vsub(cc, a)));
            if (nrm[1] > 0.9) try centers.append(gpa, dt.common.vscale(dt.common.vadd(dt.common.vadd(a, b), cc), 1.0 / 3.0));
        }
        const stride = @max(1, centers.items.len / 16);
        var i: usize = 0;
        var k: u32 = 0;
        while (i < centers.items.len and k < 6) : (i += stride) {
            for (centers.items[i + 1 ..]) |q| {
                const d = dt.common.vdist(centers.items[i], q);
                if (d < 2 or d > 12) continue;
                try o.verts.appendSlice(gpa, &centers.items[i]);
                try o.verts.appendSlice(gpa, &q);
                try o.rad.append(gpa, c.agent_radius);
                try o.flags.append(gpa, 1);
                try o.areas.append(gpa, 5);
                try o.dir.append(gpa, if (k % 2 == 0) dt.offmesh_con_bidir else 0);
                try o.user_id.append(gpa, 1000 + k);
                k += 1;
                break;
            }
        }
        return o;
    }
};

// ─── 两边的网格 ───

pub const Pair = struct {
    cnav: *CNav,
    znav: dt.NavMesh,
    /// 加进去的瓦片的格子
    tiles: std.ArrayList([2]i32) = .empty,

    pub fn deinit(p: *Pair, gpa: Allocator) void {
        rcd_navmesh_free(p.cnav);
        p.znav.deinit();
        p.tiles.deinit(gpa);
    }
};

/// 瓦片数据逐字节比（BV 树单独说，划分时的排序上游不稳定）
fn sameTileData(what: []const u8, zig: []const u8, cpp: []const u8) !void {
    if (std.mem.eql(u8, zig, cpp)) return;
    if (zig.len != cpp.len) {
        std.debug.print("{s}：瓦片数据长度不同 Zig {d} / C++ {d}\n", .{ what, zig.len, cpp.len });
        return error.Mismatch;
    }
    const header: *const dt.MeshHeader = @ptrCast(@alignCast(zig.ptr));
    const l = dt.DataLayout.of(header.*);
    const first = std.mem.indexOfDiff(u8, zig, cpp).?;
    var off: usize = 0;
    const names = [_][]const u8{ "头", "顶点", "多边形", "连接", "细节子网格", "细节顶点", "细节三角形", "BV 树", "离网连接" };
    const sizes = [_]usize{ l.header, l.verts, l.polys, l.links, l.detail_meshes, l.detail_verts, l.detail_tris, l.bv_tree, l.off_mesh_cons };
    for (names, sizes) |nm, sz| {
        if (first < off + sz) {
            std.debug.print("{s}：瓦片数据在「{s}」段第 {d} 字节不同（Zig 0x{x} / C++ 0x{x}）\n", .{ what, nm, first - off, zig[first], cpp[first] });
            break;
        }
        off += sz;
    }
    return error.Mismatch;
}

pub fn buildPair(gpa: Allocator, m: *const c.Mesh, off: *const OffMesh) !Pair {
    const b = rc.calcBounds(m.verts.items);
    const tiling = c.Tiling.init(b.bmin, b.bmax, 0, 32);
    // 编号的位数（和 Sample_TileMesh 一样）
    const tile_bits: u32 = @min(dt.common.ilog2(dt.common.nextPow2(@intCast(tiling.tw * tiling.th))), 14);
    const poly_bits = 22 - tile_bits;
    const max_tiles = @as(u32, 1) << @intCast(tile_bits);
    const max_polys = @as(u32, 1) << @intCast(poly_bits);
    const tcs = tiling.tileWorldSize();
    var pair: Pair = .{
        .cnav = rcd_navmesh_new(&b.bmin, tcs, tcs, @intCast(max_tiles), @intCast(max_polys)).?,
        .znav = try dt.NavMesh.init(gpa, .{ .orig = b.bmin, .tile_width = tcs, .tile_height = tcs, .max_tiles = max_tiles, .max_polys = max_polys }),
    };
    errdefer pair.deinit(gpa);
    const tp_base: TileParams = .{
        .tile_x = 0,
        .tile_y = 0,
        .walkable_height = c.agent_height,
        .walkable_radius = c.agent_radius,
        .walkable_climb = c.agent_climb,
        .off_verts = off.verts.items.ptr,
        .off_rad = off.rad.items.ptr,
        .off_flags = off.flags.items.ptr,
        .off_areas = off.areas.items.ptr,
        .off_dir = off.dir.items.ptr,
        .off_user_id = off.user_id.items.ptr,
        .off_count = @intCast(off.rad.items.len),
    };
    var ty: i32 = 0;
    while (ty < tiling.th) : (ty += 1) {
        var tx: i32 = 0;
        while (tx < tiling.tw) : (tx += 1) {
            const cfg = tiling.config(tx, ty);
            const cr = c.rco_build(m.verts.items.ptr, @intCast(m.verts.items.len / 3), m.tris.items.ptr, @intCast(m.tris.items.len / 3), &cfg);
            defer c.rco_free(cr);
            var z = try c.zigBuild(gpa, m, cfg);
            defer z.deinit(gpa);
            var tp = tp_base;
            tp.tile_x = tx;
            tp.tile_y = ty;
            var cdata: ?[*]u8 = null;
            var csize: c_int = 0;
            const cok = rcd_create_tile(cr, &tp, &cdata, &csize) != 0;
            const flags = try gpa.alloc(u16, z.pmesh.npolys);
            defer gpa.free(flags);
            @memset(flags, 1);
            const pm = &z.pmesh;
            const zdata = dt.createNavMeshData(gpa, .{
                .verts = pm.verts[0 .. pm.nverts * 3],
                .polys = pm.polys[0 .. pm.npolys * 2 * pm.nvp],
                .poly_flags = flags,
                .poly_areas = pm.areas[0..pm.npolys],
                .nvp = pm.nvp,
                .detail_meshes = z.dmesh.meshes,
                .detail_verts = z.dmesh.verts,
                .detail_tris = z.dmesh.tris,
                .off_mesh_con_verts = off.verts.items,
                .off_mesh_con_rad = off.rad.items,
                .off_mesh_con_flags = off.flags.items,
                .off_mesh_con_areas = off.areas.items,
                .off_mesh_con_dir = off.dir.items,
                .off_mesh_con_user_id = off.user_id.items,
                .tile_x = tx,
                .tile_y = ty,
                .bmin = pm.bmin,
                .bmax = pm.bmax,
                .walkable_height = c.agent_height,
                .walkable_radius = c.agent_radius,
                .walkable_climb = c.agent_climb,
                .cs = pm.cs,
                .ch = pm.ch,
            }) catch |err| {
                if (err != error.InvalidParam or cok) return err;
                continue; // 两边都建不出（瓦片里没有多边形）
            };
            if (!cok) {
                gpa.free(zdata);
                std.debug.print("瓦片 ({d},{d})：Zig 建出了数据、C++ 没有\n", .{ tx, ty });
                return error.Mismatch;
            }
            sameTileData("新建的瓦片数据", zdata, cdata.?[0..n(csize)]) catch |err| {
                std.debug.print("瓦片 ({d},{d})\n", .{ tx, ty });
                gpa.free(zdata);
                rcd_free_data(cdata.?);
                return err;
            };
            const cref = rcd_add_tile(pair.cnav, cdata.?, csize);
            const zref = try pair.znav.addTile(zdata, true, 0);
            try sameValue("瓦片编号", zref, cref);
            try pair.tiles.append(gpa, .{ tx, ty });
        }
    }
    return pair;
}

/// 两边网格里每个瓦片的数据（含连接）一样
pub fn sameNavMesh(what: []const u8, p: *const Pair) !void {
    for (p.znav.tiles, 0..) |*t, i| {
        var csize: c_int = 0;
        const cdata = rcd_tile_data(p.cnav, @intCast(i), &csize);
        if ((t.header == null) != (cdata == null)) {
            std.debug.print("{s}：瓦片 {d} 一边有一边没有\n", .{ what, i });
            return error.Mismatch;
        }
        if (cdata) |cd| sameTileData(what, t.data, cd[0..n(csize)]) catch |err| {
            std.debug.print("瓦片序号 {d}\n", .{i});
            return err;
        };
    }
}

// ─── 查询 ───

const max_path = 256;

fn compareQueries(gpa: Allocator, p: *Pair, iterations: usize) !void {
    const cq = rcd_query_new(p.cnav, 2048).?;
    defer rcd_query_free(cq);
    var zq = try dt.Query.init(gpa, &p.znav, 2048);
    defer zq.deinit();
    const filter: dt.QueryFilter = .{};
    rcd_seed(12345);
    var rng: Lcg = .{ .state = 12345 };
    for (0..iterations) |iter| {
        compareOne(cq, &zq, &filter, &rng) catch |err| {
            std.debug.print("第 {d} 次查询不一致\n", .{iter});
            return err;
        };
    }
}

fn randomPoint(cq: *CQuery, zq: *dt.Query, filter: *const dt.QueryFilter, rng: *Lcg) !dt.RandomPoint {
    var cref: u32 = 0;
    var cpt: V3 = undefined;
    const cs = rcd_random(cq, &cref, &cpt);
    const z = zq.findRandomPoint(filter, rng);
    try sameStatus("随机点", z, cs);
    const zp = try z;
    try sameValue("随机点.ref", zp.ref, cref);
    try sameV3("随机点.pt", zp.pt, cpt);
    return zp;
}

fn compareOne(cq: *CQuery, zq: *dt.Query, filter: *const dt.QueryFilter, rng: *Lcg) !void {
    const a = try randomPoint(cq, zq, filter, rng);
    const b = try randomPoint(cq, zq, filter, rng);

    // 最近的多边形
    {
        const ext: V3 = .{ 2, 4, 2 };
        var cref: u32 = 0;
        var cpt: V3 = .{ 0, 0, 0 };
        var cover: c_int = 0;
        const cs = rcd_nearest(cq, &a.pt, &ext, &cref, &cpt, &cover);
        const z = zq.findNearestPoly(a.pt, ext, filter);
        try sameStatus("最近多边形", z, cs);
        const zn = try z;
        try sameValue("最近多边形.ref", zn.ref, cref);
        if (cref != 0) {
            try sameV3("最近多边形.pt", zn.pt, cpt);
            try sameValue("最近多边形.over", zn.over_poly, cover != 0);
        }
        var cpolys: [64]u32 = undefined;
        var zpolys: [64]dt.PolyRef = undefined;
        var ccount: c_int = 0;
        const qs = rcd_query_polys(cq, &a.pt, &.{ 3, 3, 3 }, &cpolys, &ccount, 64);
        const zr = try zq.queryPolygons(a.pt, .{ 3, 3, 3 }, filter, &zpolys);
        try same(u32, "范围查询", zpolys[0..zr.count], cpolys[0..n(ccount)]);
        try sameDetail("范围查询", zr.detail, qs);
    }

    // 点和高度
    {
        var cpt: V3 = undefined;
        var cover: c_int = 0;
        const cs = rcd_closest(cq, b.ref, &a.pt, &cpt, &cover);
        const z = zq.closestPointOnPoly(b.ref, a.pt);
        try sameStatus("最近点", z, cs);
        try sameV3("最近点", (try z).pt, cpt);
        try sameValue("最近点.over", (try z).over_poly, cover != 0);
        const bs = rcd_boundary(cq, b.ref, &a.pt, &cpt);
        const zb = zq.closestPointOnPolyBoundary(b.ref, a.pt);
        try sameStatus("边界点", zb, bs);
        try sameV3("边界点", try zb, cpt);
        var ch: f32 = 0;
        const hs = rcd_height(cq, a.ref, &a.pt, &ch);
        const zh = zq.polyHeight(a.ref, a.pt);
        try sameStatus("高度", zh, hs);
        if (zh) |h| try sameValue("高度", h, ch) else |_| {}
    }

    // A* 找路 + 拉直
    var cpath: [max_path]u32 = undefined;
    var zpath: [max_path]dt.PolyRef = undefined;
    var cpath_count: c_int = 0;
    {
        const cs = rcd_find_path(cq, a.ref, b.ref, &a.pt, &b.pt, &cpath, &cpath_count, max_path);
        const z = zq.findPath(a.ref, b.ref, a.pt, b.pt, filter, &zpath);
        try sameStatus("找路", z, cs);
        const zr = try z;
        try same(u32, "找路", zpath[0..zr.count], cpath[0..n(cpath_count)]);
        try sameDetail("找路", zr.detail, cs);
        for ([_]u32{ 0, dt.straightpath_area_crossings, dt.straightpath_all_crossings }) |opt| {
            var cpts: [64]V3 = undefined;
            var cflags: [64]u8 = undefined;
            var crefs: [64]u32 = undefined;
            var ccount: c_int = 0;
            var zpts: [64]V3 = undefined;
            var zflags: [64]u8 = undefined;
            var zrefs: [64]dt.PolyRef = undefined;
            const ss = rcd_straight(cq, &a.pt, &b.pt, &cpath, cpath_count, &cpts, &cflags, &crefs, &ccount, 64, @intCast(opt));
            const zs = zq.findStraightPath(a.pt, b.pt, zpath[0..zr.count], .{ .points = &zpts, .flags = &zflags, .refs = &zrefs }, opt);
            try sameStatus("拉直", zs, ss);
            const zsr = try zs;
            try sameValue("拉直.点数", zsr.count, n(ccount));
            for (0..zsr.count) |i| try sameV3("拉直.点", zpts[i], cpts[i]);
            try same(u8, "拉直.标志", zflags[0..zsr.count], cflags[0..zsr.count]);
            try same(u32, "拉直.多边形", zrefs[0..zsr.count], crefs[0..zsr.count]);
            try sameDetail("拉直", zsr.detail, ss);
        }
    }

    // 射线
    {
        var ct: f32 = 0;
        var cnormal: V3 = undefined;
        var cedge: c_int = 0;
        var ccount: c_int = 0;
        var ccost: f32 = 0;
        var crpath: [64]u32 = undefined;
        var zrpath: [64]dt.PolyRef = undefined;
        const cs = rcd_raycast(cq, a.ref, &a.pt, &b.pt, dt.raycast_use_costs, &crpath, 64, 0, &ct, &cnormal, &cedge, &ccount, &ccost);
        const z = zq.raycast(a.ref, a.pt, b.pt, filter, dt.raycast_use_costs, &zrpath, 0);
        try sameStatus("射线", z, cs);
        const zh = try z;
        try sameValue("射线.t", zh.t, ct);
        try same(u32, "射线.路径", zrpath[0..zh.path_count], crpath[0..n(ccount)]);
        try sameValue("射线.代价", zh.path_cost, ccost);
        try sameDetail("射线", zh.detail, cs);
        if (ct < 1) {
            try sameV3("射线.法线", zh.hit_normal, cnormal);
            try sameValue("射线.边", zh.hit_edge_index, cedge);
        }
    }

    // 沿表面移动（最多走 3 米）
    {
        var target = b.pt;
        const d = dt.common.vdist(a.pt, b.pt);
        if (d > 3) target = dt.common.vlerp(a.pt, b.pt, 3 / d);
        var cres: V3 = undefined;
        var cvisited: [16]u32 = undefined;
        var zvisited: [16]dt.PolyRef = undefined;
        var ccount: c_int = 0;
        const cs = rcd_move(cq, a.ref, &a.pt, &target, &cres, &cvisited, &ccount, 16);
        const z = zq.moveAlongSurface(a.ref, a.pt, target, filter, &zvisited);
        try sameStatus("移动", z, cs);
        const zm = try z;
        try sameV3("移动.位置", zm.pos, cres);
        try same(u32, "移动.经过", zvisited[0..zm.visited_count], cvisited[0..n(ccount)]);
        try sameDetail("移动", zm.detail, cs);
    }

    // Dijkstra 搜索
    {
        var crefs: [128]u32 = undefined;
        var cparents: [128]u32 = undefined;
        var ccosts: [128]f32 = undefined;
        var zrefs: [128]dt.PolyRef = undefined;
        var zparents: [128]dt.PolyRef = undefined;
        var zcosts: [128]f32 = undefined;
        var ccount: c_int = 0;
        const cs = rcd_around_circle(cq, a.ref, &a.pt, 6, &crefs, &cparents, &ccosts, &ccount, 128);
        const z = zq.findPolysAroundCircle(a.ref, a.pt, 6, filter, .{ .refs = &zrefs, .parents = &zparents, .costs = &zcosts, .max = 128 });
        try sameStatus("圆内搜索", z, cs);
        const zr = try z;
        try same(u32, "圆内搜索.refs", zrefs[0..zr.count], crefs[0..n(ccount)]);
        try same(u32, "圆内搜索.parents", zparents[0..zr.count], cparents[0..zr.count]);
        try same(f32, "圆内搜索.costs", zcosts[0..zr.count], ccosts[0..zr.count]);
        try sameDetail("圆内搜索", zr.detail, cs);
        if (zr.count > 0) {
            const last = zrefs[zr.count - 1];
            var dcount: c_int = 0;
            const ds = rcd_dijkstra_path(cq, last, &cpath, &dcount, max_path);
            const zd = zq.pathFromDijkstraSearch(last, &zpath);
            try sameStatus("Dijkstra 路径", zd, ds);
            try same(u32, "Dijkstra 路径", zpath[0..(try zd).count], cpath[0..n(dcount)]);
        }
        // 绕 a 的 2 米方形
        const shape = [_]f32{ a.pt[0] - 2, a.pt[1], a.pt[2] - 2, a.pt[0] - 2, a.pt[1], a.pt[2] + 2, a.pt[0] + 2, a.pt[1], a.pt[2] + 2, a.pt[0] + 2, a.pt[1], a.pt[2] - 2 };
        const ss = rcd_around_shape(cq, a.ref, &shape, 4, &crefs, &cparents, &ccosts, &ccount, 128);
        const zs = zq.findPolysAroundShape(a.ref, &shape, filter, .{ .refs = &zrefs, .parents = &zparents, .costs = &zcosts, .max = 128 });
        try sameStatus("形状内搜索", zs, ss);
        const zsr = try zs;
        try same(u32, "形状内搜索.refs", zrefs[0..zsr.count], crefs[0..n(ccount)]);
        try same(f32, "形状内搜索.costs", zcosts[0..zsr.count], ccosts[0..zsr.count]);
        // 局部邻域
        const ls = rcd_local(cq, a.ref, &a.pt, 3, &crefs, &cparents, &ccount, 32);
        const zl = zq.findLocalNeighbourhood(a.ref, a.pt, 3, filter, zrefs[0..32], &zparents);
        try sameStatus("局部邻域", zl, ls);
        const zlr = try zl;
        try same(u32, "局部邻域.refs", zrefs[0..zlr.count], crefs[0..n(ccount)]);
        try same(u32, "局部邻域.parents", zparents[0..zlr.count], cparents[0..zlr.count]);
        try sameDetail("局部邻域", zlr.detail, ls);
    }

    // 墙
    {
        var cdist: f32 = 0;
        var cpos: V3 = undefined;
        var cnormal: V3 = undefined;
        const cs = rcd_wall_dist(cq, a.ref, &a.pt, 5, &cdist, &cpos, &cnormal);
        const z = zq.findDistanceToWall(a.ref, a.pt, 5, filter);
        try sameStatus("到墙距离", z, cs);
        const zw = try z;
        try sameValue("到墙距离", zw.dist, cdist);
        if (cdist < 5) {
            try sameV3("到墙距离.点", zw.pos, cpos);
            try sameV3("到墙距离.法线", zw.normal, cnormal);
        }
        var csegs: [32][2]V3 = undefined;
        var crefs: [32]u32 = undefined;
        var zsegs: [32][2]V3 = undefined;
        var zrefs: [32]dt.PolyRef = undefined;
        var ccount: c_int = 0;
        const ws = rcd_wall_segs(cq, a.ref, &csegs, &crefs, &ccount, 32);
        const zs = zq.polyWallSegments(a.ref, filter, &zsegs, &zrefs);
        try sameStatus("墙段", zs, ws);
        const zsr = try zs;
        try sameValue("墙段数", zsr.count, n(ccount));
        for (0..zsr.count) |i| {
            try sameV3("墙段.a", zsegs[i][0], csegs[i][0]);
            try sameV3("墙段.b", zsegs[i][1], csegs[i][1]);
        }
        try same(u32, "墙段.refs", zrefs[0..zsr.count], crefs[0..zsr.count]);
    }

    // 圆内随机点
    {
        var cref: u32 = 0;
        var cpt: V3 = undefined;
        const cs = rcd_random_circle(cq, a.ref, &a.pt, 5, &cref, &cpt);
        const z = zq.findRandomPointAroundCircle(a.ref, a.pt, 5, filter, rng);
        try sameStatus("圆内随机点", z, cs);
        const zr = try z;
        try sameValue("圆内随机点.ref", zr.ref, cref);
        try sameV3("圆内随机点.pt", zr.pt, cpt);
        try sameDetail("圆内随机点", zr.detail, cs);
    }

    // 分片找路
    for ([_]u32{ 0, dt.findpath_any_angle }) |opt| {
        var updates: c_int = 0;
        const cs = rcd_sliced(cq, a.ref, b.ref, &a.pt, &b.pt, opt, 8, &cpath, &cpath_count, max_path, &updates);
        var zupdates: usize = 0;
        var st = try zq.initSlicedFindPath(a.ref, b.ref, a.pt, b.pt, filter, opt);
        while (st.state == .in_progress) {
            st = zq.updateSlicedFindPath(8);
            zupdates += 1;
        }
        try sameValue("分片找路.update 次数", zupdates, n(updates));
        const z = zq.finalizeSlicedFindPath(&zpath);
        try sameStatus("分片找路", z, cs);
        if (z) |zr| {
            try same(u32, "分片找路", zpath[0..zr.count], cpath[0..n(cpath_count)]);
            try sameDetail("分片找路", zr.detail, cs);
        } else |_| {}
    }
}

test "建网格的流程：pipeline 按瓦片（三角形分桶）建的数据和 C++ 版全部三角形建的逐字节一致" {
    const gpa = testing.allocator;
    const dummy_f = [_]f32{0};
    const dummy_u16 = [_]u16{0};
    const dummy_u8 = [_]u8{0};
    const dummy_u32 = [_]u32{0};
    var tiles: usize = 0;
    for (c.meshes) |entry| {
        var m = try c.loadObj(gpa, entry.text);
        defer m.deinit(gpa);
        for ([_]nav.pipeline.Partition{ .watershed, .monotone, .layers }, 0..) |part, pi| {
            var build = try nav.pipeline.TiledBuild.init(gpa, .{ .verts = m.verts.items, .tris = m.tris.items }, .{ .partition = part });
            defer build.deinit();
            const b = rc.calcBounds(m.verts.items);
            const tiling = c.Tiling.init(b.bmin, b.bmax, @intCast(pi), 32);
            try sameValue("瓦片列数", build.tw, tiling.tw);
            var ty: i32 = 0;
            while (ty < tiling.th) : (ty += 1) {
                var tx: i32 = 0;
                while (tx < tiling.tw) : (tx += 1) {
                    const cfg = tiling.config(tx, ty);
                    const cr = c.rco_build(m.verts.items.ptr, @intCast(m.verts.items.len / 3), m.tris.items.ptr, @intCast(m.tris.items.len / 3), &cfg);
                    defer c.rco_free(cr);
                    const tp: TileParams = .{ .tile_x = tx, .tile_y = ty, .walkable_height = c.agent_height, .walkable_radius = c.agent_radius, .walkable_climb = c.agent_climb, .off_verts = &dummy_f, .off_rad = &dummy_f, .off_flags = &dummy_u16, .off_areas = &dummy_u8, .off_dir = &dummy_u8, .off_user_id = &dummy_u32, .off_count = 0 };
                    var cdata: ?[*]u8 = null;
                    var csize: c_int = 0;
                    const cok = rcd_create_tile(cr, &tp, &cdata, &csize) != 0;
                    defer if (cdata) |d| rcd_free_data(d);
                    const zdata = try build.buildTile(gpa, tx, ty);
                    defer if (zdata) |d| gpa.free(d);
                    if (cok != (zdata != null)) {
                        std.debug.print("{s} {t} 瓦片 ({d},{d})：Zig {s} / C++ {s}\n", .{ entry.name, part, tx, ty, if (zdata != null) "有" else "没有", if (cok) "有" else "没有" });
                        return error.Mismatch;
                    }
                    if (zdata) |z| {
                        sameTileData("pipeline 的瓦片", z, cdata.?[0..n(csize)]) catch |err| {
                            std.debug.print("{s} {t} 瓦片 ({d},{d})\n", .{ entry.name, part, tx, ty });
                            return err;
                        };
                        tiles += 1;
                    }
                }
            }
        }
    }
    try testing.expect(tiles > 300);
}

test "Detour：瓦片数据、多瓦片网格的连接、查询和 C++ 版逐位一致" {
    const gpa = testing.allocator;
    for (c.meshes) |entry| {
        var m = try c.loadObj(gpa, entry.text);
        defer m.deinit(gpa);
        var off = try OffMesh.pick(gpa, &m);
        defer off.deinit(gpa);
        var pair = buildPair(gpa, &m, &off) catch |err| {
            std.debug.print("{s}：建网格时不一致\n", .{entry.name});
            return err;
        };
        defer pair.deinit(gpa);
        sameNavMesh("连好的网格", &pair) catch |err| {
            std.debug.print("{s}\n", .{entry.name});
            return err;
        };
        compareQueries(gpa, &pair, 200) catch |err| {
            std.debug.print("{s}\n", .{entry.name});
            return err;
        };
        // 去掉中间的一个瓦片：邻居的连接断开；再加回来（编号换了盐）
        if (pair.tiles.items.len > 2) {
            const t = pair.tiles.items[pair.tiles.items.len / 2];
            const cref = rcd_tile_ref_at(pair.cnav, t[0], t[1]);
            const zref = pair.znav.tileRefAt(t[0], t[1], 0);
            try sameValue("去掉的瓦片编号", zref, cref);
            // 先拷一份数据再去掉（两边都是网格持有的，去掉就释放了）
            const ztile = pair.znav.tileByRef(zref).?;
            const copy = try gpa.alignedAlloc(u8, .@"4", ztile.data.len);
            @memcpy(copy, ztile.data);
            var csize: c_int = 0;
            const cdata = rcd_tile_data(pair.cnav, @intCast(dt.NavMesh.decodePolyIdTile(&pair.znav, zref)), &csize).?;
            const ccopy: [*]u8 = @ptrCast(std.c.malloc(n(csize)).?);
            @memcpy(ccopy[0..n(csize)], cdata[0..n(csize)]);
            try testing.expect(!failed(rcd_remove_tile(pair.cnav, cref)));
            try testing.expectEqual(@as(?[]align(4) u8, null), try pair.znav.removeTile(zref));
            try sameNavMesh("去掉一个瓦片后", &pair);
            try sameValue("加回来的编号", try pair.znav.addTile(copy, true, 0), rcd_add_tile(pair.cnav, ccopy, csize));
            try sameNavMesh("加回来后", &pair);
            try compareQueries(gpa, &pair, 30);
        }
    }
}
