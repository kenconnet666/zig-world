//! physics：Jolt 的 Zig 移植（docs/design/physics.md）。
pub const geometry = @import("geometry/root.zig");

test {
    _ = geometry;
}
