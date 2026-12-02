//! 标签页（WAI-ARIA 的 Tabs 模式）：一排标签（role tablist / tab）切换下面的面板（role tabpanel）。对照 vue-tsx-pro navigation/Tabs。
//!
//!   var t = g.tabs(Tab, &app.tab, .{ .label = "订单" });   // 值是任意类型 T（枚举、整数……）
//!   defer t.end();
//!   _ = t.tab("全部", .all, .{});
//!   _ = t.tab("已付款", .paid, .{});
//!   if (t.panel(.all)) |p| {                                // 只有当前标签的面板会建
//!       defer p.end();
//!       ...
//!   }
//!
//! 键盘同对面：标签之间用方向键移动（横排左右、竖排上下，到头绕回），整组一个 Tab 位置（当前标签）；焦点移到哪个标签就切换到哪个（automatic）。
//! 外观同对面：line 样式当前标签下方一条 2px 的品牌色线、压在列表 1px 的分隔线上；soft 样式像分段控件（浅色底里当前标签是表面色加阴影）；
//! 标签文字中等字重、未选中是次要色、悬停和选中是正文色，一个控件高、左右内边距 md，焦点环画在里面（列表放不下滚动时不被裁掉）。
//!
//! 和 vue-tsx-pro 的不同：作用域写法，标签和面板是作用域上的方法；下划线画在当前标签自己的底边上（对面是 TabList 里一条跟着滑动的指示条）。
//! 未做（记下）：切换时下划线滑过去的动画、manual 激活、Home / End、可关闭 / 新建 / 拖动排序、放不下时的滚动按钮和渐隐、“全部标签页”菜单、
//! lazy（面板第一次显示后保留）、soft 样式的 xs 阴影档（现在用 sm）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    list,
    tab,
    icon,
    label,
    panel,
    pub const component = "tabs";
};

pub const Variant = enum { line, soft };
pub const Orientation = enum { horizontal, vertical };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { variant: Variant = .line, orientation: Orientation = .horizontal, size: Size = .inherit };

pub const Own = struct {
    variant: ?Variant = null,
    orientation: ?Orientation = null,
    size: ?Size = null,
    /// 这组标签的读屏名称
    label: ?[]const u8 = null,
};

pub const docs = .{
    .variant = "样式：line 下划线（默认），soft 浅色底像分段控件",
    .orientation = "方向：horizontal 横排（默认，左右键切换），vertical 竖排（标签在左侧，上下键切换）",
    .size = "字号档位；inherit 跟着上下文",
    .label = "这组标签的读屏名称",
};

pub const managed = .{ .list = .{ .a11y = .{.role} }, .tab = .{ .a11y = .{ .role, .selected } }, .panel = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .md, .min_width = .none } },
        .list = .{
            .layout = .{ .direction = .row, .shrink = .off },
            .input = .{ .arrow_nav = .horizontal, .arrow_loop = .on },
            .a11y = .{ .role = .tablist },
        },
        .tab = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .gap = .sm, .min_height = .control, .padding = .{ .x = .md } },
            .look = .{ .foreground = .text_muted, .radius = .{ .all = .sm }, .ring_place = .inset },
            .text = .{ .weight = .medium, .wrap = .off },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .tab },
            .motion = .{ .transition = .colors, .duration = .fast },
            .states = .{ .hover = .{ .foreground = .text }, .selected = .{ .foreground = .text }, .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
        },
        .icon = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off }, .a11y = .{ .hidden = .on } },
        .panel = .{
            .layout = .{ .direction = .column, .grow = .on, .min_width = .none },
            .look = .{ .radius = .{ .all = .sm } },
            .input = .{ .focusable = .on },
            .a11y = .{ .role = .tabpanel },
            .states = .{ .focus = .{ .ring = .accent } },
        },
    },
    .variants = .{
        .variant = .{
            // 下划线：列表底边一条淡分隔线，当前标签的底边一条 2px 的品牌色线压在它上面
            .line = .{
                .list = .{ .layout = .{ .gap = .md }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } } },
                .tab = .{ .look = .{ .border = .{ .width = .xs, .color = .transparent, .sides = .bottom } }, .states = .{ .selected = .{ .border_color = .accent } }, .raw = .{ .margin_px = .{ 0, 0, -1, 0 } } },
            },
            // 浅色底：像分段控件
            .soft = .{
                // 按内容宽（下划线样式的分隔线要铺满整行，浅色底不用）
                .list = .{ .layout = .{ .gap = .xs, .padding = .{ .all = .xs }, .align_self = .start }, .look = .{ .radius = .{ .all = .md }, .background = .fill } },
                .tab = .{ .states = .{ .selected = .{ .background = .surface, .shadow = .sm } } },
            },
        },
        .orientation = .{
            .horizontal = .{},
            // 竖排：标签在左侧一列，面板在右边
            .vertical = .{
                .root = .{ .layout = .{ .direction = .row, .align_items = .start } },
                .list = .{ .layout = .{ .direction = .column }, .input = .{ .arrow_nav = .vertical } },
                .tab = .{ .layout = .{ .justify = .start } },
            },
        },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
    },
    .compound = &.{
        // 竖排的下划线在结束边：列表右边一条分隔线，当前标签右边的品牌色线压在它上面
        .{ .when = .{ .variant = .line, .orientation = .vertical }, .parts = .{
            .list = .{ .layout = .{ .gap = .xs }, .look = .{ .border = .{ .sides = .right } } },
            .tab = .{ .look = .{ .border = .{ .sides = .right } }, .raw = .{ .margin_px = .{ 0, -1, 0, 0 } } },
        } },
    },
};

