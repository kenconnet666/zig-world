//! 直角坐标图表：类目轴 + 数值轴，系列画成柱（分组、堆叠、百分比堆叠，竖向或横向）。对照 vue-tsx-pro charts/XYChart.tsx、
//! BarChart.tsx、marks.tsx 的柱、HistogramChart.tsx。
//!
//!   const months = [_][]const u8{ "项目 01", "项目 02", ... };
//!   const r = g.barChart("各项目销售额", &months, &.{
//!       .{ .label = "预期销售", .values = &planned },          // values: []const ?f64，和类目一一对应，null 是空值
//!       .{ .label = "实际销售", .values = &actual },
//!   }, .{ .unit = "万元" });
//!   if (r.clicked) |i| openLedger(i);                    // clickable 时点了一个类目（下钻）
//!   g.histogramChart("订单金额的分布", &amounts, .{ .unit = "单" });
//!
//! 同对面：
//! - 类目轴：每个类目一格、柱画在格子中间；刻度文字放不下时隔几个写一个；横向时类目在纵轴，名字太长截短（最多占宽的 30%）。
//! - 数值轴：默认从 0 起（有负数时含负数），两端扩到“好看”的刻度上，约 2～6 格（每格不少于 45px，横着的轴 90px）；
//!   value_min / value_max 指定的一端不扩；百分比堆叠时是 0～100%。数据跨过 0 时画一条零线。
//! - 柱：一组占一格的 70%（堆叠 60%）、最宽 96px（堆叠 48px），分组时柱间留一成柱宽；末端圆角（堆叠时只给最外一段）。
//! - 悬停一个类目：这一格铺一层浅底，提示框列出这一组的全部系列（百分比堆叠时带占比）。点图例隐藏 / 恢复系列。
//! - 目标线：数值轴上的虚线（横向图是竖线），标签后面带上数值，数值轴的范围会包含它；颜色默认危险色。
//! - 加载中是一排高低不一的骨架柱；没有数据时是“暂无数据”。
//!
//! 和 vue-tsx-pro 的不同：数据是类目数组加每个系列一组可空的数（对面是对象数组加字段名）；图形是普通节点（对面是 SVG），
//! 每根柱带读屏名称（对面是隐藏的数据表）；柱的圆角是主题的圆角档（对面是 px）。
//! 未做（记下）：折线、面积、组合、散点（等 plan.md §8 的画路径节点）、第二数值轴、标注与区间、缩放、柱从基线长出来的进场。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const frame = @import("frame.zig");
const scale = @import("scale.zig");
const number = @import("../input/number_field.zig");

pub const Part = enum {
    /// 绘图区里的画布（悬停、点击按它算）
    root,
    grid,
    tick,
    /// 零线（数值轴有负数时）
    baseline,
    /// 悬停的类目铺的一层浅底
    hover_band,
    bar,
    target_line,
    target_label,
    pub const component = "xy_chart";
};

pub const Stacked = enum { none, stacked, percent };
pub const Orientation = enum { vertical, horizontal };
pub const Look = struct {};

/// 一个系列：和类目一一对应的一组数（null 是空值）
pub const Series = struct {
    label: []const u8,
    values: []const ?f64,
    /// 颜色；不写时按系列的顺序取色板（chart1～chart8）
    color: ?ui.Color = null,
    /// 任意颜色（0xRRGGBBAA），写了就盖过 color
    color_rgba: ?u32 = null,
};

/// 目标线：数值轴上的一条虚线
pub const Target = struct {
    value: f64,
    label: ?[]const u8 = null,
    color: ui.Color = .danger,
};

