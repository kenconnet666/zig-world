//! 横幅：贴着页面（或区域）顶部的一行通栏通知：系统维护、试用到期、新功能上线、只读模式这类整页都相关的消息。对照 vue-tsx-pro feedback/Banner。
//!
//!   var b = g.banner("今晚 22:00–23:00 暂停服务", .{ .tone = .warning, .variant = .solid, .title = "系统维护", .closable = true });
//!   defer b.end();
//!   if (b.closed) app.maintenance_closed = true;   // 点了关闭（调用方移除它、记住“已关闭”）
//!   b.action();                                     // 之后写的是正文后的操作（链接或小按钮）
//!   _ = g.link("查看公告", .{});
//!
//! 和 Alert 的分工同对面：Alert 放在内容里、说明某一块的状态，可以有多行正文；Banner 占满宽度、一行说完，内容居中，没有圆角，
//! 放在页面最上方。外观：浅色底（soft，默认）/ 实底（solid，必须先看到的消息）× 六种色调（色表同 Badge、Alert）；
//! 上下内边距 sm、左右 lg，有关闭按钮时结束边多留 2em（关闭按钮贴在结束边、竖直居中，不参与居中）；
//! 标题中等字重、和正文在同一段里折行；操作区中等字重。图标按色调选（同 Alert）。
//! 读屏：页面加载时就在的横幅不播报（off，默认）；运行中才出现的用 polite / assertive（同 Alert）。
//!
//! 关闭同 Alert：点了先淡出，淡完那一帧 `closed` 为真；焦点在里面的交给相邻元素（motion/dismiss.zig）。
//!
//! 和 vue-tsx-pro 的不同：作用域写法（同 Alert），操作区用 `b.action()` 开；关闭是淡完那一帧的 `closed`（对面是 onClose）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const badge = @import("../base/badge.zig");
const alert_mod = @import("alert.zig");
const dismiss = @import("../motion/dismiss.zig");

pub const Part = enum {
    root,
    icon,
    /// 标题和正文（一段，跨片段折行）
    content,
    title,
    text,
    action,
    close,
    pub const component = "banner";
};

pub const Variant = badge.Variant;
pub const Tone = badge.Tone;
pub const Live = alert_mod.Live;
pub const Size = badge.Size;
pub const Look = struct { variant: Variant = .soft, tone: Tone = .info, size: Size = .inherit, closable: bool = false };

pub const Own = struct {
    variant: ?Variant = null,
    tone: ?Tone = null,
    size: ?Size = null,
    /// 加粗的开头（“系统维护”），和正文在同一行
    title: ?[]const u8 = null,
    /// 图标；不写时按色调选
    icon: ?*const ui.Vector = null,
    /// 不显示图标
    no_icon: ?bool = null,
    /// 读屏播报方式，默认 off
    live: ?Live = null,
    /// 显示关闭按钮（点了这一帧 closed 为真，调用方移除它）
    closable: ?bool = null,
};

pub const docs = .{
    .variant = "样式：soft 浅色底（默认）、solid 实底（最醒目，必须先看到的消息）；surface、outline 同 Alert",
    .tone = "色调，默认 info",
    .size = "字号档位；inherit 跟着上下文",
    .title = "加粗的开头（“系统维护”），和正文在同一行",
    .icon = "图标；不写时按色调选",
    .no_icon = "不显示图标",
    .live = "读屏播报：off 不播报（默认，页面加载时就在的横幅），polite（role status），assertive（role alert）",
    .closable = "显示关闭按钮；点了这一帧 closed 为真，调用方移除它并记住",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .live } } };
pub const sub = .{ .close = @import("../base/button.zig") };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 内容居中、一行说完，窄的时候换行；关闭按钮绝对定位，不参与居中
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .wrap = .on, .gap = .sm, .row_gap = .xs, .width = .fill, .padding = .{ .y = .sm, .x = .lg } },
            .look = .{ .border = .{ .width = .xxs, .color = .transparent } },
            .text = .{ .line_height = .normal, .@"align" = .center },
        },
        .icon = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off }, .a11y = .{ .hidden = .on } },
        .content = .{ .layout = .{ .inline_flow = .on, .min_width = .none } },
        // 对面是 margin-inline-end；段落里的片段用右内边距（没有底色，看起来一样）
        .title = .{ .layout = .{ .padding = .{ .right = .sm } }, .text = .{ .weight = .medium } },
        .action = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .shrink = .off }, .text = .{ .weight = .medium } },
        // 贴结束边、竖直居中（同对面 inset-inline-end sm、top 50%、translate -50%）
        .close = .{ .layout = .{ .position = .absolute, .inset = .{ .right = .sm } }, .raw = .{ .top_pct = 50, .translate_pct = .{ 0, -50 } } },
    },
    .variants = .{
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        // 有关闭按钮时结束边留 lg + 2em
        .closable = .{ .@"true" = .{ .root = .{ .raw = .{ .padding_right_em = 3 } } } },
    },
    .compound = &badge.statusCompounds(Part, Look, .root, null),
};

