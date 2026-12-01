//! 导航的对照层（移植完成后和 C++ 版一起删，见 docs/design/navigation.md）：oracle.cpp 是 C++ 版的 C 包装，
//! recast.zig、detour.zig、crowd.zig、tile_cache.zig 是逐位对照的测试，common.zig 是它们共用的。
test {
    _ = @import("recast.zig");
    _ = @import("detour.zig");
    _ = @import("crowd.zig");
    _ = @import("tile_cache.zig");
}