pub const Own = struct {
    stacked: ?Stacked = null,
    orientation: ?Orientation = null,
    /// 柱末端的圆角
    radius: ?ui.Radius = null,
    unit: ?[]const u8 = null,
    format: ?number.Format = null,
    height_px: ?f32 = null,
    legend: ?bool = null,
    grid: ?bool = null,
    value_min: ?f64 = null,
    value_max: ?f64 = null,
    tooltip: ?bool = null,
    loading: ?bool = null,
    empty_text: ?[]const u8 = null,
    targets: ?[]const Target = null,
    clickable: ?bool = null,
    /// 隐藏的系列（第 i 位是第 i 个系列）：调用方存着时可以记住或从外面控制；不写时组件自己记
    hidden: ?*u64 = null,
};

pub const docs = .{
    .stacked = "堆叠：none 并排（默认）、stacked 同一类目的系列叠成一根、percent 按占比叠满 100%（数值轴是百分比，提示框带占比）",
    .orientation = "方向：vertical 竖向的柱（默认）、horizontal 横向的条（类目名较长、类目较多时）",
    .radius = "柱末端的圆角，默认 sm；堆叠时只给最外一段",
    .unit = "单位：显示在数值轴上方，提示框里的数值后面带上（百分比堆叠时轴上不写）",
    .format = "数值的格式（同 NumberField：小数位、千分位、百分数、换算）：数值轴、提示框共用",
    .height_px = "绘图区的高度（逻辑像素），默认 240",
    .legend = "图例：默认多于一个系列时显示；点图例隐藏、恢复系列",
    .grid = "数值轴的网格线，默认 true",
    .value_min = "数值轴的最小值；不写时按数据（默认从 0 起，有负数时取负数）",
    .value_max = "数值轴的最大值；不写时按数据、扩到好看的刻度上",
    .tooltip = "悬停时的提示框，默认 true",
    .loading = "加载中：绘图区显示一排高低不一的骨架柱并扫光",
    .empty_text = "没有数据时的说明，默认“暂无数据”",
    .targets = "目标线：数值轴上的虚线（横向图是竖线），标签后面带上数值；数值轴的范围会包含它",
    .clickable = "点一个类目下钻（指针是手形），结果的 clicked 是它的位置；同样的去处页面上还要有链接或按钮",
    .hidden = "隐藏的系列（第 i 位是第 i 个系列）：调用方存着时可以记住或从外面控制",
};

pub const Props = ui.PropsOf(@This());

/// 刻度文字与绘图区的距离
const tick_gap: f32 = 8;
/// 骨架柱的高度（百分比）：高低错落，看起来像一组数据
const skeleton_heights = [_]f32{ 55, 80, 40, 70, 90, 50, 65 };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .width = .fill, .height = .fill }, .input = .{ .cursor = .default } },
        .grid = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .border_muted }, .a11y = .{ .hidden = .on } },
        .tick = .{ .layout = .{ .position = .absolute }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
        .baseline = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .border }, .a11y = .{ .hidden = .on } },
        .hover_band = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .fill }, .a11y = .{ .hidden = .on } },
        .bar = .{ .layout = .{ .position = .absolute }, .a11y = .{ .role = .image } },
        .target_line = .{ .layout = .{ .position = .absolute }, .look = .{ .border = .{ .width = .xs, .sides = .top, .dashed = .on } }, .a11y = .{ .hidden = .on } },
        .target_label = .{ .layout = .{ .position = .absolute }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
    },
};

const Self = @This();

/// 跨帧：组件自己记的隐藏系列
const State = struct { hidden: u64 = 0 };

pub const Result = struct {
    /// clickable 时这一帧点了的类目
    clicked: ?usize = null,
    /// 指针所在的类目
    hovered: ?usize = null,
};

/// 绝对定位的矩形（相对画布左上角的逻辑像素）
fn place(x: f32, y: f32, w: f32, h: f32) ui.KitDiv {
    return .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = .{ x, y }, .width_px = @max(0, w), .height_px = @max(0, h) } };
}

fn bit(i: usize) u64 {
    return @as(u64, 1) << @intCast(@min(i, 63));
}

/// 柱状图（xyChart 的柱）
pub fn barChart(g: *Gui, label: []const u8, categories: []const []const u8, series: []const Series, o: Props) Result {
    return xyChart(g, label, categories, series, o);
}

