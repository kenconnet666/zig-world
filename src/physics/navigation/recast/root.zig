//! Recast：从三角形建导航网格（体素化 → 紧凑高度场 → 区域 → 轮廓 → 多边形网格 → 细节网格），
//! 移植自 recastnavigation 9f4ce64 Recast（zlib），见 docs/design/physics/navigation.md。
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
pub const V3 = heightfield.V3;
pub const vert = heightfield.vert;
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
