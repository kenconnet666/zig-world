//! 横向导航（顶部菜单）：一行链接，有子项的是下拉菜单；放不下时后面的收进“更多”菜单。后台的顶栏、门户的主导航。
//! 对照 vue-tsx-pro navigation/NavBar；侧边的多级导航用 NavList。
//!
//!   const items = [_]kit.nav_bar.Item{
//!       .{ .label = "工作台", .icon = &kit.lucide.house, .current = page == .home },
//!       .{ .label = "采购", .children = &.{ .{ .label = "采购单" }, .{ .label = "供应商" } } },
//!       .{ .label = "报表", .badge = 3 },
//!   };
//!   if (g.navBar("主导航", &items, .{})) |picked| go(picked);       // 点了哪一项（顶层的链接或菜单里的子项），指向 items 里的那一项
//!
//! 外观同对面：链接、菜单按钮、“更多”同一个样子——至少一个控件高、左右 md、圆角 md、中等字重、次要色，悬停正文色加浅底；
//! 当前页（子项里有当前页时它的菜单按钮也算）品牌色文字、底边一条 2px 品牌色、下面两个角不圆；项间距 xs；计数是危险色的小徽标（99+）。
//! 下拉菜单是 Menu（↑↓ 移动、Esc 关闭回到按钮）。放不下：按上一帧量的各项宽度算放得下前几项，其余收进“更多”
//!（菜单里有子项的项按分组列出）；收起来的项不建，不占位、读屏和 Tab 都跳过。
//!
//! 和 vue-tsx-pro 的不同：没有地址和路由，当前页由应用写在项的 `current` 上，点了哪一项返回它（同 NavList）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");

pub const Part = enum {
    root,
    list,
    /// 一项：链接或有子项时的菜单按钮（同一个样子）
    link,
    /// “更多”按钮
    more,
    icon,
    label,
    chevron,
    pub const component = "nav_bar";
};

/// 一项：有 children 的是下拉菜单（一层），没有的是链接
pub const Item = struct {
    label: []const u8,
    icon: ?*const ui.Vector = null,
    children: []const Item = &.{},
    /// 计数角标（待办、未读），0 不显示
    badge: u32 = 0,
    disabled: bool = false,
    /// 当前页（应用自己知道）
    current: bool = false,
    /// 是一组（目录）：没有子项时也不当链接，NavMenu 里空目录不显示；有 children 时不用写
    group: bool = false,

    /// 是不是一组（有子项或标了 group）
    pub fn isGroup(it: Item) bool {
        return it.group or it.children.len > 0;
    }

    /// 它或它的子项是不是当前页
    fn active(it: Item) bool {
        if (it.current) return true;
        for (it.children) |c| if (c.active()) return true;
        return false;
    }
};

pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

/// 链接、菜单按钮、“更多”同一个样子
const link_div: ui.KitDiv = .{
    .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .min_height = .control, .padding = .{ .x = .md }, .shrink = .off },
    .look = .{ .foreground = .text_muted, .radius = .{ .all = .md } },
    .text = .{ .weight = .medium, .wrap = .off },
    .input = .{ .focusable = .on, .cursor = .pointer },
    .motion = .{ .transition = .colors, .duration = .fast },
    .states = .{ .hover = .{ .foreground = .text, .background = .fill_hover }, .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
};

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{ .layout = .{ .direction = .row, .min_width = .none }, .a11y = .{ .role = .navigation } },
    // 一行：放不下的项不建，收进“更多”
    .list = .{ .layout = .{ .direction = .row, .align_items = .stretch, .gap = .xs, .grow = .on, .min_width = .none, .overflow = .clip } },
    .link = link_div,
    .more = blk: {
        var d = link_div;
        d.a11y.role = .button;
        break :blk d;
    },
    .icon = .{ .layout = icon_mod.box.layout, .a11y = .{ .hidden = .on } },
    .label = .{},
    .chevron = .{ .layout = icon_mod.box.layout, .a11y = .{ .hidden = .on } },
} };

