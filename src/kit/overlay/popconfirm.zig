//! 气泡确认（role alertdialog）：在触发按钮旁边问一句再执行，比确认对话框轻（删除一行、撤回、移出成员）。
//! 建在 Popover 上：点外面、Esc 等于取消，关闭后焦点回到触发器；打开时焦点落在“取消”上，误按 Enter 不会执行。
//! 对照 vue-tsx-pro overlay/Popconfirm。
//!
//!   const r = g.iconButton("删除", &kit.lucide.trash_2, .{});
//!   switch (g.popconfirm(r, &row.confirming, "删除这条记录？", .{ .description = "删除后无法恢复", .tone = .danger, .confirm_text = "删除" })) {
//!       .confirm => remove(row),
//!       .cancel, .none => {},
//!   }
//!
//! 确认要等接口时写 `.wait = true`：点确认不自动关，调用方设 pending（确认按钮加载中、取消不可用），
//! 成功后把 open 设成 false，失败时保持打开（可以再试或取消，原因由调用方提示）。
//! 外观同对面：弹出框的表面，里面左边一个色调图标（不写按色调选，no_icon 不显示），右边问题（中等粗细）和说明
//!（次要色、小一号），最宽 20rem；下面靠结束边两个小按钮：取消（soft 中性）、确认（色调）。默认在触发器上方、色调 warning。
//!
//! 和 vue-tsx-pro 的不同：触发器先建（同 Popover）；结果是这一帧的返回值（confirm / cancel），不是回调；
//! 异步确认由调用方设 pending、自己关（对面是 onConfirm 返回 Promise / false）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const popover = @import("popover.zig");
const alert = @import("../feedback/alert.zig");
const button_mod = @import("../base/button.zig");
const icon_mod = @import("../base/icon.zig");

pub const Part = enum {
    /// 图标、问题、说明和按钮那一块（弹出层是 Popover）
    root,
    head,
    icon,
    text,
    title,
    description,
    footer,
    cancel,
    confirm,
    pub const component = "popconfirm";
};

pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Look = struct { tone: Tone = .warning };

pub const Own = struct {
    /// 弹出位置，默认 top
    placement: ?popover.Placement = null,
    /// 显示指向触发器的箭头
    arrow: ?bool = null,
    /// 确认按钮与图标的色调，默认 warning；删除这类破坏性操作用 danger
    tone: ?Tone = null,
    /// 补充说明（读屏的描述）
    description: ?[]const u8 = null,
    /// 图标；不写时按色调选
    icon: ?*const ui.Vector = null,
    /// 不显示图标
    no_icon: ?bool = null,
    /// 确认按钮的文字，默认“确定”
    confirm_text: ?[]const u8 = null,
    /// 取消按钮的文字，默认“取消”
    cancel_text: ?[]const u8 = null,
    /// 点确认不自动关：调用方等接口（设 pending），成功后自己关，失败时保持打开
    wait: ?bool = null,
    /// 等接口中：确认按钮加载中、取消不可用
    pending: ?bool = null,
};

pub const docs = .{
    .placement = "弹出位置，默认 top；空间不够时自动翻转",
    .arrow = "显示指向触发器的箭头",
    .tone = "确认按钮与图标的色调，默认 warning；破坏性操作用 danger",
    .description = "补充说明",
    .icon = "图标；不写时按色调选",
    .no_icon = "不显示图标",
    .confirm_text = "确认按钮的文字，默认“确定”",
    .cancel_text = "取消按钮的文字，默认“取消”",
    .wait = "点确认不自动关：调用方等接口、成功后自己关，失败时保持打开",
    .pending = "等接口中：确认按钮加载中、取消不可用",
};

pub const sub = .{ .cancel = button_mod, .confirm = button_mod };
pub const Props = ui.PropsOf(@This());

fn toneTable() std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) {
    var t: std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) = .{};
    for (@typeInfo(Tone).@"enum".field_names) |name| {
        const c: ui.Color = if (std.mem.eql(u8, name, "neutral")) .text else @field(ui.Color, name ++ "_text");
        @field(t, name) = .{ .icon = .{ .look = .{ .foreground = c } } };
    }
    return t;
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xs }, .raw = .{ .max_width_em = 20 * 16.0 / 14.0 } },
        .head = .{ .layout = .{ .direction = .row, .align_items = .start, .gap = .sm } },
        .icon = merged: {
            var d = icon_mod.box;
            d.raw.margin_px = .{ 0.15 * 14, 0, 0, 0 };
            break :merged d;
        },
        .text = .{ .layout = .{ .direction = .column, .gap = .xs, .grow = .on, .min_width = .none } },
        .title = .{ .text = .{ .weight = .medium, .line_height = .tight } },
        .description = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        .footer = .{ .layout = .{ .direction = .row, .justify = .end, .gap = .sm, .margin = .{ .top = .sm } } },
    },
    .variants = .{ .tone = toneTable() },
};

