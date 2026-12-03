//! 文字链接：默认带下划线（正文里的链接不能只靠颜色区分，WCAG 1.4.1）。对照 vue-tsx-pro base/Link。
//!
//!   if (g.link("查看订单", .{}).clicked) app.page = .orders;
//!   _ = g.link("帮助文档", .{ .underline = .hover, .tone = .muted });
//!   _ = g.link("Zig 文档", .{ .url = "https://ziglang.org/documentation/" });   // 外部链接：系统浏览器打开
//!
//! 色调同 Text（accent 默认、muted 悬停时换成正文色）；下划线 always / hover / none。键盘能聚焦，Enter 激活。
//! 外部链接（url）：文字后是外链图标、读屏名称后补“（在浏览器中打开）”，点了由宿主交给系统浏览器（`Core.openUrl`），
//! 右键 / Shift+F10 弹出“打开链接、复制链接地址”（网页里是浏览器自己的右键菜单）。LinkButton / IconLinkButton 的外部链接也走这里（`external`）。
//!
//! 和 vue-tsx-pro 的不同：桌面程序里没有站内地址和路由，站内链接是点了回调的文字（返回值的 clicked）；
//! 对面的 href + external 合成一个 url（只有外部链接有地址）；读屏提示是“在浏览器中打开”（对面“在新窗口打开”）。
//! 未做（记下）：下划线平时半透明、悬停变实色（画布的下划线还不能单独设颜色和偏移）、写在段落里跟着文字折行（要用 prose 的标记）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const lucide = @import("lucide.zig");

pub const Part = enum {
    root,
    /// 文字前的图标（写了 icon 时）
    icon,
    /// 写了 icon 或 url 时的文字（下划线只画在文字上）
    label,
    /// 外链图标（写了 url 时）
    icon_end,
    pub const component = "link";
};

pub const Tone = enum { accent, neutral, muted, info, success, warning, danger, inherit };
pub const Underline = enum { always, hover, none };
pub const Look = struct { tone: Tone = .accent, underline: Underline = .always };

pub const Own = struct {
    tone: ?Tone = null,
    underline: ?Underline = null,
    /// 文字前的图标（整块是链接，下划线只画在文字上）
    icon: ?*const ui.Vector = null,
    /// 外部链接的地址（http / https / mailto）：点了用系统浏览器打开
    url: ?[]const u8 = null,
};

pub const docs = .{
    .tone = "色调，默认 accent；muted 悬停时换成正文色（导航、页脚的次要链接）；inherit 跟着所在处的文字色（实底横幅里）",
    .underline = "下划线：always 一直有（正文里，默认），hover 悬停才有（列表、卡片里），none 没有（导航菜单）",
    .icon = "文字前的图标（整块是链接，下划线只画在文字上）",
    .url = "外部链接的地址（http / https / mailto）：点了用系统浏览器打开，文字后有外链图标、读屏提示，右键可复制地址",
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
    }, .label = .{ .input = .{ .follow_parent = .on } }, .icon_end = merged: {
        var d = @import("icon.zig").box;
        d.input.follow_parent = .on;
        break :merged d;
    } },
    .variants = .{
        .tone = .{
            .accent = .{ .root = .{ .look = .{ .foreground = .accent_text } } },
            .neutral = .{ .root = .{ .look = .{ .foreground = .text } } },
            .muted = .{ .root = .{ .look = .{ .foreground = .text_muted }, .states = .{ .hover = .{ .foreground = .text } } } },
            .info = .{ .root = .{ .look = .{ .foreground = .info_text } } },
            .success = .{ .root = .{ .look = .{ .foreground = .success_text } } },
            .warning = .{ .root = .{ .look = .{ .foreground = .warning_text } } },
            .danger = .{ .root = .{ .look = .{ .foreground = .danger_text } } },
            // 跟着所在处的文字色（实底横幅、提示条里，对比度才够）
            .inherit = .{ .root = .{ .look = .{ .foreground = .current } } },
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
    const parts = m.icon != null or m.url != null;
    const el = g.open(@This(), if (parts) "" else text, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    // 带图标或外链：横排图标和文字，读屏名称是文字（外链补上提示）
    if (parts) {
        el.patchRoot(&.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs }, .a11y = .{ .label = externalName(g, text, m.url) } });
        if (m.icon) |v| el.vectorLeaf(.icon, v, null);
        el.leaf(.label, text);
        if (m.url) |url| if (opensBrowser(url)) el.vectorLeaf(.icon_end, &lucide.arrow_up_right, null);
    }
    const r = el.response();
    el.close();
    if (m.url) |url| external(g, r, url);
    return r;
}

