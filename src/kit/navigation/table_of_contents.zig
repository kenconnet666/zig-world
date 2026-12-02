//! 本页目录：列出页面各节的标题，滚动时高亮正在读的一节，点了滚到那一节。对照 vue-tsx-pro navigation/TableOfContents
//!（和它用的 utils/dom/scroll-spy）。
//!
//!   const start = kit.table_of_contents.mark(g);           // 正文开始前记个位置
//!   ...正文（里面用 g.heading(2, ...) / g.heading(3, ...)）...
//!   const items = kit.table_of_contents.collect(g, start, null); // 正文结束后收集 2、3 级标题
//!   g.tableOfContents(items, .{ .scroll_root = main_id });
//!
//! 当前节（同 vue-tsx-pro 的 useScrollSpy）：顶部已经越过阅读线的最后一个标题；阅读线是滚动容器的顶边，
//! 所以点目录跳过去之后，高亮的正好是跳到的那一节。滚到底时最后几节可能永远到不了阅读线：这时高亮视口里的最后一个。
//! 位置按上一帧的排版算（`Core.lastRect`），滚动会重画，所以下一帧就跟上了。
//!
//! 和 vue-tsx-pro 的不同：标题不用 id 和锚点，直接按标题节点收集（桌面上没有地址栏）；跳转不改地址。
//! 还没做（记下）：当前节的指示条滑过去的动画（useActiveIndicator），现在指示条是当前项左边一条 1px 的品牌色线
//! （vue-tsx-pro 是 2px、盖住左边的细线，差 1px，等内核能放“相对某个节点”的浮动条再改）；链接的小圆角（只影响焦点环）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    title,
    list,
    link,
    pub const component = "table_of_contents";
};

pub const Look = struct {};

pub const Own = struct {
    /// 页面在哪个容器里滚动（容器的节点 id，如 AppShell 的 `shell.mainId()`）
    scroll_root: ?u64 = null,
    /// 目录的标题，同时是导航的读屏名称；默认“本页目录”
    title: ?[]const u8 = null,
};

pub const docs = .{
    .scroll_root = "页面在哪个容器里滚动（节点 id，AppShell 的 shell.mainId()）：按它算当前节、点了滚它",
    .title = "目录的标题，同时是导航的读屏名称；默认取语言包（本页目录）",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

/// 一条目录项：标题节点的 id、文字、级别（2 级起，每深一级多缩进一档）
pub const Entry = struct { id: u64, label: []const u8, level: u3 };

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{ .layout = .{ .direction = .column }, .a11y = .{ .role = .navigation } },
    .title = .{ .layout = .{ .margin = .{ .bottom = .sm } }, .text = .{ .size = .sm, .weight = .semibold } },
    .list = .{ .layout = .{ .direction = .column } },
    .link = .{
        .layout = .{ .padding = .{ .y = .xs, .right = .xs, .left = .md } },
        .look = .{ .foreground = .text_muted, .border = .{ .width = .xxs, .color = .border, .sides = .left } },
        .text = .{ .size = .sm, .line_height = .snug },
        .input = .{ .focusable = .on, .cursor = .pointer },
        .a11y = .{ .role = .link },
        .motion = .{ .transition = .colors, .duration = .fast },
        .states = .{ .hover = .{ .foreground = .text }, .focus = .{ .ring = .accent } },
    },
} };

/// 当前节：品牌色文字（悬停也不变）、左边的线换成品牌色
const current_link: ui.KitDiv = .{
    .look = .{ .foreground = .accent_text, .border = .{ .color = .accent } },
    .states = .{ .hover = .{ .foreground = .accent_text } },
    .a11y = .{ .selected = .yes, .current = .location },
};
const deeper: ui.KitDiv = .{ .layout = .{ .padding = .{ .left = .xl } } };

/// 正文开始前记下节点的位置（交给 `collect`）
pub fn mark(g: *Gui) usize {
    return g.core.nodes.items.len;
}

/// 收集 `from`（`mark` 记的位置）之后建的 2、3 级标题（`g.heading` 建的）；放在帧 arena 里。
/// `skip_inside`：这个组件里面的标题不收（文档页的示例框：示例里的标题是示例内容，同对面跳过 data-demo 里的）
pub fn collect(g: *Gui, from: usize, skip_inside: ?[]const u8) []const Entry {
    var list: std.ArrayList(Entry) = .empty;
    const nodes = g.core.nodes.items;
    for (nodes[from..]) |n| {
        const level = n.props.a11y.level.number();
        if (n.props.a11y.role != .heading or level < 2 or level > 3) continue;
        if (skip_inside) |comp| if (insideComponent(nodes, n, comp)) continue;
        list.append(g.core.arena(), .{ .id = n.id, .label = n.text, .level = level }) catch break;
    }
    return list.items;
}

fn insideComponent(nodes: []const ui.Node, n: ui.Node, comp: []const u8) bool {
    var p = n.parent;
    while (p != ui.no_parent) : (p = nodes[p].parent) {
        if (std.mem.eql(u8, nodes[p].component, comp)) return true;
    }
    return false;
}

