//! Recast：从三角形建导航网格（体素化 → 紧凑高度场 → 区域 → 轮廓 → 多边形网格 → 细节网格），
//! 移植自 recastnavigation 9f4ce64 Recast（zlib），见 docs/design/navigation.md。
const heightfield = @import("heightfield.zig");
const rasterization = @import("rasterization.zig");
const filter = @import("filter.zig");
const area = @import("area.zig");
const region = @import("region.zig");
const contour = @import("contour.zig");
const mesh = @import("mesh.zig");
const mesh_detail = @import("mesh_detail.zig");
const layers = @import("layers.zig");

// 数据
pub const Config = heightfield.Config;
pub const Span = heightfield.Span;
pub const Heightfield = heightfield.Heightfield;
pub const CompactCell = heightfield.CompactCell;
pub const CompactSpan = heightfield.CompactSpan;
pub const CompactHeightfield = heightfield.CompactHeightfield;
pub const Contour = contour.Contour;
pub const ContourSet = contour.ContourSet;
pub const PolyMesh = mesh.PolyMesh;
pub const PolyMeshDetail = mesh_detail.PolyMeshDetail;
pub const HeightfieldLayer = layers.HeightfieldLayer;
pub const HeightfieldLayerSet = layers.HeightfieldLayerSet;

// 常量和小工具
pub const border_reg = heightfield.border_reg;
pub const multiple_regs = heightfield.multiple_regs;
pub const border_vertex = heightfield.border_vertex;
pub const area_border = heightfield.area_border;
pub const contour_tess_wall_edges = heightfield.contour_tess_wall_edges;
pub const contour_tess_area_edges = heightfield.contour_tess_area_edges;
pub const contour_reg_mask = heightfield.contour_reg_mask;
pub const mesh_null_idx = heightfield.mesh_null_idx;
pub const null_area = heightfield.null_area;
pub const walkable_area = heightfield.walkable_area;
pub const not_connected = heightfield.not_connected;
pub const detail_edge_boundary = mesh_detail.detail_edge_boundary;
pub const getCon = heightfield.getCon;
pub const dirOffsetX = heightfield.dirOffsetX;
pub const dirOffsetZ = heightfield.dirOffsetZ;
pub const calcBounds = heightfield.calcBounds;
pub const calcGridSize = heightfield.calcGridSize;

// 流程的各步（按顺序）
pub const markWalkableTriangles = heightfield.markWalkableTriangles;
pub const clearUnwalkableTriangles = heightfield.clearUnwalkableTriangles;
pub const rasterizeTriangle = rasterization.rasterizeTriangle;
pub const rasterizeTriangles = rasterization.rasterizeTriangles;
pub const filterLowHangingWalkableObstacles = filter.filterLowHangingWalkableObstacles;
pub const filterLedgeSpans = filter.filterLedgeSpans;
pub const filterWalkableLowHeightSpans = filter.filterWalkableLowHeightSpans;
pub const erodeWalkableArea = area.erodeWalkableArea;
pub const medianFilterWalkableArea = area.medianFilterWalkableArea;
pub const markBoxArea = area.markBoxArea;
pub const markConvexPolyArea = area.markConvexPolyArea;
pub const offsetPoly = area.offsetPoly;
pub const markCylinderArea = area.markCylinderArea;
pub const buildDistanceField = region.buildDistanceField;
pub const buildRegions = region.buildRegions;
pub const buildRegionsMonotone = region.buildRegionsMonotone;
pub const buildLayerRegions = region.buildLayerRegions;
pub const buildContours = contour.buildContours;
pub const buildPolyMesh = mesh.buildPolyMesh;
pub const mergePolyMeshes = mesh.mergePolyMeshes;
pub const copyPolyMesh = mesh.copyPolyMesh;
pub const buildPolyMeshDetail = mesh_detail.buildPolyMeshDetail;
pub const mergePolyMeshDetails = mesh_detail.mergePolyMeshDetails;
pub const buildHeightfieldLayers = layers.buildHeightfieldLayers;

/// 整个流程跑一遍（和上游 Sample_SoloMesh 的顺序一样）：地面 + 一个台子 + 地面上方的桥
const testing = @import("std").testing;

const RegionKind = enum { watershed, monotone, layer };

fn testScene() struct { verts: [36]f32, tris: [18]i32 } {
    return .{
        .verts = .{
            0, 0, 0, 20, 0, 0, 20, 0, 20, 0, 0, 20, // 地面
            5, 1, 5, 9,  1, 5, 9,  1, 9,  5, 1, 9, // 台子顶（高 1，爬不上）
            2, 3, 12, 18, 3, 12, 18, 3, 14, 2, 3, 14, // 桥（高 3，下面能走人）
        },
        .tris = .{ 0, 2, 1, 0, 3, 2, 4, 6, 5, 4, 7, 6, 8, 10, 9, 8, 11, 10 },
    };
}

