//! 正文里的列表：圆点（或图标）、编号。对照 vue-tsx-pro base/List（List、OrderedList、ListItem）。
//! 界面结构上的列表（待办、通知）用 ItemList，导航、步骤用各自的组件。
//!
//!   var l = g.list(.{});                     // 圆点
//!   defer l.end();
//!   l.text("支持亮色、暗色主题");             // 一项是一段文字（prose 的简单标记：`代码`、**加粗**）
//!   {
//!       const it = l.item(.{});               // 自己写内容：段落、嵌套的列表（紧贴上一行）
//!       defer it.end();
//!       g.prose("组件按需引入", .{});
//!       var sub = g.list(.{});
//!       defer sub.end();
//!       sub.text("图标单个引入");
//!   }
//!   var ol = g.orderedList(.{ .start = 4 });  // 编号从 4 开始
//!   var ok = g.list(.{ .icon = &kit.lucide.check, .icon_tone = .success, .size = .sm, .gap = .sm });   // 功能清单
//!   ok.textWith("单点登录", .{ .icon = &kit.lucide.minus, .icon_tone = .muted });                      // 逐项换图标
//!
//! 外观同对面（Chrome 的 ul / ol）：项缩进 1.5em，标记在缩进里：编号是文字“N. ”、尾部对着项的起始边
//!（宽的编号往左伸出去），圆点是画出来的实心圆（同 Chrome 的 disc，不是“•”字形）；文字再往里 xs；项与项的间距默认 xs。有图标时不缩进：图标 1em、
//! 下移 0.2em 对着第一行、和文字间距 sm。标记和图标是装饰，读屏念“列表，几项”。
//!
//! 和 vue-tsx-pro 的不同：项是作用域里依次写的（`item` / `text`），不靠上下文传图标；图标的颜色写 icon_tone
//!（对面是 propsIcon.tone）；reversed 没写 start 时按上一帧的项数开始数（项数变了再画一帧）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("icon.zig");
const text_mod = @import("text.zig");

pub const Part = enum {
    root,
    item,
    /// 圆点或编号那一栏（1.5em 宽，文字靠结束边）
    marker,
    /// 编号的文字
    marker_text,
    /// 圆点
    dot,
    /// 一项的内容（文字、嵌套的列表）
    content,
    pub const component = "list";
};

pub const Size = text_mod.Size;
pub const Look = struct { size: Size = .inherit };

pub const Own = struct {
    size: ?Size = null,
    /// 项与项之间的间距（和 Flex、Grid 的 gap 同一套）
    gap: ?ui.Space = null,
    /// 用图标代替圆点（功能清单的对勾）；项的 icon 可以逐项覆盖。有序列表里不用
    icon: ?*const ui.Vector = null,
    /// 图标的色调
    icon_tone: ?icon_mod.Tone = null,
    /// 有序列表的第一个编号（同 ol 的 start）
    start: ?u32 = null,
    /// 有序列表倒序编号（同 ol 的 reversed）：从 start（没写时是项数）往下数
    reversed: ?bool = null,
};

pub const docs = .{
    .size = "字号档位；不写时继承",
    .gap = "项与项之间的间距，默认 xs；每项是一段话时用 md",
    .icon = "用图标代替圆点（功能清单的对勾），项的 icon 可以逐项覆盖；有序列表里不用",
    .icon_tone = "图标的色调（success 的对勾、muted 的减号），项的 icon_tone 可以逐项覆盖",
    .start = "有序列表的第一个编号，默认 1（接着上一个列表编号）；reversed 时默认是项数",
    .reversed = "有序列表倒序编号（同 ol 的 reversed：最新的在前、排行榜），从 start 往下数",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xs, .min_width = .none }, .a11y = .{ .role = .list } },
        .item = .{ .layout = .{ .direction = .row, .align_items = .start, .min_width = .none }, .a11y = .{ .role = .listitem } },
        // 标记在 1.5em 的缩进里、尾部对着项的起始边（宽的编号往左伸出去，同浏览器的 outside 标记）
        .marker = .{ .layout = .{ .direction = .row, .justify = .end, .shrink = .off }, .text = .{ .wrap = .off }, .raw = .{ .width_em = 1.5 }, .a11y = .{ .hidden = .on } },
        .marker_text = .{ .layout = .{ .shrink = .off } },
        // 圆点同 Chrome 的 disc：画成实心圆而不是字形，直径约 0.36em（上伸的三分之一）、离项的起始边 0.61em、
        // 上边 0.6em（正文行高 1.5 时对着第一行的中线；对面 14px 时量到直径 5、圆心在起始边前 11、行里 11）；颜色跟着文字
        .dot = .{
            .layout = .{ .shrink = .off },
            .look = .{ .background = .current, .radius = .{ .all = .full } },
            .raw = .{ .width_em = 0.36, .height_em = 0.36, .margin_top_em = 0.6, .margin_x_em = 0.61 },
        },
        .content = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .padding = .{ .left = .xs } } },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", Size) },
};

