//! navigation：导航（recastnavigation 的 Zig 移植，docs/design/navigation.md）。
pub const recast = @import("recast/root.zig");
pub const detour = @import("detour/root.zig");
pub const crowd = @import("crowd/root.zig");
pub const tile_cache = @import("tile_cache/root.zig");

test {
    _ = recast;
    _ = detour;
    _ = crowd;
    _ = tile_cache;
    _ = @import("tests.zig");
}
