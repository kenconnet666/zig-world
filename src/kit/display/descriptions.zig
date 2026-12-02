//! 描述列表：键值对的详情（订单信息、用户资料），可分栏、可跨列，标签在左（横排）、在上（竖排）或一行排开（行内）。
//! 对照 vue-tsx-pro display/data/Descriptions。
//!
//!   var d = g.descriptions(.{ .title = "订单信息", .columns = 3 });
//!   defer d.end();
//!   d.text("下单时间", "2026-10-18 14:32", .{});                     值是文字
//!   d.text("信用代码", code, .{ .copyable = true });                     值后面放复制按钮
//!   { const v = d.item("状态", .{}); defer v.end(); _ = g.badge("已发货", .{}); }   值是任意内容
//!   d.text("收货地址", address, .{ .span = 3 });                         跨列
//!   { var l = d.labeled("Ctrl+K", .{}); g.kbd("Ctrl", .{}); const v = l.value(); defer v.end(); ... }   标签也是任意内容（名称只给读屏）
//!
//! columns 分栏，0 时按宽度自己定（每栏不窄于 min_item_width，最多 max_columns 栏）；容器窄于 32em（512 逻辑像素）时
//! 排成一列。跨列按算出的栏数封顶。外观同对面：标签次要色、值正文色；栏间距 xl、行间距 md；横排时标签和值间距 md、
//! 按基线对齐；bordered 是表格样式（淡边框、圆角 md，标签格填充色、最窄 8em，每格内边距 sm / md）。
//! 读屏按“名称、值”念：每一项是一组，名称是标签。
//!
//! 和 vue-tsx-pro 的不同：项是作用域上的方法（text / item），不是 items 数组；排列叫 arrange（layout 是通用的排版分组）；窄容器排成一列按上一帧的宽度算（对面是容器查询）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const copy_button = @import("../base/copy_button.zig");

pub const Part = enum {
    root,
    title,
    list,
    item,
    label,
    value,
    /// 值是文字时的那段文字（text 用）
    text,
    copy,
    pub const component = "descriptions";
};

pub const Arrange = enum { horizontal, vertical, @"inline" };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { arrange: Arrange = .horizontal, bordered: bool = false, size: Size = .inherit };

pub const Own = struct {
    /// 标题
    title: ?[]const u8 = null,
    /// 分几栏（默认 1）；0 是按宽度自己定（见 min_item_width、max_columns，同对面 columns = 'auto'）
    columns: ?u8 = null,
    /// columns = 0 时每栏的最小宽度（逻辑像素），默认 240
    min_item_width: ?f32 = null,
    /// columns = 0 时最多几栏，默认 4
    max_columns: ?u8 = null,
    /// 标签与值的排列：horizontal 标签在左（默认）、vertical 标签在上、inline 各项一行排开
    arrange: ?Arrange = null,
    /// 带边框（表格样式）
    bordered: ?bool = null,
    /// 字号档位；不写时继承
    size: ?Size = null,
};

pub const docs = .{
    .title = "标题",
    .columns = "分几栏，默认 1；0 是按宽度自己定（每栏不窄于 min_item_width，最多 max_columns 栏）",
    .min_item_width = "columns = 0 时每栏的最小宽度，默认 240",
    .max_columns = "columns = 0 时最多几栏，默认 4",
    .arrange = "标签与值的排列：horizontal 标签在左（默认）、vertical 标签在上、inline 各项一行排开、放不下换行",
    .bordered = "带边框（表格样式）：标签有底色，各项之间有分隔线",
    .size = "字号档位；不写时继承",
};

pub const sub = .{ .copy = copy_button };
pub const Props = ui.PropsOf(@This());

