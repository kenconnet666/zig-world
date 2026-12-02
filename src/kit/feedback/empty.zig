//! 空状态：列表、表格、搜索结果没有内容时的说明。图标 + 标题 + 说明 + 操作，居中排列。对照 vue-tsx-pro feedback/Empty。
//!
//!   g.empty(.{ .title = "还没有订单", .description = "下单后会显示在这里。" }).end();
//!   var e = g.empty(.{ .icon = &kit.lucide.search_x, .title = "没有找到" });
//!   defer e.end();
//!   e.action();  _ = g.button("新建", .{});     // 操作区（在说明下面，隔开 sm）；不开就没有这一行
//!
//! 外观同对面：竖排居中、间距 sm、上下内边距 xl 左右 lg；图标 2.5em、次要色、细线；标题中等字重；说明次要色、最宽 32em。
//! 只是展示，不带角色。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    icon,
    title,
    description,
    action,
    pub const component = "empty";
};

pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { size: Size = .inherit };

pub const Own = struct {
    size: ?Size = null,
    /// 图标，默认 inbox
    icon: ?*const ui.Vector = null,
    /// 不显示图标
    no_icon: ?bool = null,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
};

pub const docs = .{
    .size = "字号档位，内部尺寸随之缩放；放在下拉框、小卡片里用 sm",
    .icon = "图标，默认 inbox",
    .no_icon = "不显示图标",
    .title = "标题",
    .description = "说明",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .column, .align_items = .center, .gap = .sm, .padding = .{ .y = .xl, .x = .lg } },
            .look = .{ .foreground = .text },
            .text = .{ .@"align" = .center },
        },
        .icon = .{ .look = .{ .foreground = .text_muted, .stroke = .sm }, .raw = .{ .width_em = 2.5, .height_em = 2.5 }, .a11y = .{ .hidden = .on } },
        .title = .{ .text = .{ .weight = .medium } },
        .description = .{ .look = .{ .foreground = .text_muted }, .raw = .{ .max_width_em = 32 } },
        .action = .{ .layout = .{ .direction = .row, .gap = .sm, .margin = .{ .top = .sm } } },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", Size) },
};

const Self = @This();

/// 打开着的空状态：`e.action()` 之后写操作（按钮）；`defer e.end()`
pub const Empty = struct {
    el: ui.El(Self),
    actions: ?ui.El(Self) = null,

    /// 开操作区：横排、间距 sm、和说明隔开 sm
    pub fn action(e: *Empty) void {
        if (e.actions == null) e.actions = e.el.child(.action, "");
    }

    pub fn end(e: Empty) void {
        if (e.actions) |a| a.close();
        e.el.close();
    }
};

pub fn empty(g: *Gui, o: Props) Empty {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), m.title orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    if (!(m.no_icon orelse false)) el.vectorLeaf(.icon, m.icon orelse &kit.lucide.inbox, null);
    if (m.title) |t| el.leaf(.title, t);
    if (m.description) |d| el.leaf(.description, d);
    return .{ .el = el };
}

test "空状态：图标 2.5em、标题、说明居中竖排" {
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            g.empty(.{ .title = "还没有订单", .description = "下单后会显示在这里。" }).end();
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{});
    try h.frame();
    const icon = try h.get(.{ .component = "empty", .part = "icon" });
    const title = try h.get(.{ .component = "empty", .part = "title" });
    try std.testing.expectApproxEqAbs(@as(f32, 35), icon.box.w, 0.5);
    try std.testing.expect(title.box.y > icon.box.y + icon.box.h);
    try std.testing.expectApproxEqAbs(icon.box.x + icon.box.w / 2, title.box.x + title.box.w / 2, 1);
}
