//! 侧边导航：NavList（导航地标 + 一列）> NavSection（带小标题的一组，不能收起：文档站这类按主题分组的侧栏）
//! / NavGroup（可展开的一组：后台的“订单 > 全部订单、退款”）> NavItem。对照 vue-tsx-pro navigation/NavList。
//!
//!   const nav = g.navList("文档", .{});
//!   defer nav.end();
//!   {
//!       const s = g.navSection("基础", .{});
//!       defer s.end();
//!       if (g.navItem("Button 按钮", .{ .current = page == .button }).clicked) page = .button;
//!   }
//!
//! 当前页由使用方给（`current`）：桌面应用没有路由地址，哪一页是当前页应用自己知道。当前项品牌色浅底、品牌色文字，读屏念“已选”。
//!
//! compact 沿导航作用域继承，有图标的链接显示为图标并提供提示，无图标的项保留文字。计数在展开时为徽标，紧凑时为圆点。
//! 自定义尾部用 navItemScope；当前项按最近的纵向滚动容器居中显示，焦点和手动滚动独立。小节标题字距 wide（0.02em，同对面）。
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");

// ───────────── NavList ─────────────

pub const Part = enum {
    root,
    pub const component = "nav_list";
};
pub const Look = struct {};
pub const Compact = struct { enabled: bool };
pub const Own = struct { compact: ?bool = null };
pub const docs = .{ .compact = "只显示有图标项的图标，未指定时继承外围导航的模式" };

fn compactMode(g: *Gui) bool {
    return if (g.core.inject(Compact)) |mode| mode.enabled else false;
}
pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{ .root = .{
    .layout = .{ .direction = .column, .gap = .xs },
    .a11y = .{ .role = .navigation },
} } };

/// 侧边导航：`label` 是导航地标的读屏名称（“文档”“后台”）
pub fn navList(g: *Gui, label: []const u8, o: Props) ui.Scope(@This()) {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    const d: ui.KitDiv = .{ .a11y = .{ .label = label } };
    el.patchRoot(&d);
    g.provide(Compact, .{ .enabled = m.compact orelse compactMode(g) });
    return el.scope();
}

// ───────────── NavSection ─────────────

/// 带小标题的一组：一直展开；小节之间隔 lg，第一节贴着顶部
pub const Section = struct {
    pub const Part = enum {
        root,
        label,
        icon,
        text,
        list,
        pub const component = "nav_section";
    };
    pub const Look = struct {};
    pub const Own = struct {
        /// 标题前的图标（只是标记）
        icon: ?*const ui.Vector = null,
    };
    pub const docs = .{ .icon = "标题前的图标：只是标记、不能点" };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{
        .base = .{
            .root = .{ .layout = .{ .direction = .column, .gap = .xs, .margin = .{ .top = .lg } } },
            // 标题行的内边距、间距和链接行同一套：图标、文字和下面的项上下对齐；只有文字小一档、字重 medium
            .label = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .padding = .{ .y = .xs, .x = .md } }, .look = .{ .foreground = .text } },
            .icon = muted: {
                var d = icon_mod.box;
                d.look.foreground = .text_muted;
                break :muted d;
            },
            // 小号标签的字距 wide（0.02em，同对面 sectionText）
            .text = .{ .text = .{ .size = .sm, .weight = .medium, .letter_spacing = .wide }, .a11y = .{ .role = .heading } },
            .list = .{ .layout = .{ .direction = .column, .gap = .xs }, .a11y = .{ .role = .group } },
        },
    };
};

const first: ui.KitDiv = .{ .layout = .{ .margin = .{ .top = .none } } };

/// 小节的作用域：里面写的项进列表，结束时先关列表再关小节
pub const SectionScope = struct {
    list: ui.El(Section),
    outer: ui.El(Section),
    pub fn end(s: SectionScope) void {
        s.list.close();
        s.outer.close();
    }
};