const cell: ui.KitDiv = .{ .layout = .{ .padding = .{ .y = .sm, .x = .md } } };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .md, .width = .fill } },
        .title = .{ .text = .{ .weight = .medium, .size = .md } },
        .list = .{ .layout = .{ .gap = .xl, .row_gap = .md } },
        .item = .{ .layout = .{ .min_width = .none }, .a11y = .{ .role = .group } },
        .label = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .text_muted } },
        .value = .{ .layout = .{ .grow = .on, .min_width = .none, .direction = .row, .align_items = .baseline, .gap = .xs }, .look = .{ .foreground = .text } },
        .copy = .{ .raw = .{ .margin_px = .{ -3.5, 0, -3.5, 0 } } },
    },
    .variants = .{
        .arrange = .{
            .horizontal = .{ .item = .{ .layout = .{ .direction = .row, .gap = .md, .align_items = .baseline } } },
            .vertical = .{ .item = .{ .layout = .{ .direction = .column, .gap = .xs } } },
            .@"inline" = .{
                .list = .{ .layout = .{ .direction = .row, .wrap = .on, .gap = .xl, .row_gap = .xs } },
                .item = .{ .layout = .{ .direction = .row, .gap = .xs, .align_items = .baseline } },
            },
        },
        .bordered = .{
            .@"true" = .{
                .list = .{ .layout = .{ .gap = .none, .row_gap = .none, .overflow = .clip }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted }, .radius = .{ .all = .md } } },
                // 每格画上、起始边的线，外框由列表画；第一行、第一列的线往回叠 1px 被列表的边框盖住
                .item = .{ .layout = .{ .align_items = .stretch, .gap = .none }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .top_left } }, .raw = .{ .margin_px = .{ -1, 0, 0, -1 } } },
                .label = merged: {
                    var d = cell;
                    d.look.background = .fill;
                    d.raw.min_width_em = 8;
                    break :merged d;
                },
                .value = cell,
            },
            .@"false" = .{},
        },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
    },
};

const Self = @This();

/// 一项的参数
pub const Item = struct {
    /// 占几列，默认 1；超过栏数时按栏数
    span: u8 = 1,
    /// 值后面放复制按钮（text 用）
    copyable: bool = false,
    /// 复制的文字；不写时是值的文字
    copy_text: ?[]const u8 = null,
};

/// 打开着的描述列表：`defer d.end()`
pub const Descriptions = struct {
    g: *Gui,
    el: ui.El(Self),
    list: ui.El(Self),
    columns: u8,
    count: u32 = 0,

    /// 值是文字（空的显示“—”）
    pub fn text(d: *Descriptions, label: []const u8, value: []const u8, o: Item) void {
        const v = d.item(label, o);
        defer v.end();
        v.el.leaf(.text, if (value.len == 0) "—" else value);
        if (o.copyable) _ = copy_button.copyButtonNamed(d.g, o.copy_text orelse value, d.g.core.fmt("复制{s}", .{label}), d.el.sub(.copy, .{ .size = .xs }));
    }

    /// 值是任意内容：写在返回的作用域里
    pub fn item(d: *Descriptions, label: []const u8, o: Item) Value {
        const g = d.g;
        d.count += 1;
        _ = g.core.key(@as(u64, d.count));
        const it = d.el.child(.item, label);
        it.patchRoot(&.{ .a11y = .{ .label = label } });
        const span = @min(@max(o.span, 1), d.columns);
        if (span > 1) it.patchRoot(&.{ .layout = .{ .span = @enumFromInt(span) } });
        it.leaf(.label, label);
        const v = d.el.child(.value, "");
        return .{ .el = v, .item = it };
    }

    /// 标签是任意内容（键帽、图标）：先在返回的作用域里写标签，再 `value()` 开值；name 是读屏念的名称
    pub fn labeled(d: *Descriptions, name: []const u8, o: Item) Label {
        const g = d.g;
        d.count += 1;
        _ = g.core.key(@as(u64, d.count));
        const it = d.el.child(.item, name);
        it.patchRoot(&.{ .a11y = .{ .label = name } });
        const span = @min(@max(o.span, 1), d.columns);
        if (span > 1) it.patchRoot(&.{ .layout = .{ .span = @enumFromInt(span) } });
        return .{ .d = d, .item = it, .label = d.el.childWith(.label, "", &.{ .layout = .{ .direction = .row, .wrap = .on, .align_items = .center } }) };
    }

    pub fn end(d: Descriptions) void {
        d.list.close();
        d.el.close();
    }
};