const Self = @This();

/// 一项的选项
pub const ItemOptions = struct {
    /// 这一项的图标，覆盖列表的 icon（有序列表里不用）
    icon: ?*const ui.Vector = null,
    icon_tone: ?icon_mod.Tone = null,
};

/// 开着的一项：内容写完 `end`
pub const Item = struct {
    row: ui.El(Self),
    content: ui.El(Self),

    pub fn end(it: Item) void {
        it.content.close();
        it.row.close();
    }
};

/// 开着的列表：`item` / `text` 一项项写，`end` 关掉
pub const List = struct {
    g: *Gui,
    el: ui.El(Self),
    ordered: bool,
    icon: ?*const ui.Vector,
    icon_tone: ?icon_mod.Tone,
    next: i64,
    /// 编号每项加几：倒序时是 -1
    step: i64 = 1,
    /// 写了几项；倒序且没写 start 时记下来（下一帧从它开始数）
    count: u32 = 0,
    counted: ?*u32 = null,

    /// 一项，内容写在返回的作用域里（`defer it.end()`）
    pub fn item(l: *List, o: ItemOptions) Item {
        const g = l.g;
        const row = l.el.child(.item, "");
        const shown = if (l.ordered) null else o.icon orelse l.icon;
        if (shown) |v| {
            // 图标代替圆点：不缩进，图标下移 0.2em 对着第一行，和文字间距 sm
            row.patchRoot(&.{ .layout = .{ .gap = .sm } });
            g.icon(v, .{ .tone = o.icon_tone orelse l.icon_tone, .raw = .{ .margin_top_em = 0.2 } });
        } else {
            const mark = row.child(.marker, "");
            defer mark.close();
            // 同浏览器的标记：编号是文字“N. ”（不换行的空格，行尾也量宽），圆点是画出来的实心圆
            if (l.ordered) mark.leaf(.marker_text, g.core.fmt("{d}.\u{a0}", .{l.next})) else mark.leaf(.dot, "");
        }
        l.next += l.step;
        l.count += 1;
        const content = row.child(.content, "");
        if (shown != null) content.patchRoot(&.{ .layout = .{ .padding = .{ .left = .none } } });
        return .{ .row = row, .content = content };
    }

    /// 一项是一段文字（prose 的简单标记：`行内代码`、**加粗**）
    pub fn text(l: *List, markup: []const u8) void {
        l.textWith(markup, .{});
    }

    pub fn textWith(l: *List, markup: []const u8, o: ItemOptions) void {
        const it = l.item(o);
        defer it.end();
        l.g.prose(markup, .{});
    }

    pub fn end(l: List) void {
        // 倒序且没写 start：项数变了就再画一帧（这一帧的编号是按上一帧的项数数的）
        if (l.counted) |c| if (c.* != l.count) {
            c.* = l.count;
            l.g.core.wakeAt(l.g.input().time);
        };
        l.el.close();
    }
};

fn open(g: *Gui, o: Props, ordered: bool) List {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    if (m.gap) |sp| el.patchRoot(&.{ .layout = .{ .gap = sp } });
    var l: List = .{ .g = g, .el = el, .ordered = ordered, .icon = m.icon, .icon_tone = m.icon_tone, .next = m.start orelse 1 };
    if (ordered and (m.reversed orelse false)) {
        l.step = -1;
        if (m.start == null) {
            const c = g.state(u32, el.id() ^ 0x8E7E_85ED, 0);
            l.counted = c;
            l.next = c.*;
        }
    }
    return l;
}

/// 无序列表：圆点，或 icon 代替圆点
pub fn list(g: *Gui, o: Props) List {
    return open(g, o, false);
}

/// 有序列表：编号（start 是第一个编号）
pub fn orderedList(g: *Gui, o: Props) List {
    return open(g, o, true);
}

// ───────────── 测试（数字和 vue-tsx-pro 文档站 /components/text 量到的对照） ─────────────

const testing = std.testing;

