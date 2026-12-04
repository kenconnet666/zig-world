//! 迷你图：没有坐标轴的小折线、面积或柱，嵌在指标卡（Stat）、表格的格子、列表的一行里看走势。
//! 对照 vue-tsx-pro display/data/Sparkline.tsx。
//!
//!   g.sparkline(&monthly, .{ .kind = .area, .label = "近 12 个月" });
//!   g.sparkline(&.{ 3, 5, null, 4, 8 }, .{ .kind = .bar, .tone = .success });
//!
//! 同对面：宽度占满容器，高度默认 2em（随字号缩放，`.raw.height_px` / `height_em` 可以改）；横坐标按位置、纵坐标按值拉伸到整个高度
//!（范围不写的一端按数据取，柱从 0 起）。折线 1.5px（不随拉伸变粗）、圆角接头；面积是折线下面填一层 15% 的色；
//! 柱每个值一格、占格宽的 70%（85% 不透明）。空值处断开（柱是空位）。默认标出最后一个值：折线、面积画一个 6px 的点
//!（一圈表面色把点和线分开），柱是最新的一根实色、前面的淡到 40%。颜色按色调（同 StatusDot）。
//! 读屏念成一句话：几个值、从哪到哪、最低最高（按 format 格式化），label 写在前面。
//!
//! 和 vue-tsx-pro 的不同：画法的名字是 `kind`（对面是 type），范围是 `min` / `max`（对面是 domain）；折线和面积是节点上挂的路径
//!（按比例坐标，对面是拉伸的 SVG）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const dot = @import("../base/status_dot.zig");
const number = @import("../input/number_field.zig");

pub const Part = enum {
    root,
    line,
    area,
    bar,
    /// 最后一个点
    last,
    pub const component = "sparkline";
};

pub const Kind = enum { line, area, bar };
pub const Tone = dot.Tone;
pub const Look = struct {};

pub const Own = struct {
    kind: ?Kind = null,
    tone: ?Tone = null,
    /// 标出最后一个值
    show_last: ?bool = null,
    /// 纵向范围；不写的一端按数据取（柱从 0 起）
    min: ?f64 = null,
    max: ?f64 = null,
    /// 读屏念的数值格式
    format: ?number.Format = null,
    /// 名称：读屏先念它
    label: ?[]const u8 = null,
};

pub const docs = .{
    .kind = "画法：line 折线（默认）、area 折线下面填一层浅色、bar 每个值一根柱（从 0 起）",
    .tone = "色调（同 StatusDot），默认 accent",
    .show_last = "标出最后一个值：折线、面积画一个点，柱是最新的一根实色、前面的淡下去；默认 true",
    .min = "纵向范围的下端；不写时按数据取（柱从 0 起）",
    .max = "纵向范围的上端；不写时按数据取",
    .format = "读屏念的数值格式（同 NumberField）",
    .label = "名称：读屏先念它（“近 12 个月实际销售”），后面是数据的概括",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

/// 铺满根节点的绝对定位（路径按比例画在里面）
const whole: ui.KitDiv = .{ .raw = .{ .left_pct = 0, .top_pct = 0, .width_pct = 100, .height_pct = 100 } };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .width = .fill }, .raw = .{ .height_em = 2 }, .a11y = .{ .role = .image } },
        .line = .{ .layout = .{ .position = .absolute }, .a11y = .{ .hidden = .on } },
        .area = .{ .layout = .{ .position = .absolute }, .a11y = .{ .hidden = .on } },
        .bar = .{ .layout = .{ .position = .absolute }, .a11y = .{ .hidden = .on } },
        // 点 6px，外面一圈 2px 的表面色（对面是 box-shadow）：盒子 10px、边框是表面色
        .last = .{
            .layout = .{ .position = .absolute },
            .look = .{ .radius = .{ .all = .full }, .border = .{ .width = .xs, .color = .surface } },
            .a11y = .{ .hidden = .on },
            .raw = .{ .width_px = 10, .height_px = 10, .translate_pct = .{ -50, -50 } },
        },
    },
};

