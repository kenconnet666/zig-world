//! 导航的集成测试：同一个小场景（地面 + 爬不上的台子 + 地面上方的桥）跑 Recast 的整个流程（和上游 Sample_SoloMesh 的顺序一样），
//! 再建 Detour 的瓦片和导航网格。和 C++ 版逐位对照的在 oracle/compare.zig。
const std = @import("std");
const rc = @import("recast/root.zig");
const dt = @import("detour/root.zig");
const dc = @import("crowd/root.zig");
const tc = @import("tile_cache/root.zig");
const testing = std.testing;
const Allocator = std.mem.Allocator;

const RegionKind = enum { watershed, monotone, layer };

const cs: f32 = 0.3;
const ch: f32 = 0.2;
const walkable_height = 10;
const walkable_climb = 4;

const scene_verts = [_]f32{
    0, 0, 0, 20, 0, 0, 20, 0, 20, 0, 0, 20, // 地面
    5, 1, 5, 9,  1, 5, 9,  1, 9,  5, 1, 9, // 台子顶（高 1，爬不上）
    2, 3, 11, 18, 3, 11, 18, 3, 15, 2, 3, 15, // 桥（高 3，宽 4：两边是悬崖、再按半径收进去，太窄就没了；下面能走人）
};
const scene_tris = [_]i32{ 0, 2, 1, 0, 3, 2, 4, 6, 5, 4, 7, 6, 8, 10, 9, 8, 11, 10 };

fn buildTestChf(gpa: Allocator, kind: RegionKind) !rc.CompactHeightfield {
    const b = rc.calcBounds(&scene_verts);
    const g = rc.calcGridSize(b.bmin, b.bmax, cs);
    var hf = try rc.Heightfield.init(gpa, g.x, g.z, b.bmin, b.bmax, cs, ch);
    defer hf.deinit(gpa);
    var areas: [6]u8 = @splat(0);
    rc.markWalkableTriangles(45, &scene_verts, &scene_tris, &areas);
    for (areas) |a| try testing.expectEqual(rc.walkable_area, a);
    try rc.rasterizeTriangles(gpa, &scene_verts, &scene_tris, &areas, &hf, walkable_climb);
    rc.filterLowHangingWalkableObstacles(walkable_climb, &hf);
    rc.filterLedgeSpans(walkable_height, walkable_climb, &hf);
    rc.filterWalkableLowHeightSpans(walkable_height, &hf);
    var chf = try rc.CompactHeightfield.build(gpa, walkable_height, walkable_climb, &hf);
    errdefer chf.deinit(gpa);
    try rc.erodeWalkableArea(gpa, 2, &chf);
    try rc.medianFilterWalkableArea(gpa, &chf);
    switch (kind) {
        .watershed => {
            try rc.buildDistanceField(gpa, &chf);
            try rc.buildRegions(gpa, &chf, 0, 64, 400);
        },
        .monotone => try rc.buildRegionsMonotone(gpa, &chf, 0, 64, 400),
        .layer => try rc.buildLayerRegions(gpa, &chf, 0, 64),
    }
    return chf;
}

/// 场景的多边形网格和细节网格
const Meshes = struct {
    chf: rc.CompactHeightfield,
    pmesh: rc.PolyMesh,
    dmesh: rc.PolyMeshDetail,

    fn build(gpa: Allocator, kind: RegionKind) !Meshes {
        var chf = try buildTestChf(gpa, kind);
        errdefer chf.deinit(gpa);
        var cset = try rc.buildContours(gpa, &chf, 1.3, 40, rc.contour_tess_wall_edges);
        defer cset.deinit(gpa);
        var pmesh = try rc.buildPolyMesh(gpa, &cset, 6);
        errdefer pmesh.deinit(gpa);
        const dmesh = try rc.buildPolyMeshDetail(gpa, &pmesh, &chf, 1.8, 0.2);
        return .{ .chf = chf, .pmesh = pmesh, .dmesh = dmesh };
    }

    fn deinit(m: *Meshes, gpa: Allocator) void {
        m.chf.deinit(gpa);
        m.pmesh.deinit(gpa);
        m.dmesh.deinit(gpa);
    }
};