/// 直射坐标图表：现在画柱（折线、面积等画路径的节点定了再加）
pub fn xyChart(g: *Gui, label: []const u8, categories: []const []const u8, series: []const Series, o: Props) Result {
    const m = g.resolve(@This(), o);
    const a = g.core.arena();
    var result: Result = .{};
    const horizontal = (m.orientation orelse .vertical) == .horizontal;
    const stacked = m.stacked orelse .none;
    const percent = stacked == .percent;
    const height = m.height_px orelse 240;

    // 图例与隐藏的系列（状态按标签记：外层的 id 要先知道）
    const s = g.state(State, g.core.scopeId(std.hash.Wyhash.hash(0x8C1A, label)), .{});
    const hidden = m.hidden orelse &s.hidden;
    const paints = a.alloc(frame.Paint, series.len) catch @panic("OOM");
    const legend = a.alloc(frame.LegendItem, series.len) catch @panic("OOM");
    for (series, paints, legend, 0..) |sr, *p, *l, i| {
        p.* = frame.Paint.resolve(sr.color, sr.color_rgba, i);
        l.* = .{ .label = sr.label, .paint = p.* };
    }
    const f = frame.open(g, label, .{
        .unit = if (percent) null else m.unit,
        .legend = if (m.legend orelse (series.len > 1)) legend else &.{},
        .hidden = hidden,
        .height_px = height,
        .loading = m.loading orelse false,
        .empty = categories.len == 0,
        .empty_text = m.empty_text,
    }, .{});
    defer f.end();
    if (f.state == .loading) {
        skeleton(g);
        return result;
    }
    if (f.state != .plot) return result;

    _ = g.core.key(0xC4A7);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    if (m.clickable orelse false) el.patchRoot(&.{ .input = .{ .cursor = .pointer } });
    const tip: ?Tip = draw: {
    const px = g.core.media.scale;
    // 宽度按上一帧的画布（第一帧还不知道宽：不画，排完版再画一帧）
    const rect = g.core.lastRect(el.id()) orelse {
        g.core.wakeAt(g.input().time);
        break :draw null;
    };
    const width = rect[2] / px;

    // ─── 显示中的系列与每个类目上画的值（百分比堆叠时是占比） ───
    var shown: std.ArrayList(usize) = .empty;
    for (series, 0..) |_, i| if (hidden.* & bit(i) == 0) shown.append(a, i) catch @panic("OOM");
    const n = categories.len;
    const totals = a.alloc(f64, n) catch @panic("OOM");
    for (totals, 0..) |*t, r| {
        t.* = 0;
        for (shown.items) |i| if (valueAt(series[i], r)) |v| {
            t.* += @max(v, 0);
        };
    }
    const drawn = a.alloc([]const ?f64, shown.items.len) catch @panic("OOM");
    for (shown.items, drawn) |i, *d| {
        const vs = a.alloc(?f64, n) catch @panic("OOM");
        for (vs, 0..) |*v, r| {
            v.* = valueAt(series[i], r);
            if (percent) if (v.*) |x| {
                v.* = if (totals[r] == 0) null else x / totals[r];
            };
        }
        d.* = vs;
    }
    const stacks = if (stacked != .none) scale.stack(a, drawn) catch @panic("OOM") else &[_][]scale.Segment{};

    // ─── 数值轴的范围与刻度 ───
    const value_len: f32 = if (horizontal) width else height;
    const count = scale.tickCount(value_len, horizontal);
    var domain: [2]f64 = undefined;
    if (percent) {
        domain = .{ 0, 1 };
    } else {
        var low: f64 = 0;
        var high: f64 = 0;
        var any = false;
        for (0..n) |r| {
            if (stacked != .none) {
                var pos: f64 = 0;
                var neg: f64 = 0;
                for (drawn) |vs| if (vs[r]) |v| {
                    if (v >= 0) pos += v else neg += v;
                };
                low = @min(low, neg);
                high = @max(high, pos);
                any = true;
            } else for (drawn) |vs| if (vs[r]) |v| {
                low = @min(low, v);
                high = @max(high, v);
                any = true;
            };
        }
        for (m.targets orelse &.{}) |t| {
            low = @min(low, t.value);
            high = @max(high, t.value);
            any = true;
        }
        if (!any) high = 1;
        if (low == high) {
            low -= 1;
            high += 1;
        }
        const nice = scale.niceDomain(.{ m.value_min orelse low, m.value_max orelse high }, count);
        domain = .{ m.value_min orelse nice[0], m.value_max orelse nice[1] };
    }
    const ticks = scale.linearTicks(a, domain[0], domain[1], count) catch @panic("OOM");
    const fmt = m.format orelse number.Format{};
    var tick_fmt = fmt;
    tick_fmt.unit = null;
    if (percent) tick_fmt = .{ .percent = true, .decimals = 0 };
    const value_labels = a.alloc([]const u8, ticks.len) catch @panic("OOM");
    for (ticks, value_labels) |t, *l| l.* = number.display(a, t, tick_fmt);

    // ─── 边距：放得下刻度文字（文字宽度按估算，同对面） ───
    const tp = frame.text_px;
    var widest_value: f32 = 0;
    for (value_labels) |l| widest_value = @max(widest_value, frame.textWidth(l, tp));
    var widest_category: f32 = 0;
    for (categories) |c| widest_category = @max(widest_category, frame.textWidth(c, tp));
    const margin: [4]f32 = if (horizontal) .{
        4, // 上
        @max(8, if (value_labels.len > 0) frame.textWidth(value_labels[value_labels.len - 1], tp) / 2 else 0), // 右
        tp + tick_gap + 2, // 下
        @min(widest_category, width * 0.3) + tick_gap, // 左
    } else .{ 8, 8, tp + tick_gap + 2, widest_value + tick_gap };
    const plot = .{ .x = margin[3], .y = margin[0], .w = @max(0, width - margin[3] - margin[1]), .h = @max(0, height - margin[0] - margin[2]) };

    // 类目轴：每个类目一格；数值轴：竖向时 0 在下沿
    const c_start: f32 = if (horizontal) plot.y else plot.x;
    const c_len: f32 = if (horizontal) plot.h else plot.w;
    const step = c_len / @as(f32, @floatFromInt(@max(n, 1)));
    const Scale = struct {
        d: [2]f64,
        r: [2]f32,
        fn at(sc: @This(), v: f64) f32 {
            const span = sc.d[1] - sc.d[0];
            if (span == 0) return (sc.r[0] + sc.r[1]) / 2;
            return sc.r[0] + @as(f32, @floatCast((v - sc.d[0]) / span)) * (sc.r[1] - sc.r[0]);
        }
    };
    const vs: Scale = if (horizontal) .{ .d = domain, .r = .{ plot.x, plot.x + plot.w } } else .{ .d = domain, .r = .{ plot.y + plot.h, plot.y } };
    const center = struct {
        fn at(start: f32, st: f32, i: usize) f32 {
            return start + st * (@as(f32, @floatFromInt(i)) + 0.5);
        }
    }.at;

    // ─── 悬停与点击：指针所在的类目（按上一帧的画布位置） ───
    const in = g.input();
    var hover: ?usize = null;
    var pointer: [2]f32 = .{ 0, 0 };
    if (in.hovered == el.id() and n > 0) {
        pointer = .{ (in.pointer[0] - rect[0]) / px, (in.pointer[1] - rect[1]) / px };
        const inside = pointer[0] >= plot.x - 4 and pointer[0] <= plot.x + plot.w + 4 and pointer[1] >= plot.y - 4 and pointer[1] <= plot.y + plot.h + 4;
        if (inside) {
            const along = if (horizontal) pointer[1] else pointer[0];
            const k = @floor((along - c_start) / @max(step, 1));
            hover = @intFromFloat(std.math.clamp(k, 0, @as(f32, @floatFromInt(n - 1))));
        }
    }
    result.hovered = hover;
    if (in.clicked != 0 and in.clicked == el.id()) result.clicked = hover;

    // ─── 数值轴：网格线与刻度文字 ───
    for (ticks, value_labels, 0..) |t, l, k| {
        const p = @round(vs.at(t));
        _ = g.core.key(0x9D1D_0000 + @as(u64, k));
        if (m.grid orelse true) el.leafWith(.grid, "", &(if (horizontal) place(p, plot.y, 1, plot.h) else place(plot.x, p, plot.w, 1)));
        _ = g.core.key(0x71C0_0000 + @as(u64, k));
        var d: ui.KitDiv = undefined;
        if (horizontal) {
            d = place(p, plot.y + plot.h + tick_gap, 0, 0);
            d.raw.width_px = null;
            d.raw.height_px = null;
            d.raw.translate_pct = .{ -50, 0 };
        } else {
            d = place(0, p, plot.x - tick_gap, 0);
            d.raw.height_px = null;
            d.raw.translate_pct = .{ 0, -50 };
            d.text.@"align" = .end;
        }
        el.leafWith(.tick, l, &d);
    }
    // 类目刻度：放不下时隔几个写一个（横着排时按文字宽度，竖着排时按行高）
    const every: usize = @max(1, @as(usize, @intFromFloat(@ceil((if (horizontal) tp + 4 else widest_category + 12) / @max(step, 1)))));
    for (categories, 0..) |c, i| {
        if (i % every != 0) continue;
        const cpos = center(c_start, step, i);
        _ = g.core.key(0xCA7_0000 + @as(u64, i));
        var d: ui.KitDiv = undefined;
        if (horizontal) {
            d = place(0, cpos, plot.x - tick_gap, 0);
            d.raw.height_px = null;
            d.raw.translate_pct = .{ 0, -50 };
            d.text.@"align" = .end;
            el.leafWith(.tick, frame.truncate(a, c, width * 0.3, tp), &d);
        } else {
            d = place(cpos, plot.y + plot.h + tick_gap, 0, 0);
            d.raw.width_px = null;
            d.raw.height_px = null;
            d.raw.translate_pct = .{ -50, 0 };
            el.leafWith(.tick, c, &d);
        }
    }
    // 零线：数值轴跨过 0 时
    if (domain[0] < 0 and domain[1] > 0) {
        const z = @round(vs.at(0));
        _ = g.core.key(0xB45E);
        el.leafWith(.baseline, "", &(if (horizontal) place(z, plot.y, 1, plot.h) else place(plot.x, z, plot.w, 1)));
    }
    // 悬停的类目铺一层浅底
    if (hover) |hi| {
        const cpos = center(c_start, step, hi);
        const half = @max(step / 2, 1);
        _ = g.core.key(0x40BA);
        el.leafWith(.hover_band, "", &(if (horizontal) place(plot.x, cpos - half, plot.w, half * 2) else place(cpos - half, plot.y, half * 2, plot.h)));
    }

    // ─── 柱：一组占一格的 70%（堆叠 60%）、最宽 96（堆叠 48）；分组时柱间留一成柱宽 ───
    const k_shown: f32 = @floatFromInt(shown.items.len);
    const group_w = @min(step * (if (stacked != .none) @as(f32, 0.6) else 0.7), if (stacked != .none) @as(f32, 48) else 96);
    const bar_w = if (stacked != .none) group_w else group_w / (k_shown + (k_shown - 1) * 0.1);
    const radius = m.radius orelse .sm;
    const lo_d: f64 = @min(domain[0], domain[1]);
    const hi_d: f64 = @max(domain[0], domain[1]);
    for (0..n) |r| {
        const group_start = center(c_start, step, r) - group_w / 2;
        for (shown.items, 0..) |si, sk| {
            const v = drawn[sk][r] orelse continue;
            if (v == 0) continue;
            const seg: scale.Segment = if (stacked != .none) stacks[sk][r] else .{ .low = @min(0, v), .high = @max(0, v), .value = v };
            const negative = seg.high <= 0 and seg.low < 0;
            // 夹到数值轴的范围内：轴不从 0 起时从 0 起画的柱不冲出绘图区
            const p0 = vs.at(std.math.clamp(seg.low, lo_d, hi_d));
            const p1 = vs.at(std.math.clamp(seg.high, lo_d, hi_d));
            const start = if (stacked != .none) group_start else group_start + @as(f32, @floatFromInt(sk)) * bar_w * 1.1;
            var d = if (horizontal) place(@min(p0, p1), start, @abs(p1 - p0), bar_w) else place(start, @min(p0, p1), bar_w, @abs(p1 - p0));
            const fill = paints[si].fill();
            d.look.background = fill.look.background;
            d.raw.background_rgba = fill.raw.background_rgba;
            // 末端圆角：堆叠时只给每一摩最外面的一段（正负各一）
            if (stacked == .none or outermost(drawn, r, negative) == sk) {
                if (horizontal) {
                    if (negative) {
                        d.look.radius.top_left = radius;
                        d.look.radius.bottom_left = radius;
                    } else {
                        d.look.radius.top_right = radius;
                        d.look.radius.bottom_right = radius;
                    }
                } else if (negative) d.look.radius.bottom = radius else d.look.radius.top = radius;
            }
            const value_text = number.display(a, valueAt(series[si], r).?, withUnit(fmt, m.unit));
            d.a11y.label = g.core.fmt("{s} {s} {s}", .{ categories[r], series[si].label, value_text });
            _ = g.core.key(0xBA2_0000_0000 + @as(u64, r) * 64 + si);
            el.leafWith(.bar, "", &d);
        }
    }

    // ─── 目标线：虚线加标签（“年度指标 1,200”） ───
    for (m.targets orelse &.{}, 0..) |t, k| {
        const at = @round(vs.at(t.value));
        _ = g.core.key(0x7A2_0000 + @as(u64, k));
        var line = if (horizontal) place(at, plot.y, 0, plot.h) else place(plot.x, at, plot.w, 0);
        line.look.border = .{ .color = t.color, .sides = if (horizontal) .left else .top };
        el.leafWith(.target_line, "", &line);
        const text = number.display(a, t.value, withUnit(fmt, m.unit));
        const words = if (t.label) |l| g.core.fmt("{s} {s}", .{ l, text }) else text;
        var lab = if (horizontal) place(at + 4, plot.y + 4, 0, 0) else place(plot.x + 4, at - 5, 0, 0);
        lab.raw.width_px = null;
        lab.raw.height_px = null;
        if (!horizontal) lab.raw.translate_pct = .{ 0, -100 };
        lab.look.foreground = t.color;
        _ = g.core.key(0x7A3_0000 + @as(u64, k));
        el.leafWith(.target_label, words, &lab);
    }

    // ─── 提示框：类目和这一组的各系列 ───
    if (hover) |hi| if (m.tooltip orelse true) {
        const rows = a.alloc(frame.TipRow, shown.items.len) catch @panic("OOM");
        for (shown.items, rows) |si, *row| {
            const raw = valueAt(series[si], hi);
            var text: []const u8 = if (raw) |v| number.display(a, v, withUnit(fmt, m.unit)) else "—";
            if (percent) if (raw) |v| if (totals[hi] > 0) {
                text = g.core.fmt("{s}（{s}）", .{ text, number.display(a, v / totals[hi], .{ .percent = true, .decimals = 1 }) });
            };
            row.* = .{ .label = series[si].label, .paint = paints[si], .value = text };
        }
        const cpos = center(c_start, step, hi);
        break :draw Tip{ .x = if (horizontal) pointer[0] else cpos, .y = if (horizontal) cpos else pointer[1], .width = width, .title = categories[hi], .rows = rows };
    };
    break :draw null;
    };
    el.close();
    // 提示框放在绘图区里、画布的后面（盖在图形上）
    if (tip) |t| f.tooltip(t.x, t.y, t.width, t.title, t.rows);
    return result;
}

