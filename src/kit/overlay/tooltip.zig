//! 文字提示：指针停在触发器上、或用键盘聚焦它时，显示一句简短说明（图标按钮的用途、快捷键）。对照 vue-tsx-pro overlay/Tooltip。
//!
//!   const r = g.iconButton("复制", &kit.lucide.copy, .{});
//!   g.tooltip(r, "复制（Ctrl+C）", .{});              // 写在触发器后面，传触发器的返回值
//!
//! 行为同 vue-tsx-pro：指针停留 delay（默认 0.5 秒）后显示，刚关掉一个提示（0.3 秒内）时下一个直接显示；键盘聚焦立即显示；
//! 按下触发器或按 Esc 时隐藏（离开再进来才会再显示）；指针离开 0.1 秒后才隐藏，可以移到提示上（WCAG 1.4.13）；同一时间只显示一个；
//! 不可用但仍可聚焦的按钮也显示（说明为什么不能点）。默认在上方，空间不够时翻到下方（ui/floating.zig）。
//! 外观：反色底、圆角 sm、字号 sm、正文行高、最大宽 20em，淡入。
//!
//! 和 vue-tsx-pro 的不同：是函数不是包住触发器的组件（立即模式：触发器先建，提示按它的返回值决定显示不显示、贴着它定位）；
//! 未做（记下）：触发器上的 aria-describedby（读屏树还没有“描述”的关系）。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const placement = @import("placement.zig");

pub const Part = enum {
    root,
    pub const component = "tooltip";
};

pub const Placement = placement.Placement;
pub const Look = struct { placement: Placement = .top, arrow: bool = false };

pub const Own = struct {
    placement: ?Placement = null,
    /// 显示指向触发器的箭头
    arrow: ?bool = null,
    /// 指针停留多久后显示（秒）
    delay: ?f32 = null,
    /// 不显示（触发器照常）
    disabled: ?bool = null,
};

pub const docs = .{
    .placement = "显示位置；空间不够时自动翻转。默认 top",
    .arrow = "显示指向触发器的箭头",
    .delay = "指针停留多久后显示（秒），默认 0.5",
    .disabled = "不显示（触发器照常）",
};

pub const Props = ui.PropsOf(@This());

/// 指针离开后多久隐藏（秒）：留出移到提示上的时间
pub const close_delay = 0.1;
/// 刚关掉一个提示多久内，下一个不用等 delay（同 Radix 的 skipDelayDuration）
pub const skip_delay = 0.3;

pub const recipe: ui.Recipe(Part, Look) = .{ .variants = .{ .arrow = .{ .@"true" = .{ .root = .{ .layout = .{ .arrow = .on } } } } }, .base = .{ .root = .{
    .layout = .{ .layer = .overlay, .padding = .{ .y = .xs, .x = .sm } },
    .look = .{ .background = .inverse_surface, .foreground = .inverse_text, .radius = .{ .all = .sm } },
    .text = .{ .size = .sm, .line_height = .normal },
    .a11y = .{ .role = .tooltip },
    .motion = .{ .enter = .fade, .duration = .fast },
    // 对面写死的值：最大宽 20em
    .raw = .{ .max_width_em = 20 },
} } };

/// 一个提示的状态（按触发器的 id 存）
const State = struct {
    open: bool = false,
    /// 指针开始停在触发器上的时刻
    hover_start: ?f64 = null,
    /// 指针离开后要隐藏的时刻
    leave_at: ?f64 = null,
    /// 按过触发器或者 Esc：指针离开、焦点移走前不再显示
    suppressed: bool = false,
    /// 上一帧指针在提示上
    over_panel: bool = false,
};

/// 所有提示一组：现在显示的是哪个、上次关掉的时刻
const Group = struct { shown: u64 = 0, last_closed: f64 = -1000 };

