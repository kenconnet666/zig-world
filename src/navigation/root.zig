//! navigation：导航（recastnavigation 的 Zig 移植，docs/design/navigation.md）。
pub const recast = @import("recast/root.zig");
pub const detour = @import("detour/root.zig");
pub const crowd = @import("crowd/root.zig");
pub const tile_cache = @import("tile_cache/root.zig");
/// 从三角形建导航网格的整个流程（按瓦片、可并行）
pub const pipeline = @import("pipeline.zig");

test {
    _ = recast;
    _ = detour;
    _ = crowd;
    _ = tile_cache;
    _ = pipeline;
    _ = @import("tests/scene.zig");
    _ = @import("tests/snapshot.zig");
}