const Self = @This();

/// 写自己内容的标签：`defer s.end()`
pub const TabScope = struct {
    el: ui.El(Self),
    response: ui.Response,
    pub fn end(s: TabScope) void {
        s.el.close();
    }
};

/// 一项标签的选项
pub const Tab = struct {
    disabled: bool = false,
    icon: ?*const ui.Vector = null,
};

pub fn Tabs(comptime T: type) type {
    return struct {
        g: *Gui,
        root: ui.El(Self),
        list: ?ui.El(Self),
        value: *T,
        count: u32 = 0,
        selected_label: ?[]const u8 = null,

        const Me = @This();

        /// 一个标签；changed 表示这一帧切换到了它
        pub fn tab(t: *Me, label: []const u8, v: T, o: Tab) ui.Response {
            const s = t.tabScope(label, v, o) orelse return .{ .id = 0 };
            // 有图标时图标和文字是孩子（没有时标签自己就是文字）
            if (o.icon) |ic| {
                s.el.vectorLeaf(.icon, ic, null);
                s.el.leaf(.label, label);
            }
            s.el.close();
            return s.response;
        }

        /// 标签里放自己的内容（文字加计数徽标）：label 是读屏名称，内容写在作用域里、横排
        pub fn tabScope(t: *Me, label: []const u8, v: T, o: Tab) ?TabScope {
            const list = t.list orelse return null;
            _ = t.g.core.key(@as(u64, t.count) + 1);
            t.count += 1;
            const selected = std.meta.eql(t.value.*, v);
            const el = list.child(.tab, label);
            el.setDisabled(o.disabled);
            el.setFlags(.{ .selected = selected });
            // 整组一个 Tab 位置：当前标签
            el.patchRoot(&.{ .a11y = .{ .selected = if (selected) .yes else .no }, .input = .{ .tab_stop = if (selected) .unset else .skip } });
            var r = el.response();
            const in = t.g.input();
            // 点击、或方向键把焦点移过来（automatic）都切换
            if (!selected and !o.disabled and (r.clicked or (in.focus_by_arrow and in.focused == r.id))) {
                t.value.* = v;
                r.changed = true;
            }
            if (selected or r.changed) t.selected_label = el.node().props.a11y.label orelse label;
            return .{ .el = el, .response = r };
        }

        /// 当前标签的面板（不是当前的返回 null，里面的界面代码不执行）
        pub fn panel(t: *Me, v: T) ?ui.Scope(Self) {
            t.closeList();
            if (!std.meta.eql(t.value.*, v)) return null;
            _ = t.g.core.key(0xA4E1);
            const panel_el = t.root.child(.panel, "");
            if (panel_el.node().props.a11y.label == null) panel_el.patchRoot(&.{ .a11y = .{ .label = t.selected_label } });
            return panel_el.scope();
        }

        pub fn end(t: *Me) void {
            t.closeList();
            t.root.close();
        }

        fn closeList(t: *Me) void {
            if (t.list) |l| l.close();
            t.list = null;
        }
    };
}

pub fn tabs(g: *Gui, comptime T: type, value: *T, o: Props) Tabs(T) {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), m.label orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    _ = g.core.key(0x7AB1);
    const list = el.child(.list, m.label orelse "");
    if (list.node().props.a11y.label == null) list.patchRoot(&.{ .a11y = .{ .label = m.label } });
    return .{ .g = g, .root = el, .list = list, .value = value };
}

// ───────────── 测试 ─────────────

const Which = enum { all, paid, shipped };

const Demo = struct {
    tab: Which = .all,
    fn build(g: *Gui, d: *Demo) void {
        var t = g.tabs(Which, &d.tab, .{ .label = "订单" });
        defer t.end();
        _ = t.tab("全部", .all, .{});
        _ = t.tab("已付款", .paid, .{});
        _ = t.tab("已发货", .shipped, .{ .disabled = true });
        if (t.panel(.all)) |p| {
            defer p.end();
            _ = g.text("全部订单", .{});
        }
        if (t.panel(.paid)) |p| {
            defer p.end();
            _ = g.text("已付款的订单", .{});
        }
    }
};

test "标签页：点击切换、只建当前面板；方向键移动并切换、到头绕回；整组一个 Tab 位置；当前标签底边是品牌色线" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "text", .text = "全部订单" }));
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "text", .text = "已付款的订单" }));
    const all = try h.get(.{ .component = "tabs", .part = "tab", .text = "全部" });
    try std.testing.expectEqual(ui.Tri.yes, all.node.props.a11y.selected);
    const list = try h.get(.{ .component = "tabs", .part = "list" });
    try std.testing.expectEqual(ui.Role.tablist, list.node.props.a11y.role);
    try std.testing.expectEqualStrings("订单", list.node.props.a11y.label.?);
    const panel_el = try h.get(.{ .component = "tabs", .part = "panel" });
    try std.testing.expectEqualStrings("全部", panel_el.node.props.a11y.label.?);
    try std.testing.expectEqual(ui.Color.accent, all.node.props.lookFor(all.node.flags).border.color);
    try h.click(.{ .component = "tabs", .part = "tab", .text = "已付款" });
    try std.testing.expectEqual(Which.paid, d.tab);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "text", .text = "已付款的订单" }));
    // 方向键：右移到“已发货”不可用（跳过？不可用的不能聚焦）→ 绕回“全部”
    try h.press(.right);
    try std.testing.expectEqual(Which.all, d.tab);
    // Tab 从外面进来停在当前标签上
    try h.press(.left);
    try std.testing.expectEqual(Which.paid, d.tab);
}
