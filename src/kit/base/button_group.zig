//! 按钮组：组上写的外观是组里按钮的默认值（按钮自己写的优先）。
//! 实现就是一个 provider：把外观作为 `button.Props` 补丁提供给子树，按钮合并参数时自然叠上。
//!
//!   const g = ui.buttonGroup(.{ .variant = .outline, .tone = .neutral });
//!   defer g.end();
const ui = @import("ui");
const Ui = @import("../root.zig").Ui;
const button = @import("button.zig");

pub const Part = enum {
    root,
    pub const component = "button_group";
};

pub const Orientation = enum { horizontal, vertical };
pub const Look = struct { orientation: Orientation = .horizontal };

pub const Own = struct {
    orientation: ?Orientation = null,
    variant: ?button.Variant = null,
    tone: ?button.Tone = null,
    size: ?button.Size = null,
    radius: ?ui.Radius = null,
};

pub const docs = .{
    .orientation = "排列方向",
    .variant = "组里按钮的默认样式",
    .tone = "组里按钮的默认色调",
    .size = "组里按钮的默认字号",
    .radius = "组里按钮的默认圆角",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .layout = .{ .direction = .row, .align_items = .stretch }, .a11y = .{ .role = .group } } },
    .variants = .{ .orientation = .{ .vertical = .{ .root = .{ .layout = .{ .direction = .column } } } } },
};

pub fn buttonGroup(u: *Ui, o: Props) ui.Scope(@This()) {
    const m = u.resolve(@This(), o);
    const el = u.open(@This(), "", &m, u.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    u.provide(button.Props, .{ .variant = m.variant, .tone = m.tone, .size = m.size, .radius = m.radius });
    u.provide(button.InGroup, .{});
    return el.scope();
}
