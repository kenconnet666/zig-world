//! 时间条图（甘特图式）：每行一个任务（项目、设备、人），横轴是时间，每项一段时间条；计划画成宽而浅的轨道、
//! 实际画在上面，一眼看出提前还是拖期；可以标出“今天”与里程碑。对照 vue-tsx-pro charts/TimelineChart。
//!
//!   _ = g.timelineChart("项目进度", &.{
//!       .{ .row = "官网改版", .series = 0, .start = "2026-03-01", .end = "2026-06-30" },
//!       .{ .row = "官网改版", .series = 1, .start = "2026-03-10", .end = "2026-07-20" },
//!   }, &.{ .{ .label = "计划", .track = true }, .{ .label = "实际" } }, .{ .today = "2026-10-24" });
//!
//! 同对面：
//! - 时间是 ISO 日期（“2026-06-30”）或日期时间（“2026-10-24T08:00”）；只有日期的结束含这一天。行按第一次出现的顺序。
//! - 左侧是行名（最宽 160，更长的截短），隔行一层浅底；底下是整齐的时间刻度（月初、周、日、整点）和竖的网格线；
//!   实际的条高是行高的 32%、轨道 62%，两头全圆；悬停一段描一圈正文色，提示框列出名称、天数、起止。
//! - “今天”和里程碑是竖的虚线，文字在线的右上；点图例隐藏系列。图的高度是行数 × 行高加时间轴。
//!
//! 和 vue-tsx-pro 的不同：时间按墙上时间算（不做时区换算）；系列用下标指（对面是 key）；英文的月份刻度写数字；
//! 每段带读屏名称（对面是隐藏的数据表）。未做（记下）：进场淡入。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const frame = @import("frame.zig");
const scale = @import("scale.zig");
const tween = @import("../motion/tween.zig");

pub const Part = enum {
    root,
    /// 隔行的底色条
    stripe,
    /// 左边的行名
    label,
    grid,
    tick,
    segment,
    marker_line,
    marker_label,
    pub const component = "timeline_chart";
};

pub const Look = struct {};

/// 一段时间条
pub const Item = struct {
    /// 所在的行（任务、项目、设备）
    row: []const u8,
    /// ISO 日期或日期时间
    start: []const u8,
    /// 结束；只有日期时含这一天
    end: []const u8,
    /// 名称：提示框的标题；不写时是行名
    label: ?[]const u8 = null,
    /// 系列（series 的下标）：决定颜色、粗细与图例
    series: ?usize = null,
    /// 颜色：盖过系列的颜色（拖期的一段标红）
    color: ?ui.Color = null,
};

pub const Series = struct {
    label: []const u8,
    color: ?ui.Color = null,
    color_rgba: ?u32 = null,
    /// 宽而浅的轨道，画在下面（计划）；默认实心的条
    track: bool = false,
};

/// 时间轴上的一条竖线：里程碑、截止日
pub const Marker = struct { at: []const u8, label: []const u8, color: ui.Color = .text_muted };

/// 刻度的写法
pub const DateFormat = enum { auto, month, month_day, hour_minute };

pub const Own = struct {
    /// 标出“今天”：ISO 日期
    today: ?[]const u8 = null,
    markers: ?[]const Marker = null,
    /// 每行的高度（逻辑像素）
    row_height: ?f32 = null,
    date_format: ?DateFormat = null,
    loading: ?bool = null,
    empty_text: ?[]const u8 = null,
    tooltip: ?bool = null,
    /// 隐藏的系列（第 i 位是第 i 个系列）：调用方存着时可以记住或从外面控制
    hidden: ?*u64 = null,
};

pub const docs = .{
    .today = "标出“今天”：ISO 日期，画成危险色的竖线",
    .markers = "里程碑、截止日：竖的虚线带文字，颜色默认次要色",
    .row_height = "每行的高度（逻辑像素），默认 32；图的高度按行数算",
    .date_format = "刻度上日期的写法：auto 按刻度的间隔选（几个月一格写“4月”，几天一格写“10/24”，不到一天写“14:00”）",
    .loading = "加载中：绘图区显示骨架",
    .empty_text = "没有数据时的说明，默认“暂无数据”",
    .tooltip = "悬停时的提示框，默认 true",
    .hidden = "隐藏的系列（第 i 位是第 i 个系列）：调用方存着时可以记住或从外面控制",
};

