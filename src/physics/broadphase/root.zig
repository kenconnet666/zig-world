//! 宽相（P3，docs/design/physics/rigid.md）：对象层 / 宽相层、四叉树、按宽相层分树的宽相。
pub const layers = @import("layers.zig");
pub const ObjectLayer = layers.ObjectLayer;
pub const BroadPhaseLayer = layers.BroadPhaseLayer;
pub const free_list = @import("free_list.zig");
pub const quad_tree = @import("quad_tree.zig");
pub const QuadTree = quad_tree.QuadTree;
pub const NodeAllocator = quad_tree.NodeAllocator;
pub const Tracking = quad_tree.Tracking;
pub const RayCastBodyResult = quad_tree.RayCastBodyResult;
pub const ShapeCastBodyResult = quad_tree.ShapeCastBodyResult;
pub const BodyHit = quad_tree.BodyHit;
pub const BodyPair = quad_tree.BodyPair;
pub const AabbCast = quad_tree.AabbCast;
pub const BroadPhase = @import("broad_phase.zig").BroadPhase;

test {
    _ = layers;
    _ = free_list;
    _ = @import("tests.zig");
}
