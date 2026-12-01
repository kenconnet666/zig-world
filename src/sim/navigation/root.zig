//! navigation：导航（recastnavigation 的 Zig 移植，docs/design/navigation.md）。
pub const recast = @import("recast/root.zig");
pub const detour = @import("detour/root.zig");
pub const crowd = @import("crowd/root.zig");
pub const tile_cache = @import("tile_cache/root.zig");
/// 从三角形建导航网格的整个流程（按瓦片、可并行）
pub const pipeline = @import("pipeline.zig");
/// 测试和基准用的：演示网格、读 OBJ、确定的随机数（用到时才把演示网格嵌进程序）
pub const testing = @import("tests/testutil.zig");

test {
    _ = recast;
    _ = detour;
    _ = crowd;
    _ = tile_cache;
    _ = pipeline;
    _ = @import("tests/scene.zig");
    _ = @import("tests/snapshot.zig");
}
