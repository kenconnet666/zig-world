//! navigation：导航（recastnavigation 的 Zig 移植，docs/design/navigation.md）。
pub const recast = @import("recast/root.zig");
pub const detour = @import("detour/root.zig");
pub const crowd = @import("crowd/root.zig");

test {
    _ = recast;
    _ = detour;
    _ = crowd;
    _ = @import("tests.zig");
}
