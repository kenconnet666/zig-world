//! 菜单（WAI-ARIA 的 Menu Button 模式）：按钮弹出一列操作。对照 vue-tsx-pro overlay/Menu。
//!
//!   const r = g.button("操作", .{ .icon_end = &kit.lucide.chevron_down });
//!   if (g.menu(r, .{})) |m| {                       // 写在触发器后面，传触发器的返回值
//!       defer m.end();
//!       if (m.item("编辑", .{ .icon = &kit.lucide.pencil })) edit();
//!       if (m.item("复制", .{ .shortcut = "Ctrl+D" })) duplicate();
//!       m.separator();
//!       m.groupLabel("视图");
//!       _ = m.checkboxItem("显示网格", &app.grid, .{});
//!       _ = m.radioItem("按名称", &app.sort, .name, .{});
//!       if (m.item("删除", .{ .tone = .danger })) remove();
//!   }
//!
//! 键盘同对面：触发器上 Enter / 空格 / ↓ 打开并聚焦第一项，↑ 打开并聚焦最后一项；菜单里 ↑↓ 移动（到头绕回），Enter / 空格执行，
//! Esc 关闭并回到触发器，Tab 关闭、焦点照常往后走；点外面关闭。执行普通项、单选项后关闭菜单并把焦点还给触发器，
//! 复选项默认不关（常连续勾选几项），都可以用 close_on_select 改。
//! 外观：浮起的表面（同 Popover）、内边距 xs、最小宽 12em、正文行高；菜单项是一行（图标、文字、快捷键），悬停浅底，
//! 危险项是危险色、悬停浅红底；复选、单选的标记占一列，没勾上时只占位。
//!
//! 和 vue-tsx-pro 的不同：触发器先建、菜单按它的返回值开关（立即模式）；菜单项是作用域上的方法，返回这一帧执行了没有。
//! 未做（记下）：子菜单（MenuSub）、按字母跳到项（typeahead）、Home / End、菜单项多时限高滚动（fitHeight + ScrollArea）、
//! 快捷键在菜单关着时也能触发（等命令和快捷键）、右键菜单（point 锚点）、链接项、说明（description）、波纹。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const placement = @import("placement.zig");
const icon_mod = @import("../base/icon.zig");

pub const Part = enum {
    root,
    item,
    icon,
    label,
    indicator,
    shortcut,
    group_label,
    pub const component = "menu";
};

pub const Placement = placement.Placement;
pub const Tone = enum { neutral, danger };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { placement: Placement = .bottom_start, size: Size = .inherit };

pub const Own = struct {
    placement: ?Placement = null,
    size: ?Size = null,
    /// 打开状态（受控）；不传时按触发器存在内核里
    open: ?*bool = null,
};

pub const docs = .{
    .placement = "弹出位置；空间不够时自动翻转。默认 bottom-start",
    .size = "字号档位，菜单项随之缩放；inherit 跟着上下文",
    .open = "打开状态（受控）；不传时组件自己记",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

/// 一项的选项
pub const Item = struct {
    icon: ?*const ui.Vector = null,
    /// 右侧显示的快捷键（如 "Ctrl+D"；只显示，按键由命令系统负责）
    shortcut: ?[]const u8 = null,
    tone: Tone = .neutral,
    disabled: bool = false,
    /// 执行后关不关菜单；不写时普通项、单选项关，复选项不关
    close_on_select: ?bool = null,
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .layer = .overlay, .direction = .column, .padding = .{ .all = .xs } },
            .look = .{ .background = .surface_raised, .foreground = .text, .radius = .{ .all = .lg }, .shadow = .lg, .border = .{ .width = .xxs, .color = .border } },
            .text = .{ .weight = .regular, .family = .ui, .@"align" = .start, .line_height = .normal },
            .input = .{ .arrow_nav = .vertical, .arrow_loop = .on },
            .a11y = .{ .role = .menu },
            .motion = .{ .enter = .scale, .duration = .fast, .easing = .enter },
            .raw = .{ .min_width_em = 12 },
        },
        // 一行：图标、文字、快捷键横排（同对面 itemStyles.row）；方向键在菜单里移动，Tab 不停在项上
        .item = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .width = .fill, .min_height = .control, .padding = .{ .y = .xs, .x = .sm } },
            .look = .{ .radius = .{ .all = .sm }, .foreground = .text },
            .text = .{ .line_height = .normal },
            .input = .{ .focusable = .on, .cursor = .pointer, .tab_stop = .skip },
            .a11y = .{ .role = .menuitem },
            .motion = .{ .transition = .colors, .duration = .fast },
            .states = .{ .hover = .{ .background = .fill_hover }, .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
        },
        .icon = icon_mod.box,
        .label = .{ .layout = .{ .grow = .on, .min_width = .none } },
        // 复选、单选的标记占一列，有没有勾都对齐
        .indicator = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off }, .a11y = .{ .hidden = .on } },
        .shortcut = .{ .layout = .{ .shrink = .off, .margin = .{ .left = .lg } }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        .group_label = .{ .layout = .{ .padding = .{ .y = .xs, .x = .sm } }, .text = .{ .weight = .medium } },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", Size) },
};