pub fn tooltip(g: *Gui, trigger: ui.Response, label: []const u8, o: Props) void {
    const m = g.resolve(@This(), o);
    const now = g.input().time;
    const group = g.state(Group, 0x7001_7001, .{});
    const s = g.state(State, trigger.id ^ 0x7001_0000_0000, .{});
    const delay: f64 = m.delay orelse 0.5;

    // Esc 关掉最上面的那个提示（上一帧登记的是它才收得到）
    if (s.open and g.core.takeEscape(trigger.id ^ 0x7001_0000_0000)) s.suppressed = true;
    if (trigger.pressed) s.suppressed = true;
    if (!trigger.over and !trigger.focus_visible) s.suppressed = false;
    const wants = !(m.disabled orelse false) and !s.suppressed and (trigger.over or trigger.focus_visible or s.over_panel);
    if (wants) {
        s.leave_at = null;
        if (!s.open) {
            const warm = group.shown != 0 or now - group.last_closed < skip_delay;
            if (trigger.focus_visible or warm) {
                s.open = true;
            } else {
                const start = s.hover_start orelse now;
                s.hover_start = start;
                if (now - start >= delay) s.open = true else g.core.wakeAt(start + delay);
            }
        }
    } else {
        s.hover_start = null;
        if (s.open) {
            // 按下触发器时立即隐藏，指针离开时稍后隐藏
            const at = if (s.suppressed) now else s.leave_at orelse (now + close_delay);
            s.leave_at = at;
            if (now >= at) {
                s.open = false;
                s.leave_at = null;
                group.last_closed = now;
                if (group.shown == trigger.id) group.shown = 0;
            } else g.core.wakeAt(at);
        }
    }
    // 同一时间只显示一个：后打开的顶替前一个
    if (s.open and group.shown != trigger.id) {
        if (group.shown != 0 and !trigger.over and !trigger.focus_visible) {
            s.open = false;
        } else group.shown = trigger.id;
    }
    if (!s.open) {
        s.over_panel = false;
        return;
    }
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    el.anchorTo(trigger.id);
    placement.apply(el, look.placement);
    s.over_panel = el.response().over;
}

// ───────────── 测试 ─────────────

const std = @import("std");

test "提示：带箭头时离触发器多留出箭头的高度，箭头对着触发器中间" {
    const kit = @import("../root.zig");
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            const box = g.flex(.{ .raw = .{ .padding_px = .{ 100, 20, 20, 20 } } });
            defer box.end();
            const r = g.button("复制", .{});
            g.tooltip(r, "复制（Ctrl+C）", .{ .arrow = true, .delay = 0 });
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 600, .height = 300 });
    try h.frame();
    try h.hover(.{ .component = "button", .text = "复制" });
    try h.frame();
    const tip = try h.get(.{ .component = "tooltip" });
    const button = try h.get(.{ .component = "button", .text = "复制" });
    const arrows = h.arranged.?.arrows;
    try std.testing.expectEqual(@as(usize, 1), arrows.len);
    const size = arrows[0].size;
    try std.testing.expectApproxEqAbs(button.box.y - 6 - size * 0.7, tip.box.y + tip.box.h, 1);
    try std.testing.expectEqual(ui.floating.Side.top, arrows[0].side);
    try std.testing.expectApproxEqAbs(button.box.x + button.box.w / 2, tip.box.x + arrows[0].offset + size / 2, 1);
}

test "提示：停 0.5 秒后显示、贴着触发器上方；离开 0.1 秒后隐藏" {
    const kit = @import("../root.zig");
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            // 上面留出放提示的地方（放不下会翻到下方）
            const box = g.flex(.{ .raw = .{ .padding_px = .{ 100, 20, 20, 20 } } });
            defer box.end();
            _ = g.button("占位", .{});
            const r = g.button("复制", .{});
            g.tooltip(r, "复制（Ctrl+C）", .{});
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 600, .height = 300 });
    try h.frame();
    try h.hover(.{ .component = "button", .text = "复制" });
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "tooltip" }));
    try h.advance(0.6);
    const tip = try h.get(.{ .component = "tooltip" });
    const button = try h.get(.{ .component = "button", .text = "复制" });
    // 上方、和按钮水平居中，隔 6
    try std.testing.expect(tip.box.y + tip.box.h <= button.box.y);
    try std.testing.expectApproxEqAbs(button.box.x + button.box.w / 2, tip.box.x + tip.box.w / 2, 1);
    try std.testing.expectEqual(ui.Role.tooltip, tip.node.props.a11y.role);
    // 移开：0.1 秒后才隐藏
    try h.hover(.{ .component = "button", .text = "占位" });
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tooltip" }));
    try h.advance(0.2);
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "tooltip" }));
    // 移回来：刚关掉不久，直接显示；Esc 关掉后，指针不离开就不再显示
    try h.hover(.{ .component = "button", .text = "复制" });
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tooltip" }));
    try h.frame(); // 登记要 Esc 的是上一帧的它
    try h.press(.escape);
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "tooltip" }));
    try h.advance(1);
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "tooltip" }));
}
