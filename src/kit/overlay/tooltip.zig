//! 文字提示：指针停在触发器上、或用键盘聚焦它时，显示一句简短说明（图标按钮的用途、快捷键）。对照 vue-tsx-pro overlay/Tooltip。
//!
//!   const r = g.iconButton("复制", &kit.lucide.copy, .{});
//!   g.tooltip(r, "复制（Ctrl+C）", .{});              // 写在触发器后面，传触发器的返回值
//!
//! 行为同 vue-tsx-pro：指针停留 delay（默认 0.5 秒）后显示，刚关掉一个提示（0.3 秒内）时下一个直接显示；键盘聚焦立即显示；
//! 按下触发器或按 Esc 时隐藏（离开再进来才会再显示）；指针离开 0.1 秒后才隐藏，可以移到提示上（WCAG 1.4.13）；同一时间只显示一个；
//! 不可用但仍可聚焦的按钮也显示（说明为什么不能点）。默认在上方，空间不够时翻到下方（ui/overlay/floating.zig）。
//! 外观：反色底、圆角 sm、字号 sm、正文行高、最大宽 20em，淡入。
//!
//! 和 vue-tsx-pro 的不同：是函数不是包住触发器的组件（立即模式：触发器先建，提示按它的返回值决定显示不显示、贴着它定位）；
//! 提示文字是触发器的读屏描述（对面是 aria-describedby 指向提示；这里没有节点间的引用，直接写进触发器的 description，
//! 提示没显示时也在）。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const placement = @import("placement.zig");
const hover_intent = @import("hover_intent.zig");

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
    /// 受控：写了就按它显示或隐藏，不看悬停和聚焦（同对面的 open；引导、截图用）
    open: ?bool = null,
};

pub const docs = .{
    .placement = "显示位置；空间不够时自动翻转。默认 top",
    .arrow = "显示指向触发器的箭头",
    .delay = "指针停留多久后显示（秒），默认 0.5",
    .disabled = "不显示（触发器照常）",
    .open = "受控：写了就按它显示或隐藏，不看悬停和聚焦（引导、截图用）",
};

pub const Props = ui.PropsOf(@This());

/// 指针离开后多久隐藏（秒）：留出移到提示上的时间
pub const close_delay = 0.1;

pub const recipe: ui.Recipe(Part, Look) = .{ .variants = .{ .arrow = .{ .@"true" = .{ .root = .{ .layout = .{ .arrow = .on } } } } }, .base = .{ .root = .{
    // 作用域写法里的文字和快捷键横排、竖直居中，间距约一个空格（对面是行内文字里的空格）
    .layout = .{ .layer = .overlay, .padding = .{ .y = .xs, .x = .sm }, .direction = .row, .align_items = .center, .gap = .xs },
    .look = .{ .background = .inverse_surface, .foreground = .inverse_text, .radius = .{ .all = .sm } },
    .text = .{ .size = .sm, .line_height = .normal },
    .a11y = .{ .role = .tooltip },
    .motion = .{ .enter = .fade, .duration = .fast },
    // 对面写死的值：最大宽 20em
    .raw = .{ .max_width_em = 20 },
} } };

pub fn tooltip(g: *Gui, trigger: ui.Response, label: []const u8, o: Props) void {
    if (tooltipScope(g, trigger, label, o)) |t| t.end();
}

/// 提示里放自己的内容（文字加快捷键）：label 是读屏念的话，内容写在作用域里。
///
///   if (g.tooltipScope(r, "加粗 Ctrl+B", .{})) |t| {
///       defer t.end();
///       _ = g.text("加粗 ", .{});
///       _ = g.kbd("Ctrl+B", .{});
///   }
pub fn tooltipScope(g: *Gui, trigger: ui.Response, label: []const u8, o: Props) ?Tooltip {
    const m = g.resolve(@This(), o);
    // 所有提示一组；状态按触发器存
    const group = g.state(hover_intent.Group, 0x7001_7001, .{});
    const key = trigger.id ^ 0x7001_0000_0000;
    const s = g.state(hover_intent.State, key, .{});
    const disabled = m.disabled orelse false;
    const shown = hover_intent.update(g, group, s, trigger, key, .{ .delay = m.delay orelse 0.5, .close_delay = close_delay, .disabled = disabled });
    if (!disabled) describe(g, trigger.id, label);
    if (!(m.open orelse shown)) return null;

    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    el.anchorTo(trigger.id);
    placement.apply(el, look.placement);
    return .{ .g = g, .el = el, .s = s };
}

/// 提示文字作触发器的读屏描述（UIA HelpText，同对面触发器上的 aria-describedby）。自己定的：不等提示显示出来，
/// 描述一直在（网页上提示随聚焦弹出后读屏才念到，效果一样，这里不依赖时机）；和触发器名称相同时不重复；调用方写了描述的不动
fn describe(g: *Gui, id: u64, label: []const u8) void {
    const n = g.core.nodeById(id) orelse return;
    if (label.len == 0 or n.props.a11y.description != null) return;
    if (std.mem.eql(u8, label, n.props.a11y.label orelse n.text)) return;
    const d = g.core.arena().create(ui.Div) catch @panic("OOM");
    d.* = n.props.*;
    d.a11y.description = label;
    n.props = d;
}

const Self = @This();

/// 开着的提示：`defer t.end()`
pub const Tooltip = struct {
    g: *Gui,
    el: ui.El(Self),
    s: *hover_intent.State,

    pub fn end(t: Tooltip) void {
        t.s.inside = hover_intent.inside(t.g, t.el);
        t.el.close();
    }
};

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
    var g = kit.testGui();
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

test "提示：文字是触发器的读屏描述（没显示时也在）；和名称相同、不可用时不写" {
    const kit = @import("../root.zig");
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            const box = g.flex(.{});
            defer box.end();
            g.tooltip(g.button("复制", .{}), "复制（Ctrl+C）", .{});
            g.tooltip(g.button("粘贴", .{}), "粘贴", .{});
            g.tooltip(g.button("剪切", .{}), "剪切（Ctrl+X）", .{ .disabled = true });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 600, .height = 300 });
    try h.frame();
    const tr = try ui.a11y.Tree.create(std.testing.allocator);
    defer tr.release();
    try ui.a11y.build(tr, &g.core, &h.arranged.?, .{ 600, 300 }, h.input.focused);
    const of = struct {
        fn f(hh: anytype, t: anytype, text: []const u8) ![]const u8 {
            return t.get((try hh.get(.{ .component = "button", .text = text })).id()).?.description;
        }
    }.f;
    try std.testing.expectEqualStrings("复制（Ctrl+C）", try of(&h, tr, "复制"));
    try std.testing.expectEqualStrings("", try of(&h, tr, "粘贴"));
    try std.testing.expectEqualStrings("", try of(&h, tr, "剪切"));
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
    var g = kit.testGui();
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
