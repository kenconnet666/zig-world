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
pub const internal_edge_removal = @import("internal_edge_removal.zig");
pub const castShapeVsShapeLocal = collide.castShapeVsShapeLocal;
pub const castShapeVsShapeWorld = collide.castShapeVsShapeWorld;
pub const positiveEarlyOut = collide.positiveEarlyOut;
pub const manifold = @import("manifold.zig");
pub const active_edges = @import("active_edges.zig");
pub const triangles = @import("triangles.zig");
const transformed_shape = @import("transformed_shape.zig");
pub const TransformedShape = transformed_shape.TransformedShape;
pub const RayCastD = transformed_shape.RayCastD;
pub const ShapeCastD = transformed_shape.ShapeCastD;
const collision_group = @import("collision_group.zig");
pub const CollisionGroup = collision_group.CollisionGroup;
pub const GroupFilterTable = collision_group.GroupFilterTable;

test {
    _ = manifold;
    _ = active_edges;
    _ = @import("tests.zig");
    _ = @import("triangle_tests.zig");
    _ = @import("transformed_shape_tests.zig");
    _ = collision_group;
}