pub fn sparkline(g: *Gui, values: []const ?f64, o: Props) void {
    const m = g.resolve(@This(), o);
    const a = g.core.arena();
    const kind = m.kind orelse .line;
    const fill = @as(Tone, m.tone orelse .accent).fill();
    const show_last = m.show_last orelse true;
    const fmt = m.format orelse number.Format{};

    // 范围与概括
    var present: usize = 0;
    var first: ?usize = null;
    var last: ?usize = null;
    var lo: f64 = std.math.inf(f64);
    var hi: f64 = -std.math.inf(f64);
    for (values, 0..) |v, i| if (finite(v)) |x| {
        present += 1;
        if (first == null) first = i;
        last = i;
        lo = @min(lo, x);
        hi = @max(hi, x);
    };
    const summary = if (present == 0) "—" else g.tf(.sparkline_summary, &.{
        g.core.fmt("{d}", .{present}),
        number.display(a, values[first.?].?, fmt),
        number.display(a, values[last.?].?, fmt),
        number.display(a, lo, fmt),
        number.display(a, hi, fmt),
    });
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = if (m.label) |l| g.core.fmt("{s}：{s}", .{ l, summary }) else summary } });
    if (present == 0) return;

    const bars = kind == .bar;
    const low = m.min orelse (if (bars) @min(lo, 0) else lo);
    const high = m.max orelse (if (bars) @max(hi, 0) else hi);
    const span = if (high - low != 0) high - low else 1;
    // 纵坐标 0（上）～1（下）；横坐标按位置，柱每个占一格
    const yOf = struct {
        fn f(v: f64, l: f64, s: f64) f32 {
            return @floatCast(1 - (v - l) / s);
        }
    }.f;
    const width: f32 = @floatFromInt(if (bars) values.len else @max(values.len, 2) - 1);

    if (bars) {
        const base = yOf(@max(low, 0), low, span);
        for (values, 0..) |v, i| if (finite(v)) |x| {
            const y = yOf(x, low, span);
            var d = whole;
            d.raw.left_pct = (@as(f32, @floatFromInt(i)) + 0.15) / width * 100;
            d.raw.width_pct = 0.7 / width * 100;
            d.raw.top_pct = @min(y, base) * 100;
            d.raw.height_pct = @abs(y - base) * 100;
            d.look.background = fill;
            // 标出最后一个值：前面的淡下去，最新的一根实色
            d.raw.opacity = if (!show_last) 0.85 else if (i == last.?) 1 else 0.4;
            _ = g.core.key(0xBA2_0000 + @as(u64, i));
            el.leafWith(.bar, "", &d);
        };
        return;
    }

    // 折线和面积：空值处断开成几段；面积每段封到底边
    var line_cmds: std.ArrayList(ui.PathCmd) = .empty;
    var area_cmds: std.ArrayList(ui.PathCmd) = .empty;
    var start: ?usize = null;
    for (0..values.len + 1) |i| {
        const v = if (i < values.len) finite(values[i]) else null;
        if (v) |x| {
            const p: ui.PathCmd = if (start == null) .{ .move = .{ @as(f32, @floatFromInt(i)) / width, yOf(x, low, span) } } else .{ .line = .{ @as(f32, @floatFromInt(i)) / width, yOf(x, low, span) } };
            if (start == null) start = i;
            line_cmds.append(a, p) catch @panic("OOM");
            continue;
        }
        const s = start orelse continue;
        start = null;
        if (kind != .area or i - s < 2) continue;
        const seg = line_cmds.items[line_cmds.items.len - (i - s) ..];
        area_cmds.appendSlice(a, seg) catch @panic("OOM");
        area_cmds.appendSlice(a, &.{
            .{ .line = .{ @as(f32, @floatFromInt(i - 1)) / width, 1 } },
            .{ .line = .{ @as(f32, @floatFromInt(s)) / width, 1 } },
            .close,
        }) catch @panic("OOM");
    }
    if (area_cmds.items.len > 0) {
        const shape = a.create(ui.Shape) catch @panic("OOM");
        shape.* = .{ .cmds = area_cmds.items, .units = .fraction, .fill = .{ .color = fill, .opacity = 0.15 } };
        _ = g.core.key(0xA2EA);
        _ = el.shapeLeaf(.area, shape, &whole);
    }
    const shape = a.create(ui.Shape) catch @panic("OOM");
    shape.* = .{ .cmds = line_cmds.items, .units = .fraction, .stroke = .{ .width = 1.5, .paint = .{ .color = fill } } };
    _ = g.core.key(0x11E);
    _ = el.shapeLeaf(.line, shape, &whole);
    if (show_last) {
        var d: ui.KitDiv = .{ .raw = .{
            .left_pct = @as(f32, @floatFromInt(last.?)) / width * 100,
            .top_pct = yOf(values[last.?].?, low, span) * 100,
        } };
        d.look.background = fill;
        _ = g.core.key(0x1A57);
        el.leafWith(.last, "", &d);
    }
}