test "Recast 整个流程：三种分区都能建出多边形网格和细节网格" {
    const gpa = testing.allocator;
    for ([_]RegionKind{ .watershed, .monotone, .layer }) |kind| {
        var m = try Meshes.build(gpa, kind);
        defer m.deinit(gpa);
        const pmesh = &m.pmesh;
        const dmesh = &m.dmesh;
        try testing.expect(m.chf.max_regions >= 3);
        try testing.expect(pmesh.npolys >= 3);
        // 顶点都在网格里、多边形至少 3 个顶点、邻居是双向的
        for (0..pmesh.nverts) |i| try testing.expect(pmesh.verts[i * 3] <= m.chf.width and pmesh.verts[i * 3 + 2] <= m.chf.height);
        for (0..pmesh.npolys) |i| {
            const p = pmesh.poly(i);
            try testing.expect(p[2] != rc.mesh_null_idx);
            for (0..6) |j| {
                if (p[j] == rc.mesh_null_idx) break;
                const nb = p[6 + j];
                if (nb & 0x8000 != 0) continue;
                try testing.expect(std.mem.indexOfScalar(u16, pmesh.poly(nb)[6..12], @intCast(i)) != null);
            }
        }
        try testing.expectEqual(pmesh.npolys, dmesh.nmeshes());
        try testing.expect(dmesh.ntris() >= pmesh.npolys);
        // 细节顶点贴在三个高度（0、1、3）附近
        for (0..dmesh.nverts()) |i| {
            const y = dmesh.verts[i * 3 + 1];
            try testing.expect(@abs(y - 0) < 0.5 or @abs(y - 1) < 0.5 or @abs(y - 3) < 0.5);
        }
        // 合并和复制
        var copy = try rc.copyPolyMesh(gpa, pmesh);
        defer copy.deinit(gpa);
        var merged = try rc.mergePolyMeshes(gpa, &.{ pmesh, &copy });
        defer merged.deinit(gpa);
        try testing.expectEqual(pmesh.nverts, merged.nverts);
        try testing.expectEqual(pmesh.npolys * 2, merged.npolys);
        var dmerged = try rc.mergePolyMeshDetails(gpa, &.{ dmesh, dmesh });
        defer dmerged.deinit(gpa);
        try testing.expectEqual(dmesh.ntris() * 2, dmerged.ntris());
    }
}

test "Recast 高度场分层：桥和桥下的地面分在不同层" {
    const gpa = testing.allocator;
    var chf = try buildTestChf(gpa, .watershed);
    defer chf.deinit(gpa);
    var lset = try rc.buildHeightfieldLayers(gpa, &chf, 0, 10);
    defer lset.deinit(gpa);
    try testing.expect(lset.layers.len >= 2);
    for (lset.layers) |l| {
        try testing.expect(l.minx <= l.maxx and l.miny <= l.maxy);
        try testing.expect(l.hmax - l.hmin < 255);
    }
}

/// 多边形网格和细节网格转成建瓦片的输入（多边形标志按区域给 1）
fn createParams(m: *const Meshes, flags: []u16) dt.CreateParams {
    const pm = &m.pmesh;
    for (flags) |*f| f.* = 1;
    return .{
        .verts = pm.verts[0 .. pm.nverts * 3],
        .polys = pm.polys[0 .. pm.npolys * 2 * pm.nvp],
        .poly_flags = flags,
        .poly_areas = pm.areas[0..pm.npolys],
        .nvp = pm.nvp,
        .detail_meshes = m.dmesh.meshes,
        .detail_verts = m.dmesh.verts,
        .detail_tris = m.dmesh.tris,
        .bmin = pm.bmin,
        .bmax = pm.bmax,
        .walkable_height = walkable_height * ch,
        .walkable_radius = 2 * cs,
        .walkable_climb = walkable_climb * ch,
        .cs = pm.cs,
        .ch = pm.ch,
    };
}

