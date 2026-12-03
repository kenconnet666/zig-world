//! 弹出框（非模态）：点击触发器在旁边弹出一块内容（筛选条件、简短表单、详情），点外面或按 Esc 关闭。对照 vue-tsx-pro overlay/Popover。
//!
//!   const r = g.button("筛选", .{});
//!   if (g.popover(r, &app.filter_open, .{})) |p| {     // 写在触发器后面，传触发器的返回值和打开状态
//!       defer p.end();
//!       ...内容...
//!       if (g.button("应用", .{}).clicked) p.close();  // 从里面关：焦点回到触发器
//!   }
//!
//! 行为同 vue-tsx-pro：点触发器开关；打开时焦点移到里面第一个可聚焦的节点（没有就是面板）；按 Esc 关闭、焦点回到触发器；
//! 点外面关闭（焦点留在点到的地方）；嵌套的弹出框写在外层里面，点它不会关掉外层。触发器标上展开状态（读屏的 expanded、配方的 open 样式）。
//! 面板是 role dialog，读屏名称默认是触发器的文字。外观：浮起的表面（细边框、圆角 lg、阴影 lg、surface_raised）、内边距 md，
//! 进场从 96% 放大并淡入（120 ms）。默认在触发器下方、起始边对齐，放不下翻到上方。
//!
//! 和 vue-tsx-pro 的不同：触发器先建、弹出框按它的返回值开关和定位（立即模式），不是传给弹出框的渲染函数。
//! 气泡确认（Popconfirm）建在它上面，把角色换成 alertdialog。
//! 没有箭头时面板最高到触发器上下更宽裕的一侧（同对面 fitHeight: !arrow），超出纵向滚动；有箭头时不限高、不裁剪。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const placement = @import("placement.zig");

pub const Part = enum {
    root,
    pub const component = "popover";
};

pub const Placement = placement.Placement;
pub const Look = struct { placement: Placement = .bottom_start, arrow: bool = false };

pub const Own = struct {
    placement: ?Placement = null,
    /// 显示指向触发器的箭头
    arrow: ?bool = null,
    /// 读屏名称（不写用触发器的文字）
    label: ?[]const u8 = null,
};

pub const docs = .{
    .placement = "弹出位置；空间不够时自动翻转。默认 bottom-start",
    .arrow = "显示指向触发器的箭头",
    .label = "读屏名称；不写用触发器的文字",
};

pub const Props = ui.PropsOf(@This());

/// 没有箭头时面板限高、超出纵向滚动（同对面 fitHeight: !arrow）；有箭头时不裁剪（箭头画在面板外）
pub const recipe: ui.Recipe(Part, Look) = .{ .variants = .{ .arrow = .{
    .@"true" = .{ .root = .{ .layout = .{ .arrow = .on } } },
    .@"false" = .{ .root = .{ .layout = .{ .overflow = .scroll_y } } },
} }, .base = .{ .root = .{
    .layout = .{ .layer = .overlay, .direction = .column, .padding = .{ .all = .md } },
    // 浮起的表面（同对面 floatingStyles.surface）：面板写在触发器旁边，标题、粗体里打开时不跟着粗
    .look = .{ .background = .surface_raised, .foreground = .text, .radius = .{ .all = .lg }, .shadow = .lg, .border = .{ .width = .xxs, .color = .border } },
    .text = .{ .weight = .regular, .family = .ui, .@"align" = .start },
    .a11y = .{ .role = .dialog },
    .motion = .{ .enter = .scale, .duration = .fast, .easing = .enter },
} } };

const Self = @This();

/// 打开着的弹出框：`defer p.end()`；`p.close()` 从里面关掉
pub const Popover = struct {
    g: *Gui,
    el: ui.El(Self),
    open: *bool,
    trigger: u64,

    pub fn end(p: Popover) void {
        p.el.close();
    }

    /// 关掉，焦点回到触发器（“应用”“取消”这类按钮用）
    pub fn close(p: Popover) void {
        p.open.* = false;
        p.g.core.requestFocus(p.trigger);
    }
};

pub fn popover(g: *Gui, trigger: ui.Response, open: *bool, o: Props) ?Popover {
    const m = g.resolve(@This(), o);
    const was_open = open.*;
    if (trigger.clicked) open.* = !open.*;
    // 触发器标上展开状态（最后再标：中间可能关掉；节点表会变长，指针不能留着）
    defer placement.markTrigger(g, trigger.id, open.*);
    if (!open.*) return null;

    const look = ui.lookOf(Look, m);
    const label = m.label orelse if (g.core.nodeById(trigger.id)) |n| n.text else "";
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    el.anchorTo(trigger.id);
    if (m.label) |explicit| el.patchRoot(&.{ .a11y = .{ .label = explicit } });
    placement.apply(el, look.placement);
    if (!look.arrow) placement.fitHeight(g, el, trigger.id);
    const id = el.id();
    // 刚打开：焦点移进去（按的是键盘时显示焦点环）
    if (!was_open) g.core.focusFirstIn(id);
    // Esc 关闭、焦点回到触发器；点外面关闭（点触发器由上面的开关处理）
    const esc = g.core.takeEscape(id);
    if (esc or g.core.pressedOutside(&.{ id, trigger.id })) {
        open.* = false;
        if (esc) g.core.requestFocus(trigger.id);
    }
    // 这一帧仍然画出来（关闭从下一帧开始），调用方的内容照常写完
    return .{ .g = g, .el = el, .open = open, .trigger = trigger.id };
}