fn finite(v: ?f64) ?f64 {
    const x = v orelse return null;
    return if (std.math.isFinite(x)) x else null;
}

test "迷你图：折线在空值处断开、按比例铺满高度；标出最后一个点；面积封到底边；柱从 0 起、最新一根实色；读屏念概括" {
    const D = struct {
        kind: Kind = .line,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill } });
            defer col.end();
            g.sparkline(&.{ 3, 5, null, 4, 8 }, .{ .kind = d.kind, .label = "近 5 天", .raw = .{ .width_px = 200 } });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 300, .height = 100 });
    try h.frame();
    const root = try h.get(.{ .component = "sparkline", .part = "root" });
    try t.expectEqualStrings("近 5 天：4 个值，从 3 到 8，最低 3，最高 8", root.node.props.a11y.label.?);
    try t.expectApproxEqAbs(@as(f32, 28), root.box.h, 0.5);
    const line = try h.get(.{ .component = "sparkline", .part = "line" });
    const cmds = line.node.shape.?.cmds;
    // 两段：(0, 1)→(0.25, 0.4)，(0.75, 0.8)→(1, 0)
    try t.expectEqual(@as(usize, 4), cmds.len);
    try t.expectEqual(ui.PathCmd{ .move = .{ 0, 1 } }, cmds[0]);
    try t.expectEqual(ui.PathCmd{ .move = .{ 0.75, 0.8 } }, cmds[2]);
    try t.expectEqual(ui.PathCmd{ .line = .{ 1, 0 } }, cmds[3]);
    const last = try h.get(.{ .component = "sparkline", .part = "last" });
    try t.expectApproxEqAbs(root.box.x + root.box.w, last.box.x + last.box.w / 2, 0.5);
    try t.expectApproxEqAbs(root.box.y, last.box.y + last.box.h / 2, 0.5);
    d.kind = .area;
    try h.frame();
    const area = try h.get(.{ .component = "sparkline", .part = "area" });
    try t.expectEqual(ui.PathCmd.close, area.node.shape.?.cmds[area.node.shape.?.cmds.len - 1]);
    d.kind = .bar;
    try h.frame();
    const bars = try h.all(.{ .component = "sparkline", .part = "bar" });
    try t.expectEqual(@as(usize, 4), bars.len);
    // 从 0 起：8 的柱占满高度，4 的一半；前面的淡、最新的实色
    try t.expectApproxEqAbs(root.box.h, bars[3].box.h, 0.5);
    try t.expectApproxEqAbs(root.box.h / 2, bars[2].box.h, 0.5);
    try t.expectEqual(@as(f32, 0.4), bars[0].node.props.raw.opacity.?);
    try t.expectEqual(@as(f32, 1), bars[3].node.props.raw.opacity.?);
}
