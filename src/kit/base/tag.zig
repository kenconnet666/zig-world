//! 标签：外观同 Badge，可以带移除按钮（筛选条件、已选项、输入的关键词）。对照 vue-tsx-pro base/Tag。
//!
//!   if (g.tag(item.name, .{ .removable = true }).removed) remove(item);
//!   _ = g.tag("已归档", .{ .tone = .success, .icon = &kit.lucide.archive });
//!
//! 默认值同 Badge：soft 样式、中性色、字号 sm、圆角 sm。可移除时右内边距收到 xs，移除按钮紧贴右侧：
//! 1.5em 见方、上下负外边距不撑高标签、圆形、颜色跟着标签的文字（同对面）。移除按钮这个部件本身是 Button。
//! 读屏：移除按钮的名称是“移除 标签文字”。
//!
//! 移除同对面：点了 × 先淡出（0.12 秒，motion/dismiss.zig），淡完那一帧 removed 为真、调用方移除它（没移除就重新显示）；
//! 焦点在它里面的交给后面（没有就前面）能 Tab 到的元素。
//!
//! 离场淡出同时缩到 0.8 倍（内核 raw.scale）。
//! 和 vue-tsx-pro 的不同：移除是返回值的 removed（对面是 onRemove）；可选中的标签是另一个函数 tagToggle。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const badge = @import("badge.zig");
const button = @import("button.zig");
const dismiss = @import("../motion/dismiss.zig");

pub const Part = enum {
    root,
    icon,
    label,
    remove,
    pub const component = "tag";
};

pub const Variant = badge.Variant;
pub const Tone = badge.Tone;
pub const Size = badge.Size;
pub const Look = struct { variant: Variant = .soft, tone: Tone = .neutral, size: Size = .sm, radius: ui.Radius = .sm, removable: bool = false };

pub const Own = struct {
    variant: ?Variant = null,
    tone: ?Tone = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 文字前的图标
    icon: ?*const ui.Vector = null,
    /// 显示移除按钮：点了返回值的 removed 为真
    removable: ?bool = null,
    /// 移除按钮的读屏名称，默认“移除 标签文字”
    remove_label: ?[]const u8 = null,
};

pub const docs = .{
    .variant = "样式，同 Badge：solid、soft（默认）、surface、outline",
    .tone = "色调，默认 neutral",
    .size = "字号档位，默认 sm",
    .radius = "圆角，默认 sm",
    .icon = "文字前的图标",
    .removable = "显示移除按钮：点了返回值的 removed 为真",
    .remove_label = "移除按钮的读屏名称，默认“移除 标签文字”",
};

/// 移除按钮是 Button
pub const sub = .{ .remove = button };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = badge.recipe.base.root,
        .icon = badge.recipe.base.icon,
        .label = badge.recipe.base.label,
        // 比独立的图标按钮紧凑：1.5em 见方、上下各负 xs（对面写死的值）
        .remove = .{ .layout = .{ .min_height = .auto }, .raw = .{ .width_em = 1.5, .height_em = 1.5, .margin_px = .{ -4, 0, -4, 0 } } },
    },
    .variants = .{
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .removable = .{ .@"true" = .{ .root = .{ .layout = .{ .padding = .{ .right = .xs } } } } },
    },
    .compound = &badge.statusCompounds(Part, Look, .root, null),
};

pub const Result = struct {
    /// 移除：点了 × 之后淡完的那一帧为真（调用方这时移除它）
    removed: bool = false,
    /// 移除按钮的 id（没有时是 0）
    remove_id: u64 = 0,
    response: ui.Response,
};

pub fn tag(g: *Gui, label: []const u8, o: Props) Result {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    var out: Result = .{ .response = el.response() };
    if (m.icon) |v| el.vectorLeaf(.icon, v, null);
    if (label.len > 0) el.leaf(.label, label);
    if (m.removable orelse false) {
        // 颜色跟着标签的文字色（各色调的标签上都协调）
        const fg = el.node().props.look.foreground;
        const name = m.remove_label orelse g.fmt("{s} {s}", .{ g.t(.remove), label });
        const r = g.closeButtonNamed(name, el.sub(.remove, .{ .radius = .full, .look = .{ .foreground = fg } }));
        out.remove_id = r.id;
        // 先淡出，淡完才报告移除（焦点交给相邻的元素）
        const ds = g.state(dismiss.State, el.id() ^ 0xD15_7A60, .{});
        const fade = dismiss.step(g, ds, r.clicked);
        // 淡出同时缩到 0.8 倍（同对面 removing：opacity 0、scale 0.8，同一条缓动）
        if (fade.opacity) |op| el.patchRoot(&.{ .raw = .{ .opacity = op, .scale = 0.8 + 0.2 * op } });
        dismiss.settle(g, ds, el, fade.closed);
        out.removed = fade.closed;
    }
    return out;
}

