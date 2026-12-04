//! 各种图表共用的外层结构：上方一行的单位与图例（点一项隐藏 / 恢复那个系列）、绘图区（加载中的骨架、空状态、图表自己画的图形）、
//! 跟着指针的提示框；还有图里文字的宽度估算、系列颜色。对照 vue-tsx-pro charts/frame.tsx、plot.tsx、series.ts、text-size.ts。
//!
//!   var f = frame.open(g, "各项目销售额", .{ .unit = "万元", .legend = items, .hidden = &hidden, .height_px = 240 }, .{});
//!   defer f.end();
//!   if (f.state == .plot) { ...在绘图区里用绝对定位的节点画... f.tooltip(x, y, width, "三月", rows); }
//!
//! 外观同对面：整体字号 sm、上下间距 sm；单位是 xs 次要色；图例靠结束边、项间距 xs / md，项是 xs 次要色的文字加 0.625em 的色块，
//! 悬停变成正文色，隐藏的系列划线、色块变空心；提示框是浮起表面（细淡边、圆角 md、阴影 md、内边距 sm / md），
//! 放在指针右侧（过了绘图区的一半放左侧）、纵向以指针为中线，每行色块、名字（次要色）、数值（等宽数字、中等字重）。
//!
//! 提示框消失时保留上一次的内容淡出（120 ms，标准缓动，同对面 fading）；减少动效时直接消失。
//!
//! 和 vue-tsx-pro 的不同：绘图区里是普通节点（对面是 SVG），读屏直接念各图形上的名称（对面是隐藏的数据表）；
//! 提示框换位置时滑过去（120 ms，同对面 transform 的过渡），只是换到指针另一侧时不滑（对面连百分比的偏移一起过渡）。
//! 未做（记下）：导出菜单（PNG / CSV）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const tween = @import("../motion/tween.zig");

pub const Part = enum {
    root,
    /// 上方一行（单位与图例）
    header,
    unit,
    unit_end,
    legend,
    legend_item,
    /// 代表系列颜色的小方块（图例、提示框）
    swatch,
    legend_label,
    plot,
    /// 没有数据时绘图区里居中的那一层
    state,
    tooltip,
    tooltip_title,
    tooltip_row,
    tooltip_label,
    tooltip_value,
    pub const component = "chart";
};

pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .sm, .width = .fill, .min_width = .none }, .text = .{ .size = .sm }, .a11y = .{ .role = .group } },
        .header = .{ .layout = .{ .direction = .row, .align_items = .center, .justify = .between, .gap = .md }, .raw = .{ .min_height_em = 1.5 } },
        .unit = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs } },
        .unit_end = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs } },
        .legend = .{ .layout = .{ .direction = .row, .wrap = .on, .justify = .end, .gap = .md, .row_gap = .xs, .push_end = .on } },
        // 图例项：可以点（切换系列），焦点环和按钮一样
        .legend_item = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .xs },
            .look = .{ .foreground = .text_muted, .radius = .{ .all = .sm } },
            .text = .{ .size = .xs, .wrap = .off },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .states = .{ .hover = .{ .foreground = .text }, .focus = .{ .ring = .accent } },
            .a11y = .{ .role = .button },
        },
        .swatch = .{ .layout = .{ .shrink = .off }, .look = .{ .radius = .{ .all = .sm } }, .a11y = .{ .hidden = .on }, .raw = .{ .width_em = 0.625, .height_em = 0.625 } },
        .legend_label = .{},
        .plot = .{ .layout = .{ .direction = .column, .min_width = .none, .width = .fill } },
        .state = .{ .layout = .{ .grow = .on, .align_items = .center, .justify = .center } },
        .tooltip = .{
            .layout = .{ .position = .absolute, .direction = .column, .gap = .xs, .padding = .{ .y = .sm, .x = .md } },
            .look = .{ .background = .surface_raised, .foreground = .text, .border = .{ .width = .xxs, .color = .border_muted }, .radius = .{ .all = .md }, .shadow = .md },
            .text = .{ .size = .xs, .wrap = .off },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
            .raw = .{ .left_pct = 0, .top_pct = 0 },
        },
        .tooltip_title = .{ .text = .{ .weight = .medium } },
        .tooltip_row = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm } },
        .tooltip_label = .{ .layout = .{ .grow = .on }, .look = .{ .foreground = .text_muted } },
        .tooltip_value = .{ .layout = .{ .margin = .{ .left = .lg } }, .text = .{ .tabular = .on, .weight = .medium } },
    },
};

const Self = @This();

/// 图里文字（刻度、标注）的字号：主题的 xs
pub const text_px: f32 = 12;

