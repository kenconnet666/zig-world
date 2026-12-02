//! 提示条：页面或区块里的说明、成功、警告、错误信息。图标按色调自动选，可以换或去掉；可以关闭。对照 vue-tsx-pro feedback/Alert。
//!
//!   g.alert(.{ .tone = .warning, .title = "即将过期", .description = "你的订阅将在 3 天后到期。" }).end();
//!   var a = g.alert(.{ .tone = .danger, .description = "保存失败，请重试", .live = .assertive, .closable = true });
//!   defer a.end();
//!   if (a.closed) app.error = null;                 // 点了关闭（调用方移除它）
//!   ...说明下面的额外内容...
//!   a.action();                                     // 之后写的是右侧的操作（“重试”按钮）
//!
//! 外观同对面：浅色底（soft，默认）/ 浅色底加描边（surface）/ 只有描边（outline）× 六种色调，色表同 Badge；圆角 md、内边距 md、
//! 图标和第一行文字对齐；标题中等字重、说明是正文色；关闭按钮的悬停底色取提示条的文字色。
//! 读屏：页面加载时就在的提示不播报（off，默认）；操作后才出现的用 polite（role status）或 assertive（role alert）。
//!
//! 和 vue-tsx-pro 的不同：作用域写法，额外内容写在作用域里、操作区用 `a.action()` 开；关闭是这一帧的 `closed`，没有淡出（自己定的：先不做离场动画）。
//! 未做（记下）：关闭时的淡出、关闭后焦点交给相邻元素、横幅 Banner。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const badge = @import("../base/badge.zig");
const icon_mod = @import("../base/icon.zig");

pub const Part = enum {
    root,
    icon,
    body,
    title,
    description,
    action,
    close,
    pub const component = "alert";
};

pub const Variant = badge.Variant;
pub const Tone = badge.Tone;
pub const Live = enum { off, polite, assertive };
pub const Size = badge.Size;
pub const Look = struct { variant: Variant = .soft, tone: Tone = .info, radius: ui.Radius = .md, size: Size = .inherit };

pub const Own = struct {
    variant: ?Variant = null,
    tone: ?Tone = null,
    radius: ?ui.Radius = null,
    size: ?Size = null,
    title: ?[]const u8 = null,
    /// 说明（标题下面的正文）
    description: ?[]const u8 = null,
    /// 图标；不写时按色调选
    icon: ?*const ui.Vector = null,
    /// 不显示图标
    no_icon: ?bool = null,
    /// 进行中（如“正在上传”）：图标换成转圈，读屏 busy
    loading: ?bool = null,
    /// 读屏播报方式，默认 off
    live: ?Live = null,
    /// 显示关闭按钮（点了这一帧 closed 为真，调用方移除它）
    closable: ?bool = null,
};

pub const docs = .{
    .variant = "样式：soft 浅色底（默认）、surface 浅色底加描边、outline 只有描边（实底不用于大块文字）",
    .tone = "色调，默认 info",
    .radius = "圆角，默认 md；贴着页面顶部的通栏写 none",
    .size = "字号档位：图标、内边距随之缩放；inherit 跟着上下文",
    .title = "标题（中等字重的第一行）",
    .description = "说明（标题下面的正文）",
    .icon = "图标；不写时按色调选",
    .no_icon = "不显示图标",
    .loading = "进行中：图标换成转圈",
    .live = "读屏播报：off 不播报（默认），polite 等念完当前内容再念（role status），assertive 立即打断（role alert，只用于错误）",
    .closable = "显示关闭按钮",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .live, .busy } } };
pub const sub = .{ .close = @import("../base/button.zig") };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .row, .align_items = .start, .gap = .sm, .padding = .{ .all = .md } },
            .look = .{ .border = .{ .width = .xxs, .color = .transparent } },
            .text = .{ .line_height = .normal },
        },
        // 图标和第一行文字对齐：行高 1.5em 里居中 1em 的图标
        .icon = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off, .margin = .{ .y = .xs } }, .a11y = .{ .hidden = .on } },
        .body = .{ .layout = .{ .direction = .column, .gap = .xs, .grow = .on, .min_width = .none } },
        .title = .{ .text = .{ .weight = .medium } },
        .description = .{ .look = .{ .foreground = .text } },
        .action = .{ .layout = .{ .direction = .row, .gap = .sm, .shrink = .off, .align_self = .center } },
        .close = .{ .layout = .{ .shrink = .off } },
    },
    .variants = .{
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .size = ui.axisTable(Part, .root, "text", "size", Size),
    },
    .compound = &badge.status_compounds(Part, Look, .root, null),
};

