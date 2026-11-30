//! 卡片：容器组件返回作用域，子元素写在两行之间，靠 defer 收尾。
//!
//!   const c = ui.card(.{ .title = "岩石材质" });
//!   defer c.end();
const ui = @import("../ui/root.zig");

pub const Part = enum {
    root,
    title,
    pub const component = "card";
};

pub const Variant = enum { surface, outline, ghost };
pub const Look = struct { variant: Variant = .surface, padding: ui.Space = .md };

pub const Options = struct {
    title: []const u8 = "",
    variant: ?Variant = null,
    padding: ?ui.Space = null,
    sx: ui.Sx = .{},
    parts: ui.PartStyles(Part) = .{},

    pub const docs = .{
        .title = "标题；空串不显示标题行",
        .variant = "样式",
        .padding = "内边距档位",
        .sx = "改根部件的样式",
        .parts = "改部件的样式",
    };
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .base = .{ .direction = .column, .gap = .sm, .radius = .md } },
        .title = .{ .base = .{ .weight = .semibold, .foreground = .text } },
    },
    .variants = .{
        .variant = .{
            .surface = .{ .root = .{ .base = .{ .background = .surface, .border = .border, .border_width = .xxs } } },
            .outline = .{ .root = .{ .base = .{ .border = .border, .border_width = .xxs } } },
        },
        .padding = ui.axisTable(Part, .root, "padding_x", ui.Space),
    },
};

pub fn card(u: *ui.Ui, o: Options) ui.Scope(Part) {
    const look = ui.resolveLook(Look, o, &.{u.themeDefaults(@This())});
    const el = u.open(Part, o.title, u.recipeParts(@TypeOf(recipe), &recipe, look), o.sx, o.parts);
    if (o.title.len > 0) el.leaf(.title, o.title);
    return el.scope();
}