/// 地址由浏览器打开（http / https）：mailto 这类交给别的程序，不加外链图标和“在浏览器中打开”（同对面不写 external 的邮件链接）
pub fn opensBrowser(url: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(url, "http://") or std.ascii.startsWithIgnoreCase(url, "https://");
}

/// 读屏名称：由浏览器打开的外部链接在名称后补“（在浏览器中打开）”
pub fn externalName(g: *Gui, name: []const u8, url: ?[]const u8) []const u8 {
    const u = url orelse return name;
    return if (opensBrowser(u)) g.core.fmt("{s}{s}", .{ name, g.t(.link_new_window) }) else name;
}

/// 外部链接的行为（Link、LinkButton、IconLinkButton 共用）：点了用系统浏览器打开；右键 / Shift+F10 弹出
/// “打开链接、复制链接地址”。r 是已经建好的链接节点的响应（菜单是它后面的浮层）
pub fn external(g: *Gui, r: ui.Response, url: []const u8) void {
    if (r.clicked) g.core.openUrl(url);
    if (g.contextMenu(r.id, .{})) |menu| {
        defer menu.end();
        if (menu.item(g.t(.link_open), .{ .icon = &lucide.external_link })) g.core.openUrl(url);
        if (menu.item(g.t(.link_copy), .{ .icon = &lucide.link })) g.core.copyText(url);
    }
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
    var g = kit.testGui();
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

test "外部链接：外链图标、读屏提示；点了交给宿主打开；右键菜单能打开、复制地址；LinkButton / IconLinkButton 同样" {
    const url = "https://ziglang.org/";
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            const row = g.flex(.{});
            defer row.end();
            _ = g.link("Zig", .{ .url = url });
            _ = g.linkButton("文档", url, .{});
            _ = g.linkButton("新建", null, .{ .disabled = true });
            _ = g.iconLinkButton("手册", &lucide.book_open, url, .{});
            _ = g.linkButton("发邮件", "mailto:hi@example.com", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    try h.frame();
    const t = std.testing;
    const a = try h.get(.{ .component = "link", .part = "root" });
    try t.expectEqualStrings("Zig（在浏览器中打开）", a.node.props.a11y.label.?);
    _ = try h.get(.{ .component = "link", .part = "icon_end" });
    try h.click(.{ .component = "link", .part = "root" });
    try t.expectEqualStrings(url, g.core.takeOpenUrl().?);

    // 按钮样子的链接：读屏是 link，外链有后置图标和提示；不可用的不能聚焦、仍是 link
    const doc = try h.get(.{ .component = "button", .part = "root", .text = "文档（在浏览器中打开）" });
    try t.expectEqual(ui.Role.link, doc.node.props.a11y.role);
    try t.expectEqual(ui.Color.accent, doc.node.props.look.background);
    _ = try h.get(.{ .component = "button", .part = "icon_end" });
    const off = try h.get(.{ .component = "button", .part = "root", .text = "新建" });
    try t.expectEqual(ui.Role.link, off.node.props.a11y.role);
    try t.expect(off.node.flags.disabled);
    const book = try h.get(.{ .component = "button", .part = "root", .text = "手册（在浏览器中打开）" });
    try t.expectEqual(ui.Role.link, book.node.props.a11y.role);
    try t.expectEqual(ui.Color.transparent, book.node.props.look.background);
    try h.click(.{ .component = "button", .part = "root", .text = "手册（在浏览器中打开）" });
    try t.expectEqualStrings(url, g.core.takeOpenUrl().?);
    // 邮件链接交给邮件程序：不说“在浏览器中打开”、没有外链图标
    const mail = try h.get(.{ .component = "button", .part = "root", .text = "发邮件" });
    try t.expectEqualStrings("发邮件", mail.node.props.a11y.label.?);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "button", .part = "icon_end" }));

    // 右键：弹出菜单，“复制链接地址”放进剪贴板，“打开链接”交给宿主
    try h.rightClick(.{ .component = "link", .part = "root" });
    try h.click(.{ .component = "menu", .part = "item", .text = "复制链接地址" });
    try t.expectEqualStrings(url, g.core.takeCopy().?);
    try h.rightClick(.{ .component = "button", .part = "root", .text = "文档（在浏览器中打开）" });
    // 菜单换到另一个链接下：排版树不变、节点下标变了（曾按下标复用上一帧布局，点不到菜单项）
    try h.click(.{ .component = "menu", .part = "item", .text = "打开链接" });
    try t.expectEqualStrings(url, g.core.takeOpenUrl().?);
}
