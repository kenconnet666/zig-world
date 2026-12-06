//! 实体操作：布尔（交 / 并 / 差）、倒圆角、修复（truck-shapeops 的 Zig 移植）。
pub const boolean = @import("boolean.zig");
pub const intersect = boolean.intersect;
pub const unite = boolean.unite;
pub const subtract = boolean.subtract;
pub const fillet = @import("fillet.zig");
pub const filletEdge = fillet.filletEdge;
pub const heal = @import("heal.zig");
/// 掏空（任意实体的抽壳）
pub const hollow = @import("hollow.zig");

test {
    _ = boolean;
    _ = fillet;
    _ = heal;
    _ = hollow;
}
