//! 条目列表：一行一条，起始边是图标、色点或头像，中间是标题与说明，结束边是标记、数字或操作。
//! 待办、通知、收件箱、主从视图左边的列表、编辑器里的资源列表（正文里的列表用 prose）。对照 vue-tsx-pro display/list/ItemList。
//!
//!   var list = g.itemList("文件夹", .{ .inset = .sm });
//!   defer list.end();
//!   for (folders, 0..) |f, i| {
//!       _ = g.core.key(i);
//!       var it = list.item(f.name, .{ .action = .button, .selected = i == app.current });
//!       if (it.start()) |s| { defer s.end(); g.icon(f.icon, .{ .tone = .muted }); }
//!       if (it.trailing()) |e| { defer e.end(); _ = g.badge("12", .{ .radius = .full }); }
//!       if (it.end().clicked) app.current = i;
//!   }
//!
//! divided 在条目之间画线；hoverable 悬停时着底色；inset 是条目两侧的内边距（悬停着底色、整条可点时不写也留 sm）。
//! 整条可点：action = .link（读屏是链接）或 .button，整条是一个可聚焦的节点，点哪里都一样（结束边的按钮照常可点），
//! 焦点环画在整条上；selected 是正在看的一条（选中色的底色，读屏的 selected）；disabled 变淡、点不了。
//! align = .start 让起始边、结束边贴着第一行（色点对齐标题）。标题、说明放不下时换行。
//!
//! 和 vue-tsx-pro 的不同：条目是作用域里依次写的段，起始边、结束边是 `start()`、`trailing()` 打开的段
//!（要写在 `end()` 之前，start 在 trailing 之前）；标题是文字（`title_link` 时是悬停有下划线的链接），
//! 自定义的标题内容写在 `body()` 里；没有路由（action = .link 时返回值的 clicked 交给调用方跳转）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const link_mod = @import("../base/link.zig");

pub const Part = enum {
    root,
    item,
    start,
    body,
    title,
    description,
    end,
    pub const component = "item_list";
};

pub const Density = enum { compact, standard };
pub const Align = enum { center, start };
pub const Action = enum { none, link, button };
pub const Look = struct { density: Density = .standard };

pub const Own = struct {
    /// 条目之间画线
    divided: ?bool = null,
    /// 悬停时着底色
    hoverable: ?bool = null,
    density: ?Density = null,
    /// 条目两侧的内边距（与弹出层、卡片的内边距对齐）；不写时悬停着底色、整条可点的留 sm，否则不留
    inset: ?ui.Space = null,
};

pub const docs = .{
    .divided = "条目之间画线",
    .hoverable = "悬停时着底色",
    .density = "疏密：standard（默认，上下内边距 sm）、compact（xs，卡片里的短列表）",
    .inset = "条目两侧的内边距；不写时悬停着底色、整条可点的留 sm，否则不留",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .min_width = .none }, .a11y = .{ .role = .list } },
        .item = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .min_width = .none },
            .look = .{ .radius = .{ .all = .sm }, .ring_place = .inset },
            .a11y = .{ .role = .listitem },
            .states = .{ .disabled = .{ .opacity = .disabled } },
        },
        .start = .{ .layout = .{ .direction = .row, .align_items = .center, .shrink = .off } },
        .body = .{ .layout = .{ .direction = .column, .gap = .xxs, .grow = .on, .min_width = .none } },
        .title = .{ .layout = .{ .min_width = .none } },
        .description = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs }, .layout = .{ .min_width = .none } },
        .end = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .shrink = .off } },
    },
    .variants = .{ .density = .{
        .compact = .{ .item = .{ .layout = .{ .padding = .{ .y = .xs } } } },
        .standard = .{ .item = .{ .layout = .{ .padding = .{ .y = .sm } } } },
    } },
};

const Self = @This();

/// 一条的选项
pub const ItemOptions = struct {
    description: ?[]const u8 = null,
    /// 起始边、结束边与内容的对齐：center 垂直居中（默认），start 贴着第一行
    @"align": Align = .center,
    /// 整条可点：link（读屏是链接）、button；默认不可点
    action: Action = .none,
    /// 正在看的一条：选中色的底色
    selected: bool = false,
    /// 整条可点时不可用：变淡、点不了
    disabled: bool = false,
    /// 标题是链接（悬停有下划线，只有标题可点）：返回值的 title_clicked
    title_link: bool = false,
};

/// 一条的结果
pub const ItemResult = struct {
    /// 整条被点了（action 不是 none 时）
    clicked: bool = false,
    /// 标题链接被点了（title_link 时）
    title_clicked: bool = false,
    response: ui.Response,
};

/// 开着的条目列表：`item` 一条条写，`end` 关掉
pub const ItemList = struct {
    g: *Gui,
    el: ui.El(Self),
    divided: bool,
    hoverable: bool,
    inset: ?ui.Space,
    count: u32 = 0,

    pub fn item(l: *ItemList, title: []const u8, o: ItemOptions) Item {
        const g = l.g;
        const interactive = o.action != .none;
        var d: ui.KitDiv = .{};
        const inset = l.inset orelse if (l.hoverable or interactive) ui.Space.sm else null;
        if (inset) |sp| d.layout.padding.x = sp;
        if (o.@"align" == .start) d.layout.align_items = .start;
        // 分隔线：除了第一条，每条上面一条淡线（同对面每条下面一条、最后一条没有）
        if (l.divided and l.count > 0) d.look.border = .{ .width = .xxs, .color = .border_muted, .sides = .top };
        if (l.hoverable or interactive) d.states.hover.background = .fill_hover;
        if (interactive) {
            d.input.focusable = if (o.disabled) .off else .on;
            d.input.cursor = if (o.disabled) .not_allowed else .pointer;
            d.a11y.role = if (o.action == .link) .link else .button;
            d.a11y.label = title;
            d.states.focus.ring = .accent;
        }
        if (o.selected) {
            d.look.background = .accent_soft;
            d.states.hover.background = .accent_soft_hover;
            d.a11y.selected = .yes;
        }
        l.count += 1;
        const row = l.el.childWith(.item, title, &d);
        if (interactive) row.setDisabled(o.disabled);
        return .{ .g = g, .row = row, .title = title, .o = o };
    }

    pub fn end(l: ItemList) void {
        l.el.close();
    }
};