const Self = @This();

/// 打开着的提示条：`defer a.end()`；作用域里写说明下面的额外内容，`a.action()` 之后写右侧的操作
pub const Alert = struct {
    g: *Gui,
    el: ui.El(Self),
    body: ?ui.El(Self),
    action_el: ?ui.El(Self) = null,
    closable: bool,
    /// 这一帧点了关闭
    closed: bool,
    close_key: *u64,

    /// 关掉文字区，开右侧的操作区
    pub fn action(a: *Alert) void {
        if (a.body) |b| b.close();
        a.body = null;
        _ = a.g.core.key(0xAC7);
        a.action_el = a.el.child(.action, "");
    }

    pub fn end(a: Alert) void {
        if (a.body) |b| b.close();
        if (a.action_el) |ac| ac.close();
        if (a.closable) {
            _ = a.g.core.key(0xC105E);
            a.close_key.* = a.g.closeButton(a.el.sub(.close, .{ .size = .sm, .variant = .ghost, .look = .{ .foreground = a.el.node().props.look.foreground } })).id;
        }
        a.el.close();
    }
};

pub fn alert(g: *Gui, o: Props) Alert {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), m.title orelse m.description orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    const live = m.live orelse .off;
    const loading = m.loading orelse false;
    el.patchRoot(&.{ .a11y = .{
        .role = switch (live) {
            .off => .unset,
            .polite => .status,
            .assertive => .alert,
        },
        .live = switch (live) {
            .off => .unset,
            .polite => .polite,
            .assertive => .assertive,
        },
        .busy = if (loading) .on else .unset,
    } });
    // 关闭按钮上一帧的 id：这一帧点了就是关闭
    const close_key = g.state(u64, el.id() ^ 0xC105_E000, 0);
    const closed = close_key.* != 0 and g.input().clicked == close_key.*;
    if (loading) {
        _ = g.core.key(0x1C0);
        _ = g.spinner(.{ .layout = .{ .shrink = .off, .margin = .{ .y = .xs } } });
    } else if (!(m.no_icon orelse false)) {
        el.vectorLeaf(.icon, m.icon orelse statusIcon(look.tone), null);
    }
    _ = g.core.key(0xB0D);
    const body = el.child(.body, "");
    if (m.title) |t| body.leaf(.title, t);
    if (m.description) |d| body.leaf(.description, d);
    return .{ .g = g, .el = el, .body = body, .closable = m.closable orelse false, .closed = closed, .close_key = close_key };
}

/// 每种色调默认的图标（同对面 statusIcons）
pub fn statusIcon(t: Tone) *const ui.Vector {
    const L = kit.lucide;
    return switch (t) {
        .neutral, .accent, .info => &L.info,
        .success => &L.circle_check,
        .warning => &L.triangle_alert,
        .danger => &L.circle_alert,
    };
}

test "提示条：按色调选图标和颜色；assertive 是 role alert；关闭按钮点了 closed；action 之后的内容在右侧" {
    const D = struct {
        open: bool = true,
        retries: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            if (!d.open) return;
            var a = g.alert(.{ .tone = .danger, .title = "保存失败", .description = "网络断开了", .live = .assertive, .closable = true });
            defer a.end();
            if (a.closed) d.open = false;
            a.action();
            if (g.button("重试", .{ .size = .sm }).clicked) d.retries += 1;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const root = try h.get(.{ .component = "alert", .part = "root" });
    try std.testing.expectEqual(ui.Role.alert, root.node.props.a11y.role);
    try std.testing.expectEqual(ui.Color.danger_soft, root.node.props.look.background);
    const close = try h.get(.{ .component = "button", .part = "root", .text = "关闭" });
    try std.testing.expectEqual(root.node.props.look.foreground, close.node.props.look.foreground);
    const retry = try h.get(.{ .component = "button", .part = "root", .text = "重试" });
    const desc = try h.get(.{ .component = "alert", .part = "description" });
    try std.testing.expect(retry.box.x > desc.box.x);
    try h.click(.{ .component = "button", .part = "root", .text = "关闭" });
    try std.testing.expect(!d.open);
}