test "Detour：建瓦片数据、加载成单瓦片网格，连接和多边形的邻居一致" {
    const gpa = testing.allocator;
    var m = try Meshes.build(gpa, .watershed);
    defer m.deinit(gpa);
    const flags = try gpa.alloc(u16, m.pmesh.npolys);
    defer gpa.free(flags);
    const data = try dt.createNavMeshData(gpa, createParams(&m, flags));
    var nav = try dt.NavMesh.initSingle(gpa, data, true);
    defer nav.deinit();
    const tile = &nav.tiles[0];
    try testing.expectEqual(m.pmesh.npolys, tile.polys.len);
    try testing.expectEqual(2 * m.pmesh.npolys, tile.bv_tree.len);
    const base = nav.polyRefBase(tile);
    for (tile.polys, 0..) |*p, i| {
        // 每条内部边恰好一条连接，指向那个邻居
        var links: usize = 0;
        var l = p.first_link;
        while (l != dt.null_link) : (l = tile.links[l].next) {
            const link = tile.links[l];
            try testing.expectEqual(base | (p.neis[link.edge] - 1), link.ref);
            links += 1;
        }
        var internal: usize = 0;
        for (p.neis[0..p.vert_count]) |nb| {
            if (nb != 0 and nb & dt.ext_link == 0) internal += 1;
        }
        try testing.expectEqual(internal, links);
        try testing.expect(nav.isValidPolyRef(base | @as(dt.PolyRef, @intCast(i))));
    }
    // 地面中间的点在某个多边形正上方，高度是 0；桥上的点高度是 3
    var found_ground = false;
    var found_bridge = false;
    for (tile.polys) |*p| {
        if (dt.NavMesh.polyHeight(tile, p, .{ 15, 0, 3 })) |h| {
            try testing.expect(@abs(h) < 0.3);
            found_ground = true;
        }
        if (dt.NavMesh.polyHeight(tile, p, .{ 10, 3, 13 })) |h| {
            if (h > 2) found_bridge = true;
        }
    }
    try testing.expect(found_ground and found_bridge);
}

/// 测试用的随机数（LCG，和对照层的 C++ 版同一个序列）
const Lcg = struct {
    state: u32 = 1,
    pub fn next(r: *Lcg) f32 {
        r.state = r.state *% 1664525 +% 1013904223;
        return @as(f32, @floatFromInt(r.state >> 8)) / 16777216.0;
    }
};