pub const Props = ui.PropsOf(@This());

/// 行名最宽多少，更长的截短
const label_max: f32 = 160;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .width = .fill, .height = .fill } },
        .stripe = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .surface_alt }, .a11y = .{ .hidden = .on } },
        .label = .{ .layout = .{ .position = .absolute }, .look = .{ .foreground = .text }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
        .grid = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .border_muted }, .a11y = .{ .hidden = .on } },
        .tick = .{ .layout = .{ .position = .absolute }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
        .segment = .{ .layout = .{ .position = .absolute }, .look = .{ .radius = .{ .all = .full } }, .input = .{ .cursor = .default }, .a11y = .{ .role = .image } },
        .marker_line = .{ .layout = .{ .position = .absolute }, .look = .{ .border = .{ .width = .xxs, .sides = .left, .dashed = .on } }, .a11y = .{ .hidden = .on } },
        // 竖线的文字描一圈表面色（同对面的 halo），压在条上也看得清
        .marker_label = .{ .layout = .{ .position = .absolute }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on }, .raw = .{ .text_halo_px = 3 } },
    },
};

const Self = @This();

const State = struct { hidden: u64 = 0 };

fn place(x: f32, y: f32, w: f32, h: f32) ui.KitDiv {
    return .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = .{ x, y }, .width_px = @max(0, w), .height_px = @max(0, h) } };
}

/// 一段变成毫秒以后；读不懂的时间不画
const Seg = struct { item: usize, start: i64, end: i64, track: bool, paint: frame.Paint, row: usize };

fn endOf(s: []const u8) ?i64 {
    const p = scale.parseIso(s) orelse return null;
    // 只有日期的结束含这一天
    return if (p.date_only) p.ms + scale.day_ms else p.ms;
}

