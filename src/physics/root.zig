//! physics：Jolt 的 Zig 移植（docs/design/physics.md）。
pub const geometry = @import("geometry/root.zig");
pub const shape = @import("shape/root.zig");
pub const collision = @import("collision/root.zig");
pub const settings = @import("settings.zig");

test {
    _ = geometry;
    _ = shape;
    _ = collision;
}