test "Detour 查询：找路绕开台子、射线撞墙、沿表面移动、搜索和随机点" {
    const gpa = testing.allocator;
    var m = try Meshes.build(gpa, .watershed);
    defer m.deinit(gpa);
    const flags = try gpa.alloc(u16, m.pmesh.npolys);
    defer gpa.free(flags);
    var nav = try dt.NavMesh.initSingle(gpa, try dt.createNavMeshData(gpa, createParams(&m, flags)), true);
    defer nav.deinit();
    var q = try dt.Query.init(gpa, &nav, 512);
    defer q.deinit();
    const filter: dt.QueryFilter = .{};
    const ext: dt.V3 = .{ 1, 2, 1 };

    // 地面上的两个点：台子（5..9）挡在中间
    const a = try q.findNearestPoly(.{ 3, 0, 7 }, ext, &filter);
    const b = try q.findNearestPoly(.{ 11, 0, 7 }, ext, &filter);
    try testing.expect(a.ref != 0 and b.ref != 0 and a.over_poly and b.over_poly);
    var path: [64]dt.PolyRef = undefined;
    const pr = try q.findPath(a.ref, b.ref, a.pt, b.pt, &filter, &path);
    try testing.expect(pr.count >= 2 and !pr.detail.partial_result);
    try testing.expectEqual(b.ref, path[pr.count - 1]);
    var pts: [32]dt.V3 = undefined;
    var pflags: [32]u8 = undefined;
    const sp = try q.findStraightPath(a.pt, b.pt, path[0..pr.count], .{ .points = &pts, .flags = &pflags }, 0);
    // 绕开台子至少拐一次；起点和终点标志对
    try testing.expect(sp.count >= 3);
    try testing.expectEqual(dt.straightpath_start, pflags[0]);
    try testing.expectEqual(dt.straightpath_end, pflags[sp.count - 1]);
    for (pts[1 .. sp.count - 1]) |p| try testing.expect(p[2] < 5.5 or p[2] > 8.5);

    // 射线：直穿台子会撞墙；沿着地面边上走不会
    var rpath: [32]dt.PolyRef = undefined;
    const hit = try q.raycast(a.ref, a.pt, b.pt, &filter, dt.raycast_use_costs, &rpath, 0);
    try testing.expect(hit.t > 0 and hit.t < 1);
    try testing.expect(@abs(hit.hit_normal[0]) > 0.9);
    const c = try q.findNearestPoly(.{ 3, 0, 2 }, ext, &filter);
    const d = try q.findNearestPoly(.{ 3, 0, 4 }, ext, &filter);
    const free_ray = try q.raycast(c.ref, c.pt, d.pt, &filter, 0, &rpath, 0);
    try testing.expectEqual(std.math.floatMax(f32), free_ray.t);

    // 沿表面移动：往台子里走会停在台子外面
    var visited: [16]dt.PolyRef = undefined;
    const mv = try q.moveAlongSurface(a.ref, a.pt, .{ 7, 0, 7 }, &filter, &visited);
    try testing.expect(mv.visited_count >= 1 and mv.pos[0] < 5.5);

    // 搜索
    var refs: [64]dt.PolyRef = undefined;
    var costs: [64]f32 = undefined;
    const around = try q.findPolysAroundCircle(a.ref, a.pt, 5, &filter, .{ .refs = &refs, .costs = &costs, .max = 64 });
    try testing.expect(around.count >= 2);
    try testing.expectEqual(a.ref, refs[0]);
    for (1..around.count) |i| try testing.expect(costs[i] >= costs[0]);
    try testing.expect(q.isInClosedList(refs[around.count - 1]));
    const dpath = try q.pathFromDijkstraSearch(refs[around.count - 1], &path);
    try testing.expectEqual(a.ref, path[0]);
    try testing.expect(dpath.count >= 1);
    const shape = [_]f32{ 2, 0, 6, 4, 0, 6, 4, 0, 8, 2, 0, 8 };
    const sh = try q.findPolysAroundShape(a.ref, &shape, &filter, .{ .refs = &refs, .max = 64 });
    try testing.expect(sh.count >= 1);
    const local = try q.findLocalNeighbourhood(a.ref, a.pt, 3, &filter, &refs, null);
    try testing.expect(local.count >= 1);
    // 整个瓦片：每个多边形都在（上游的 BV 树多留了一个全 0 节点，查询框盖到瓦片原点时多边形 0 会出现两次）
    const qp = try q.queryPolygons(.{ 10, 0, 10 }, .{ 20, 5, 20 }, &filter, &refs);
    for (0..nav.tiles[0].polys.len) |i| try testing.expect(std.mem.indexOfScalar(dt.PolyRef, refs[0..qp.count], nav.polyRefBase(&nav.tiles[0]) | @as(dt.PolyRef, @intCast(i))) != null);

    // 墙
    var segs: [16][2]dt.V3 = undefined;
    var srefs: [16]dt.PolyRef = undefined;
    const walls = try q.polyWallSegments(a.ref, &filter, &segs, &srefs);
    try testing.expect(walls.count >= 3);
    const wall = try q.findDistanceToWall(a.ref, a.pt, 10, &filter);
    try testing.expect(wall.dist > 0 and wall.dist < 10);

    // 点和高度
    try testing.expect(@abs(try q.polyHeight(a.ref, a.pt) - a.pt[1]) < 1e-4);
    const inside = try q.closestPointOnPolyBoundary(a.ref, a.pt);
    try testing.expectEqual(a.pt, inside);
    var rng: Lcg = .{};
    for (0..20) |_| {
        const rp = try q.findRandomPoint(&filter, &rng);
        try testing.expect(nav.isValidPolyRef(rp.ref));
        const rc_pt = try q.findRandomPointAroundCircle(a.ref, a.pt, 4, &filter, &rng);
        try testing.expect(nav.isValidPolyRef(rc_pt.ref));
    }

    // 分片找路（任意角度）和整次找路到同一个终点
    var st = try q.initSlicedFindPath(a.ref, b.ref, a.pt, b.pt, &filter, dt.findpath_any_angle);
    while (st.state == .in_progress) st = q.updateSlicedFindPath(4);
    try testing.expectEqual(dt.SlicedState.success, st.state);
    const sliced = try q.finalizeSlicedFindPath(&path);
    try testing.expectEqual(b.ref, path[sliced.count - 1]);
}

