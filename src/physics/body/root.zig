//! 物体：创建设置和列存的存储（P4，docs/design/physics/rigid.md）。
const settings = @import("settings.zig");
const bodies = @import("bodies.zig");

pub const BodyId = @import("id.zig").BodyId;
pub const MotionType = settings.MotionType;
pub const MotionQuality = settings.MotionQuality;
pub const AllowedDofs = settings.AllowedDofs;
pub const OverrideMassProperties = settings.OverrideMassProperties;
pub const CreationSettings = settings.CreationSettings;
pub const Bodies = bodies.Bodies;
pub const Row = bodies.Row;
pub const Motion = bodies.Motion;
pub const Flags = bodies.Flags;
pub const none = bodies.none;
pub const inverseMass = bodies.inverseMass;
pub const boundsOf = bodies.boundsOf;

test {
    _ = settings;
    _ = bodies;
    _ = @import("id.zig");
    _ = @import("tests.zig");
}
