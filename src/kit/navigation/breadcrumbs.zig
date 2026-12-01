//! 面包屑：当前页在层级里的位置。最后一项是当前页（不是链接），前面各级是次要色、悬停出下划线的链接，中间隔着右向的 chevron。
//! 对照 vue-tsx-pro navigation/Breadcrumbs。
//!
//!   if (g.breadcrumbs("订单位置", &.{ .{ .label = "首页", .icon = &kit.lucide.house }, .{ .label = "订单" }, .{ .label = "#10234" } }, .{})) |i| go(i);
//!
//! 返回这一帧点了哪一级（在 items 里的位置）。路径太长时 max_items 把中间几级收进菜单（保留第一项和最后两项，
//! 同 Radix Themes），不会把布局撑乱。文字小一号，当前页正文色、中等粗细，放不下换行。
//! 读屏：整条是一组导航（名称是 label），分隔符隐藏。
//!
//! 和 vue-tsx-pro 的不同：没有地址和路由，各级是点了返回位置的链接（对面是 href / onNavigate）；当前页的 aria-current 还没有
//!（读屏树还没有这个属性）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");
const link = @import("../base/link.zig");
const menu = @import("../overlay/menu.zig");
const button = @import("../base/button.zig");

pub const Part = enum {
    root,
    item,
    label,
    label_icon,
    current,
    separator,
    expand,
    pub const component = "breadcrumbs";
};

pub const Look = struct {};

pub const Own = struct {
    /// 超过这么多项时折叠中间部分（保留第一项与最后两项），被折叠的各级放进菜单
    max_items: ?u32 = null,
    /// 分隔符图标，默认右向的 chevron
    separator: ?*const ui.Vector = null,
};

pub const docs = .{
    .max_items = "超过这么多项时折叠中间部分（保留第一项与最后两项），被折叠的各级放进菜单",
    .separator = "分隔符图标，默认右向的 chevron",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const sub = .{ .label = link, .expand = button };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .row, .wrap = .on, .align_items = .center, .gap = .xs }, .text = .{ .size = .sm }, .a11y = .{ .role = .navigation } },
        .item = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .min_width = .none } },
        .current = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs }, .look = .{ .foreground = .text }, .text = .{ .weight = .medium } },
        .label_icon = icon_mod.box,
        .separator = merged: {
            var d = icon_mod.box;
            d.look.foreground = .text_muted;
            break :merged d;
        },
    },
};

/// 一级路径
pub const Crumb = struct {
    label: []const u8,
    /// 文字前的图标
    icon: ?*const ui.Vector = null,
};

/// items 是从根到当前页的路径（最后一项是当前页）；返回这一帧点了的那一级
pub fn breadcrumbs(g: *Gui, label: []const u8, items: []const Crumb, o: Props) ?usize {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    if (items.len == 0) return null;
    const sep_icon = m.separator orelse &kit.lucide.chevron_right;
    const last = items.len - 1;
    // 第一项与最后两项总是留着：再多出来的才有东西可折
    const collapse = if (m.max_items) |mx| items.len > @max(mx, 3) else false;
    var picked: ?usize = null;
    var i: usize = 0;
    while (i < items.len) : (i += 1) {
        _ = g.core.key(@as(u64, i));
        const it = el.child(.item, "");
        defer it.close();
        if (collapse and i == 1) {
            // 折叠处：菜单按钮，被折叠的各级在菜单里
            const r = button.iconButton(g, g.t(.breadcrumbs_expand), &kit.lucide.ellipsis, el.sub(.expand, .{ .size = .sm }));
            if (g.menu(r, .{})) |mn| {
                defer mn.end();
                for (items[1 .. items.len - 2], 1..) |hidden, k| {
                    _ = g.core.key(@as(u64, k));
                    if (mn.item(hidden.label, .{ .icon = hidden.icon })) picked = k;
                }
            }
            it.vectorLeaf(.separator, sep_icon, null);
            i = items.len - 3;
            continue;
        }
        const c = items[i];
        if (i == last) {
            const cur = it.child(.current, c.label);
            defer cur.close();
            if (c.icon) |v| cur.vectorLeaf(.label_icon, v, null);
            cur.leaf(.label, c.label);
        } else {
            if (link.link(g, c.label, el.sub(.label, .{ .tone = .muted, .underline = .hover, .icon = c.icon })).clicked) picked = i;
            it.vectorLeaf(.separator, sep_icon, &.{ .a11y = .{ .hidden = .on } });
        }
    }
    return picked;
}

test "面包屑：最后一项是当前页（不是链接），前面是链接、点了返回位置；max_items 把中间收进菜单" {
    const D = struct {
        picked: ?usize = null,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            if (g.breadcrumbs("订单位置", &.{ .{ .label = "首页", .icon = &kit.lucide.house }, .{ .label = "订单" }, .{ .label = "#10234" } }, .{})) |i| d.picked = i;
            if (g.breadcrumbs("设计稿位置", &.{ .{ .label = "首页" }, .{ .label = "项目" }, .{ .label = "官网改版" }, .{ .label = "设计稿" }, .{ .label = "2026 秋季" }, .{ .label = "首页 v3.fig" } }, .{ .max_items = 4 })) |i| d.picked = i;
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    const t = std.testing;
    try h.frame();
    try t.expectEqual(ui.Role.navigation, (try h.get(.{ .component = "breadcrumbs", .part = "root" })).node.props.a11y.role);
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "link", .part = "root", .text = "#10234" }));
    try h.click(.{ .component = "link", .text = "订单" });
    try t.expectEqual(@as(?usize, 1), d.picked);
    // 折叠：只显示首页、…、最后两项；菜单里是中间三级
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "link", .text = "官网改版" }));
    try h.click(.{ .component = "button", .text = "显示被折叠的路径" });
    try h.frame();
    try h.click(.{ .component = "menu", .part = "item", .text = "官网改版" });
    try t.expectEqual(@as(?usize, 2), d.picked);
}