const Self = @This();

/// 一个菜单的状态（按触发器存）
const State = struct {
    open: bool = false,
    /// 打开后要聚焦哪一项（下一帧生效）
    focus_on_open: enum { none, first, last } = .none,
    /// 上一帧焦点在菜单里（焦点移出去了：Tab 关闭）
    focus_inside: bool = false,
    /// 这一帧已经建了几项（菜单项按次序给 key）
    count: u32 = 0,
};

/// 打开着的菜单：`defer m.end()`；菜单项是它的方法
pub const Menu = struct {
    g: *Gui,
    el: ui.El(Self),
    s: *State,
    open: *bool,
    trigger: u64,

    /// 普通项：这一帧执行了返回 true（默认随后关闭菜单）
    pub fn item(m: Menu, label: []const u8, o: Item) bool {
        const r = m.row(label, o, null, .menuitem, null);
        if (r and (o.close_on_select orelse true)) m.closeAndReturn();
        return r;
    }

    /// 复选项：执行时切换 checked（默认不关菜单）；返回这一帧切换了没有
    pub fn checkboxItem(m: Menu, label: []const u8, checked: *bool, o: Item) bool {
        const r = m.row(label, o, &kit.lucide.check, .menuitemcheckbox, checked.*);
        if (r) {
            checked.* = !checked.*;
            if (o.close_on_select orelse false) m.closeAndReturn();
        }
        return r;
    }

    /// 单选项：执行时把 value 设成 v（默认关菜单）；返回这一帧选了没有
    pub fn radioItem(m: Menu, label: []const u8, value: anytype, v: @TypeOf(value.*), o: Item) bool {
        const on = std.meta.eql(value.*, v);
        const r = m.row(label, o, &kit.lucide.check, .menuitemradio, on);
        if (r) {
            value.* = v;
            if (o.close_on_select orelse true) m.closeAndReturn();
        }
        return r;
    }

    /// 分隔线
    pub fn separator(m: Menu) void {
        _ = m.g.key(0x5E9A_0000 + @as(u64, m.s.count)).separator(.{ .layout = .{ .margin = .{ .y = .xs } } });
        m.s.count += 1;
    }

    /// 分组的标题（中等字重，不能聚焦）
    pub fn groupLabel(m: Menu, text: []const u8) void {
        _ = m.g.core.key(0x6A0B_0000 + @as(u64, m.s.count));
        m.el.leaf(.group_label, text);
        m.s.count += 1;
    }

    /// 焦点从菜单里移出去了（Tab）就关掉（不还焦点：焦点照常往后走）；关闭菜单的元素
    pub fn end(m: Menu) void {
        const in = m.g.input();
        const inside = in.focused != 0 and m.el.contains(in.focused);
        if (m.s.focus_inside and !inside and in.focused != m.trigger) m.open.* = false;
        m.s.focus_inside = inside;
        m.el.close();
    }

    /// 关掉菜单，焦点回到触发器
    pub fn closeAndReturn(m: Menu) void {
        m.open.* = false;
        m.g.core.requestFocus(m.trigger);
    }

    /// 一行：标记（复选、单选）+ 图标 + 文字 + 快捷键；返回这一帧执行了没有
    fn row(m: Menu, label: []const u8, o: Item, mark: ?*const ui.Vector, role: ui.Role, checked: ?bool) bool {
        _ = m.g.core.key(@as(u64, m.s.count) + 1);
        m.s.count += 1;
        const it = m.el.child(.item, label);
        defer it.close();
        var p: ui.KitDiv = .{ .a11y = .{ .role = role } };
        if (checked) |c| p.a11y.checked = if (c) .yes else .no;
        // 危险操作：红色文字，悬停浅红底
        if (o.tone == .danger) {
            p.look.foreground = .danger_text;
            p.states.hover.background = .danger_soft;
        }
        it.patchRoot(&p);
        it.setDisabled(o.disabled);
        if (mark) |v| it.vectorLeaf(.indicator, v, if (checked orelse false) null else &.{ .look = .{ .opacity = .hidden } });
        if (o.icon) |v| it.vectorLeaf(.icon, v, null);
        it.leaf(.label, label);
        if (o.shortcut) |sc| it.leafWith(.shortcut, sc, &.{ .a11y = .{ .hidden = .on } });
        return it.response().clicked;
    }
};