// ───────────── 测试 ─────────────

const kit = @import("../root.zig");

const Demo = struct {
    open: bool = false,
    applied: u32 = 0,

    fn build(g: *Gui, d: *Demo) void {
        const box = g.flex(.{ .layout = .{ .direction = .column }, .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
        defer box.end();
        _ = g.button("别处", .{});
        const r = g.button("筛选", .{});
        if (g.popover(r, &d.open, .{})) |p| {
            defer p.end();
            _ = g.text("只看未完成", .{});
            if (g.button("应用", .{}).clicked) {
                d.applied += 1;
                p.close();
            }
        }
    }
};

fn harness(g: *Gui, d: *Demo) ui.Harness(Gui, *Demo) {
    return .init(g, d, Demo.build, .{ .width = 600, .height = 400 });
}

test "弹出框：点触发器打开、贴着下方起始边、焦点进到第一个按钮；再点关闭" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try h.click(.{ .component = "button", .text = "筛选" });
    try std.testing.expect(d.open);
    const panel = try h.get(.{ .component = "popover" });
    const trig = try h.get(.{ .component = "button", .text = "筛选" });
    try std.testing.expectEqual(ui.Role.dialog, panel.node.props.a11y.role);
    try std.testing.expectEqualStrings("筛选", panel.node.text);
    const tr = try ui.a11y.Tree.create(std.testing.allocator);
    defer tr.release();
    try ui.a11y.build(tr, &g.core, &h.arranged.?, .{ 600, 400 }, h.input.focused);
    try std.testing.expectEqualStrings("筛选", tr.get(panel.id()).?.name);
    try std.testing.expectApproxEqAbs(trig.box.x, panel.box.x, 1);
    try std.testing.expectApproxEqAbs(trig.box.y + trig.box.h + 6, panel.box.y, 1);
    try std.testing.expectEqual(ui.Tri.yes, trig.node.props.a11y.expanded);
    // 下一帧焦点进到面板里的“应用”
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "button", .text = "应用" })).id(), h.input.focused);
    try h.click(.{ .component = "button", .text = "筛选" });
    try std.testing.expect(!d.open);
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "popover" }));
}

test "弹出框：没有箭头时面板限高到可用空间、超出纵向滚动；有箭头时不限高" {
    const Tall = struct {
        open: bool = true,
        arrow: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const box = g.flex(.{ .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
            defer box.end();
            const r = g.button("详情", .{});
            if (g.popover(r, &d.open, .{ .arrow = d.arrow })) |p| {
                defer p.end();
                for (0..30) |i| {
                    _ = g.key(i);
                    _ = g.text("一行内容", .{});
                }
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Tall = .{};
    var h = ui.Harness(Gui, *Tall).init(&g, &d, Tall.build, .{ .width = 400, .height = 300 });
    try h.frame();
    try h.frame();
    const t = std.testing;
    const panel = try h.get(.{ .component = "popover" });
    try t.expect(panel.node.props.layout.overflow == .scroll_y);
    // 触发器在顶上 20～52：下方 300 - 52 - 14 = 234 是最高
    try t.expectApproxEqAbs(@as(f32, 234), panel.box.h, 1);
    d.arrow = true;
    try h.frame();
    try h.frame();
    const with_arrow = try h.get(.{ .component = "popover" });
    try t.expect(with_arrow.node.props.raw.max_height_px == null);
    try t.expect(with_arrow.box.h > 300);
}

test "弹出框：点里面不关、点外面关；Esc 关闭并把焦点还给触发器；里面的按钮 close 也还焦点" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try h.click(.{ .component = "button", .text = "筛选" });
    // 点面板里的文字：不关
    try h.click(.{ .component = "text", .text = "只看未完成" });
    try std.testing.expect(d.open);
    // 点外面的按钮：关
    try h.click(.{ .component = "button", .text = "别处" });
    try std.testing.expect(!d.open);

    // 再打开，按 Esc
    try h.click(.{ .component = "button", .text = "筛选" });
    try h.frame();
    try h.press(.escape);
    try std.testing.expect(!d.open);
    try h.frame();
    const trig = (try h.get(.{ .component = "button", .text = "筛选" })).id();
    try std.testing.expectEqual(trig, h.input.focused);

    try h.click(.{ .component = "button", .text = "筛选" });
    try h.click(.{ .component = "button", .text = "应用" });
    try std.testing.expectEqual(@as(u32, 1), d.applied);
    try std.testing.expect(!d.open);
    try h.frame();
    try std.testing.expectEqual(trig, h.input.focused);
}
