//! 手风琴（WAI-ARIA 的 Accordion 模式）：一组可展开收起的项，单开或多开。每个标题是 heading 里的按钮（expanded），
//! 内容是以标题为名称的 region；标题都在 Tab 顺序里，另外 ↑ / ↓ 在标题之间移动（到头绕回），Home / End 到两端。
//! 对照 vue-tsx-pro display/disclosure/Accordion。
//!
//!   var acc = g.accordion("常见问题", .{});
//!   defer acc.end();
//!   if (acc.item("付款后多久发货？", &app.faq, Faq.ship, .{})) |c| { defer c.end(); ... }   单开：展开的是哪一项（?T）
//!   if (acc.toggle("通知", &app.notify_open, .{ .icon = &kit.lucide.bell })) |c| { defer c.end(); ... }   多开：每项一个 bool
//!
//! 单开时再点展开的那项可以收起（collapsible，默认 true）。展开收起的动画同 Collapsible（`collapse`）。
//! 外观同对面：每项底边一条淡线；标题整行宽、上下 md 左右 sm 内边距、中等粗细、悬停浅底、焦点环画在里面，
//! 右边向下的箭头展开时朝上；内容左右 sm、下 md。不可用的项标题半透明、不能展开。
//!
//! 和 vue-tsx-pro 的不同：项自己说是单开（item，绑一个 ?T）还是多开（toggle，绑 bool），同 ToggleGroup；
//! 标题里的图标、计数是项的参数（对面 title 是任意内容）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const collapsible = @import("collapsible.zig");
const icon_mod = @import("../base/icon.zig");

pub const Part = enum {
    root,
    item,
    heading,
    trigger,
    title,
    title_icon,
    count,
    chevron,
    content,
    pub const component = "accordion";
};

pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Level = enum { h2, h3, h4, h5, h6 };
pub const Look = struct { size: Size = .inherit };

pub const Own = struct {
    /// 单开时允许把唯一展开的那项也收起，默认 true
    collapsible: ?bool = null,
    /// 标题的层级，按所在页面的大纲选，默认 h3
    heading_level: ?Level = null,
    /// 字号档位；不写时继承
    size: ?Size = null,
    /// 整组不可用
    disabled: ?bool = null,
};

pub const docs = .{
    .collapsible = "单开时允许把唯一展开的那项也收起，默认 true",
    .heading_level = "标题的层级（h2～h6），按所在页面的大纲选，默认 h3",
    .size = "字号档位；不写时继承",
    .disabled = "整组不可用",
};

pub const managed = .{ .root = .{ .a11y = .{.label} } };
/// 标题后的计数是 Badge
pub const sub = .{ .count = @import("../base/badge.zig") };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column } },
        .item = .{ .layout = .{ .direction = .column }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } } },
        .heading = .{ .layout = .{ .direction = .column } },
        // 标题按钮：整行宽、两端对齐、悬停浅底、焦点环画在里面（放进不留内边距的卡片时不被裁掉）
        .trigger = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .between, .gap = .md, .padding = .{ .y = .md, .x = .sm } },
            .look = .{ .radius = .{ .all = .sm }, .foreground = .text, .ring_place = .inset },
            .text = .{ .weight = .medium, .@"align" = .start },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .button },
            .states = .{ .hover = .{ .background = .fill }, .disabled = .{ .background = .transparent, .opacity = .disabled } },
            .motion = .{ .transition = .colors, .duration = .fast },
            .raw = .{ .min_height_px = 24 },
        },
        .title = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .min_width = .none } },
        .title_icon = icon_mod.box,
        .count = .{},
        // 向下的箭头：展开时朝上（跟着标题按钮的 open 状态）
        .chevron = merged: {
            var d = icon_mod.box;
            d.look.foreground = .text_muted;
            d.input.follow_parent = .on;
            d.states.open.rotate = .half;
            break :merged d;
        },
        .content = .{ .layout = .{ .direction = .column, .padding = .{ .x = .sm, .bottom = .md } }, .look = .{ .foreground = .text } },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", Size) },
};