pub fn menu(g: *Gui, trigger: ui.Response, o: Props) ?Menu {
    const m = g.resolve(@This(), o);
    const s = g.state(State, trigger.id ^ 0x3E2E_0000_0000, .{});
    const open = m.open orelse &s.open;
    const in = g.input();
    const was_open = open.*;
    if (trigger.clicked) {
        open.* = !open.*;
        if (open.*) s.focus_on_open = .first;
    }
    // 触发器上 ↓ 打开并聚焦第一项、↑ 聚焦最后一项
    if (!open.* and in.focused == trigger.id and in.arrow[1] != 0) {
        open.* = true;
        s.focus_on_open = if (in.arrow[1] > 0) .first else .last;
    }
    defer placement.markTrigger(g, trigger.id, open.*);
    if (!open.*) {
        s.focus_inside = false;
        return null;
    }
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), if (g.core.nodeById(trigger.id)) |n| n.text else "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    el.anchorTo(trigger.id);
    placement.apply(el, look.placement);
    const id = el.id();
    switch (s.focus_on_open) {
        .none => {},
        .first => g.core.focusFirstIn(id),
        .last => g.core.focusLastIn(id),
    }
    s.focus_on_open = .none;
    s.count = 0;
    if (!was_open) s.focus_inside = false;
    const result: Menu = .{ .g = g, .el = el, .s = s, .open = open, .trigger = trigger.id };
    // Esc 关闭并回到触发器；点外面关闭（焦点移出去在 end 里看：那时菜单项已经建了）
    if (g.core.takeEscape(id)) {
        result.closeAndReturn();
    } else if (g.core.pressedOutside(&.{ id, trigger.id })) {
        open.* = false;
    }
    return result;
}

// ───────────── 测试 ─────────────

const Sort = enum { name, date };

const Demo = struct {
    edits: u32 = 0,
    removes: u32 = 0,
    grid: bool = false,
    sort: Sort = .name,

    fn build(g: *Gui, d: *Demo) void {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md }, .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
        defer col.end();
        const r = g.button("操作", .{});
        if (g.menu(r, .{})) |m| {
            defer m.end();
            if (m.item("编辑", .{ .icon = &kit.lucide.pencil, .shortcut = "Ctrl+E" })) d.edits += 1;
            m.separator();
            m.groupLabel("视图");
            _ = m.checkboxItem("显示网格", &d.grid, .{});
            _ = m.radioItem("按名称", &d.sort, .name, .{});
            _ = m.radioItem("按日期", &d.sort, .date, .{});
            if (m.item("删除", .{ .tone = .danger })) d.removes += 1;
        }
        _ = g.button("别处", .{});
    }
};

fn harness(g: *Gui, d: *Demo) ui.Harness(Gui, *Demo) {
    return .init(g, d, Demo.build, .{ .width = 600, .height = 500 });
}

test "菜单：点触发器打开、焦点到第一项、贴着下方起始边；点项执行并关闭，焦点回到触发器" {
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try h.click(.{ .component = "button", .text = "操作" });
    const panel = try h.get(.{ .component = "menu", .part = "root" });
    const trig = try h.get(.{ .component = "button", .text = "操作" });
    try std.testing.expectEqual(ui.Role.menu, panel.node.props.a11y.role);
    try std.testing.expectApproxEqAbs(trig.box.x, panel.box.x, 1);
    try std.testing.expectEqual(ui.Tri.yes, trig.node.props.a11y.expanded);
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "menu", .part = "item", .text = "编辑" })).id(), h.input.focused);
    try h.click(.{ .component = "menu", .part = "item", .text = "编辑" });
    try std.testing.expectEqual(@as(u32, 1), d.edits);
    try h.frame(); // 关闭从下一帧开始
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
    try h.frame();
    try std.testing.expectEqual(trig.id(), h.input.focused);
}

test "菜单：↑↓ 移动到头绕回；空格切换复选项不关菜单；单选项选中后关闭；Esc 关闭回到触发器" {
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    // 键盘：Tab 到触发器、↑ 打开并聚焦最后一项
    try h.press(.tab);
    try h.press(.up);
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "menu", .part = "item", .text = "删除" })).id(), h.input.focused);
    // ↓ 绕回第一项，再 ↓ 到“显示网格”
    try h.press(.down);
    try std.testing.expectEqual((try h.get(.{ .component = "menu", .part = "item", .text = "编辑" })).id(), h.input.focused);
    try h.press(.down);
    try h.press(.space);
    try std.testing.expect(d.grid);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "menu", .part = "root" }));
    try h.press(.down);
    try h.press(.down);
    try h.press(.enter);
    try std.testing.expectEqual(Sort.date, d.sort);
    try h.frame(); // 关闭从下一帧开始
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
    // 再开，Esc 关闭
    try h.click(.{ .component = "button", .text = "操作" });
    try h.frame();
    try h.press(.escape);
    try h.frame(); // 关闭从下一帧开始
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "button", .text = "操作" })).id(), h.input.focused);
    // 点外面关闭
    try h.click(.{ .component = "button", .text = "操作" });
    try h.click(.{ .component = "button", .text = "别处" });
    try h.frame(); // 关闭从下一帧开始
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
}