/// 写着标签的一项：写完标签 `value()` 开值
pub const Label = struct {
    d: *Descriptions,
    item: ui.El(Self),
    label: ui.El(Self),

    pub fn value(l: Label) Value {
        l.label.close();
        return .{ .el = l.d.el.child(.value, ""), .item = l.item };
    }
};

/// 一项的值：`defer v.end()`
pub const Value = struct {
    el: ui.El(Self),
    item: ui.El(Self),

    pub fn end(v: Value) void {
        v.el.close();
        v.item.close();
    }
};

/// 窄于这个宽度（逻辑像素，同对面容器查询的 32em）时排成一列
const narrow = 512;

pub fn descriptions(g: *Gui, o: Props) Descriptions {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), m.title orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    if (m.title) |t| el.leaf(.title, t);
    _ = g.core.key(0xD15C);
    const list = el.child(.list, "");
    // 栏数：按列表上一帧的宽度（第一帧不知道就按写的）
    const width: ?f32 = if (g.core.lastRect(list.id())) |r| r[2] / g.core.media.scale else null;
    var cols: u8 = m.columns orelse 1;
    if (cols == 0) {
        const minw = m.min_item_width orelse 240;
        cols = if (width) |w| @intFromFloat(std.math.clamp(@floor(w / minw), 1, @as(f32, @floatFromInt(m.max_columns orelse 4)))) else 1;
    } else if (width) |w| {
        if (w < narrow) cols = 1;
    }
    if (look.arrange != .@"inline") list.patchRoot(&.{ .layout = .{ .columns = .of(cols) } });
    return .{ .g = g, .el = el, .list = list, .columns = if (look.arrange == .@"inline") 255 else cols };
}

// ───────────── 测试 ─────────────

test "描述列表：三栏、跨列占整行；标签在值左边、次要色；窄容器排成一列；复制按钮；读屏每项是一组" {
    const D = struct {
        width: f32 = 900,
        fn build(g: *Gui, d: *@This()) void {
            const box = g.flex(.{ .layout = .{ .direction = .column }, .raw = .{ .width_px = d.width } });
            defer box.end();
            var ds = g.descriptions(.{ .title = "订单信息", .columns = 3 });
            defer ds.end();
            ds.text("订单号", "A-10234", .{ .copyable = true });
            {
                const v = ds.item("状态", .{});
                defer v.end();
                _ = g.badge("已发货", .{});
            }
            ds.text("下单时间", "2026-10-18 14:32", .{});
            ds.text("收货地址", "上海市徐汇区", .{ .span = 3 });
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 1000, .height = 600 });
    const t = std.testing;
    try h.frame();
    try h.frame();
    const a = try h.get(.{ .component = "descriptions", .part = "item", .text = "订单号" });
    const b = try h.get(.{ .component = "descriptions", .part = "item", .text = "状态" });
    const addr = try h.get(.{ .component = "descriptions", .part = "item", .text = "收货地址" });
    try t.expectEqual(ui.Role.group, a.node.props.a11y.role);
    try t.expectApproxEqAbs(a.box.y, b.box.y, 0.5);
    try t.expect(b.box.x > a.box.x + a.box.w);
    try t.expect(addr.box.w > 800);
    const label = try h.get(.{ .component = "descriptions", .part = "label", .text = "订单号" });
    const value = try h.get(.{ .component = "descriptions", .part = "text", .text = "A-10234" });
    try t.expect(value.box.x > label.box.x + label.box.w);
    try t.expectEqual(ui.Color.text_muted, label.node.props.look.foreground);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "button", .part = "root", .text = "复制订单号" }));
    // 窄容器：一列
    d.width = 400;
    try h.frame();
    try h.frame();
    const a2 = try h.get(.{ .component = "descriptions", .part = "item", .text = "订单号" });
    const b2 = try h.get(.{ .component = "descriptions", .part = "item", .text = "状态" });
    try t.expect(b2.box.y > a2.box.y);
}