/// 可选中的标签（筛选条件的一排短文字）：整个标签是按钮（按下状态），点一下切换 on；没选中时是描边样式，
/// 选中时实底色、前面一个对勾（不只靠颜色），不写色调时用 accent、字号 sm。返回这一帧切换了没有。
/// 只能选一个的分段控件用 ToggleGroup。（对面是 Tag 的 _selected）
pub fn tagToggle(g: *Gui, label: []const u8, on: *bool, o: Props) bool {
    var p = o;
    if (p.tone == null) p.tone = .accent;
    if (p.size == null) p.size = .sm;
    const variant: Variant = if (on.*) .solid else p.variant orelse .surface;
    p.variant = variant;
    if (on.*) p.icon = &kit.lucide.check;
    p.removable = false;
    const m = g.resolve(@This(), p);
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    // 悬停：同色深一档（对面是状态叠层）
    const hover: ui.Color = switch (look.tone) {
        inline else => |t| if (variant == .solid) @field(ui.Color, @tagName(t) ++ "_hover") else @field(ui.Color, @tagName(t) ++ "_soft_hover"),
    };
    el.patchRoot(&.{
        .input = .{ .focusable = .on, .cursor = .pointer },
        .a11y = .{ .role = .button, .checked = if (on.*) .yes else .no, .label = label },
        .states = .{ .hover = .{ .background = hover }, .focus = .{ .ring = .accent } },
    });
    if (m.icon) |v| el.vectorLeaf(.icon, v, null);
    el.leaf(.label, label);
    if (el.response().clicked) {
        on.* = !on.*;
        return true;
    }
    return false;
}

test "可选中的标签：是按钮、按下状态；点一下选上（实底 + 对勾）、再点取消（描边）" {
    const D = struct {
        on: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.tagToggle("加急", &d.on, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 100 });
    const t = std.testing;
    try h.frame();
    var root = try h.get(.{ .component = "tag", .part = "root" });
    try t.expectEqual(ui.Role.button, root.node.props.a11y.role);
    try t.expectEqual(ui.Color.accent_soft, root.node.props.look.background);
    try h.click(.{ .component = "tag", .part = "root" });
    try t.expect(d.on);
    try h.frame();
    root = try h.get(.{ .component = "tag", .part = "root" });
    try t.expectEqual(ui.Color.accent, root.node.props.look.background);
    try t.expectEqual(ui.Tri.yes, root.node.props.a11y.checked);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "tag", .part = "icon" }));
}

test "标签：默认同 Badge；可移除时有“移除 文字”按钮、点了 removed，按钮 1.5em 不撑高标签" {
    const D = struct {
        removed: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const row = g.flex(.{});
            defer row.end();
            _ = g.tag("草稿", .{});
            if (g.tag("前端", .{ .removable = true, .tone = .accent }).removed) d.removed += 1;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 100 });
    try h.frame();
    const plain = try h.get(.{ .component = "tag", .text = "草稿" });
    const removable = try h.get(.{ .component = "tag", .text = "前端" });
    try std.testing.expectEqual(ui.Color.neutral_soft, plain.node.props.look.background);
    try std.testing.expectApproxEqAbs(plain.box.h, removable.box.h, 0.5);
    const x = try h.get(.{ .component = "button", .text = "移除 前端" });
    // 1.5em 见方（sm 字号），比标签矮
    try std.testing.expectApproxEqAbs(x.box.w, x.box.h, 0.5);
    try std.testing.expect(x.box.h < removable.box.h);
    try std.testing.expectEqual(ui.Color.accent_text, x.node.props.look.foreground);
    // 点了先淡出，0.12 秒后才报告移除
    try h.click(.{ .component = "button", .text = "移除 前端" });
    try std.testing.expectEqual(@as(u32, 0), d.removed);
    try h.advance(0.06);
    const fading = try h.get(.{ .component = "tag", .part = "root", .text = "前端" });
    try std.testing.expect(fading.node.props.raw.opacity.? > 0 and fading.node.props.raw.opacity.? < 1);
    // 同时缩小：在 0.8～1 之间，和不透明度走同一条缓动
    try std.testing.expectApproxEqAbs(0.8 + 0.2 * fading.node.props.raw.opacity.?, fading.node.props.raw.scale.?, 1e-4);
    try h.advance(0.1);
    try std.testing.expectEqual(@as(u32, 1), d.removed);
}
