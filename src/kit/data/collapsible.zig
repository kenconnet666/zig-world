//! 可折叠区：收起时返回 null，里面的界面代码整段不执行；展开时返回作用域。
//! `open` 传指针时由调用方控制，不传时状态按元素 id 存在内核里。
//!
//!   if (g.collapsible("高级选项", .{})) |s| {
//!       defer s.end();
//!       ...
//!   }
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    header,
    indicator,
    pub const component = "collapsible";
};

pub const Look = struct {};

pub const Own = struct {
    open: ?*bool = null,
    default_open: ?bool = null,
};

pub const docs = .{
    .open = "展开状态（受控）；不传时组件自己记",
    .default_open = "不受控时一开始是否展开",
};

pub const managed = .{ .header = .{ .a11y = .{ .role, .expanded } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xs } },
        .header = .{ .layout = .{ .direction = .row, .gap = .sm }, .text = .{ .weight = .medium }, .input = .{ .focusable = .on, .cursor = .pointer }, .a11y = .{ .role = .button }, .states = .{ .hover = .{ .background = .fill_hover } } },
        .indicator = .{ .look = .{ .foreground = .text_muted } },
    },
};

pub fn collapsible(g: *Gui, title: []const u8, o: Props) ?ui.Scope(@This()) {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), title, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    const open = m.open orelse g.state(bool, el.id(), m.default_open orelse false);
    if (el.response().clicked) open.* = !open.*;
    el.setFlags(.{ .open = open.* });
    el.leaf(.header, title);
    el.leaf(.indicator, if (open.*) g.t(.collapse) else g.t(.expand));
    if (!open.*) {
        el.close();
        return null;
    }
    return el.scope();
}