/// 这一帧的结果
pub const Outcome = enum {
    none,
    /// 点了确认（没写 wait 时随后关闭）
    confirm,
    /// 取消：点取消、点外面、按 Esc（等接口中被关掉的不算）
    cancel,
};

/// 写在触发器后面，传触发器的返回值和打开状态；title 是问题（同时是读屏名称）
pub fn popconfirm(g: *Gui, trigger: ui.Response, open: *bool, title: []const u8, o: Props) Outcome {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const pending = m.pending orelse false;
    const was_open = open.*;
    const p = popover.popover(g, trigger, open, .{ .placement = m.placement orelse .top, .arrow = m.arrow, .label = title }) orelse {
        return if (was_open and !pending) .cancel else .none;
    };
    defer p.end();
    p.el.patchRoot(&.{ .a11y = .{ .role = .alertdialog, .label = title, .description = m.description } });
    // Esc、点外面：popover 已经把 open 设成 false（这一帧仍然画出来）
    var outcome: Outcome = if (was_open and !open.* and !pending) .cancel else .none;
    const el = g.open(@This(), title, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    {
        const head = el.child(.head, "");
        defer head.close();
        if (!(m.no_icon orelse false)) head.vectorLeaf(.icon, m.icon orelse alert.statusIcon(switch (look.tone) {
            inline else => |t| @field(alert.Tone, @tagName(t)),
        }), null);
        const text = head.child(.text, "");
        defer text.close();
        text.leaf(.title, title);
        if (m.description) |d| text.leaf(.description, d);
    }
    const footer = el.child(.footer, "");
    defer footer.close();
    // 打开时焦点落在取消上（popover 把焦点移到第一个可聚焦的，就是它）：误按 Enter 不会执行
    if (g.button(m.cancel_text orelse g.t(.cancel), el.sub(.cancel, .{ .size = .sm, .variant = .soft, .tone = .neutral, .disabled = pending })).clicked and !pending) {
        p.close();
        outcome = .cancel;
    }
    const tone: kit.button.Tone = switch (look.tone) {
        inline else => |t| @field(kit.button.Tone, @tagName(t)),
    };
    if (g.button(m.confirm_text orelse g.t(.confirm), el.sub(.confirm, .{ .size = .sm, .tone = tone, .loading = pending })).clicked and !pending) {
        if (!(m.wait orelse false)) p.close();
        outcome = .confirm;
    }
    return outcome;
}

// ───────────── 测试 ─────────────

test "气泡确认：角色 alertdialog、焦点在取消、在触发器上方；确认执行并关闭、焦点回到触发器；Esc 等于取消；wait 时不自动关" {
    const D = struct {
        open: bool = false,
        wait: bool = false,
        confirmed: u32 = 0,
        cancelled: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const box = g.flex(.{ .layout = .{ .direction = .column }, .raw = .{ .padding_px = .{ 200, 20, 20, 20 } } });
            defer box.end();
            const r = g.button("删除", .{});
            switch (g.popconfirm(r, &d.open, "删除这条记录？", .{ .description = "删除后无法恢复", .tone = .danger, .confirm_text = "确认删除", .wait = d.wait })) {
                .confirm => d.confirmed += 1,
                .cancel => d.cancelled += 1,
                .none => {},
            }
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    const t = std.testing;
    try h.frame();
    try h.click(.{ .component = "button", .text = "删除" });
    try h.frame();
    const panel = try h.get(.{ .component = "popover" });
    try t.expectEqual(ui.Role.alertdialog, panel.node.props.a11y.role);
    const trig = try h.get(.{ .component = "button", .text = "删除" });
    try t.expect(panel.box.y + panel.box.h <= trig.box.y);
    try t.expectEqual((try h.get(.{ .component = "button", .text = "取消" })).id(), h.input.focused);
    try h.click(.{ .component = "button", .text = "确认删除" });
    try t.expectEqual(@as(u32, 1), d.confirmed);
    try t.expect(!d.open);
    try h.frame();
    try t.expectEqual(trig.id(), h.input.focused);
    // Esc 等于取消
    try h.click(.{ .component = "button", .text = "删除" });
    try h.frame();
    try h.press(.escape);
    try t.expectEqual(@as(u32, 1), d.cancelled);
    try t.expect(!d.open);
    // wait：点确认不自动关
    d.wait = true;
    try h.frame();
    try h.click(.{ .component = "button", .text = "删除" });
    try h.frame();
    try h.click(.{ .component = "button", .text = "确认删除" });
    try t.expectEqual(@as(u32, 2), d.confirmed);
    try t.expect(d.open);
}
