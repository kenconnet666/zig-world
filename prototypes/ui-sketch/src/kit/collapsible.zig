//! 可折叠区：收起时返回 null，里面的界面代码整段不执行（零成本），展开时返回作用域。
//! `open` 传指针时由调用方控制，传 null 时状态按元素 id 存在内核里（对应 vue-tsx-pro 的受控 / 非受控）。
//!
//!   if (ui.collapsible("高级选项", .{})) |s| {
//!       defer s.end();
//!       ...
//!   }
const ui = @import("../ui/root.zig");

pub const Part = enum {
    root,
    header,
    indicator,
    body,
    pub const component = "collapsible";
};

pub const Look = struct {};

pub const Options = struct {
    open: ?*bool = null,
    default_open: bool = false,
    sx: ui.Sx = .{},
    parts: ui.PartStyles(Part) = .{},

    pub const docs = .{
        .open = "展开状态（受控）；不传时组件自己记",
        .default_open = "不受控时一开始是否展开",
        .sx = "改根部件的样式",
        .parts = "改部件的样式",
    };
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .base = .{ .direction = .column, .gap = .xs } },
        .header = .{ .base = .{ .direction = .row, .gap = .sm, .weight = .medium }, .hover = .{ .background = .fill_hover } },
        .indicator = .{ .base = .{ .foreground = .text_muted } },
    },
};

pub fn collapsible(u: *ui.Ui, title: []const u8, o: Options) ?ui.Scope(Part) {
    const el = u.open(Part, title, u.recipeParts(@TypeOf(recipe), &recipe, .{}), o.sx, o.parts);
    const open = o.open orelse u.state(bool, el.id(), o.default_open);
    if (el.response().clicked) open.* = !open.*;
    el.leaf(.header, title);
    el.leaf(.indicator, if (open.*) u.t(.collapse) else u.t(.expand));
    if (!open.*) {
        el.close();
        return null;
    }
    return el.scope();
}