test "列表：缩进 1.5em、文字再往里 xs、项间距 xs；嵌套的列表紧贴上一行；编号从 start 开始；图标列表不缩进、图标下移 0.2em" {
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            // 文档站的外壳写了行高 normal（1.5，同网页的 body），对面量的数字是在它里面量的
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg, .align_items = .start }, .text = .{ .line_height = .normal } });
            defer col.end();
            {
                var l = g.list(.{});
                defer l.end();
                l.text("一二");
                {
                    const it = l.item(.{});
                    defer it.end();
                    g.prose("三四", .{});
                    var sub = g.list(.{});
                    defer sub.end();
                    sub.text("五六");
                    sub.text("七八");
                }
            }
            {
                var ol = g.orderedList(.{ .start = 4 });
                defer ol.end();
                ol.text("甲");
                ol.text("乙");
            }
            {
                var rv = g.orderedList(.{ .reversed = true });
                defer rv.end();
                rv.text("丙");
                rv.text("丁");
                rv.text("戊");
            }
            {
                var ok = g.list(.{ .icon = &kit.lucide.check, .icon_tone = .success, .size = .sm, .gap = .sm });
                defer ok.end();
                ok.text("不限项目");
                ok.textWith("单点登录", .{ .icon = &kit.lucide.minus, .icon_tone = .muted });
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 600 });
    try h.frame();
    // 定宽假字：md 14px，行高 1.5 → 21
    const root = try h.get(.{ .component = "list", .part = "root" });
    try testing.expectEqual(ui.Role.list, root.node.props.a11y.role);
    const items = try h.all(.{ .component = "list", .part = "item" });
    const first_text = try h.get(.{ .component = "text", .text = "一二" });
    // 文字从列表左边 21 + 3.5 开始（对面 323.5 - 299）
    try testing.expectApproxEqAbs(root.box.x + 24.5, first_text.box.x, 0.6);
    // 第二项在第一项下面 21 + 3.5；它有 21 + 嵌套的 2 × 21 + 3.5（对面 66.5）
    try testing.expectApproxEqAbs(items[0].box.y + 24.5, items[1].box.y, 0.6);
    try testing.expectApproxEqAbs(@as(f32, 66.5), items[1].box.h, 0.6);
    // 圆点：直径 5、圆心在项的起始边前 11、行里 11（对面量到的），跟着文字色；编号尾部对着项的起始边；读屏看不到
    const dot = try h.get(.{ .component = "list", .part = "dot" });
    try testing.expectEqual(ui.Color.current, dot.node.props.look.background);
    try testing.expectApproxEqAbs(@as(f32, 5), dot.box.w, 0.6);
    try testing.expectApproxEqAbs(root.box.x + 21 - 11, dot.box.x + dot.box.w / 2, 0.8);
    try testing.expectApproxEqAbs(items[0].box.y + 11, dot.box.y + dot.box.h / 2, 0.8);
    const four = try h.get(.{ .component = "list", .part = "marker_text", .text = "4.\u{a0}" });
    const ol_root = try h.get(.{ .component = "list", .part = "root", .nth = 2 });
    try testing.expectApproxEqAbs(ol_root.box.x + 21, four.box.x + four.box.w, 0.6);
    _ = try h.get(.{ .component = "list", .part = "marker_text", .text = "5.\u{a0}" });
    // 倒序：从项数往下数（3. 2. 1.），项数按上一帧算：第二帧起对
    try h.frame();
    const marks = try h.all(.{ .component = "list", .part = "marker_text" });
    try testing.expectEqualStrings("3.\u{a0}", marks[marks.len - 3].node.text);
    try testing.expectEqualStrings("1.\u{a0}", marks[marks.len - 1].node.text);
    try testing.expectEqual(ui.Switch.on, (try h.get(.{ .component = "list", .part = "marker" })).node.props.a11y.hidden);
    // 图标列表：sm 13px：图标 13、下移 2.6、文字在图标后 13 + 6.5（对面 333.5 - 314）
    const icons = try h.all(.{ .component = "icon" });
    try testing.expectEqual(@as(usize, 2), icons.len);
    try testing.expectEqual(ui.Color.success_text, icons[0].node.props.look.foreground);
    try testing.expectEqual(ui.Color.text_muted, icons[1].node.props.look.foreground);
    try testing.expectApproxEqAbs(@as(f32, 13), icons[0].box.w, 0.6);
    const feature = try h.get(.{ .component = "text", .text = "不限项目" });
    try testing.expectApproxEqAbs(icons[0].box.x + 19.5, feature.box.x, 0.6);
    // 图标列表的第一项：前面有无序 4 项（含嵌套）、有序 2 项、倒序 3 项
    const icon_row = try h.get(.{ .component = "list", .part = "item", .nth = 9 });
    // 位置吸附到整像素，2.6 的下移量出来是 2 或 3
    try testing.expectApproxEqAbs(icon_row.box.y + 2.6, icons[0].box.y, 1);
}
