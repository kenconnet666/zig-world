//! navigation：导航（recastnavigation 的 Zig 移植，docs/design/physics/navigation.md）。
const real = @import("real.zig");
/// 导航的浮点类型和向量（双精度，docs/design/precision.md）
pub const Real = real.Real;
pub const V3 = real.V3;
pub const recast = @import("recast/root.zig");
pub const detour = @import("detour/root.zig");
pub const crowd = @import("crowd/root.zig");
pub const tile_cache = @import("tile_cache/root.zig");
/// 从三角形建导航网格的整个流程（按瓦片、可并行）
pub const pipeline = @import("pipeline.zig");
/// 从物理世界的静态几何建导航网格、按变化局部重建
pub const from_physics = @import("from_physics.zig");
pub const PhysicsNavMesh = from_physics.PhysicsNavMesh;
/// 测试和基准用的：演示网格、读 OBJ、确定的随机数（用到时才把演示网格嵌进程序）
pub const testing = @import("tests/testutil.zig");

test {
    _ = recast;
    _ = detour;
    _ = crowd;
    _ = tile_cache;
    _ = pipeline;
    _ = from_physics;
    _ = @import("tests/scene.zig");
    _ = @import("tests/snapshot.zig");
}