pub fn timelineChart(g: *Gui, label: []const u8, items: []const Item, series: []const Series, o: Props) void {
    const m = g.resolve(@This(), o);
    const a = g.core.arena();
    const row_h = m.row_height orelse 32;
    const s = g.state(State, g.core.scopeId(std.hash.Wyhash.hash(0x7E1A, label)), .{});
    const hidden = m.hidden orelse &s.hidden;

    // 行：按第一次出现的顺序
    var rows: std.ArrayList([]const u8) = .empty;
    for (items) |it| {
        for (rows.items) |r| {
            if (std.mem.eql(u8, r, it.row)) break;
        } else rows.append(a, it.row) catch @panic("OOM");
    }
    const legend = a.alloc(frame.LegendItem, series.len) catch @panic("OOM");
    for (series, legend, 0..) |sr, *l, i| l.* = .{ .label = sr.label, .paint = frame.Paint.resolve(sr.color, sr.color_rgba, i), .opacity = if (sr.track) 0.3 else 1 };

    const f = frame.open(g, label, .{
        .legend = legend,
        .hidden = hidden,
        .height_px = @as(f32, @floatFromInt(rows.items.len)) * row_h + 36,
        .loading = m.loading orelse false,
        .empty = items.len == 0,
        .empty_text = m.empty_text,
    }, .{});
    defer f.end();
    if (f.state == .loading) {
        g.skeleton(.{ .shape = .fill });
        return;
    }
    if (f.state != .plot) return;

    // 画的各段：轨道先画（在下面），同一行里按开始时间
    var segs: std.ArrayList(Seg) = .empty;
    for (items, 0..) |it, k| {
        if (it.series) |si| if (hidden.* & (@as(u64, 1) << @intCast(@min(si, 63))) != 0) continue;
        const st = scale.parseIso(it.start) orelse continue;
        const en = endOf(it.end) orelse continue;
        const sr: ?Series = if (it.series) |si| (if (si < series.len) series[si] else null) else null;
        const row = for (rows.items, 0..) |r, ri| {
            if (std.mem.eql(u8, r, it.row)) break ri;
        } else unreachable;
        const paint: frame.Paint = if (it.color) |c| .{ .token = c } else if (it.series) |si| (if (si < series.len) legend[si].paint else frame.Paint.resolve(null, null, 0)) else frame.Paint.resolve(null, null, 0);
        segs.append(a, .{ .item = k, .start = st.ms, .end = en, .track = if (sr) |x| x.track else false, .paint = paint, .row = row }) catch @panic("OOM");
    }
    std.mem.sort(Seg, segs.items, {}, struct {
        fn lt(_: void, x: Seg, y: Seg) bool {
            if (x.row != y.row) return x.row < y.row;
            if (x.track != y.track) return x.track;
            return x.start < y.start;
        }
    }.lt);

    _ = g.core.key(0x7E1C);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    // 进场：整块内容淡入（同对面 chartSvgStyles.fadeIn：第一次出现时 0 → 1，lg 300 ms）
    const fade: f32 = @floatCast(tween.step(g, g.state(tween.State, el.id() ^ 0xFADE_1000, .{}), 1, .{ .duration = tween.reveal_s, .from = 0, .easing = .enter }));
    if (fade < 1) el.patchRoot(&.{ .raw = .{ .opacity = fade } });
    const px = g.core.media.scale;
    var tip: ?struct { x: f32, y: f32, width: f32, seg: Seg } = null;
    draw: {
        const rect = g.core.lastRect(el.id()) orelse {
            g.core.wakeAt(g.input().time);
            break :draw;
        };
        const width = rect[2] / px;
        const tp = frame.text_px;
        const rows_h = @as(f32, @floatFromInt(rows.items.len)) * row_h;
        var widest: f32 = 0;
        for (rows.items) |r| widest = @max(widest, frame.textWidth(r, tp));
        const label_w = @min(label_max, widest + 16);

        // 时间范围：各段和竖线
        const today_marker: ?Marker = if (m.today) |t| Marker{ .at = t, .label = g.t(.chart_today), .color = .danger } else null;
        var marks: std.ArrayList(struct { m: Marker, t: i64 }) = .empty;
        if (today_marker) |tm| if (scale.parseIso(tm.at)) |p| marks.append(a, .{ .m = tm, .t = p.ms }) catch @panic("OOM");
        for (m.markers orelse &.{}) |mk| if (scale.parseIso(mk.at)) |p| marks.append(a, .{ .m = mk, .t = p.ms }) catch @panic("OOM");
        var low: i64 = std.math.maxInt(i64);
        var high: i64 = std.math.minInt(i64);
        for (segs.items) |sg| {
            low = @min(low, sg.start);
            high = @max(high, sg.end);
        }
        for (marks.items) |mk| {
            low = @min(low, mk.t);
            high = @max(high, mk.t);
        }
        if (low > high) {
            low = 0;
            high = scale.day_ms;
        }
        if (low == high) {
            low -= scale.day_ms;
            high += scale.day_ms;
        }
        const x0 = label_w + 8;
        const x1 = @max(label_w + 9, width - 16);
        const xs = struct {
            lo: i64,
            hi: i64,
            r0: f32,
            r1: f32,
            fn at(sc: @This(), t: i64) f32 {
                return sc.r0 + @as(f32, @floatCast(@as(f64, @floatFromInt(t - sc.lo)) / @as(f64, @floatFromInt(sc.hi - sc.lo)))) * (sc.r1 - sc.r0);
            }
        }{ .lo = low, .hi = high, .r0 = x0, .r1 = x1 };
        const ticks = scale.timeTicks(a, low, high, @max(2, @round((width - label_w) / 110))) catch @panic("OOM");
        const fmt: DateFormat = switch (m.date_format orelse .auto) {
            .auto => blk: {
                const step = if (ticks.len > 1) ticks[1] - ticks[0] else scale.day_ms;
                break :blk if (step >= 28 * scale.day_ms) .month else if (step >= scale.day_ms) .month_day else .hour_minute;
            },
            else => |x| x,
        };

        // 隔行的底色条
        for (rows.items, 0..) |_, ri| if (ri % 2 == 0) {
            _ = g.core.key(0x57B1_0000 + @as(u64, ri));
            el.leafWith(.stripe, "", &place(0, @as(f32, @floatFromInt(ri)) * row_h, width, row_h));
        };
        // 时间轴：竖的网格线穿过各行，刻度文字在下面
        for (ticks, 0..) |t, k| {
            const x = @round(xs.at(t));
            _ = g.core.key(0x9D1D_0000 + @as(u64, k));
            el.leafWith(.grid, "", &place(x, 0, 1, rows_h));
            var d = place(x, rows_h + 8, 0, 0);
            d.raw.width_px = null;
            d.raw.height_px = null;
            d.raw.translate_pct = .{ -50, 0 };
            _ = g.core.key(0x71C0_0000 + @as(u64, k));
            el.leafWith(.tick, dateLabel(g, t, fmt), &d);
        }
        // 行名
        for (rows.items, 0..) |r, ri| {
            var d = place(0, @as(f32, @floatFromInt(ri)) * row_h + row_h / 2, 0, 0);
            d.raw.width_px = null;
            d.raw.height_px = null;
            d.raw.translate_pct = .{ 0, -50 };
            _ = g.core.key(0x1AB_0000 + @as(u64, ri));
            el.leafWith(.label, frame.truncate(a, r, label_w - 12, tp), &d);
        }
        // 时间条：实际高 32%、轨道 62%，两头全圆；悬停的描一圈正文色
        const in = g.input();
        for (segs.items) |sg| {
            const thick = row_h * (if (sg.track) @as(f32, 0.62) else 0.32);
            const x = xs.at(sg.start);
            const len = @max(thick, xs.at(sg.end) - x);
            var d = place(x, @as(f32, @floatFromInt(sg.row)) * row_h + (row_h - thick) / 2, len, thick);
            const fill = sg.paint.fill();
            d.look.background = fill.look.background;
            d.raw.background_rgba = fill.raw.background_rgba;
            if (sg.track) d.raw.opacity = 0.3;
            const it = items[sg.item];
            d.a11y.label = g.core.fmt("{s} {s}～{s}", .{ it.label orelse it.row, it.start, it.end });
            _ = g.core.key(0x5E60_0000 + @as(u64, sg.item));
            const id = el.leafId(.segment, "", &d);
            if (in.hovered == id) {
                // 悬停按上一帧的 id 认（按项给了 key，id 不变）：刚建的这个节点补上描边
                tip = .{ .x = (in.pointer[0] - rect[0]) / px, .y = (in.pointer[1] - rect[1]) / px, .width = width, .seg = sg };
                g.core.nodes.items[g.core.nodes.items.len - 1].props = withRing(g, g.core.nodes.items[g.core.nodes.items.len - 1].props);
            }
        }
        // 今天与里程碑：竖的虚线，文字在右上
        for (marks.items, 0..) |mk, k| {
            const x = @round(xs.at(mk.t));
            var line = place(x, 0, 0, rows_h);
            line.look.border = .{ .color = mk.m.color };
            _ = g.core.key(0x3A2_0000 + @as(u64, k));
            el.leafWith(.marker_line, "", &line);
            var lab = place(x + 4, 4, 0, 0);
            lab.raw.width_px = null;
            lab.raw.height_px = null;
            lab.look.foreground = mk.m.color;
            _ = g.core.key(0x3A3_0000 + @as(u64, k));
            el.leafWith(.marker_label, mk.m.label, &lab);
        }
    }
    el.close();
    if (tip) |t| if (m.tooltip orelse true) {
        const it = items[t.seg.item];
        var rows_out: [3]frame.TipRow = undefined;
        var n: usize = 0;
        if (it.series) |si| if (si < series.len) {
            rows_out[n] = .{ .label = series[si].label, .paint = t.seg.paint, .value = g.tf(.chart_days, &.{g.core.fmt("{d}", .{@divFloor(t.seg.end - t.seg.start + scale.day_ms / 2, scale.day_ms)})}) };
            n += 1;
        };
        rows_out[n] = .{ .label = g.t(.chart_start), .paint = null, .value = dateText(g, t.seg.start) };
        rows_out[n + 1] = .{ .label = g.t(.chart_end), .paint = null, .value = dateText(g, t.seg.end - 1) };
        f.tooltip(t.x, t.y, t.width, it.label orelse it.row, rows_out[0 .. n + 2]);
    };
}