/// TileCache 建瓦片前按区域填标志：可走的是 1
const WalkFlags = struct {
    pub fn process(_: *WalkFlags, _: *dt.CreateParams, areas: []u8, flags: []u16) void {
        for (areas, flags) |a, *f| f.* = if (a == tc.walkable_area) 1 else 0;
    }
};

/// a 到 b 拉直后的路径长度（走不到时 null）
fn pathLength(q: *dt.Query, a: dt.V3, b: dt.V3) !?f32 {
    const filter: dt.QueryFilter = .{};
    const ext: dt.V3 = .{ 0.5, 1, 0.5 };
    const na = try q.findNearestPoly(a, ext, &filter);
    const nb = try q.findNearestPoly(b, ext, &filter);
    if (na.ref == 0 or nb.ref == 0) return null;
    var path: [64]dt.PolyRef = undefined;
    const pr = try q.findPath(na.ref, nb.ref, na.pt, nb.pt, &filter, &path);
    if (pr.detail.partial_result) return null;
    var pts: [32]dt.V3 = undefined;
    const sp = try q.findStraightPath(na.pt, nb.pt, path[0..pr.count], .{ .points = &pts }, 0);
    var len: f32 = 0;
    for (1..sp.count) |i| len += dt.common.vdist(pts[i - 1], pts[i]);
    return len;
}

