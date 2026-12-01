//! 卡片：容器组件返回作用域，子元素写在两行之间，靠 defer 收尾。
//!
//!   const c = ui.card(.{ .title = "岩石材质" });
//!   defer c.end();
const ui = @import("ui");
const Context = @import("../root.zig").Context;

pub const Part = enum {
    root,
    title,
    pub const component = "card";
};

pub const Variant = enum { surface, outline, ghost };
pub const Look = struct { variant: Variant = .surface, padding: ui.Space = .md };

pub const Own = struct {
    title: ?[]const u8 = null,
    variant: ?Variant = null,
    padding: ?ui.Space = null,
};

pub const docs = .{
    .title = "标题；不写不显示标题行",
    .variant = "样式",
    .padding = "内边距档位",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .sm }, .look = .{ .radius = .{ .all = .md } }, .a11y = .{ .role = .group } },
        .title = .{ .text = .{ .weight = .semibold }, .look = .{ .foreground = .text }, .a11y = .{ .role = .heading } },
    },
    .variants = .{
        .variant = .{
            .surface = .{ .root = .{ .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border } } } },
            .outline = .{ .root = .{ .look = .{ .border = .{ .width = .xxs, .color = .border } } } },
        },
        .padding = ui.axisTable(Part, .root, "layout", "padding", ui.Space),
    },
};

pub fn card(u: *Context, o: Props) ui.Scope(@This()) {
    const m = u.resolve(@This(), o);
    const title = m.title orelse "";
    const el = u.open(@This(), title, &m, u.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    if (title.len > 0) el.leaf(.title, title);
    return el.scope();
}