pub fn navSection(g: *Gui, label: []const u8, o: Section.Props) SectionScope {
    const m = g.resolve(Section, o);
    const is_first = g.core.childCount() == 0;
    const el = g.open(Section, label, &m, g.recipeParts(@TypeOf(Section.recipe), &Section.recipe, .{}));
    if (is_first) el.patchRoot(&first);
    {
        const icon_only = m.icon != null and compactMode(g);
        const head = el.childWith(.label, "", if (icon_only) &.{
            .layout = .{ .justify = .center, .padding = .{ .x = .none, .top = .sm } },
            .look = .{ .border = .{ .sides = .top, .width = .xxs, .color = .border_muted } },
        } else null);
        defer head.close();
        if (m.icon) |v| head.vectorLeaf(.icon, v, null);
        if (!icon_only) head.leaf(.text, label);
    }
    // 列表由标题命名：读屏进组时念小节名
    // 标题在紧凑模式少一个文字节点，列表身份仍固定，使已聚焦链接和在用的 UIA 引用持续有效。
    _ = g.key("links");
    const list = el.child(.list, label);
    const named: ui.KitDiv = .{ .a11y = .{ .label = label } };
    list.patchRoot(&named);
    return .{ .list = list, .outer = el };
}

// ───────────── NavGroup ─────────────

/// 可展开的一组：标题行（图标、文字、转 90° 的箭头）+ 展开时缩进的子列表（高度 0.2 秒过渡，同 Collapsible）。
/// 紧凑时只剩图标，悬停、聚焦时子项从右边的卡片里弹出来（标题加完整的项，里面不再紧凑）。
pub const Group = struct {
    pub const Part = enum {
        root,
        /// 标题行（按钮）
        trigger,
        icon,
        label,
        chevron,
        /// 子项的列表（由标题命名）
        list,
        /// 紧凑时弹出卡片里的标题
        flyout_label,
        pub const component = "nav_group";
    };
    pub const Look = struct {};
    pub const Own = struct {
        /// 标题前的图标（紧凑时只剩它）
        icon: ?*const ui.Vector = null,
        /// 展开着没有（父级持有）；不给时组件自己记
        open: ?*bool = null,
        /// 组里有当前页：变成 true 时自动展开（离开时不自动收起），紧凑时分组的图标是当前项的外观
        current: ?bool = null,
    };
    pub const docs = .{
        .icon = "标题前的图标；紧凑时只剩它，子项在悬停弹出的卡片里",
        .open = "展开着没有（父级持有）；不给时组件自己记",
        .current = "组里有当前页：变成 true 时自动展开，紧凑时分组图标高亮",
    };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{
        .base = .{
            .root = .{ .layout = .{ .direction = .column } },
            // 标题行和链接行同一套（对面 trigger: row），只是按钮、没有波纹
            .trigger = trigger: {
                var d = Item.recipe.base.root;
                d.a11y.role = .button;
                d.motion.ripple = .unset;
                break :trigger d;
            },
            .icon = icon_mod.box,
            .label = .{ .layout = .{ .grow = .on, .min_width = .none }, .text = .{ .wrap = .off, .truncate = .on, .@"align" = .start } },
            .chevron = muted: {
                var d = icon_mod.box;
                d.look.foreground = .text_muted;
                break :muted d;
            },
            // 子列表缩进 lg、上边留 xs
            .list = .{ .layout = .{ .direction = .column, .gap = .xs, .padding = .{ .left = .lg, .top = .xs } }, .a11y = .{ .role = .group } },
            // 卡片里的标题：同小节标题行（内边距和链接行一致、正文色）
            .flyout_label = .{ .layout = .{ .padding = .{ .y = .xs, .x = .md } }, .look = .{ .foreground = .text }, .text = .{ .weight = .medium, .wrap = .off } },
        },
    };
};

/// 分组里子项的作用域：结束时关掉列表、弹出卡片（或折叠区）和分组
pub const GroupScope = struct {
    g: *Gui,
    outer: ui.El(Group),
    list: ui.El(Group),
    collapse: ?kit.collapsible.Collapse = null,
    card: ?kit.hover_card.HoverCard = null,

    pub fn end(s: GroupScope) void {
        s.list.close();
        if (s.collapse) |c| c.end();
        if (s.card) |c| c.end();
        s.outer.close();
    }
};