/// 估算文字的宽度（逻辑像素）：中日韩文字、全角符号按一个字号宽，其余按 0.6 个字号宽，宁宽勿窄
///（同对面 estimateTextWidth：画之前就要知道留多少边距、类目刻度隔几个写一个）
pub fn textWidth(s: []const u8, px: f32) f32 {
    var w: f32 = 0;
    var it = std.unicode.Utf8Iterator{ .bytes = s, .i = 0 };
    while (it.nextCodepoint()) |cp| w += if (wide(cp)) px else px * 0.6;
    return w;
}

fn wide(cp: u21) bool {
    return (cp >= 0x1100 and cp <= 0x115F) or (cp >= 0x2E80 and cp <= 0xA4CF) or (cp >= 0xAC00 and cp <= 0xD7A3) or
        (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFE30 and cp <= 0xFE4F) or (cp >= 0xFF00 and cp <= 0xFF60) or (cp >= 0xFFE0 and cp <= 0xFFE6);
}

/// 文字超过 max 时截短并加省略号；放得下时原样返回（结果在 a 里）
pub fn truncate(a: std.mem.Allocator, s: []const u8, max: f32, px: f32) []const u8 {
    if (textWidth(s, px) <= max) return s;
    const room = max - px;
    var w: f32 = 0;
    var it = std.unicode.Utf8Iterator{ .bytes = s, .i = 0 };
    var end: usize = 0;
    while (it.nextCodepoint()) |cp| {
        w += if (wide(cp)) px else px * 0.6;
        if (w > room) break;
        end = it.i;
    }
    return std.mem.concat(a, u8, &.{ s[0..end], "…" }) catch s;
}

/// 系列的颜色：主题 token（色板 chart1～chart8、语义色）或任意 0xRRGGBBAA
pub const Paint = union(enum) {
    token: ui.Color,
    rgba: u32,

    /// 系列没写颜色时按位置取色板，多于 8 个循环（同对面 resolveColor）
    pub fn resolve(token: ?ui.Color, rgba: ?u32, index: usize) Paint {
        if (rgba) |c| return .{ .rgba = c };
        if (token) |t| return .{ .token = t };
        return .{ .token = palette[index % palette.len] };
    }

    /// 画成路径（线、面积、点）的颜色
    pub fn shape(p: Paint, opacity: f32) ui.Shape.Paint {
        return switch (p) {
            .token => |t| .{ .color = t, .opacity = opacity },
            .rgba => |c| .{ .rgba = c, .opacity = opacity },
        };
    }

    /// 画成底色的属性
    pub fn fill(p: Paint) ui.KitDiv {
        return switch (p) {
            .token => |t| .{ .look = .{ .background = t } },
            .rgba => |c| .{ .raw = .{ .background_rgba = c } },
        };
    }
};

pub const palette = [_]ui.Color{ .chart1, .chart2, .chart3, .chart4, .chart5, .chart6, .chart7, .chart8 };

/// 图例里的一项；opacity 是色块的不透明度（时间条图的计划轨道是系列色的 30%）
pub const LegendItem = struct { label: []const u8, paint: Paint, opacity: f32 = 1 };

/// 提示框的一行：名字、色块（null 时透明占位，各行的名字对齐）、格式化好的数值
pub const TipRow = struct { label: []const u8, paint: ?Paint, value: []const u8 };

/// 提示框淡出的时长（秒，同对面 durations.sm）
const tip_fade: f32 = 0.12;

/// 跨帧：上一次显示的提示框（位置、标题和各行复制在 buf 里），这一帧显示了没有，消失的时刻
const TipState = struct {
    buf: std.ArrayList(u8) = .empty,
    rows: std.ArrayList(Saved) = .empty,
    title: [2]usize = .{ 0, 0 },
    x: f32 = 0,
    y: f32 = 0,
    width: f32 = 0,
    has: bool = false,
    shown: bool = false,
    gone_at: ?f64 = null,
    /// 显示中换位置时滑过去（同对面 transform 的 120 ms 过渡）
    left: tween.State = .{},
    top: tween.State = .{},
    /// 上一帧放在指针左侧
    flipped: bool = false,

    const Saved = struct { label: [2]usize, value: [2]usize, paint: ?Paint };

    pub fn deinit(s: *TipState, gpa: std.mem.Allocator) void {
        s.buf.deinit(gpa);
        s.rows.deinit(gpa);
    }

    fn put(s: *TipState, gpa: std.mem.Allocator, words: []const u8) [2]usize {
        const at = s.buf.items.len;
        s.buf.appendSlice(gpa, words) catch @panic("OOM");
        return .{ at, s.buf.items.len };
    }

    fn get(s: *const TipState, r: [2]usize) []const u8 {
        return s.buf.items[r[0]..r[1]];
    }
};

