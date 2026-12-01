//! 工具栏（WAI-ARIA 的 Toolbar 模式）：一组相关的按钮。整栏只占一个 Tab 位置，栏里用方向键移动（漫游焦点），
//! 键盘用户不必一个个 Tab 过去。对照 vue-tsx-pro navigation/Toolbar。
//!
//!   const tb = g.toolbar("文字格式", .{});
//!   defer tb.end();
//!   _ = g.iconButton("加粗", &kit.lucide.bold, .{});
//!   const tb = g.toolbar("主工具栏", .{ .docked = .top, .variant = .surface });   停在区域顶上的工具条
//!   g.flex(.{ .layout = .{ .grow = .on } }).end();                                        把后面的项推到结束边
//!
//! 键盘同对面：Tab 进来落在上次聚焦的项（没有就是第一项）；← →（竖排 ↑ ↓）在按钮之间移动、到头绕回，
//! Home / End 到两端；里面的输入框、下拉框不参与方向键移动（它们自己用方向键），单独占 Tab 位置；
//! 里面的 ToggleGroup 不再自己管焦点，它的按钮和其他按钮一起移动（同 WAI-ARIA 的文字格式工具栏示例）。
//! docked 是停在所在区域的哪条边上：朝里的那条边画淡分隔线、留出内边距（至少放得下焦点环）、不折行、不被挤小；
//! variant = .surface 是抬高一层的表面色（工具条、状态栏）。
//!
//! 和 vue-tsx-pro 的不同：参与方向键移动的是能聚焦、自己不用方向键的节点（对面是 items 选择器）；停靠的内边距写死了
//! 四边 4px（对面是焦点环宽 borderWidths.lg 和 max(xs, 它)，算下来也是 4px）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    pub const component = "toolbar";
};

pub const Orientation = enum { horizontal, vertical };
pub const Variant = enum { plain, surface };
pub const Docked = enum { none, top, bottom, start, end };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Gap = enum { none, xs, sm, md, lg };
pub const Look = struct { orientation: Orientation = .horizontal, variant: Variant = .plain, docked: Docked = .none, wrap: bool = true, size: Size = .inherit, gap: Gap = .xs };

pub const Own = struct {
    orientation: ?Orientation = null,
    variant: ?Variant = null,
    docked: ?Docked = null,
    /// 放不下时折行；不写时不停靠折行、停靠不折行
    wrap: ?bool = null,
    size: ?Size = null,
    gap: ?Gap = null,
};

pub const docs = .{
    .orientation = "方向：horizontal 横排（默认，← → 移动），vertical 竖排（↑ ↓）",
    .variant = "外观：plain 没有底色（默认），surface 抬高一层的表面色（工具条、状态栏）",
    .docked = "停在所在区域的哪条边上：朝里的边画分隔线、留出内边距、不折行；none 是普通的一组按钮",
    .wrap = "放不下时折行；不写时不停靠折行、停靠不折行",
    .size = "字号档位，里面的按钮、文字随之缩放（状态栏用 sm）",
    .gap = "项之间的间距，默认 xs",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

/// 停靠时：四边留 4px（焦点环往外占的，贴边的按钮聚焦时不被外层裁掉），朝里的边一条淡分隔线、不被挤小
fn dock(comptime sides: ui.Sides) ui.PartDivs(Part) {
    return .{ .root = .{
        .layout = .{ .shrink = .off },
        .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = sides } },
        .raw = .{ .padding_px = .{ 4, 4, 4, 4 } },
    } };
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .layout = .{ .direction = .row, .align_items = .center, .min_width = .none }, .input = .{ .arrow_loop = .on }, .a11y = .{ .role = .toolbar } } },
    .variants = .{
        .orientation = .{
            .horizontal = .{ .root = .{ .input = .{ .arrow_nav = .horizontal } } },
            .vertical = .{ .root = .{ .layout = .{ .direction = .column, .align_items = .stretch }, .input = .{ .arrow_nav = .vertical } } },
        },
        .variant = .{ .plain = .{}, .surface = .{ .root = .{ .look = .{ .background = .surface_raised, .foreground = .text } } } },
        .docked = .{ .none = .{}, .top = dock(.bottom), .bottom = dock(.top), .start = dock(.right), .end = dock(.left) },
        // 停靠的工具条放不下时项不换行、文字不折，不把工具条撑高
        .wrap = .{ .@"true" = .{ .root = .{ .layout = .{ .wrap = .on } } }, .@"false" = .{ .root = .{ .text = .{ .wrap = .off } } } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .gap = .{
            .none = .{ .root = .{ .layout = .{ .gap = .none } } },
            .xs = .{ .root = .{ .layout = .{ .gap = .xs } } },
            .sm = .{ .root = .{ .layout = .{ .gap = .sm } } },
            .md = .{ .root = .{ .layout = .{ .gap = .md } } },
            .lg = .{ .root = .{ .layout = .{ .gap = .lg } } },
        },
    },
};

const Self = @This();

/// 工具栏提供给里面的标记：ToggleGroup 看到它就不自己管方向键和 Tab 位置
pub const InToolbar = struct {};