/// 可展开的导航分组：展开着（或正在展开 / 收起、紧凑时卡片开着）返回子项的作用域，收起时 null（子项不建）。
///
///   if (g.navGroup("订单", .{ .icon = &L.package, .current = page.isOrder() })) |grp| {
///       defer grp.end();
///       if (g.navItem("全部订单", .{ .current = page == .orders }).clicked) page = .orders;
///   }
pub fn navGroup(g: *Gui, label: []const u8, o: Group.Props) ?GroupScope {
    const m = g.resolve(Group, o);
    const el = g.open(Group, label, &m, g.recipeParts(@TypeOf(Group.recipe), &Group.recipe, .{}));
    const State = struct { own_open: bool = false, had_current: bool = false };
    const s = g.state(State, el.id() ^ 0x96_0000, .{});
    const open = m.open orelse &s.own_open;
    const current = m.current orelse false;
    // 进入含当前页的分组时自动展开；离开时不自动收起（用户可能还想看）
    if (current and !s.had_current) open.* = true;
    s.had_current = current;

    if (m.icon != null and compactMode(g)) {
        // 紧凑：只剩图标（组里有当前页时是当前项的外观），读屏名称是标题
        var d: ui.KitDiv = .{ .layout = .{ .justify = .center, .padding = .{ .x = .none } }, .a11y = .{ .label = label } };
        if (current) {
            d.look.background = .accent_soft;
            d.look.foreground = .accent_text;
            d.states.hover = .{ .background = .accent_soft_hover, .foreground = .accent_text };
        }
        const t = el.childWith(.trigger, label, &d);
        t.vectorLeaf(.icon, m.icon.?, null);
        const r = t.response();
        t.close();
        // 悬停、聚焦时从右边弹出（对面 HoverCard right-start、延迟 150ms）；卡片比侧栏宽、放得下完整的文字
        const card = g.hoverCard(r, .{ .delay = 0.15, .placement = .right_start, .layout = .{ .padding = .{ .all = .xs } }, .raw = .{ .min_width_em = 12 } }) orelse {
            el.close();
            return null;
        };
        g.provide(Compact, .{ .enabled = false });
        el.leaf(.flyout_label, label);
        const list = el.child(.list, label);
        list.patchRoot(&.{ .layout = .{ .padding = .{ .left = .none, .top = .none } }, .a11y = .{ .label = label } });
        return .{ .g = g, .outer = el, .list = list, .card = card };
    }

    const t = el.childWith(.trigger, label, &.{ .a11y = .{ .expanded = if (open.*) .yes else .no } });
    if (m.icon) |v| t.vectorLeaf(.icon, v, null);
    t.leaf(.label, label);
    t.vectorLeaf(.chevron, &kit.lucide.chevron_right, &.{ .look = .{ .rotate = if (open.*) .quarter else .none } });
    const r = t.response();
    t.close();
    if (r.clicked) open.* = !open.*;
    const c = g.collapse(open.*, .{}) orelse {
        el.close();
        return null;
    };
    const list = el.child(.list, label);
    list.patchRoot(&.{ .a11y = .{ .label = label } });
    return .{ .g = g, .outer = el, .list = list, .collapse = c };
}

// ───────────── NavItem ─────────────