/// 当前页：品牌色文字（悬停也不变）、底边 2px 品牌色、下面两个角不圆（对面是 inset 的 box-shadow）
const current_div: ui.KitDiv = .{
    .look = .{ .foreground = .accent_text, .border = .{ .width = .xs, .color = .accent, .sides = .bottom }, .radius = .{ .bottom_left = .none, .bottom_right = .none } },
    .states = .{ .hover = .{ .foreground = .accent_text } },
};

const max_items = 32;

/// 跨帧：各项和“更多”上一帧量的宽（逻辑像素）、各项的 id
const State = struct {
    widths: [max_items]f32 = @splat(0),
    ids: [max_items]u64 = @splat(0),
    more_w: f32 = 40,
    more: u64 = 0,
    list: u64 = 0,
};

const Self = @This();

/// 横向导航：返回这一帧点了的那一项（顶层链接或菜单里的子项）
pub fn navBar(g: *Gui, label: []const u8, items: []const Item, o: Props) ?*const Item {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const s = g.state(State, el.id() ^ 0x4AB_BA00, .{});
    const scale = g.core.media.scale;
    const n = @min(items.len, max_items);
    // 量上一帧：建了的项更新宽度（没建的沿用上次量的）
    for (0..n) |i| if (s.ids[i] != 0) if (g.core.lastRect(s.ids[i])) |r| {
        s.widths[i] = r[2] / scale;
    };
    if (s.more != 0) if (g.core.lastRect(s.more)) |r| {
        s.more_w = r[2] / scale;
    };
    // 放得下前几项：全部放得下就全显示，否则给“更多”留出位置
    // 项间距（xs）按上一帧前两项的距离量，没有时估 4
    var gap: f32 = 4;
    if (n >= 2 and s.ids[0] != 0 and s.ids[1] != 0) if (g.core.lastRect(s.ids[0])) |a| if (g.core.lastRect(s.ids[1])) |b| {
        gap = @max(0, (b[0] - a[0] - a[2]) / scale);
    };
    var visible = n;
    if (s.list != 0) if (g.core.lastRect(s.list)) |r| {
        const avail = r[2] / scale;
        var total: f32 = 0;
        for (s.widths[0..n], 0..) |w, i| total += w + if (i > 0) gap else 0;
        if (total > avail + 0.5) {
            visible = 0;
            var used: f32 = s.more_w;
            for (s.widths[0..n]) |w| {
                if (used + gap + w > avail + 0.5) break;
                used += gap + w;
                visible += 1;
            }
        }
    };
    var picked: ?*const Item = null;
    _ = g.core.key(0x115);
    const list = el.child(.list, "");
    defer list.close();
    s.list = list.id();
    @memset(s.ids[0..n], 0);
    for (items[0..visible], 0..) |*it, i| {
        _ = g.core.key(i);
        const r = linkNode(g, el, if (it.isGroup()) .menu else .link, it);
        s.ids[i] = r.id;
        if (!it.isGroup()) {
            if (r.clicked and !it.disabled) picked = it;
        } else if (g.menu(r, .{})) |menu| {
            defer menu.end();
            if (menuLinks(menu, it.children)) |c| picked = c;
        }
    }
    s.more = 0;
    if (visible < n) {
        // “更多”：收起来的各项，有子项的按分组列出；里面有当前页时它也高亮
        _ = g.core.key(0x3E0E);
        var current = false;
        for (items[visible..n]) |it| current = current or it.active();
        const more = el.childWith(.more, "", if (current) &current_div else null);
        more.patchRoot(&.{ .a11y = .{ .label = g.t(.nav_bar_more) } });
        more.vectorLeaf(.icon, &kit.lucide.ellipsis, null);
        more.close();
        const r = more.response();
        s.more = r.id;
        if (g.menu(r, .{ .placement = .bottom_end })) |menu| {
            defer menu.end();
            for (items[visible..n]) |*it| {
                if (it.children.len > 0) {
                    menu.groupLabel(it.label);
                    if (menuLinks(menu, it.children)) |c| picked = c;
                } else if (menuLinks(menu, it[0..1])) |c| picked = c;
            }
        }
    }
    return picked;
}

