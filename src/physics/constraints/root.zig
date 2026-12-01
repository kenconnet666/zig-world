//! 约束：接触约束和模拟岛（P4c）；关节约束在 P5。
const contact_manager = @import("contact_manager.zig");
const island_builder = @import("island_builder.zig");

pub const ContactManager = contact_manager.ContactManager;
pub const ContactManifold = contact_manager.ContactManifold;
pub const ContactSettings = contact_manager.ContactSettings;
pub const CombineFn = contact_manager.CombineFn;
pub const UpdateErrors = contact_manager.UpdateErrors;
pub const IslandBuilder = island_builder.IslandBuilder;

test {
    _ = contact_manager;
    _ = island_builder;
    _ = @import("contact_part.zig");
}