/// 导航项：一行（图标、文字），整行可点
pub const Item = struct {
    pub const Part = enum {
        root,
        icon,
        label,
        badge,
        indicator,
        pub const component = "nav_item";
    };
    pub const Current = enum { no, yes };
    pub const Look = struct { current: Current = .no };
    pub const Own = struct {
        /// 是不是当前页
        current: ?bool = null,
        /// 文字前的图标
        icon: ?*const ui.Vector = null,
        disabled: ?bool = null,
        badge: ?u32 = null,
        badge_tone: ?kit.badge.Tone = null,
    };
    pub const docs = .{
        .current = "是不是当前页：品牌色浅底、品牌色文字，读屏念“已选”",
        .icon = "文字前的图标",
        .disabled = "不可用：不能点、不能聚焦",
        .badge = "计数为零时隐藏，大于 99 显示 99+；紧凑图标显示圆点并保留完整读屏计数",
        .badge_tone = "计数角标的色调，默认 danger",
    };
    pub const managed = .{ .root = .{ .a11y = .{ .role, .selected, .current } } };
    pub const sub = .{ .badge = kit.badge, .indicator = kit.indicator };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{
        .base = .{
            // 列表行（vue-tsx-pro itemStyles.row）之上：内边距 md、圆角 md、字重 medium、平时次要色，悬停填充底、正文色
            .root = .{
                .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .width = .fill, .min_height = .control, .padding = .{ .y = .xs, .x = .md }, .overflow = .clip },
                .look = .{ .foreground = .text_muted, .radius = .{ .all = .md }, .ring_place = .inset },
                .text = .{ .weight = .medium, .line_height = .normal, .wrap = .off },
                .input = .{ .focusable = .on, .cursor = .pointer },
                .a11y = .{ .role = .link },
                .motion = .{ .transition = .colors, .duration = .fast, .ripple = .on },
                .states = .{ .hover = .{ .background = .fill_hover, .foreground = .text }, .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
            },
            .icon = icon_mod.box,
            .label = .{ .layout = .{ .grow = .on, .min_width = .none }, .text = .{ .wrap = .off, .truncate = .on } },
        },
        .variants = .{
            // 当前页：品牌色浅底（悬停深一档）、品牌色文字（悬停也不变）
            .current = .{ .yes = .{ .root = .{
                .look = .{ .background = .accent_soft, .foreground = .accent_text },
                .states = .{ .hover = .{ .background = .accent_soft_hover, .foreground = .accent_text } },
            } } },
        },
    };
};

pub fn navItem(g: *Gui, label: []const u8, o: Item.Props) ui.Response {
    return navItemScope(g, label, o).end();
}

pub const ItemScope = struct {
    g: *Gui,
    el: ui.El(Item),
    /// 可以在这个作用域写自定义尾部内容（状态标记等）。只剩图标时省去这些节点。
    show_end: bool,
    count: u32,
    tone: kit.badge.Tone,

    pub fn end(item: ItemScope) ui.Response {
        const el = item.el;
        const label = el.node().text;
        if (item.show_end and item.count > 0) {
            const value = if (item.count > 99) "99+" else item.g.fmt("{d}", .{item.count});
            _ = item.g.badge(value, el.sub(.badge, .{ .size = .xs, .radius = .full, .variant = .solid, .tone = item.tone }));
        }
        const response = el.response();
        el.close();
        const n = el.node();
        if (!item.show_end and !n.flags.inert and !n.flags.disabled and n.props.input.disabled != .on)
            item.g.tooltip(response, label, .{ .placement = .right, .delay = 0.2 });
        return response;
    }
};

pub fn navItemScope(g: *Gui, label: []const u8, o: Item.Props) ItemScope {
    var merged: Item.Props = undefined;
    const m = g.resolveRef(Item, &o, &merged);
    const current = m.current orelse false;
    const el = g.open(Item, label, m, g.recipeParts(@TypeOf(Item.recipe), &Item.recipe, .{ .current = if (current) .yes else .no }));
    el.setDisabled(m.disabled orelse false);
    const icon_only = m.icon != null and compactMode(g);
    const count = m.badge orelse 0;
    const tone = m.badge_tone orelse .danger;
    if (current) {
        el.patchRoot(&.{ .a11y = .{ .selected = .yes, .current = .page } });
        if (!el.node().flags.inert) revealCurrent(g, el);
    }
    if (icon_only) {
        const name = if (count == 0) label else g.fmt("{s}，{d}{s}", .{ label, count, g.t(.indicator_count_suffix) });
        el.patchRoot(&.{ .layout = .{ .justify = .center, .padding = .{ .x = .none } }, .a11y = .{ .label = name } });
    }
    if (m.icon) |v| {
        if (icon_only and count > 0) {
            const dot = g.indicator(el.sub(.indicator, .{ .dot = true, .tone = switch (tone) {
                inline else => |k| @field(kit.indicator.Tone, @tagName(k)),
            }, .a11y = .{ .hidden = .on } }));
            const mark = el.child(.icon, "");
            mark.node().vector = v;
            mark.close();
            dot.end();
        } else el.vectorLeaf(.icon, v, null);
    }
    if (!icon_only) el.leaf(.label, label);
    return .{ .g = g, .el = el, .show_end = !icon_only, .count = count, .tone = tone };
}