pub const Options = struct {
    /// 单位：显示在左上方
    unit: ?[]const u8 = null,
    /// 第二数值轴的单位：显示在右上方
    unit_end: ?[]const u8 = null,
    /// 图例的各项；空时不显示图例
    legend: []const LegendItem = &.{},
    /// 图例里隐藏着的项（第 i 位是第 i 项）；点图例时改它
    hidden: *u64,
    /// 绘图区的高度（逻辑像素）
    height_px: f32 = 240,
    loading: bool = false,
    /// 没有数据：绘图区显示空状态
    empty: bool = false,
    empty_text: ?[]const u8 = null,
    /// 上方一行的结束边放导出菜单（图片 / 数据）；点了哪一项在 Frame.export_action 里，图表自己生成内容、请宿主存
    exportable: bool = false,
    /// 导出菜单里有没有“导出图片”（用普通节点画的都能截；留着给以后导不出图片的图表）
    export_image: bool = true,
};

/// 导出菜单里点了哪一项
pub const ExportAction = enum { image, data };

/// 打开着的图表外层：`defer f.end()`；state 是 plot 时绘图区开着，里面用绝对定位的节点画；loading 时画骨架
pub const Frame = struct {
    g: *Gui,
    el: ui.El(Self),
    plot: ui.El(Self),
    state: enum { plot, loading, empty },
    tip: *TipState,
    /// 绘图区已经关上（开了下方的 footer）
    plot_closed: bool = false,
    /// 这一帧在导出菜单里点了哪一项
    export_action: ?ExportAction = null,

    /// 跟着指针的提示框：x、y 是指针在绘图区里的位置（逻辑像素），width 是绘图区的宽；放在指针右侧，过了一半放左侧。
    /// 哪一帧不再调它，提示框就保留这次的内容淡出
    pub fn tooltip(f: Frame, x: f32, y: f32, width: f32, title: []const u8, rows: []const TipRow) void {
        const gpa = f.g.core.gpa;
        const s = f.tip;
        // 新出现（不是从另一个位置换过来）：直接在指针旁边，不滑
        if (!s.has) {
            s.left = .{};
            s.top = .{};
        }
        s.buf.clearRetainingCapacity();
        s.rows.clearRetainingCapacity();
        s.title = s.put(gpa, title);
        for (rows) |r| s.rows.append(gpa, .{ .label = s.put(gpa, r.label), .value = s.put(gpa, r.value), .paint = r.paint }) catch @panic("OOM");
        s.x = x;
        s.y = y;
        s.width = width;
        s.has = true;
        s.shown = true;
        s.gone_at = null;
        f.drawTip(null);
    }

    /// 按 TipState 里存的内容画提示框；opacity 是淡出中的不透明度
    fn drawTip(f: Frame, opacity: ?f32) void {
        const g = f.g;
        const s = f.tip;
        const flip = s.x > s.width / 2;
        if (flip != s.flipped) {
            s.left = .{};
            s.top = .{};
            s.flipped = flip;
        }
        const left: f32 = @floatCast(tween.step(g, &s.left, @round(if (flip) s.x - 14 else s.x + 14), .{ .duration = tip_fade }));
        const top: f32 = @floatCast(tween.step(g, &s.top, @round(s.y), .{ .duration = tip_fade }));
        _ = g.core.key(0x7001);
        const box = f.el.childWith(.tooltip, "", &.{ .raw = .{ .translate_px = .{ @round(left), @round(top) }, .translate_pct = .{ if (flip) -100 else 0, -50 }, .opacity = opacity } });
        defer box.close();
        const title = s.get(s.title);
        if (title.len > 0) box.leaf(.tooltip_title, title);
        for (s.rows.items, 0..) |r, k| {
            _ = g.core.key(0x7002_0000 + @as(u64, k));
            const row = f.el.child(.tooltip_row, "");
            defer row.close();
            var sw: ui.KitDiv = if (r.paint) |p| p.fill() else .{ .look = .{ .background = .transparent } };
            sw.a11y.hidden = .on;
            row.leafWith(.swatch, "", &sw);
            row.leaf(.tooltip_label, s.get(r.label));
            row.leaf(.tooltip_value, s.get(r.value));
        }
    }

    /// 关上绘图区，之后写的内容在它下面（缩放的滑块，同对面 frame 的 footer）
    pub fn footer(f: *Frame) void {
        if (f.plot_closed) return;
        f.closePlot();
        f.plot_closed = true;
    }

    pub fn end(f: Frame) void {
        if (!f.plot_closed) f.closePlot();
        f.el.close();
    }

    fn closePlot(f: Frame) void {
        const s = f.tip;
        // 这一帧没显示：上一次的内容淡出，淡完丢掉（画在绘图区里，和显示时同一层）
        if (!s.shown and s.has) {
            const g = f.g;
            const now = g.input().time;
            const since = s.gone_at orelse now;
            s.gone_at = since;
            const k: f32 = if (g.core.reduced_motion) 1 else @floatCast((now - since) / tip_fade);
            if (k < 1) {
                f.drawTip(1 - ui.ease(.standard, k));
                g.core.wakeAt(since + tip_fade);
            } else {
                s.has = false;
                s.gone_at = null;
            }
        }
        s.shown = false;
        f.plot.close();
    }
};

