//! 缩写：点状下划线，指针停上去、键盘聚焦时显示全称。对照 vue-tsx-pro base/Abbr。
//!
//!   const p = g.paragraph(.{});
//!   defer p.end();
//!   _ = g.abbr("SLA", "服务等级协议", .{});
//!   _ = g.text(" 承诺可用率 99.9%。", .{});
//!
//! 全称放在 Tooltip 里（停 0.2 秒）：缩写能聚焦（Tab 能到），读屏把全称作为描述念出来；第一次出现时最好仍把全称写在正文里。
//! 外观同对面：点状下划线、帮助光标、圆角 xs、键盘聚焦时的焦点环。
//! 和 vue-tsx-pro 的不同：没有触屏点按打开（桌面没有触屏的停留）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    pub const component = "abbr";
};

pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const managed = .{ .root = .{ .a11y = .{.description} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{ .root = .{
    .look = .{ .decoration = .dotted, .radius = .{ .all = .xs } },
    .input = .{ .focusable = .on, .cursor = .help },
    .states = .{ .focus = .{ .ring = .accent } },
} } };

/// text 是缩写，title 是全称（显示在提示里、读屏作为描述）
pub fn abbr(g: *Gui, text: []const u8, title: []const u8, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), text, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .description = title } });
    el.close();
    const r = el.response();
    g.tooltip(r, title, .{ .delay = 0.2 });
    return r;
}

test "缩写：点状下划线、帮助光标、能聚焦；全称是读屏的描述，键盘聚焦时显示在提示里" {
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            const box = g.flex(.{ .raw = .{ .padding_px = .{ 80, 20, 20, 20 } } });
            defer box.end();
            const p = g.paragraph(.{});
            defer p.end();
            _ = g.abbr("SLA", "服务等级协议", .{});
            _ = g.text(" 承诺 99.9%", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 300 });
    try h.frame();
    const t = std.testing;
    const a = try h.get(.{ .component = "abbr" });
    try t.expectEqual(ui.Decoration.dotted, a.node.props.look.decoration);
    try t.expectEqualStrings("服务等级协议", a.node.props.a11y.description.?);
    try h.hover(.{ .component = "abbr" });
    try t.expectEqual(ui.Cursor.help, h.core().cursor());
    try h.press(.tab);
    try t.expectEqualStrings("SLA", h.focused().?.node.text);
    try h.frame();
    const tip = try h.get(.{ .component = "tooltip" });
    _ = tip;
    _ = try h.get(.{ .text = "服务等级协议" });
}