const Self = @This();

/// 一项的参数
pub const Item = struct {
    /// 不可用：标题半透明、不能展开收起
    disabled: bool = false,
    /// 标题前的图标
    icon: ?*const ui.Vector = null,
    /// 标题后的计数（圆形徽标）
    count: ?u32 = null,
};

/// 打开着的手风琴：`defer acc.end()`
pub const Accordion = struct {
    g: *Gui,
    el: ui.El(Self),
    m: Props,
    count: u32 = 0,
    /// 各项标题按钮的 id（方向键在它们之间移动）
    triggers: std.ArrayList(u64) = .empty,
    /// 当前这一项的外层（row 开、content 关或交给 Content）
    item_el: ?ui.El(Self) = null,

    /// 单开的一项：current 是展开的那一项（null 是都收起）；这一项展开着（或在动画里）时返回内容的作用域
    pub fn item(acc: *Accordion, title: []const u8, current: anytype, value: std.meta.Child(@TypeOf(current.*)), o: Item) ?Content {
        const open = if (current.*) |c| std.meta.eql(c, value) else false;
        const r = acc.row(title, open, o);
        if (r.clicked) {
            if (!open) current.* = value else if (acc.m.collapsible orelse true) current.* = null;
        }
        return acc.content(title, if (current.*) |c| std.meta.eql(c, value) else false);
    }

    /// 多开的一项：各自展开收起
    pub fn toggle(acc: *Accordion, title: []const u8, open: *bool, o: Item) ?Content {
        if (acc.row(title, open.*, o).clicked) open.* = !open.*;
        return acc.content(title, open.*);
    }

    /// 一项的外层和标题行（外层开着，内容由 content 接着建）
    fn row(acc: *Accordion, title: []const u8, open: bool, o: Item) ui.Response {
        const g = acc.g;
        acc.count += 1;
        _ = g.core.key(@as(u64, acc.count));
        const off = o.disabled or (acc.m.disabled orelse false);
        acc.item_el = acc.el.child(.item, "");
        const heading = acc.el.child(.heading, title);
        defer heading.close();
        heading.patchRoot(&.{ .a11y = .{ .role = .heading, .level = switch (acc.m.heading_level orelse .h3) {
            inline else => |l| @field(@FieldType(@FieldType(ui.Div, "a11y"), "level"), @tagName(l)),
        } } });
        const trig = acc.el.child(.trigger, title);
        defer trig.close();
        trig.patchRoot(&.{ .a11y = .{ .label = title, .expanded = if (open) .yes else .no }, .input = .{ .disabled = if (off) .on else .unset } });
        trig.setFlags(.{ .open = open });
        // 建节点时的参数里还没有不可用（上面才补上）：状态样式和孩子跟着它
        trig.setDisabled(off);
        {
            const t = acc.el.child(.title, "");
            defer t.close();
            if (o.icon) |v| t.vectorLeaf(.title_icon, v, null);
            t.leaf(.title, title);
            if (o.count) |n| _ = g.badge(g.core.fmt("{d}", .{n}), acc.el.sub(.count, .{ .radius = .full, .size = .xs }));
        }
        trig.vectorLeaf(.chevron, &kit.lucide.chevron_down, null);
        acc.triggers.append(g.core.arena(), trig.id()) catch @panic("OOM");
        return trig.response();
    }

    fn content(acc: *Accordion, title: []const u8, open: bool) ?Content {
        const item_el = acc.item_el.?;
        acc.item_el = null;
        const c = collapsible.collapse(acc.g, open, .{ .label = title }) orelse {
            item_el.close();
            return null;
        };
        const body = acc.el.child(.content, "");
        return .{ .c = c, .body = body, .item = item_el };
    }

    pub fn end(acc: Accordion) void {
        const core = &acc.g.core;
        const in = core.input;
        // ↑ / ↓ 在标题之间移动（绕回），Home / End 到两端；只在焦点在标题按钮上时
        const ids = acc.triggers.items;
        if (std.mem.indexOfScalar(u64, ids, in.focused)) |at| for (in.edits) |e| {
            const next: ?usize = switch (e.key) {
                .down => (at + 1) % ids.len,
                .up => (at + ids.len - 1) % ids.len,
                .home => 0,
                .end => ids.len - 1,
                else => null,
            };
            if (next) |n| core.requestFocus(ids[n]);
        };
        acc.el.close();
    }
};