const Self = @This();

/// 打开着的横幅：`defer b.end()`；`b.action()` 之后写正文后的操作
pub const Banner = struct {
    g: *Gui,
    el: ui.El(Self),
    action_el: ?ui.El(Self) = null,
    closable: bool,
    /// 这一帧点了关闭
    closed: bool,
    close_key: *u64,
    ds: *dismiss.State,

    /// 开正文后的操作区（链接或小按钮）
    pub fn action(b: *Banner) void {
        _ = b.g.core.key(0xAC7);
        b.action_el = b.el.child(.action, "");
    }

    pub fn end(b: Banner) void {
        if (b.action_el) |ac| ac.close();
        if (b.closable) {
            _ = b.g.core.key(0xC105E);
            // 悬停、按下的底色取横幅的文字色（彩色横幅上不是一块灰），图标小一号
            b.close_key.* = b.g.closeButton(b.el.sub(.close, .{ .size = .sm, .variant = .ghost, .look = .{ .foreground = b.el.node().props.look.foreground } })).id;
        }
        dismiss.settle(b.g, b.ds, b.el, b.closed);
        b.el.close();
    }
};

pub fn banner(g: *Gui, text: []const u8, o: Props) Banner {
    const m = g.resolve(@This(), o);
    var look = ui.lookOf(Look, m);
    look.closable = m.closable orelse false;
    const el = g.open(@This(), m.title orelse text, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    const live = m.live orelse .off;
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
    } });
    const close_key = g.state(u64, el.id() ^ 0xC105_E000, 0);
    // 点了关闭先淡出，淡完才报告 closed（焦点交给相邻元素）
    const ds = g.state(dismiss.State, el.id() ^ 0xD15_0000, .{});
    const fade = dismiss.step(g, ds, close_key.* != 0 and g.input().clicked == close_key.*);
    if (fade.opacity) |op| el.patchRoot(&.{ .raw = .{ .opacity = op } });
    const closed = fade.closed;
    if (!(m.no_icon orelse false)) el.vectorLeaf(.icon, m.icon orelse alert_mod.statusIcon(look.tone), null);
    _ = g.core.key(0xB0D);
    const content = el.child(.content, "");
    if (m.title) |t| content.leaf(.title, t);
    if (text.len > 0) content.leaf(.text, text);
    content.close();
    return .{ .g = g, .el = el, .closable = look.closable, .closed = closed, .close_key = close_key, .ds = ds };
}

test "横幅：通栏、内容居中；关闭按钮贴结束边竖直居中、不参与居中，点了 closed；按色调选图标和颜色" {
    const D = struct {
        open: bool = true,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill } });
            defer col.end();
            if (d.open) {
                var b = g.banner("今晚暂停服务", .{ .tone = .warning, .variant = .solid, .title = "系统维护", .closable = true });
                defer b.end();
                if (b.closed) d.open = false;
            }
            g.banner("当前项目已归档", .{ .tone = .neutral }).end();
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 800, .height = 300 });
    try h.frame();
    const root = try h.get(.{ .component = "banner", .part = "root", .text = "系统维护" });
    try t.expectEqual(ui.Color.warning, root.node.props.look.background);
    try t.expectApproxEqAbs(@as(f32, 800), root.box.w, 1);
    // 内容（图标 + 文字）居中：左右留白相同（关闭按钮另外占了结束边的 2em，不参与）
    const icon = (try h.all(.{ .component = "banner", .part = "icon" }))[0];
    const content = (try h.all(.{ .component = "banner", .part = "content" }))[0];
    const left = icon.box.x - root.box.x;
    const right = root.box.x + root.box.w - (content.box.x + content.box.w);
    try t.expectApproxEqAbs(left + 14 * 2, right, 1);
    const close = try h.get(.{ .component = "button", .part = "root", .text = "关闭" });
    try t.expectApproxEqAbs(root.box.y + root.box.h / 2, close.box.y + close.box.h / 2, 1);
    try t.expectApproxEqAbs(root.box.x + root.box.w - 7, close.box.x + close.box.w, 1);
    try t.expectEqual(root.node.props.look.foreground, close.node.props.look.foreground);
    try h.click(.{ .component = "button", .part = "root", .text = "关闭" });
    try h.advance(0.2);
    try t.expect(!d.open);
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "banner", .part = "root" }));
    // 没有关闭按钮：两边留白一样
    const plain = try h.get(.{ .component = "banner", .part = "root" });
    try t.expect(plain.node.props.raw.padding_right_em == null);
}