// 成为当前页时，只调整最近一个有纵向滚动范围的祖先。用户之后自己滚动时不会被拉回。
fn revealCurrent(g: *Gui, el: ui.El(Item)) void {
    const State = struct { done: bool = false, waited: bool = false };
    const s = g.state(State, el.id(), .{});
    if (s.done) return;
    const rect = g.core.lastRect(el.id());
    if (rect == null or rect.?[3] <= 0) {
        if (!s.waited) g.core.wakeAt(g.input().time);
        s.waited = true;
        return;
    }
    const r = rect.?;
    var parent = el.node().parent;
    while (parent != ui.no_parent) {
        const n = &g.core.nodes.items[parent];
        // 整个文档正文相当于网页的 body，独立侧栏或示例滚动区才为导航定位。
        if (n.props.a11y.role == .main) break;
        if (g.core.lastRect(n.id)) |b| {
            if (ui.Arranged.scrollAxes(n.props)[1]) {
                if (g.core.scrollState(n.id)) |sc| if (sc.max[1] > 0) {
                    if (r[1] < b[1] or r[1] + r[3] > b[1] + b[3]) g.core.scrollTo(n.id, 1, sc.offset[1] + r[1] - b[1] - (b[3] - r[3]) / 2);
                    break;
                };
            } else if (n.props.layout.overflow == .clip and (r[1] < b[1] or r[1] + r[3] > b[1] + b[3])) return;
        }
        if (ui.Arranged.isOverlayRoot(n.props)) break;
        parent = n.parent;
    }
    s.done = true;
}

// ───────────── NavMenu ─────────────

/// 菜单树的一项：同 NavBar 的项（同一份菜单数据可以同时给顶部的 NavBar 和侧栏的 NavMenu），可以多层嵌套
pub const MenuItem = @import("nav_bar.zig").Item;

/// 顶层有子项的项怎么显示：section 带小标题、一直展开（默认）；group 可收起
pub const TopLevel = enum { section, group };

/// 数据驱动的侧边导航（同 vue-tsx-pro NavMenu）：菜单是一棵树（后端按角色返回、配置文件里写的），直接交给它，不用自己递归。
/// 有 children 的项是一组：顶层的显示成小节（top_level = section）或可收起的分组（group），更深的都是分组（含当前页的自动展开）；
/// 没有 children 的是链接。标了 group 、下面又没有能显示的项的目录不显示（后端返回的目录下没有这个用户能看的页面时自然消失）。
/// 返回这一帧点了的链接（指向 items 里的那一项）。
///
///   if (g.navMenu("主菜单", &menu, .{})) |it| go(it);
pub fn navMenu(g: *Gui, label: []const u8, items: []const MenuItem, o: struct { top_level: TopLevel = .section, nav: Props = .{} }) ?*const MenuItem {
    const nav = navList(g, label, o.nav);
    defer nav.end();
    var picked: ?*const MenuItem = null;
    for (items, 0..) |*it, i| {
        _ = g.core.key(i);
        if (menuNode(g, it, 0, o.top_level)) |p| picked = p;
    }
    return picked;
}

/// 这一项（或它的子孙）有没有能显示的页面：空目录不画
fn menuVisible(it: MenuItem) bool {
    if (!it.isGroup()) return true;
    for (it.children) |c| if (menuVisible(c)) return true;
    return false;
}

fn menuActive(it: MenuItem) bool {
    if (it.current) return true;
    for (it.children) |c| if (menuActive(c)) return true;
    return false;
}