/// 开着的一条：可选的 `start()`、`body()`、`trailing()` 依次写，最后 `end()`
pub const Item = struct {
    g: *Gui,
    row: ui.El(Self),
    title: []const u8,
    o: ItemOptions,
    stage: enum { fresh, body_open, body_done } = .fresh,
    body_el: ?ui.El(Self) = null,
    title_clicked: bool = false,

    /// 起始边：图标、色点、头像（`defer s.end()`）
    pub fn start(it: *Item) ?ui.Scope(Self) {
        if (it.stage != .fresh) return null;
        var d: ui.KitDiv = .{};
        // 贴着第一行：起始边至少一行高、内容垂直居中
        if (it.o.@"align" == .start) d.raw.min_height_em = 1.5;
        return it.row.childWith(.start, "", &d).scope();
    }

    /// 标题与说明那一栏：标题、说明之后再写的内容（说明下面的更多内容）到 trailing / end 为止
    pub fn body(it: *Item) void {
        if (it.stage != .fresh) return;
        const g = it.g;
        _ = g.core.key(0xB0D1);
        const b = it.row.child(.body, "");
        if (it.title.len > 0) {
            if (it.o.title_link) {
                const t = b.child(.title, "");
                defer t.close();
                it.title_clicked = g.link(it.title, .{ .underline = .hover }).clicked;
            } else b.leaf(.title, it.title);
        }
        if (it.o.description) |desc| b.leaf(.description, desc);
        it.body_el = b;
        it.stage = .body_open;
    }

    fn closeBody(it: *Item) void {
        if (it.stage == .fresh) it.body();
        if (it.stage == .body_open) {
            if (it.body_el) |b| b.close();
            it.stage = .body_done;
        }
    }

    /// 结束边：标记、数字、时间、操作（`defer e.end()`）
    pub fn trailing(it: *Item) ?ui.Scope(Self) {
        it.closeBody();
        _ = it.g.core.key(0xE7D1);
        return it.row.child(.end, "").scope();
    }

    pub fn end(it: *Item) ItemResult {
        it.closeBody();
        const r = it.row.response();
        it.row.close();
        return .{ .clicked = it.o.action != .none and !it.o.disabled and r.clicked, .title_clicked = it.title_clicked, .response = r };
    }
};

pub fn itemList(g: *Gui, label: []const u8, o: Props) ItemList {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    return .{ .g = g, .el = el, .divided = m.divided orelse false, .hoverable = m.hoverable orelse false, .inset = m.inset };
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "条目列表：起始边、标题说明、结束边排成一行；整条是按钮时点哪里都算、结束边的按钮照常可点；选中色、不可用；分隔线" {
    const D = struct {
        current: usize = 0,
        more: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            var list = g.itemList("文件夹", .{ .divided = true });
            defer list.end();
            const names = [_][]const u8{ "收件箱", "项目", "回收站" };
            for (names, 0..) |n, i| {
                _ = g.core.key(i);
                var it = list.item(n, .{ .description = "说明", .action = .button, .selected = i == d.current, .disabled = i == 2 });
                if (it.start()) |s| {
                    defer s.end();
                    g.icon(&kit.lucide.inbox, .{});
                }
                if (it.trailing()) |e| {
                    defer e.end();
                    if (g.button("更多", .{ .size = .sm }).clicked) d.more += 1;
                }
                if (it.end().clicked) d.current = i;
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 400 });
    try h.frame();
    const rows = try h.all(.{ .component = "item_list", .part = "item" });
    try testing.expectEqual(@as(usize, 3), rows.len);
    try testing.expectEqual(ui.Color.accent_soft, rows[0].node.props.look.background);
    try testing.expectEqual(ui.Role.button, rows[1].node.props.a11y.role);
    // 分隔线：第二条起上面一条线
    try testing.expectEqual(ui.Color.border_muted, rows[1].node.props.look.border.color);
    // 起始边、标题、结束边从左到右
    const icon = try h.get(.{ .component = "icon" });
    const title = try h.get(.{ .component = "item_list", .part = "title" });
    const more = try h.get(.{ .component = "button", .text = "更多" });
    try testing.expect(icon.box.x < title.box.x and title.box.x < more.box.x);
    // 点第二条的说明：整条算点了
    try h.hover(.{ .component = "item_list", .part = "description", .nth = 1 });
    try h.click(.{ .component = "item_list", .part = "description", .nth = 1 });
    try testing.expectEqual(@as(usize, 1), d.current);
    // 结束边的按钮照常可点，不算点了整条
    try h.hover(.{ .component = "button", .text = "更多" });
    try h.click(.{ .component = "button", .text = "更多" });
    try testing.expectEqual(@as(u32, 1), d.more);
    try testing.expectEqual(@as(usize, 1), d.current);
    // 不可用的一条点不了
    try h.hover(.{ .component = "item_list", .part = "title", .nth = 2 });
    try h.click(.{ .component = "item_list", .part = "title", .nth = 2 });
    try testing.expectEqual(@as(usize, 1), d.current);
}
