//! 按钮组：几个相关的按钮连成一条，共用外观（分段操作、拆分按钮、翻页、对齐方式这类工具栏）。对照 vue-tsx-pro base/ButtonGroup。
//!
//!   const g = ui.buttonGroup(.{ .variant = .outline, .tone = .neutral, .a11y = .{ .label = "文字对齐" } });
//!   defer g.end();
//!   _ = ui.iconButton("左对齐", &kit.lucide.align_left, .{});
//!
//! - 相连：相邻一侧没有圆角、边框叠成一条（内核的 layout.attached，ControlGroup 也用它）；焦点环画在邻居上面。
//! - 组上写的 variant、tone、size、radius 是组里按钮的默认值，按钮自己写的优先（就是一个 provider）；
//!   组里的 IconButton 也用 Button 的默认色调（拆分按钮的两半同色）。
//! - 实底（solid）的相邻按钮之间没有分隔，连成一条时用 outline、surface 更清楚。
//! 只是排一排、不相连的按钮用 Flex；选中其中一项用 ToggleGroup。
const ui = @import("ui");
const Context = @import("../root.zig").Context;
const button = @import("button.zig");

pub const Part = enum {
    root,
    pub const component = "button_group";
};

pub const Orientation = enum { horizontal, vertical };
pub const Look = struct { orientation: Orientation = .horizontal };

pub const Own = struct {
    orientation: ?Orientation = null,
    variant: ?button.Variant = null,
    tone: ?button.Tone = null,
    size: ?button.Size = null,
    radius: ?ui.Radius = null,
};

pub const docs = .{
    .orientation = "排列方向",
    .variant = "组里按钮的默认样式",
    .tone = "组里按钮的默认色调",
    .size = "组里按钮的默认字号",
    .radius = "组里按钮的默认圆角",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .layout = .{ .direction = .row, .align_items = .stretch, .attached = .on }, .a11y = .{ .role = .group } } },
    .variants = .{ .orientation = .{ .vertical = .{ .root = .{ .layout = .{ .direction = .column } } } } },
};

pub fn buttonGroup(u: *Context, o: Props) ui.Scope(@This()) {
    const m = u.resolve(@This(), o);
    const el = u.open(@This(), "", &m, u.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    u.provide(button.Props, .{ .variant = m.variant, .tone = m.tone, .size = m.size, .radius = m.radius });
    u.provide(button.InGroup, .{});
    return el.scope();
}

// ───────────── 测试 ─────────────

const std = @import("std");
const kit = @import("../root.zig");
const lucide = @import("lucide.zig");

test "按钮组：相连（第二个起往回叠一个边框、相邻一侧没有圆角），组上的外观是默认值" {
    const theme: kit.Theme = .{};
    var u: Context = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer u.deinit();
    var h = ui.Harness(Context, void).init(&u, {}, struct {
        fn f(x: *Context, _: void) void {
            const g = x.buttonGroup(.{ .variant = .outline, .tone = .neutral, .layout = .{ .align_self = .start } });
            defer g.end();
            _ = x.button("上一页", .{});
            _ = x.button("1", .{ .tone = .accent });
            _ = x.iconButton("下一页", &lucide.chevron_right, .{});
        }
    }.f, .{});
    try h.frame();
    const a = try h.get(.{ .component = "button", .part = "root", .text = "上一页" });
    const b = try h.get(.{ .component = "button", .part = "root", .text = "1" });
    const c = try h.get(.{ .component = "button", .part = "root", .text = "下一页" });
    // 边框 1：后一个的左边和前一个的右边重合
    try std.testing.expectEqual(a.box.x + a.box.w - 1, b.box.x);
    try std.testing.expectEqual(b.box.x + b.box.w - 1, c.box.x);
    const at = h.arranged.?.attach;
    try std.testing.expect(!at[a.index].start and at[a.index].end);
    try std.testing.expect(at[b.index].start and at[b.index].end);
    try std.testing.expect(at[c.index].start and !at[c.index].end);
    try std.testing.expectEqual(ui.Color.neutral_border, a.node.props.look.border.color);
    try std.testing.expectEqual(ui.Color.accent_border, b.node.props.look.border.color);
    try std.testing.expectEqual(ui.Color.transparent, c.node.props.look.background); // 组上的 outline 盖过图标按钮默认的 ghost
    try std.testing.expectEqual(ui.Color.neutral_text, c.node.props.look.foreground);
}