/// 悬停的时间条描一圈正文色（同对面的 active 档）
fn withRing(g: *Gui, p: *const ui.Div) *const ui.Div {
    const out = g.core.arena().create(ui.Div) catch @panic("OOM");
    out.* = p.*;
    out.look.border = .{ .width = .xs, .color = .text };
    return out;
}

/// 刻度上的日期：“4月”、“10/24”、“14:00”
fn dateLabel(g: *Gui, t: i64, fmt: DateFormat) []const u8 {
    const c = scale.civilFromDays(@divFloor(t, scale.day_ms));
    const ms = @mod(t, scale.day_ms);
    return switch (fmt) {
        .auto, .month => g.tf(.chart_month, &.{g.core.fmt("{d}", .{c.month})}),
        .month_day => g.core.fmt("{d}/{d}", .{ c.month, c.day }),
        .hour_minute => g.core.fmt("{d:0>2}:{d:0>2}", .{ @as(u64, @intCast(@divFloor(ms, scale.hour_ms))), @as(u64, @intCast(@divFloor(@mod(ms, scale.hour_ms), scale.minute_ms))) }),
    };
}

/// 提示框里的日期：“2026年3月1日”
fn dateText(g: *Gui, t: i64) []const u8 {
    const c = scale.civilFromDays(@divFloor(t, scale.day_ms));
    return g.tf(.chart_date, &.{ g.core.fmt("{d}", .{c.year}), g.core.fmt("{d}", .{c.month}), g.core.fmt("{d}", .{c.day}) });
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const test_items = [_]Item{
    .{ .row = "官网首页改版", .series = 0, .start = "2026-03-01", .end = "2026-06-30" },
    .{ .row = "官网首页改版", .series = 1, .start = "2026-03-10", .end = "2026-06-30" },
    .{ .row = "官网首页改版", .series = 1, .start = "2026-07-01", .end = "2026-07-24", .color = .danger, .label = "官网首页改版（拖期）" },
    .{ .row = "门店照明改造", .series = 0, .start = "2026-06-15", .end = "2026-12-31" },
    .{ .row = "门店照明改造", .series = 1, .start = "2026-07-01", .end = "2026-10-24" },
};
const test_series = [_]Series{ .{ .label = "计划", .track = true, .color = .chart1 }, .{ .label = "实际", .color = .chart1 } };

test "时间条图：行名、隔行底色、轨道在下且更粗更浅、今天和里程碑、按月的刻度；悬停一段的提示框；点图例隐藏计划" {
    const D = struct {
        fn build(g: *Gui, _: void) void {
            g.timelineChart("项目进度", &test_items, &test_series, .{ .today = "2026-10-24", .markers = &.{.{ .at = "2026-07-15", .label = "年中评审" }} });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, D.build, .{ .width = 900, .height = 400 });
    for (0..3) |_| try h.frame();
    // 进场淡入：刚出现时半透明，0.3 秒后不再带不透明度
    const entering = (try h.get(.{ .component = "timeline_chart", .part = "root" })).node.props.raw.opacity.?;
    try testing.expect(entering < 1);
    try h.advance(0.35);
    try h.frame();
    try testing.expect((try h.get(.{ .component = "timeline_chart", .part = "root" })).node.props.raw.opacity == null);
    _ = try h.get(.{ .component = "timeline_chart", .part = "label", .text = "门店照明改造" });
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "timeline_chart", .part = "stripe" }));
    _ = try h.get(.{ .component = "timeline_chart", .part = "marker_label", .text = "今天" });
    _ = try h.get(.{ .component = "timeline_chart", .part = "marker_label", .text = "年中评审" });
    _ = try h.get(.{ .component = "timeline_chart", .part = "tick", .text = "7月" });
    const segs = try h.all(.{ .component = "timeline_chart", .part = "segment" });
    try testing.expectEqual(@as(usize, 5), segs.len);
    // 第一行：轨道先画、粗（32 × 0.62）、半透明；实际细（32 × 0.32）、上下居中
    try testing.expectApproxEqAbs(@as(f32, 19.84), segs[0].box.h, 0.6);
    try testing.expectEqual(@as(?f32, 0.3), segs[0].node.props.raw.opacity);
    try testing.expectApproxEqAbs(@as(f32, 10.24), segs[1].box.h, 0.6);
    try testing.expectApproxEqAbs(segs[0].box.y + segs[0].box.h / 2, segs[1].box.y + segs[1].box.h / 2, 0.6);
    try testing.expectEqual(ui.Color.danger, segs[2].node.props.look.background);
    // 悬停拖期的一段：提示框标题、天数、起止
    h.pointer.x, h.pointer.y = segs[2].center();
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "chart", .part = "tooltip_title", .text = "官网首页改版（拖期）" });
    _ = try h.get(.{ .component = "chart", .part = "tooltip_value", .text = "24 天" });
    _ = try h.get(.{ .component = "chart", .part = "tooltip_value", .text = "2026年7月24日" });
    // 点图例“计划”：剩 3 段
    try h.click(.{ .component = "chart", .part = "legend_item", .text = "计划" });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 3), h.count(.{ .component = "timeline_chart", .part = "segment" }));
}
