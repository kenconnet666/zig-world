//! 按钮组：几个相关的按钮连成一条，组上写的外观是组里按钮的默认值（按钮自己写的优先）。
//!
//!   const g = ui.buttonGroup(.{ .variant = .outline, .tone = .neutral });
//!   defer g.end();
//!   _ = ui.button("左对齐", .{});
const ui = @import("../ui/root.zig");
const button = @import("button.zig");

pub const Part = enum {
    root,
    pub const component = "button_group";
};

pub const Orientation = enum { horizontal, vertical };
pub const Look = struct { orientation: Orientation = .horizontal };

pub const Options = struct {
    orientation: ?Orientation = null,
    // 交给组里按钮的外观
    variant: ?button.Variant = null,
    tone: ?button.Tone = null,
    size: ?button.Size = null,
    radius: ?ui.Radius = null,
    sx: ui.Sx = .{},
    parts: ui.PartStyles(Part) = .{},

    pub const docs = .{
        .orientation = "排列方向",
        .variant = "组里按钮的默认样式",
        .tone = "组里按钮的默认色调",
        .size = "组里按钮的默认字号",
        .radius = "组里按钮的默认圆角",
        .sx = "改根部件的样式",
        .parts = "改部件的样式",
    };
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .base = .{ .direction = .row, .align_items = .stretch } } },
    .variants = .{ .orientation = .{ .vertical = .{ .root = .{ .base = .{ .direction = .column } } } } },
};

pub fn buttonGroup(u: *ui.Ui, o: Options) ui.Scope(Part) {
    const look = ui.resolveLook(Look, o, &.{u.themeDefaults(@This())});
    const el = u.open(Part, "", u.recipeParts(@TypeOf(recipe), &recipe, look), o.sx, o.parts);
    u.provide(button.Group, .{ .look = ui.pickLook(button.Look, o) });
    return el.scope();
}
