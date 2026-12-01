//! 悬停卡片：指针停在触发器（链接、用户名）上、或用键盘聚焦它时，弹出一张富内容卡片（用户资料、链接预览）。对照 vue-tsx-pro overlay/HoverCard。
//!
//!   const r = g.link("@yihang", .{});
//!   if (g.hoverCard(r, .{})) |c| {          // 写在触发器后面，传触发器的返回值
//!       defer c.end();
//!       ...卡片内容（可以有按钮、链接）...
//!   }
//!
//! 开关时机同 Tooltip（overlay/hover_intent.zig）：停 0.7 秒打开、离开 0.3 秒后关闭、可以移到卡片上、同组只开一个、
//! 刚关掉一个时下一个直接打开；键盘聚焦触发器立即打开，Tab 进卡片不关，焦点离开触发器和卡片时关；Esc 关闭。
//! 定位同 Popover（默认在下方居中、可选箭头）。外观同 Popover 的浮起表面，内边距 md，字号固定 md（触发器常在小字、行内代码里，
//! 卡片不跟着缩小），最大宽 22em。卡片只是预览：里面的信息在别处也要能拿到（触屏没有悬停）。
//!
//! 和 vue-tsx-pro 的不同：触发器先建、卡片按它的返回值决定开不开（立即模式），不是传给卡片的渲染函数。
//! 未做（记下）：最大宽里 calc(100vw - 2em) 那一半（窄窗口时按视口限宽）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const placement = @import("placement.zig");
const hover_intent = @import("hover_intent.zig");

pub const Part = enum {
    root,
    pub const component = "hover_card";
};

pub const Placement = placement.Placement;
pub const Look = struct { placement: Placement = .bottom, arrow: bool = false };

pub const Own = struct {
    placement: ?Placement = null,
    arrow: ?bool = null,
    /// 指针停留多久后打开（秒）
    delay: ?f32 = null,
    /// 指针离开多久后关闭（秒）
    close_delay: ?f32 = null,
    /// 不打开（触发器照常）
    disabled: ?bool = null,
};

pub const docs = .{
    .placement = "弹出位置；空间不够时自动翻转。默认 bottom",
    .arrow = "显示指向触发器的箭头",
    .delay = "指针停留多久后打开（秒），默认 0.7",
    .close_delay = "指针离开多久后关闭（秒），默认 0.3",
    .disabled = "不打开（触发器照常）",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .variants = .{ .arrow = .{ .@"true" = .{ .root = .{ .layout = .{ .arrow = .on } } } } },
    .base = .{ .root = .{
        .layout = .{ .layer = .overlay, .direction = .column, .padding = .{ .all = .md } },
        // 浮起的表面（同 Popover）
        .look = .{ .background = .surface_raised, .foreground = .text, .radius = .{ .all = .lg }, .shadow = .lg, .border = .{ .width = .xxs, .color = .border } },
        .text = .{ .size = .md, .weight = .regular, .family = .ui, .@"align" = .start },
        .motion = .{ .enter = .scale, .duration = .fast, .easing = .enter },
        // 对面写死的值：最大宽 22em
        .raw = .{ .max_width_em = 22 },
    } },
};

const Self = @This();

/// 打开着的卡片：`defer c.end()`
pub const HoverCard = struct {
    g: *Gui,
    el: ui.El(Self),
    s: *hover_intent.State,

    /// 记下指针、焦点在不在卡片上（决定离开触发器时关不关），关掉卡片
    pub fn end(c: HoverCard) void {
        c.s.inside = hover_intent.inside(c.g, c.el);
        c.el.close();
    }
};

pub fn hoverCard(g: *Gui, trigger: ui.Response, o: Props) ?HoverCard {
    const m = g.resolve(@This(), o);
    // 所有悬停卡片一组（和提示分开）
    const group = g.state(hover_intent.Group, 0x4C4D_4C4D, .{});
    const key = trigger.id ^ 0x4C4D_0000_0000;
    const s = g.state(hover_intent.State, key, .{});
    if (!hover_intent.update(g, group, s, trigger, key, .{ .delay = m.delay orelse 0.7, .close_delay = m.close_delay orelse 0.3, .disabled = m.disabled orelse false })) return null;
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    el.anchorTo(trigger.id);
    placement.apply(el, look.placement);
    return .{ .g = g, .el = el, .s = s };
}

// ───────────── 测试 ─────────────

const Demo = struct {
    follows: u32 = 0,

    fn build(g: *Gui, d: *Demo) void {
        const box = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg }, .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
        defer box.end();
        _ = g.button("别处", .{});
        const r = g.button("@yihang", .{});
        if (g.hoverCard(r, .{})) |c| {
            defer c.end();
            _ = g.text("交互设计师", .{});
            if (g.button("关注", .{}).clicked) d.follows += 1;
        }
    }
};

test "悬停卡片：停 0.7 秒打开、贴着下方居中；移到卡片上不关，卡片里的按钮能点；离开 0.3 秒后关" {
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 600, .height = 400 });
    try h.frame();
    try h.hover(.{ .component = "button", .text = "@yihang" });
    try h.advance(0.5);
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "hover_card" }));
    try h.advance(0.3);
    const card = try h.get(.{ .component = "hover_card" });
    const trig = try h.get(.{ .component = "button", .text = "@yihang" });
    try std.testing.expectApproxEqAbs(trig.box.x + trig.box.w / 2, card.box.x + card.box.w / 2, 1);
    try std.testing.expect(card.box.y >= trig.box.y + trig.box.h);
    // 移到卡片里的按钮上、等过关闭延迟：还开着；点按钮
    try h.frame(); // 上一帧的矩形
    try h.hover(.{ .component = "button", .text = "关注" });
    try h.advance(0.5);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "hover_card" }));
    try h.click(.{ .component = "button", .text = "关注" });
    try std.testing.expectEqual(@as(u32, 1), d.follows);
    // 移到别处：0.3 秒后关
    try h.hover(.{ .component = "button", .text = "别处" });
    try h.advance(0.1);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "hover_card" }));
    try h.advance(0.3);
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "hover_card" }));
}