/// 展开着的一项的内容：`defer c.end()`
pub const Content = struct {
    c: collapsible.Collapse,
    body: ui.El(Self),
    item: ui.El(Self),

    pub fn end(c: Content) void {
        c.body.close();
        c.c.end();
        c.item.close();
    }
};

pub fn accordion(g: *Gui, label: []const u8, o: Props) Accordion {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    return .{ .g = g, .el = el, .m = m };
}

// ───────────── 测试 ─────────────

test "手风琴：单开时点另一项换过去、再点收起；标题是 heading 里的按钮、expanded；↓ / End 在标题间移动；不可用的不展开；多开各自开关" {
    const Faq = enum { ship, refund, member };
    const D = struct {
        faq: ?Faq = .ship,
        a: bool = true,
        b: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
            defer col.end();
            {
                var acc = g.accordion("常见问题", .{});
                defer acc.end();
                if (acc.item("发货", &d.faq, Faq.ship, .{})) |c| {
                    defer c.end();
                    _ = g.text("48 小时内", .{});
                }
                if (acc.item("退款", &d.faq, Faq.refund, .{})) |c| {
                    defer c.end();
                    _ = g.text("原路退回", .{});
                }
                if (acc.item("会员", &d.faq, Faq.member, .{ .disabled = true })) |c| {
                    defer c.end();
                    _ = g.text("敲请期待", .{});
                }
            }
            var acc = g.accordion("设置", .{});
            defer acc.end();
            if (acc.toggle("通知", &d.a, .{ .icon = &kit.lucide.bell, .count = 2 })) |c| {
                defer c.end();
                _ = g.text("邮件", .{});
            }
            if (acc.toggle("隐私", &d.b, .{})) |c| {
                defer c.end();
                _ = g.text("公开", .{});
            }
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 600 });
    const t = std.testing;
    try h.frame();
    const ship = try h.get(.{ .component = "accordion", .part = "trigger", .text = "发货" });
    try t.expectEqual(ui.Role.button, ship.node.props.a11y.role);
    try t.expectEqual(ui.Tri.yes, ship.node.props.a11y.expanded);
    try t.expectEqual(ui.Role.heading, (try h.get(.{ .component = "accordion", .part = "heading", .text = "发货" })).node.props.a11y.role);
    try h.click(.{ .component = "accordion", .part = "trigger", .text = "退款" });
    try t.expectEqual(@as(?Faq, .refund), d.faq);
    try h.click(.{ .component = "accordion", .part = "trigger", .text = "退款" });
    try t.expectEqual(@as(?Faq, null), d.faq);
    try h.click(.{ .component = "accordion", .part = "trigger", .text = "会员" });
    try t.expectEqual(@as(?Faq, null), d.faq);
    // Tab 进到第一个标题，↓ 到下一个
    try h.press(.tab);
    try t.expectEqual((try h.get(.{ .component = "accordion", .part = "trigger", .text = "发货" })).id(), h.input.focused);
    try h.press(.down);
    try h.frame();
    try t.expectEqual((try h.get(.{ .component = "accordion", .part = "trigger", .text = "退款" })).id(), h.input.focused);
    // 多开
    try h.click(.{ .component = "accordion", .part = "trigger", .text = "隐私" });
    try t.expect(d.a and d.b);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "badge", .part = "root", .text = "2" }));
}