fn menuNode(g: *Gui, it: *const MenuItem, depth: u32, top: TopLevel) ?*const MenuItem {
    if (!menuVisible(it.*)) return null;
    if (!it.isGroup()) {
        // 没有子项：链接
        return if (navItem(g, it.label, .{ .icon = it.icon, .current = it.current, .disabled = it.disabled, .badge = if (it.badge > 0) it.badge else null }).clicked and !it.disabled) it else null;
    }
    var picked: ?*const MenuItem = null;
    if (depth == 0 and top == .section) {
        const s = navSection(g, it.label, .{ .icon = it.icon });
        defer s.end();
        for (it.children, 0..) |*c, i| {
            _ = g.core.key(i);
            if (menuNode(g, c, depth + 1, top)) |p| picked = p;
        }
    } else if (navGroup(g, it.label, .{ .icon = it.icon, .current = menuActive(it.*) })) |grp| {
        defer grp.end();
        for (it.children, 0..) |*c, i| {
            _ = g.core.key(i);
            if (menuNode(g, c, depth + 1, top)) |p| picked = p;
        }
    }
    return picked;
}

// ───────────── 测试 ─────────────

test "按菜单数据渲染：顶层有子项的是小节（或分组）、更深的是分组；空目录不显示；点链接返回它" {
    const menu = [_]MenuItem{
        .{ .label = "首页", .icon = &kit.lucide.house },
        .{ .label = "降本管理", .children = &.{ .{ .label = "降本项目", .badge = 3, .current = true }, .{ .label = "台账" } } },
        .{ .label = "系统", .children = &.{ .{ .label = "数据字典", .children = &.{.{ .label = "字典类型" }} } } },
        .{ .label = "审批", .group = true },
    };
    const D = struct {
        top: TopLevel = .section,
        picked: ?[]const u8 = null,
        fn build(g: *Gui, d: *@This()) void {
            if (navMenu(g, "主菜单", &menu, .{ .top_level = d.top })) |it| d.picked = it.label;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 600 });
    try h.frame();
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "nav_section", .part = "root" }));
    try testing.expect(h.find(.{ .component = "nav_section", .text = "审批" }) == null);
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "nav_group", .part = "root" }));
    try h.frame();
    try h.click(.{ .component = "nav_item", .part = "root", .text = "台账" });
    try testing.expectEqualStrings("台账", d.picked.?);
    // 顶层改成分组：含当前页的“降本管理”自动展开
    d.top = .group;
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "nav_section", .part = "root" }));
    try testing.expect(h.find(.{ .component = "nav_item", .text = "降本项目" }) != null);
}

const std = @import("std");
const testing = std.testing;

const Demo = struct {
    page: u8 = 1,
    fn build(g: *Gui, d: *Demo) void {
        const nav = g.navList("文档", .{});
        defer nav.end();
        inline for (.{ "指南", "基础" }, 0..) |title, s| {
            const sec = g.key(s).navSection(title, .{});
            defer sec.end();
            inline for (.{ "一", "二" }, 0..) |name, i| {
                const n: u8 = s * 2 + i;
                if (g.key(n).navItem(name ++ title, .{ .current = d.page == n }).clicked) d.page = n;
            }
        }
    }
};

const test_theme: kit.Theme = .{};

/// 分组的测试：概览 + 订单分组（全部订单、退款）
const GroupDemo = struct {
    page: u8 = 0,
    compact: bool = false,
    fn build(g: *Gui, d: *@This()) void {
        const nav = g.navList("后台", .{ .compact = d.compact, .raw = .{ .width_px = if (d.compact) 48 else 240 } });
        defer nav.end();
        if (g.navItem("概览", .{ .icon = &kit.lucide.house, .current = d.page == 0 }).clicked) d.page = 0;
        if (g.navGroup("订单", .{ .icon = &kit.lucide.package, .current = d.page >= 1 })) |grp| {
            defer grp.end();
            if (g.navItem("全部订单", .{ .current = d.page == 1 }).clicked) d.page = 1;
            if (g.navItem("退款", .{ .current = d.page == 2 }).clicked) d.page = 2;
        }
    }
};