const Tip = struct { x: f32, y: f32, width: f32, title: []const u8, rows: []const frame.TipRow };

/// 单位直接接在数后面（同对面的 suffix：“438.4万元”）
fn withUnit(fmt: number.Format, unit: ?[]const u8) number.Format {
    var f = fmt;
    if (unit) |u| f.unit = u;
    return f;
}

fn valueAt(sr: Series, r: usize) ?f64 {
    if (r >= sr.values.len) return null;
    const v = sr.values[r] orelse return null;
    return if (std.math.isFinite(v)) v else null;
}

/// 一摩里最外面的一段（正或负那一边）
fn outermost(drawn: []const []const ?f64, r: usize, negative: bool) ?usize {
    var k = drawn.len;
    while (k > 0) {
        k -= 1;
        if (drawn[k][r]) |v| if (v != 0 and (v < 0) == negative) return k;
    }
    return null;
}

/// 加载中：一排高低不一的骨架柱
fn skeleton(g: *Gui) void {
    _ = g.core.key(0x5E1E);
    const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .end, .justify = .around, .gap = .md, .width = .fill, .height = .fill }, .a11y = .{ .hidden = .on } });
    defer row.end();
    for (skeleton_heights, 0..) |h, k| {
        _ = g.core.key(0x5E10 + @as(u64, k));
        g.skeleton(.{ .layout = .{ .grow = .on }, .look = .{ .radius = .{ .all = .sm } }, .raw = .{ .height_pct = h, .grow = 1, .width_px = 1 } });
    }
}

