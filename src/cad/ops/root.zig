//! 实体操作：布尔（交 / 并 / 差）、倒圆角；修复接着放这里（truck-shapeops 的 Zig 移植）。
pub const boolean = @import("boolean.zig");
pub const intersect = boolean.intersect;
pub const unite = boolean.unite;
pub const subtract = boolean.subtract;
pub const fillet = @import("fillet.zig");
pub const filletEdge = fillet.filletEdge;

test {
    _ = boolean;
    _ = fillet;
}