/// 一项的节点：链接（role link、当前页）或菜单按钮（末尾向下的箭头）
fn linkNode(g: *Gui, el: ui.El(Self), kind: enum { link, menu }, it: *const Item) ui.Response {
    const current = it.active();
    const node = el.childWith(.link, it.label, if (current) &current_div else null);
    node.patchRoot(&.{ .a11y = .{
        .role = if (kind == .link) .link else .button,
        .label = it.label,
        .current = if (current and kind == .link) .page else .unset,
    } });
    node.setDisabled(it.disabled);
    if (it.icon) |v| node.vectorLeaf(.icon, v, null);
    node.leaf(.label, it.label);
    if (it.badge > 0) badge(g, it.badge);
    if (kind == .menu) node.vectorLeaf(.chevron, &kit.lucide.chevron_down, null);
    node.close();
    return node.response();
}

/// 计数角标：危险色的小徽标，超过 99 显示 99+
fn badge(g: *Gui, count: u32) void {
    _ = g.badge(if (count > 99) "99+" else g.fmt("{d}", .{count}), .{ .size = .xs, .variant = .solid, .tone = .danger, .radius = .full });
}

/// 菜单里的一组子项；返回这一帧点了的
fn menuLinks(menu: kit.menu.Menu, children: []const Item) ?*const Item {
    var picked: ?*const Item = null;
    for (children, 0..) |*c, i| {
        _ = menu.g.core.key(0x31E0_0000 + @as(u64, i));
        const label = if (c.badge > 0) menu.g.fmt("{s}（{d}）", .{ c.label, c.badge }) else c.label;
        if (menu.item(label, .{ .icon = c.icon, .disabled = c.disabled })) picked = c;
    }
    return picked;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const demo_items = [_]Item{
    .{ .label = "工作台", .icon = &kit.lucide.house, .current = true },
    .{ .label = "采购", .children = &.{ .{ .label = "采购单" }, .{ .label = "合同" } } },
    .{ .label = "供应商" },
    .{ .label = "物流", .badge = 3 },
    .{ .label = "报表", .children = &.{ .{ .label = "销售月报" } } },
    .{ .label = "设置" },
};

test "横向导航：一行链接、当前页品牌色加底线；有子项的是菜单、点子项返回它；放不下的收进“更多”" {
    const D = struct {
        width: f32 = 900,
        picked: ?[]const u8 = null,
        fn build(g: *Gui, d: *@This()) void {
            const box = g.flex(.{ .raw = .{ .width_px = d.width } });
            defer box.end();
            if (g.navBar("主导航", &demo_items, .{ .layout = .{ .grow = .on } })) |it| d.picked = it.label;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 1000, .height = 400 });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 6), h.count(.{ .component = "nav_bar", .part = "link" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "nav_bar", .part = "more" }));
    const home = try h.get(.{ .component = "nav_bar", .part = "link", .text = "工作台" });
    try testing.expectEqual(ui.Color.accent_text, home.node.props.look.foreground);
    try testing.expectEqual(ui.Sides.bottom, home.node.props.look.border.sides);
    try h.click(.{ .component = "nav_bar", .part = "link", .text = "供应商" });
    try testing.expectEqualStrings("供应商", d.picked.?);
    // 菜单：点“采购”打开，点“合同”返回它
    try h.click(.{ .component = "nav_bar", .part = "link", .text = "采购" });
    try h.frame();
    try h.click(.{ .component = "menu", .part = "item", .text = "合同" });
    try testing.expectEqualStrings("合同", d.picked.?);
    // 变窄：后面的项收进“更多”，里面有子项的按分组
    d.width = 300;
    try h.frame();
    try h.frame();
    const shown = h.count(.{ .component = "nav_bar", .part = "link" });
    try testing.expect(shown > 0 and shown < 6);
    const more = try h.get(.{ .component = "nav_bar", .part = "more" });
    const list = try h.get(.{ .component = "nav_bar", .part = "list" });
    try testing.expect(more.box.x + more.box.w <= list.box.x + list.box.w + 0.5);
    try h.click(.{ .component = "nav_bar", .part = "more" });
    try h.frame();
    try h.click(.{ .component = "menu", .part = "item", .text = "设置" });
    try testing.expectEqualStrings("设置", d.picked.?);
}