/// 直方图：一组数分成等宽的几档，每档一根柱子，高度是落在这一档里的个数（同对面 HistogramChart：它就是一张柱状图）。
/// 档数默认按 Sturges 规则；bins 改档数、bin_width 直接给档宽；类目是“下界–上界”，两端按 range_format 写
pub const HistogramOptions = struct {
    bins: ?usize = null,
    bin_width: ?f64 = null,
    range_format: number.Format = .{ .decimals = 0 },
    /// 柱子的名字（提示框里写的），默认“个数”
    label: ?[]const u8 = null,
    color: ?ui.Color = null,
};

pub fn histogramChart(g: *Gui, label: []const u8, values: []const f64, h: HistogramOptions, o: Props) Result {
    const a = g.core.arena();
    const bins = scale.histogramBins(a, values, h.bins, h.bin_width) catch @panic("OOM");
    const cats = a.alloc([]const u8, bins.len) catch @panic("OOM");
    const counts = a.alloc(?f64, bins.len) catch @panic("OOM");
    for (bins, cats, counts) |b, *c, *v| {
        c.* = g.core.fmt("{s}–{s}", .{ number.display(a, b.from, h.range_format), number.display(a, b.to, h.range_format) });
        v.* = @floatFromInt(b.count);
    }
    var p = o;
    if (p.legend == null) p.legend = false;
    return xyChart(g, label, cats, &.{.{ .label = h.label orelse g.t(.chart_count), .values = counts, .color = h.color }}, p);
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const projects = [_][]const u8{ "项目 01", "项目 02", "项目 03", "项目 04", "项目 05", "项目 06" };
const planned = [_]?f64{ 272, 280, 246, 252, 157.5, 160 };
const actual = [_]?f64{ 438.4, 438.4, 257.4, 214.56, 210, 211 };

const TestData = struct {
    o: Props = .{ .unit = "万元" },
    last: Result = .{},
    fn build(g: *Gui, d: *@This()) void {
        d.last = g.barChart("各项目销售额", &projects, &.{ .{ .label = "预期销售", .values = &planned }, .{ .label = "实际销售", .values = &actual } }, d.o);
    }
};

test "柱状图：数值轴从 0 起、扩到好看的刻度，分组的柱并排、高度按数值；悬停类目出浅底和提示框；点图例隐藏系列" {
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{};
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    // 刻度 0、100、…、500（高 240 → 约 5 格）
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "500" });
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "项目 06" });
    const bars = try h.all(.{ .component = "xy_chart", .part = "bar" });
    try testing.expectEqual(@as(usize, 12), bars.len);
    // 项目 01：预期 272、实际 438.4，同一底边、高度之比同数值之比，并排留一成柱宽
    try testing.expectApproxEqAbs(bars[0].box.y + bars[0].box.h, bars[1].box.y + bars[1].box.h, 0.6);
    try testing.expectApproxEqAbs(@as(f32, 438.4 / 272.0), bars[1].box.h / bars[0].box.h, 0.02);
    try testing.expectApproxEqAbs(bars[0].box.w * 1.1, bars[1].box.x - bars[0].box.x, 0.6);
    try testing.expectEqualStrings("项目 01 实际销售 438.4万元", bars[1].node.props.a11y.label.?);
    try testing.expectEqual(ui.Color.chart2, bars[1].node.props.look.background);
    // 悬停项目 03
    h.pointer.x, h.pointer.y = .{ bars[4].box.x + 2, bars[4].box.y + bars[4].box.h - 5 };
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(?usize, 2), d.last.hovered);
    _ = try h.get(.{ .component = "xy_chart", .part = "hover_band" });
    _ = try h.get(.{ .component = "chart", .part = "tooltip_title", .text = "项目 03" });
    _ = try h.get(.{ .component = "chart", .part = "tooltip_value", .text = "257.4万元" });
    // 点图例“预期销售”：只剩 6 根
    try h.click(.{ .component = "chart", .part = "legend_item", .text = "预期销售" });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 6), h.count(.{ .component = "xy_chart", .part = "bar" }));
}

