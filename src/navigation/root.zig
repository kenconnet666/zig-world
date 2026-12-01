//! navigation：导航（recastnavigation 的 Zig 移植，docs/design/navigation.md）。
pub const recast = @import("recast/root.zig");
pub const detour = @import("detour/root.zig");

test {
    _ = recast;
    _ = detour;
    _ = @import("tests.zig");
}