/// 当前节的下标（按上一帧的位置）；还没滚到第一节时是 null
pub fn currentIndex(g: *Gui, items: []const Entry, scroll_root: u64) ?usize {
    const root = g.core.lastRect(scroll_root) orelse return null;
    const st = g.core.scrollState(scroll_root) orelse return null;
    const at_bottom = st.offset[1] >= st.max[1] - 1;
    var cur: ?usize = null;
    for (items, 0..) |e, i| {
        const r = g.core.lastRect(e.id) orelse continue;
        const offset = r[1] - root[1];
        // +1：跳转后标题正好停在阅读线上，取整误差不该让它算作还没到
        if (offset <= 1 or (at_bottom and offset < root[3])) cur = i;
    }
    return cur;
}

/// 把滚动容器滚到第 i 节的标题停在顶边
pub fn scrollToEntry(g: *Gui, e: Entry, scroll_root: u64) void {
    const root = g.core.lastRect(scroll_root) orelse return;
    const r = g.core.lastRect(e.id) orelse return;
    const st = g.core.scrollState(scroll_root) orelse return;
    g.core.scrollTo(scroll_root, 1, st.offset[1] + (r[1] - root[1]));
}

pub fn tableOfContents(g: *Gui, items: []const Entry, o: Props) void {
    const m = g.resolve(@This(), o);
    const title = m.title orelse g.t(.table_of_contents);
    const el = g.open(@This(), title, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    const named: ui.KitDiv = .{ .a11y = .{ .label = title } };
    el.patchRoot(&named);
    el.leaf(.title, title);
    const list = el.child(.list, "");
    defer list.close();
    const root = m.scroll_root orelse 0;
    const cur = if (root != 0) currentIndex(g, items, root) else null;
    for (items, 0..) |e, i| {
        var d: ui.KitDiv = if (cur == i) current_link else .{};
        if (e.level > 2) ui.apply(&d, deeper);
        _ = g.core.key(e.id);
        const id = list.leafId(.link, e.label, &d);
        if (g.core.input.clicked == id and root != 0) scrollToEntry(g, e, root);
    }
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const Demo = struct {
    main: u64 = 0,
    fn build(g: *Gui, d: *Demo) void {
        const row = g.flex(.{ .layout = .{ .width = .fill, .height = .fill } });
        defer row.end();
        var items: []const Entry = &.{};
        {
            const main = g.scrollArea(.{ .layout = .{ .grow = .on, .gap = .md } });
            defer main.end();
            d.main = main.el.id();
            const start = mark(g);
            inline for (.{ "安装", "用法", "配置", "接口" }, 0..) |name, i| {
                _ = g.key(i).heading(2, name, .{});
                _ = g.heading(3, name ++ "细节", .{});
                for (0..8) |k| _ = g.key(i * 100 + k).text("一行正文", .{});
            }
            items = collect(g, start, null);
        }
        g.tableOfContents(items, .{ .scroll_root = d.main });
    }
};

const test_theme: kit.Theme = .{};

test "本页目录：文字恰好放得下边框盒但放不下内容盒时，第二行给下一个链接留出高度" {
    const D = struct {
        fn build(g: *Gui, _: void) void {
            const box = g.flex(.{ .raw = .{ .width_px = 196 }, .layout = .{ .direction = .column } });
            defer box.end();
            g.tableOfContents(&.{
                .{ .id = 41, .label = "一二三四五六七八九十甲乙丙丁戊", .level = 2 },
                .{ .id = 42, .label = "API", .level = 2 },
            }, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, D.build, .{});
    try h.frame();
    const link = try h.get(.{ .component = "table_of_contents", .part = "link" });
    const next = try h.get(.{ .component = "table_of_contents", .part = "link", .nth = 1 });
    try testing.expect(link.box.h >= 40);
    try testing.expect(next.box.y >= link.box.y + 40);
}

test "本页目录：收集 2、3 级标题；没滚时没有当前节，点了滚到那一节并高亮它；3 级多缩进一档" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 600, .height = 200 });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 8), h.count(.{ .component = "table_of_contents", .part = "link" }));
    const q: ui.Query = .{ .component = "table_of_contents", .part = "link", .text = "配置" };
    try testing.expect((try h.get(q)).node.props.a11y.selected != .yes);
    // 3 级比 2 级多缩进一档：md（10.5）→ xl（21）
    const l2 = try h.get(.{ .component = "table_of_contents", .part = "link", .text = "安装" });
    const l3 = try h.get(.{ .component = "table_of_contents", .part = "link", .text = "安装细节" });
    try testing.expect(l3.node.props.layout.padding.left == .xl and l2.node.props.layout.padding.left == .md);
    // 点“配置”：滚动容器滚到它的标题停在顶边；下一帧它是当前节
    try h.click(q);
    try h.frame();
    try h.frame();
    const heading = try h.get(.{ .component = "heading", .text = "配置" });
    const main_box = (try h.get(.{ .component = "scroll_area" })).box;
    try testing.expectApproxEqAbs(main_box.y, heading.box.y, 1);
    try testing.expectEqual(ui.Tri.yes, (try h.get(q)).node.props.a11y.selected);
}