test "导航分组：点标题展开、箭头转 90°、子项缩进 lg；再点收起后子项不建；变成含当前页时自动展开" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: GroupDemo = .{};
    var h = ui.Harness(Gui, *GroupDemo).init(&g, &d, GroupDemo.build, .{});
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "nav_item", .part = "root", .text = "退款" }));
    const trig = try h.get(.{ .component = "nav_group", .part = "trigger" });
    try testing.expectEqual(ui.Tri.no, trig.node.props.a11y.expanded);
    try testing.expectEqual(@as(f32, 32), trig.box.h);
    try h.click(.{ .component = "nav_group", .part = "trigger" });
    try h.advance(0.3);
    try testing.expectEqual(ui.Tri.yes, (try h.get(.{ .component = "nav_group", .part = "trigger" })).node.props.a11y.expanded);
    const item = try h.get(.{ .component = "nav_item", .part = "root", .text = "全部订单" });
    // 子项缩进 lg（14）
    try testing.expectApproxEqAbs(trig.box.x + 14, item.box.x, 0.5);
    try h.click(.{ .component = "nav_item", .part = "root", .text = "退款" });
    try testing.expectEqual(@as(u8, 2), d.page);
    // 收起：动画走完后子项不建
    try h.click(.{ .component = "nav_group", .part = "trigger" });
    try h.advance(0.3);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "nav_item", .part = "root", .text = "退款" }));
    // 离开再回到组里的页：自动展开
    d.page = 0;
    try h.frame();
    d.page = 1;
    try h.advance(0.3);
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "nav_item", .part = "root", .text = "退款" }));
}

test "紧凑导航分组：只剩图标（含当前页时高亮）；悬停时右边弹出卡片，里面是标题和完整的项" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: GroupDemo = .{ .compact = true, .page = 1 };
    var h = ui.Harness(Gui, *GroupDemo).init(&g, &d, GroupDemo.build, .{});
    try h.frame();
    const trig = try h.get(.{ .component = "nav_group", .part = "trigger" });
    try testing.expectEqualStrings("订单", trig.node.props.a11y.label.?);
    try testing.expectEqual(ui.Color.accent_soft, trig.node.props.look.background);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "nav_group", .part = "label" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "nav_item", .part = "root", .text = "退款" }));
    try h.hover(.{ .component = "nav_group", .part = "trigger" });
    try h.advance(0.3);
    _ = try h.get(.{ .component = "nav_group", .part = "flyout_label", .text = "订单" });
    // 卡片里不再紧凑：项显示文字，在图标右边
    const item = try h.get(.{ .component = "nav_item", .part = "root", .text = "退款" });
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "nav_item", .part = "label", .text = "退款" }));
    try testing.expect(item.box.x >= trig.box.x + trig.box.w);
}

test "导航：项高 32（控件高度）、内边距 md；第一节没有上边距、后面的隔 lg；点了换当前项，当前项品牌色浅底、读屏已选" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    const item = try h.get(.{ .component = "nav_item", .part = "root", .text = "一指南" });
    try testing.expectEqual(@as(f32, 32), item.box.h);
    const s0 = try h.get(.{ .component = "nav_section", .part = "root", .text = "指南" });
    const s1 = try h.get(.{ .component = "nav_section", .part = "root", .text = "基础" });
    try testing.expectEqual(@as(f32, 0), s0.box.y);
    // 第二节：第一节的底 + 列表间距 xs（3.5）+ 上边距 lg（14），排版取整到像素
    try testing.expectEqual(@round(s0.box.y + s0.box.h + 3.5 + 14), s1.box.y);
    const cur = (try h.get(.{ .component = "nav_item", .part = "root", .text = "二指南" })).node.props;
    try testing.expectEqual(ui.Color.accent_soft, cur.look.background);
    try testing.expectEqual(ui.Tri.yes, cur.a11y.selected);
    try h.click(.{ .component = "nav_item", .part = "root", .text = "一基础" });
    try testing.expectEqual(@as(u8, 2), d.page);
}

