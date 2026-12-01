//! 侧边导航：NavList（导航地标 + 一列）> NavSection（带小标题的一组，不能收起：文档站这类按主题分组的侧栏）> NavItem。
//! 对照 vue-tsx-pro navigation/NavList（NavList、NavSection、NavItem）。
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
//! 和 vue-tsx-pro 的不同：没有 href 和路由适配（见上）；焦点环画在外面（vue-tsx-pro 是画在里面，因为分组展开区裁掉了溢出，
//! 这边的侧栏滚动区域给焦点环留了内边距）。没做的（用到时做）：可展开的 NavGroup、紧凑（只剩图标）、计数角标 badge、
//! 成了当前项时滚到侧栏可见范围、文字放不下时省略号（等文字截断）、小节标题的字距 letter-spacing wide（等文字整形）。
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
pub const Own = struct {};
pub const docs = .{};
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
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{ .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xs, .margin = .{ .top = .lg } } },
        // 标题行的内边距、间距和链接行同一套：图标、文字和下面的项上下对齐；只有文字小一档、字重 medium
        .label = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .padding = .{ .y = .xs, .x = .md } }, .look = .{ .foreground = .text } },
        .icon = muted: {
            var d = icon_mod.box;
            d.look.foreground = .text_muted;
            break :muted d;
        },
        .text = .{ .text = .{ .size = .sm, .weight = .medium }, .a11y = .{ .role = .heading } },
        .list = .{ .layout = .{ .direction = .column, .gap = .xs }, .a11y = .{ .role = .group } },
    } };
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
        const head = el.child(.label, "");
        defer head.close();
        if (m.icon) |v| head.vectorLeaf(.icon, v, null);
        head.leaf(.text, label);
    }
    // 列表由标题命名：读屏进组时念小节名
    const list = el.child(.list, label);
    const named: ui.KitDiv = .{ .a11y = .{ .label = label } };
    list.patchRoot(&named);
    return .{ .list = list, .outer = el };
}

// ───────────── NavItem ─────────────

/// 导航项：一行（图标、文字），整行可点
pub const Item = struct {
    pub const Part = enum {
        root,
        icon,
        label,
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
    };
    pub const docs = .{
        .current = "是不是当前页：品牌色浅底、品牌色文字，读屏念“已选”",
        .icon = "文字前的图标",
        .disabled = "不可用：不能点、不能聚焦",
    };
    pub const managed = .{ .root = .{ .a11y = .{ .role, .selected } } };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{
        .base = .{
            // 列表行（vue-tsx-pro itemStyles.row）之上：内边距 md、圆角 md、字重 medium、平时次要色，悬停填充底、正文色
            .root = .{
                .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .width = .fill, .min_height = .control, .padding = .{ .y = .xs, .x = .md }, .overflow = .clip },
                .look = .{ .foreground = .text_muted, .radius = .{ .all = .md } },
                .text = .{ .weight = .medium, .line_height = .normal, .wrap = .off },
                .input = .{ .focusable = .on, .cursor = .pointer },
                .a11y = .{ .role = .link },
                .motion = .{ .transition = .colors, .duration = .fast, .ripple = .on },
                .states = .{ .hover = .{ .background = .fill_hover, .foreground = .text }, .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
            },
            .icon = icon_mod.box,
            .label = .{ .layout = .{ .grow = .on, .min_width = .none } },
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
    const m = g.resolve(Item, o);
    const current = m.current orelse false;
    const el = g.open(Item, label, &m, g.recipeParts(@TypeOf(Item.recipe), &Item.recipe, .{ .current = if (current) .yes else .no }));
    defer el.close();
    el.setDisabled(m.disabled orelse false);
    if (current) {
        const d: ui.KitDiv = .{ .a11y = .{ .selected = .yes } };
        el.patchRoot(&d);
    }
    if (m.icon) |v| el.vectorLeaf(.icon, v, null);
    el.leaf(.label, label);
    return el.response();
}

// ───────────── 测试 ─────────────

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
