//! 文字链接：默认带下划线（正文里的链接不能只靠颜色区分，WCAG 1.4.1）。对照 vue-tsx-pro base/Link。
//!
//!   if (g.link("查看订单", .{}).clicked) app.page = .orders;
//!   _ = g.link("帮助文档", .{ .underline = .hover, .tone = .muted });
//!
//! 色调同 Text（accent 默认、muted 悬停时换成正文色）；下划线 always / hover / none。键盘能聚焦，Enter 激活。
//!
//! 和 vue-tsx-pro 的不同：桌面程序里没有地址和路由，链接是点了回调的文字（返回值的 clicked）；没有 external（新窗口打开）。
//! 未做（记下）：下划线平时半透明、悬停变实色（画布的下划线还不能单独设颜色和偏移）、写在段落里跟着文字折行（要用 prose 的标记）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    /// 文字前的图标（写了 icon 时）
    icon,
    /// 写了 icon 时的文字（下划线只画在文字上）
    label,
    pub const component = "link";
};

pub const Tone = enum { accent, neutral, muted, info, success, warning, danger };
pub const Underline = enum { always, hover, none };
pub const Look = struct { tone: Tone = .accent, underline: Underline = .always };

pub const Own = struct {
    tone: ?Tone = null,
    underline: ?Underline = null,
    /// 文字前的图标（整块是链接，下划线只画在文字上）
    icon: ?*const ui.Vector = null,
};

pub const docs = .{
    .tone = "色调，默认 accent；muted 悬停时换成正文色（导航、页脚的次要链接）",
    .underline = "下划线：always 一直有（正文里，默认），hover 悬停才有（列表、卡片里），none 没有（导航菜单）",
    .icon = "文字前的图标（整块是链接，下划线只画在文字上）",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{
        .look = .{ .radius = .{ .all = .xs } },
        .input = .{ .focusable = .on, .cursor = .pointer },
        .a11y = .{ .role = .link },
        .states = .{ .focus = .{ .ring = .accent } },
    }, .icon = merged: {
        var d = @import("icon.zig").box;
        d.input.follow_parent = .on;
        break :merged d;
    }, .label = .{ .input = .{ .follow_parent = .on } } },
    .variants = .{
        .tone = .{
            .accent = .{ .root = .{ .look = .{ .foreground = .accent_text } } },
            .neutral = .{ .root = .{ .look = .{ .foreground = .text } } },
            .muted = .{ .root = .{ .look = .{ .foreground = .text_muted }, .states = .{ .hover = .{ .foreground = .text } } } },
            .info = .{ .root = .{ .look = .{ .foreground = .info_text } } },
            .success = .{ .root = .{ .look = .{ .foreground = .success_text } } },
            .warning = .{ .root = .{ .look = .{ .foreground = .warning_text } } },
            .danger = .{ .root = .{ .look = .{ .foreground = .danger_text } } },
        },
        .underline = .{
            .always = .{ .root = .{ .look = .{ .decoration = .underline } }, .label = .{ .look = .{ .decoration = .underline } } },
            .hover = .{ .root = .{ .look = .{ .decoration = .none }, .states = .{ .hover = .{ .decoration = .underline } } }, .label = .{ .look = .{ .decoration = .none }, .states = .{ .hover = .{ .decoration = .underline } } } },
            .none = .{ .root = .{ .look = .{ .decoration = .none } }, .label = .{ .look = .{ .decoration = .none } } },
        },
    },
};

pub fn link(g: *Gui, text: []const u8, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), if (m.icon == null) text else "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    // 带图标：横排图标和文字，读屏名称是文字
    if (m.icon) |v| {
        el.patchRoot(&.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs }, .a11y = .{ .label = text } });
        el.vectorLeaf(.icon, v, null);
        el.leaf(.label, text);
    }
    return el.response();
}

test "链接：点了 clicked、读屏是 link、默认带下划线；hover 档只在悬停时有下划线" {
    const D = struct {
        n: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const row = g.flex(.{});
            defer row.end();
            if (g.link("查看订单", .{}).clicked) d.n += 1;
            _ = g.link("帮助", .{ .underline = .hover });
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const a = try h.get(.{ .component = "link", .text = "查看订单" });
    try std.testing.expectEqual(ui.Role.link, a.node.props.a11y.role);
    try std.testing.expectEqual(ui.Decoration.underline, a.node.props.look.decoration);
    try h.click(.{ .component = "link", .text = "查看订单" });
    try std.testing.expectEqual(@as(u32, 1), d.n);
    try h.hover(.{ .component = "link", .text = "帮助" });
    const b = try h.get(.{ .component = "link", .text = "帮助" });
    try std.testing.expectEqual(ui.Decoration.underline, b.node.props.lookFor(b.node.flags).decoration);
}
