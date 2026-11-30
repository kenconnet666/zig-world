//! 窄相：形状对形状的碰撞、扫掠和接触流形（P2，docs/design/physics.md）。
const collide = @import("collide.zig");
pub const ActiveEdgeMode = collide.ActiveEdgeMode;
pub const CollectFacesMode = collide.CollectFacesMode;
pub const CollideShapeSettings = collide.CollideShapeSettings;
pub const CollideShapeResult = collide.CollideShapeResult;
pub const ShapeCast = collide.ShapeCast;
pub const ShapeCastSettings = collide.ShapeCastSettings;
pub const ShapeCastResult = collide.ShapeCastResult;
pub const collideShapeVsShape = collide.collideShapeVsShape;
pub const castShapeVsShapeLocal = collide.castShapeVsShapeLocal;
pub const castShapeVsShapeWorld = collide.castShapeVsShapeWorld;
pub const manifold = @import("manifold.zig");

test {
    _ = manifold;
    _ = @import("tests.zig");
}