/// 漫游焦点的 Tab 位置（ToggleGroup、Toolbar 共用）：root 子树里参与方向键移动的节点（能聚焦、自己不用方向键）只留一个在 Tab 顺序里：
/// 焦点在里面就是焦点所在的，否则是 prefer（还在的话），都没有就是第一个；返回留下的那个的 id
///（建完子树、关闭之前调）
pub fn rovingStops(core: *ui.Core, root: u32, prefer: ?u64) ?u64 {
    const nodes = core.nodes.items;
    const depth = nodes[root].depth;
    const focused = core.input.focused;
    var stop: ?usize = null;
    var preferred: ?usize = null;
    var first: ?usize = null;
    var i: usize = root + 1;
    while (i < nodes.len and nodes[i].depth > depth) : (i += 1) {
        const n = &nodes[i];
        if (!isItem(n)) continue;
        if (first == null) first = i;
        if (focused != 0 and n.id == focused) stop = i;
        if (prefer) |p| if (n.id == p) {
            preferred = i;
        };
    }
    const keep = stop orelse preferred orelse first orelse return null;
    i = root + 1;
    while (i < nodes.len and nodes[i].depth > depth) : (i += 1) {
        const n = &nodes[i];
        if (!isItem(n) or i == keep) continue;
        const d = core.arena().create(ui.Div) catch @panic("OOM");
        d.* = n.props.*;
        d.input.tab_stop = .skip;
        n.props = d;
    }
    return nodes[keep].id;
}

/// 参与方向键移动的节点：能聚焦（不可用的不算）、自己不用方向键
fn isItem(n: *const ui.Node) bool {
    return ui.focusable(n) and !ui.ownsArrows(n);
}

/// 跨帧：上次聚焦的项（Tab 回来落在它上）
const State = struct { last: u64 = 0 };

/// 开着的工具栏：`defer tb.end()`
pub const Toolbar = struct {
    g: *Gui,
    el: ui.El(Self),
    s: *State,

    pub fn end(tb: Toolbar) void {
        const core = &tb.g.core;
        const in = core.input;
        const nodes = core.nodes.items;
        const root = tb.el.index;
        // Home / End：焦点在栏里的项上时到第一项 / 最后一项
        var first: ?u64 = null;
        var last: ?u64 = null;
        var focus_item = false;
        var i: usize = root + 1;
        while (i < nodes.len and nodes[i].depth > nodes[root].depth) : (i += 1) {
            if (!isItem(&nodes[i])) continue;
            if (first == null) first = nodes[i].id;
            last = nodes[i].id;
            if (nodes[i].id == in.focused) focus_item = true;
        }
        if (focus_item) for (in.edits) |e| switch (e.key) {
            .home => if (first) |id| core.requestFocus(id),
            .end => if (last) |id| core.requestFocus(id),
            else => {},
        };
        if (rovingStops(core, root, tb.s.last)) |kept| tb.s.last = kept;
        tb.el.close();
    }
};

pub fn toolbar(g: *Gui, label: []const u8, o: Props) Toolbar {
    var m = g.resolve(@This(), o);
    if (m.wrap == null) m.wrap = (m.docked orelse .none) == .none;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    g.provide(InToolbar, .{});
    return .{ .g = g, .el = el, .s = g.state(State, el.id() ^ 0x70_0B, .{}) };
}

// ───────────── 测试 ─────────────

test "工具栏：整栏一个 Tab 位置；← → 跨过按钮和里面 ToggleGroup 的按钮、到头绕回；Home / End；输入框单独占 Tab 位置；Tab 回来落在上次的项" {
    const D = struct {
        bold: bool = false,
        text: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            {
                const tb = g.toolbar("文字格式", .{});
                defer tb.end();
                _ = g.iconButton("撤销", &kit.lucide.undo_2, .{});
                _ = g.textField("字号", &d.text, .{});
                {
                    var grp = g.toggleGroup("字形", .{});
                    defer grp.end();
                    _ = grp.toggle("加粗", &d.bold, .{ .icon = &kit.lucide.bold, .icon_only = true });
                    _ = grp.toggle("斜体", &d.bold, .{ .icon = &kit.lucide.italic, .icon_only = true });
                }
                _ = g.iconButton("链接", &kit.lucide.link_2, .{});
            }
            _ = g.button("别处", .{});
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 300 });
    const t = std.testing;
    const id = struct {
        fn f(hh: anytype, text: []const u8) !u64 {
            return (try hh.get(.{ .component = "button", .text = text })).id();
        }
    }.f;
    try h.frame();
    try t.expectEqual(ui.Role.toolbar, (try h.get(.{ .component = "toolbar" })).node.props.a11y.role);
    try h.press(.tab);
    try t.expectEqual(try id(&h, "撤销"), h.input.focused);
    // → 跳过输入框，进到 ToggleGroup 的按钮
    try h.press(.right);
    try t.expectEqual(try id(&h, "加粗"), h.input.focused);
    try h.press(.right);
    try h.press(.right);
    try t.expectEqual(try id(&h, "链接"), h.input.focused);
    // 到头绕回
    try h.press(.right);
    try t.expectEqual(try id(&h, "撤销"), h.input.focused);
    try h.press(.end);
    try h.frame();
    try t.expectEqual(try id(&h, "链接"), h.input.focused);
    try h.press(.home);
    try h.frame();
    try t.expectEqual(try id(&h, "撤销"), h.input.focused);
    // Tab：输入框单独占一个 Tab 位置，再下一个是栏外的“别处”
    try h.press(.tab);
    try t.expectEqual((try h.get(.{ .component = "text_field", .part = "input" })).id(), h.input.focused);
    try h.press(.tab);
    try t.expectEqual(try id(&h, "别处"), h.input.focused);
    // 用 → 移到“斜体”后离开，Shift+Tab 回来落在“斜体”
    try h.press(.shift_tab);
    try h.press(.shift_tab);
    try h.press(.right);
    try h.press(.right);
    try t.expectEqual(try id(&h, "斜体"), h.input.focused);
    try h.press(.tab);
    try h.press(.tab);
    try h.press(.shift_tab);
    try h.press(.shift_tab);
    try t.expectEqual(try id(&h, "斜体"), h.input.focused);
}