test "紧凑导航：可见图标与读屏名称分开，无图标项保留文字，计数和自定义尾部随模式切换" {
    const D = struct {
        compact: bool = true,
        count: u32 = 130,
        picked: usize = 0,
        fn build(g: *Gui, d: *@This()) void {
            const nav = g.navList("销售", .{ .compact = d.compact, .raw = .{ .width_px = if (d.compact) 56 else 240 } });
            defer nav.end();
            const section = g.navSection("收益", .{ .icon = &kit.lucide.folder });
            defer section.end();
            const item = g.navItemScope("复核", .{ .icon = &kit.lucide.check, .badge = d.count, .current = true });
            if (item.show_end) _ = g.text("待办", .{});
            if (item.end().clicked) d.picked += 1;
            _ = g.navItem("纯文字", .{});
            _ = g.navItem("归档", .{ .icon = &kit.lucide.box, .disabled = true });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const link = try h.get(.{ .component = "nav_item", .part = "root", .text = "复核" });
    const link_id = link.id();
    try testing.expectEqualStrings("复核，130 条新消息", link.node.props.a11y.label.?);
    try testing.expectEqual(.page, link.node.props.a11y.current);
    try testing.expectEqual(0, h.count(.{ .component = "nav_item", .part = "label", .text = "复核" }));
    try testing.expectEqual(1, h.count(.{ .component = "nav_item", .part = "label", .text = "纯文字" }));
    try testing.expectEqual(1, h.count(.{ .component = "indicator", .part = "badge" }));
    try testing.expectEqual(0, h.count(.{ .component = "text", .text = "待办" }));
    try h.press(.tab);
    try testing.expectEqual((try h.get(.{ .role = .link, .text = "复核" })).id(), h.focused().?.id());
    try testing.expectEqual(1, h.count(.{ .role = .tooltip, .text = "复核" }));
    try h.press(.space);
    try testing.expectEqual(0, d.picked);
    try h.press(.enter);
    try testing.expectEqual(1, d.picked);
    try h.press(.tab);
    try testing.expectEqualStrings("纯文字", h.focused().?.node.text);
    d.compact = false;
    try h.frame();
    try testing.expectEqual(link_id, (try h.get(.{ .role = .link, .text = "复核" })).id());
    try testing.expectEqual(1, h.count(.{ .component = "badge", .part = "label", .text = "99+" }));
    try testing.expectEqual(1, h.count(.{ .component = "text", .text = "待办" }));
    d.count = 0;
    try h.frame();
    try testing.expectEqual(0, h.count(.{ .component = "badge" }));
}

test "从导航外换页：只把当前项滚入最近滚动区，手动滚走后不回弹" {
    const D = struct {
        selected: usize = 0,
        fn build(g: *Gui, d: *@This()) void {
            const main = g.flex(.{ .layout = .{ .direction = .column, .overflow = .scroll_y }, .raw = .{ .height_px = 160 }, .a11y = .{ .role = .main } });
            defer main.end();
            const area = g.scrollArea(.{ .raw = .{ .height_px = 100 }, .layout = .{ .shrink = .off } });
            defer area.end();
            const nav = g.navList("文档", .{});
            defer nav.end();
            for (0..30) |i| _ = g.key(i).navItem(g.fmt("章{d}", .{i}), .{ .current = i == d.selected });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try h.frame();
    const id = (try h.get(.{ .component = "scroll_area", .part = "root" })).id();
    d.selected = 18;
    try h.frame();
    try testing.expect(g.core.scrollOffset(id)[1] > 0);
    const box = (try h.get(.{ .role = .link, .text = "章18" })).box;
    try testing.expectApproxEqAbs(@as(f32, 50), box.y + box.h / 2, 1);
    g.core.scrollTo(id, 1, 0);
    try h.frame();
    try testing.expectEqual(@as(f32, 0), g.core.scrollOffset(id)[1]);
    try testing.expect(h.focused() == null);
}
