//! DetourTileCache：按瓦片存压缩的高度场层，加减障碍物后只重建受影响的瓦片，移植自 recastnavigation 9f4ce64
//! DetourTileCache（zlib）；压缩用 FastLZ（MIT），见 docs/design/physics/navigation.md。
pub const fastlz = @import("fastlz.zig");
const layer = @import("layer.zig");
const layer_mesh = @import("layer_mesh.zig");
const tile_cache = @import("tile_cache.zig");

pub const LayerHeader = layer.LayerHeader;
pub const Layer = layer.Layer;
pub const buildCompressedLayer = layer.buildCompressed;
pub const layer_header_size = layer.header_size;
pub const layer_magic = layer.magic;
pub const layer_version = layer.version;
pub const walkable_area = layer.walkable_area;
pub const null_area = layer.null_area;
pub const orientedBoxRotAux = layer.orientedBoxRotAux;
pub const buildRegions = layer_mesh.buildRegions;
pub const buildContours = layer_mesh.buildContours;
pub const freeContours = layer_mesh.freeContours;
pub const buildPolyMesh = layer_mesh.buildPolyMesh;
pub const TileCache = tile_cache.TileCache;
pub const Params = tile_cache.Params;
pub const TileRef = tile_cache.TileRef;
pub const ObstacleRef = tile_cache.ObstacleRef;
pub const CompressedTile = tile_cache.CompressedTile;
pub const Obstacle = tile_cache.Obstacle;
pub const ObstacleState = tile_cache.ObstacleState;
pub const Shape = tile_cache.Shape;
pub const NoProcess = tile_cache.NoProcess;
pub const Error = tile_cache.Error;
pub const max_touched_tiles = tile_cache.max_touched_tiles;

test {
    _ = fastlz;
    _ = layer;
    _ = layer_mesh;
    _ = tile_cache;
}