test "柱状图：堆叠只给最外一段圆角、百分比堆叠的轴是 0～100%；横向的条从左往右；目标线纳入范围；空状态和直方图" {
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .o = .{ .unit = "万元", .stacked = .stacked } };
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    const bars = try h.all(.{ .component = "xy_chart", .part = "bar" });
    // 同一类目叠成一根：第二段在第一段上面、同宽；只有上面一段有圆角
    try testing.expectApproxEqAbs(bars[0].box.y, bars[1].box.y + bars[1].box.h, 0.6);
    try testing.expectEqual(bars[0].box.x, bars[1].box.x);
    try testing.expectEqual(ui.Radius.unset, bars[0].node.props.look.radius.top);
    try testing.expectEqual(ui.Radius.sm, bars[1].node.props.look.radius.top);
    d.o.stacked = .percent;
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "100%" });
    // 横向 + 目标线 600：轴到 600
    d.o = .{ .orientation = .horizontal, .targets = &.{.{ .value = 600, .label = "年度指标" }} };
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "600" });
    _ = try h.get(.{ .component = "xy_chart", .part = "target_label", .text = "年度指标 600" });
    const hb = try h.all(.{ .component = "xy_chart", .part = "bar" });
    try testing.expect(hb[0].box.w > hb[0].box.h);
}

test "柱状图：没有数据时是空状态；直方图按 Sturges 分档、类目是“下界–上界”、没有图例" {
    const D = struct {
        fn build(g: *Gui, _: void) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill } });
            defer col.end();
            _ = g.barChart("空", &.{}, &.{.{ .label = "x", .values = &.{} }}, .{});
            _ = g.histogramChart("分布", &.{ 0, 12, 25, 37, 50, 62, 75, 87, 100 }, .{}, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, D.build, .{ .width = 640, .height = 800 });
    for (0..3) |_| try h.frame();
    _ = try h.get(.{ .component = "empty", .text = "暂无数据" });
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "0–20" });
    try testing.expectEqual(@as(usize, 5), h.count(.{ .component = "xy_chart", .part = "bar" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "chart", .part = "legend_item" }));
}