fn buildTestChf(gpa: @import("std").mem.Allocator, kind: RegionKind) !CompactHeightfield {
    const scene = testScene();
    const cs: f32 = 0.3;
    const ch: f32 = 0.2;
    const walkable_height = 10;
    const walkable_climb = 4;
    const b = calcBounds(&scene.verts);
    const g = calcGridSize(b.bmin, b.bmax, cs);
    var hf = try Heightfield.init(gpa, g.x, g.z, b.bmin, b.bmax, cs, ch);
    defer hf.deinit(gpa);
    var areas: [6]u8 = @splat(0);
    markWalkableTriangles(45, &scene.verts, &scene.tris, &areas);
    for (areas) |a| try testing.expectEqual(walkable_area, a);
    try rasterizeTriangles(gpa, &scene.verts, &scene.tris, &areas, &hf, walkable_climb);
    filterLowHangingWalkableObstacles(walkable_climb, &hf);
    filterLedgeSpans(walkable_height, walkable_climb, &hf);
    filterWalkableLowHeightSpans(walkable_height, &hf);
    var chf = try CompactHeightfield.build(gpa, walkable_height, walkable_climb, &hf);
    errdefer chf.deinit(gpa);
    try erodeWalkableArea(gpa, 2, &chf);
    try medianFilterWalkableArea(gpa, &chf);
    switch (kind) {
        .watershed => {
            try buildDistanceField(gpa, &chf);
            try buildRegions(gpa, &chf, 0, 64, 400);
        },
        .monotone => try buildRegionsMonotone(gpa, &chf, 0, 64, 400),
        .layer => try buildLayerRegions(gpa, &chf, 0, 64),
    }
    return chf;
}

test "整个流程：三种分区都能建出多边形网格和细节网格" {
    const gpa = testing.allocator;
    for ([_]RegionKind{ .watershed, .monotone, .layer }) |kind| {
        var chf = try buildTestChf(gpa, kind);
        defer chf.deinit(gpa);
        try testing.expect(chf.max_regions >= 3);
        var cset = try buildContours(gpa, &chf, 1.3, 40, contour_tess_wall_edges);
        defer cset.deinit(gpa);
        try testing.expect(cset.conts.items.len >= 3);
        var pmesh = try buildPolyMesh(gpa, &cset, 6);
        defer pmesh.deinit(gpa);
        try testing.expect(pmesh.npolys >= 3);
        // 顶点都在网格里、多边形至少 3 个顶点、邻居是双向的
        for (0..pmesh.nverts) |i| try testing.expect(pmesh.verts[i * 3] <= chf.width and pmesh.verts[i * 3 + 2] <= chf.height);
        for (0..pmesh.npolys) |i| {
            const p = pmesh.poly(i);
            try testing.expect(p[2] != mesh_null_idx);
            for (0..6) |j| {
                if (p[j] == mesh_null_idx) break;
                const nb = p[6 + j];
                if (nb & 0x8000 != 0) continue;
                const q = pmesh.poly(nb);
                try testing.expect(@import("std").mem.indexOfScalar(u16, q[6..12], @intCast(i)) != null);
            }
        }
        var dmesh = try buildPolyMeshDetail(gpa, &pmesh, &chf, 1.8, 0.2);
        defer dmesh.deinit(gpa);
        try testing.expectEqual(pmesh.npolys, dmesh.nmeshes());
        try testing.expect(dmesh.ntris() >= pmesh.npolys);
        // 细节顶点贴在三个高度（0、1、3）附近
        for (0..dmesh.nverts()) |i| {
            const y = dmesh.verts[i * 3 + 1];
            try testing.expect(@abs(y - 0) < 0.5 or @abs(y - 1) < 0.5 or @abs(y - 3) < 0.5);
        }
        // 合并和复制
        var copy = try copyPolyMesh(gpa, &pmesh);
        defer copy.deinit(gpa);
        var merged = try mergePolyMeshes(gpa, &.{ &pmesh, &copy });
        defer merged.deinit(gpa);
        try testing.expectEqual(pmesh.nverts, merged.nverts);
        try testing.expectEqual(pmesh.npolys * 2, merged.npolys);
        var dmerged = try mergePolyMeshDetails(gpa, &.{ &dmesh, &dmesh });
        defer dmerged.deinit(gpa);
        try testing.expectEqual(dmesh.ntris() * 2, dmerged.ntris());
    }
}

test "高度场分层：桥和桥下的地面分在不同层" {
    const gpa = testing.allocator;
    var chf = try buildTestChf(gpa, .watershed);
    defer chf.deinit(gpa);
    var lset = try buildHeightfieldLayers(gpa, &chf, 0, 10);
    defer lset.deinit(gpa);
    try testing.expect(lset.layers.len >= 2);
    for (lset.layers) |l| {
        try testing.expect(l.minx <= l.maxx and l.miny <= l.maxy);
        try testing.expect(l.hmax - l.hmin < 255);
    }
}

test {
    _ = heightfield;
    _ = rasterization;
    _ = filter;
    _ = area;
    _ = region;
    _ = contour;
    _ = mesh;
    _ = mesh_detail;
    _ = layers;
}
