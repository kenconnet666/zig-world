//! 用户按钮：头像 + 名字（可带一行说明）+ 展开箭头，做账号菜单、切换账号的触发器；放在顶栏、侧栏底部。
//! 对照 vue-tsx-pro display/UserButton。
//!
//!   const r = g.userButton("林小满", .{ .image = &photo });
//!   if (g.menu(r, .{})) |m| { defer m.end(); ... }                     账号菜单：传它的返回值
//!   _ = g.userButton("林小满", .{ .description = "采购部 · 管理员" });   两行：名字与说明，占满一行
//!   _ = g.userButton("林小满", .{ .compact = true });                    只剩头像（名字是按钮的名称）
//!
//! 没有说明时是一颗圆角的胶囊（顶栏）；有说明时是占满宽度的一行、圆角 md（侧栏底部），箭头换成上下双箭头。
//! 外观同对面：透明底、悬停浅底；内边距上下 xs、起始 xs、结束 sm；头像 sm；名字 0.93em 中等、说明 0.86em 次要色，
//! 放不下省略；箭头次要色。名字写在旁边时头像只是装饰（不然按钮的名称里名字出现两遍）。
//!
//! 按下有波纹（同对面 ButtonBase；关掉写 `.motion = .{ .ripple = .off }`）。
//! 和 vue-tsx-pro 的不同：按钮的行为（角色、焦点、Enter / 空格）是内核给的，不套 ButtonBase。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const avatar = @import("avatar.zig");
const icon_box = @import("../base/icon.zig").box;

pub const Part = enum {
    root,
    /// 名字与说明的外层
    text,
    name,
    description,
    /// 结束边的箭头
    indicator,
    pub const component = "user_button";
};

pub const Look = struct { compact: bool = false, described: bool = false };

pub const Own = struct {
    /// 只显示头像（顶栏空间紧、侧栏收起时）
    compact: ?bool = null,
    /// 名字下面的一行说明：部门、角色、邮箱
    description: ?[]const u8 = null,
    /// 头像图片；没有时显示名字的首字母
    image: ?*const ui.Bitmap = null,
    /// 结束边的箭头；默认 chevron_down，有说明时 chevrons_up_down
    indicator_icon: ?*const ui.Vector = null,
    /// 不要箭头
    no_indicator: ?bool = null,
};

pub const docs = .{
    .compact = "只显示头像（名字成为按钮的名称）",
    .description = "名字下面的一行说明；写了时按钮占满一行（侧栏底部）",
    .image = "头像图片；没有时显示名字的首字母",
    .indicator_icon = "结束边的箭头；默认 chevron_down，有说明时 chevrons_up_down",
    .no_indicator = "不要箭头",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());


pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .shrink = .off, .padding = .{ .y = .xs, .left = .xs, .right = .sm } },
            .look = .{ .foreground = .text, .radius = .{ .all = .full } },
            .text = .{ .@"align" = .start },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .button },
            // 按下的波纹同对面 ButtonBase（默认开）
            .motion = .{ .transition = .colors, .duration = .fast, .ripple = .on },
            .states = .{ .hover = .{ .background = .fill_hover }, .focus = .{ .ring = .accent } },
        },
        .text = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none } },
        // 名字、说明放不下省略
        .name = .{ .text = .{ .weight = .medium, .wrap = .off, .truncate = .on }, .raw = .{ .font_scale = 0.93 } },
        .description = .{ .look = .{ .foreground = .text_muted }, .text = .{ .wrap = .off, .truncate = .on }, .raw = .{ .font_scale = 0.86 } },
        .indicator = muted: {
            var d = icon_box;
            d.look.foreground = .text_muted;
            break :muted d;
        },
    },
    .variants = .{ .compact = .{ .@"true" = .{ .root = .{ .layout = .{ .padding = .{ .all = .xs } } } } } },
    // 有说明：占满宽度的一行（侧栏底部），圆角随普通的行
    .compound = &.{.{ .when = .{ .described = true, .compact = false }, .parts = .{ .root = .{ .layout = .{ .width = .fill, .padding = .{ .x = .sm } }, .look = .{ .radius = .{ .all = .md } } } } }},
};

pub fn userButton(g: *Gui, name: []const u8, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    const short = m.compact orelse false;
    const described = m.description != null;
    const el = g.open(@This(), name, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .compact = short, .described = described }));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = name } });
    _ = avatar.avatar(g, name, .{ .image = m.image, .size = .sm, .decorative = !short });
    if (!short) {
        const tx = el.child(.text, "");
        tx.leaf(.name, name);
        if (m.description) |d| tx.leaf(.description, d);
        tx.close();
        if (!(m.no_indicator orelse false)) el.vectorLeaf(.indicator, m.indicator_icon orelse if (described) &kit.lucide.chevrons_up_down else &kit.lucide.chevron_down, &.{ .a11y = .{ .hidden = .on } });
    }
    return el.response();
}

test "用户按钮：头像 + 名字 + 箭头，头像是装饰；有说明时占满一行、双箭头；compact 只剩头像、名字是按钮的名称" {
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start }, .raw = .{ .width_px = 300 } });
            defer col.end();
            _ = g.userButton("林小满", .{});
            _ = g.userButton("周一航", .{ .compact = true });
            _ = g.userButton("吴悠", .{ .description = "采购部 · 管理员" });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{ .width = 400, .height = 400 });
    const t = std.testing;
    try h.frame();
    const first = try h.get(.{ .component = "user_button", .text = "林小满" });
    try t.expectEqual(ui.Role.button, first.node.props.a11y.role);
    try t.expectEqual(ui.Switch.on, first.node.props.motion.ripple);
    const av = try h.get(.{ .component = "avatar", .text = "林小满" });
    try t.expectEqual(ui.Switch.on, av.node.props.a11y.hidden);
    try t.expect(first.box.w < 200);
    const compact = try h.get(.{ .component = "user_button", .text = "周一航" });
    try t.expectEqualStrings("周一航", compact.node.props.a11y.label.?);
    try t.expectEqual(@as(usize, 2), h.count(.{ .component = "user_button", .part = "name" }));
    const wide = try h.get(.{ .component = "user_button", .text = "吴悠" });
    try t.expectApproxEqAbs(@as(f32, 300), wide.box.w, 0.5);
}
