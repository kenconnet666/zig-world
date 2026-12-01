//! 约束：接触约束、模拟岛和大岛拆分（P4），关节约束（P5：`constraint.zig`、部件在 `parts/`、各类型在 `joints/`）。
const contact_manager = @import("contact_manager.zig");
const contact_listener = @import("contact_listener.zig");
const island_builder = @import("island_builder.zig");
const constraint = @import("constraint.zig");

pub const Constraint = constraint.Constraint;
pub const ConstraintId = constraint.ConstraintId;
pub const ConstraintSettings = constraint.Settings;
pub const Space = constraint.Space;
pub const fixed = constraint.fixed;
pub const point = constraint.point;
pub const distance = constraint.distance;
pub const hinge = constraint.hinge;
pub const slider = constraint.slider;
pub const cone = constraint.cone;
pub const swing_twist = constraint.swing_twist;
pub const six_dof = constraint.six_dof;
const spring = @import("parts/spring.zig");
pub const SpringSettings = spring.SpringSettings;
pub const SpringMode = spring.SpringMode;
pub const MotorSettings = spring.MotorSettings;
pub const MotorState = spring.MotorState;

pub const ContactManager = contact_manager.ContactManager;
pub const ContactManifold = contact_listener.ContactManifold;
pub const ContactSettings = contact_listener.ContactSettings;
pub const ContactListener = contact_listener.ContactListener;
pub const ContactEvents = contact_listener.ContactEvents;
pub const ContactEvent = contact_listener.ContactEvent;
pub const ValidateResult = contact_listener.ValidateResult;
pub const SubShapeIdPair = contact_listener.SubShapeIdPair;
pub const CombineFn = contact_manager.CombineFn;
pub const UpdateErrors = contact_manager.UpdateErrors;
pub const IslandBuilder = island_builder.IslandBuilder;

test {
    _ = contact_manager;
    _ = contact_listener;
    _ = island_builder;
    _ = constraint;
    _ = @import("contact_part.zig");
    _ = @import("large_island_splitter.zig");
}