pub fn open(g: *Gui, label: []const u8, opts: Options, o: Props) Frame {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .label = label, .busy = if (opts.loading) .on else .unset } });
    var export_action: ?ExportAction = null;
    if (opts.unit != null or opts.unit_end != null or opts.legend.len > 0 or opts.exportable) {
        _ = g.core.key(0x4EAD);
        const header = el.child(.header, "");
        defer header.close();
        if (opts.unit) |u| header.leaf(.unit, u);
        if (opts.legend.len > 0) {
            const legend = el.child(.legend, "");
            defer legend.close();
            const in = g.input();
            for (opts.legend, 0..) |item, k| {
                const bit = @as(u64, 1) << @intCast(@min(k, 63));
                const off = opts.hidden.* & bit != 0;
                _ = g.core.key(0x1E9_0000 + @as(u64, k));
                const it = el.childWith(.legend_item, item.label, &.{ .a11y = .{ .checked = if (off) .no else .yes } });
                defer it.close();
                if (in.clicked != 0 and in.clicked == it.id()) opts.hidden.* ^= bit;
                // 隐藏的系列：色块变空心（系列色的描边）
                var sw = item.paint.fill();
                if (item.opacity < 1) sw.raw.opacity = item.opacity;
                if (off) sw = switch (item.paint) {
                    .token => |t| .{ .look = .{ .border = .{ .width = .sm, .color = t } } },
                    .rgba => |c| .{ .look = .{ .border = .{ .width = .sm } }, .raw = .{ .border_rgba = c } },
                };
                it.leafWith(.swatch, "", &sw);
                // 隐藏的系列划线（不降低不透明度：文字仍要满足对比度）
                it.leafWith(.legend_label, item.label, if (off) &.{ .look = .{ .decoration = .strikethrough } } else null);
            }
        }
        if (opts.unit_end) |u| header.leaf(.unit_end, u);
        // 导出：结束边一个下载图标按钮（ghost、neutral、sm），菜单里是图片和数据（同对面 exportMenu）
        if (opts.exportable) {
            _ = g.core.key(0xE5B0);
            const r = g.iconButton(g.t(.chart_export), &kit.lucide.download, .{ .size = .sm, .variant = .ghost, .tone = .neutral });
            if (g.menu(r, .{})) |menu| {
                defer menu.end();
                if (opts.export_image and menu.item(g.t(.chart_export_image), .{ .icon = &kit.lucide.image_down })) export_action = .image;
                if (menu.item(g.t(.chart_export_data), .{ .icon = &kit.lucide.file_spreadsheet })) export_action = .data;
            }
        }
    }
    _ = g.core.key(0x9107);
    const plot = el.childWith(.plot, "", &.{ .raw = .{ .height_px = opts.height_px } });
    const state: @FieldType(Frame, "state") = if (opts.loading) .loading else if (opts.empty) .empty else .plot;
    if (state == .empty) {
        _ = g.core.key(0x57A7);
        const st = el.child(.state, "");
        g.empty(.{ .size = .sm, .title = opts.empty_text orelse g.t(.chart_empty) }).end();
        st.close();
    }
    const tip = g.state(TipState, el.id() ^ 0x7177_0000, .{});
    return .{ .g = g, .el = el, .plot = plot, .state = state, .tip = tip, .export_action = export_action };
}

test "图表：文字宽度估算（中文一个字号、其余 0.6）与截短；系列没写颜色时按位置取色板" {
    try std.testing.expectApproxEqAbs(@as(f32, 72), textWidth("华东区 2026", 12), 0.01);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("很长很长…", truncate(arena.allocator(), "很长很长的类目名", 60, 12));
    try std.testing.expectEqual(Paint{ .token = .chart2 }, Paint.resolve(null, null, 9));
    try std.testing.expectEqual(Paint{ .rgba = 0xff0000ff }, Paint.resolve(.chart3, 0xff0000ff, 0));
}