test "TileCache：场景的两层（地面和桥）压缩存进缓存、建出导航网格；放个盒子挡路后绕远，去掉后恢复" {
    const gpa = testing.allocator;
    var chf = try buildTestChf(gpa, .watershed);
    defer chf.deinit(gpa);
    var lset = try rc.buildHeightfieldLayers(gpa, &chf, 0, walkable_height);
    defer lset.deinit(gpa);
    try testing.expect(lset.layers.len >= 2);
    const l0 = lset.layers[0];
    const tw = @as(f32, @floatFromInt(l0.width)) * cs;
    const th = @as(f32, @floatFromInt(l0.height)) * cs;
    var nav = try dt.NavMesh.init(gpa, .{ .orig = chf.bmin, .tile_width = tw, .tile_height = th, .max_tiles = 8, .max_polys = 1 << 12 });
    defer nav.deinit();
    const Cache = tc.TileCache(tc.fastlz.Compressor, WalkFlags);
    var cache = try Cache.init(gpa, .{
        .orig = chf.bmin,
        .cs = cs,
        .ch = ch,
        .width = l0.width,
        .height = l0.height,
        .walkable_height = walkable_height * ch,
        .walkable_radius = 2 * cs,
        .walkable_climb = walkable_climb * ch,
        .max_simplification_error = 1.3,
        .max_tiles = 8,
        .max_obstacles = 8,
    }, .{}, .{});
    defer cache.deinit();
    for (lset.layers, 0..) |l, i| {
        const header: tc.LayerHeader = .{
            .tx = 0,
            .ty = 0,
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
        const data = try tc.buildCompressedLayer(gpa, tc.fastlz.Compressor{}, header, l.heights, l.areas, l.cons);
        // 压缩了
        try testing.expect(data.len < tc.layer_header_size + l.heights.len * 3);
        _ = cache.addTile(data, true) catch |err| {
            gpa.free(data);
            return err;
        };
    }
    try cache.buildNavMeshTilesAt(0, 0, &nav);
    var tiles: usize = 0;
    for (nav.tiles) |*t| {
        if (t.header != null) tiles += 1;
    }
    try testing.expectEqual(lset.layers.len, tiles);

    var q = try dt.Query.init(gpa, &nav, 512);
    defer q.deinit();
    // 地面下边那条（z 0..5，台子在 5..9）从左走到右，差不多是直线
    const a: dt.V3 = .{ 3, 0, 2 };
    const b: dt.V3 = .{ 17, 0, 2 };
    const direct = (try pathLength(&q, a, b)).?;
    try testing.expect(direct < 14.5);
    // 盒子堵住下边那条：只能从台子上边绕
    const box = try cache.addBoxObstacle(.{ 9, -1, -1 }, .{ 10.5, 2, 5.5 });
    try testing.expect(cache.obstacleByRef(box) != null);
    var steps: usize = 0;
    while (!try cache.update(&nav)) steps += 1;
    try testing.expectEqual(tc.ObstacleState.processed, cache.obstacleByRef(box).?.state);
    const around = (try pathLength(&q, a, b)).?;
    try testing.expect(around > direct + 4);
    // 去掉盒子：又是直线，旧编号失效
    try cache.removeObstacle(box);
    while (!try cache.update(&nav)) {}
    try testing.expect(cache.obstacleByRef(box) == null);
    const back = (try pathLength(&q, a, b)).?;
    try testing.expectApproxEqAbs(direct, back, 1e-4);
    // 转过的盒子和圆柱也能挡
    _ = try cache.addOrientedBoxObstacle(.{ 9.75, 0, 2.5 }, .{ 0.8, 2, 3 }, 0.2);
    _ = try cache.addObstacle(.{ 9.75, -0.5, 0.2 }, 1.0, 3);
    while (!try cache.update(&nav)) {}
    try testing.expect((try pathLength(&q, a, b)).? > direct + 4);
}

test "群体：两队角色隔着台子互相走到对面，绕开台子、不重叠；按速度走的角色在边上停住" {
    const gpa = testing.allocator;
    var m = try Meshes.build(gpa, .watershed);
    defer m.deinit(gpa);
    const flags = try gpa.alloc(u16, m.pmesh.npolys);
    defer gpa.free(flags);
    var nav = try dt.NavMesh.initSingle(gpa, try dt.createNavMeshData(gpa, createParams(&m, flags)), true);
    defer nav.deinit();
    var crowd = try dc.Crowd.init(gpa, 16, 0.6, &nav);
    defer crowd.deinit();
    const params: dc.AgentParams = .{
        .radius = 0.4,
        .height = 2,
        .max_acceleration = 8,
        .max_speed = 3.5,
        .collision_query_range = 0.4 * 12,
        .path_optimization_range = 0.4 * 30,
        .separation_weight = 2,
        .update_flags = .{ .anticipate_turns = true, .obstacle_avoidance = true, .separation = true, .optimize_vis = true, .optimize_topo = true },
    };
    // 左边三个往右走、右边三个往左走（都在台子 z 5..9 那一带）
    var targets: [6]dt.V3 = undefined;
    for (0..6) |i| {
        const left = i < 3;
        const z: f32 = 6 + @as(f32, @floatFromInt(i % 3));
        const idx = crowd.addAgent(.{ if (left) 2 else 12, 0, z }, params).?;
        try testing.expectEqual(i, idx);
        targets[i] = .{ if (left) 12 else 2, 0, z };
        const t = try crowd.query.findNearestPoly(targets[i], crowd.agent_placement_half_extents, &crowd.filters[0]);
        try testing.expect(crowd.requestMoveTarget(idx, t.ref, t.pt));
    }
    // 按速度往 -x 走：撞上地面左边缘（收进去一个半径）停下
    const vel_idx = crowd.addAgent(.{ 3, 0, 17 }, params).?;
    try testing.expect(crowd.requestMoveVelocity(vel_idx, .{ -2, 0, 0 }));

    const dt_step = 1.0 / 30.0;
    var offmesh_or_invalid = false;
    for (0..30 * 12) |_| {
        crowd.update(dt_step, null);
        for (crowd.agents[0..7]) |*ag| {
            if (ag.state != .walking) offmesh_or_invalid = true;
            // 不走进台子（台子按半径外扩后的内部）
            const p = ag.npos;
            try testing.expect(!(p[0] > 5.6 and p[0] < 8.4 and p[2] > 5.6 and p[2] < 8.4));
        }
    }
    try testing.expect(!offmesh_or_invalid);
    for (crowd.agents[0..6], targets) |*ag, t| {
        try testing.expectEqual(dc.MoveRequestState.valid, ag.target_state);
        try testing.expect(dt.common.vdist2D(ag.npos, t) < 1.0);
    }
    // 互相不重叠太多（解穿透留一点余量）
    for (0..6) |i| for (i + 1..6) |j| {
        try testing.expect(dt.common.vdist2D(crowd.agents[i].npos, crowd.agents[j].npos) > 0.8 * 0.7);
    };
    const va = &crowd.agents[vel_idx];
    // 到边上就走不动了（避让会把朝墙的速度换成沿墙滑，所以不查 z）
    try testing.expect(va.npos[0] < 1.5 and va.npos[0] > 0.3);
    try testing.expect(va.corridor.npath == 1);
}
