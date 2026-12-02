//! 比例条按各段的数量分配横向空间。零值保留在图例和读屏名称里，只有有限的正值占轨道。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const dot = @import("../base/status_dot.zig");

pub const Part = enum {
    root,
    bar,
    segment,
    legend,
    legend_item,
    dot,
    label,
    value,
    extra,
    pub const component = "proportion_bar";
};
pub const Size = enum { sm, md };
pub const Look = struct { size: Size = .md };
pub const Own = struct { size: ?Size = null, legend: ?bool = null };
pub const docs = .{
    .size = "横条高度，sm 为 8、md 为 12 个逻辑像素",
    .legend = "在条形图下显示各段的颜色、名称与数量，默认显示",
};
pub const sub = .{ .dot = dot };
pub const managed = .{ .bar = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

pub const Segment = struct {
    /// 同一组中的稳定标识，显示名称可重复。
    key: []const u8,
    label: []const u8,
    value: f64,
    tone: ?dot.Tone = null,
    color: ?u32 = null,
    /// 图例中的文字，读屏的构成摘要仍用原始数量。
    value_text: ?[]const u8 = null,
    extra: ?[]const u8 = null,
    segment_style: ?*const ui.KitDiv = null,
    legend_style: ?*const ui.KitDiv = null,
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .sm, .min_width = .none } },
        .bar = .{ .layout = .{ .direction = .row, .overflow = .clip, .shrink = .off }, .raw = .{ .gap_px = 2 }, .look = .{ .radius = .{ .all = .full } }, .a11y = .{ .role = .image } },
        .segment = .{ .layout = .{ .min_width = .none }, .a11y = .{ .hidden = .on } },
        .legend = .{ .layout = .{ .direction = .row, .wrap = .on, .gap = .lg, .row_gap = .xs }, .text = .{ .size = .sm }, .a11y = .{ .role = .list } },
        .legend_item = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm }, .a11y = .{ .role = .listitem } },
        .value = .{ .text = .{ .weight = .semibold, .tabular = .on } },
        .extra = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs } },
    },
    .variants = .{ .size = .{ .sm = .{ .bar = .{ .raw = .{ .height_px = 8 } } }, .md = .{ .bar = .{ .raw = .{ .height_px = 12 } } } } },
};

const colors = [_]dot.Tone{ .accent, .info, .success, .warning, .danger, .neutral };

pub fn proportionBar(g: *kit.Gui, label: []const u8, segments: []const Segment, o: Props) void {
    proportionBarWith(g, label, segments, o, .{});
}

/// 自定义图例内容。renderer 可提供公开方法 value(g, segment) 在数量部件内绘制，extra(g, segment) 在图例项末尾添加内容。
pub fn proportionBarWith(g: *kit.Gui, label: []const u8, segments: []const Segment, o: Props, renderer: anytype) void {
    const Renderer = switch (@typeInfo(@TypeOf(renderer))) {
        .pointer => |p| p.child,
        else => @TypeOf(renderer),
    };
    var m = g.resolve(@This(), o);
    const name = m.a11y.label orelse label;
    m.a11y.label = null;
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    const arena = g.core.arena();
    var summary: std.Io.Writer.Allocating = .init(arena);
    summary.writer.writeAll(name) catch @panic("OOM");
    var largest: f64 = 0;
    for (segments, 0..) |s, i| {
        if (i > 0 or name.len > 0) summary.writer.writeAll(g.t(if (i == 0) .chart_label_separator else .chart_item_separator)) catch @panic("OOM");
        summary.writer.print("{s} {s}", .{ s.label, number(g, s.value) }) catch @panic("OOM");
        if (std.math.isFinite(s.value)) largest = @max(largest, s.value);
    }
    {
        _ = g.key(1);
        const bar = el.childWith(.bar, "", &.{ .a11y = .{ .label = summary.written() } });
        defer bar.close();
        for (segments, 0..) |s, i| {
            if (!std.math.isFinite(s.value) or s.value <= 0) continue;
            const tone = s.tone orelse colors[i % colors.len];
            // 先按最大值归一化，避免极大的数溢出 f32，分数构成也能占满扣去间距后的宽度。
            var style: ui.KitDiv = .{ .raw = .{ .grow = @floatCast(s.value / largest), .background_rgba = s.color }, .look = .{ .background = tone.fill() } };
            if (s.segment_style) |patch| ui.apply(&style, patch.*);
            _ = g.key(s.key);
            bar.leafWith(.segment, "", &style);
        }
    }
    if (!(m.legend orelse true)) return;
    _ = g.key(2);
    const legend = el.child(.legend, "");
    defer legend.close();
    for (segments, 0..) |s, i| {
        _ = g.key(s.key);
        const item = legend.childWith(.legend_item, "", s.legend_style);
        defer item.close();
        g.statusDot(item.sub(.dot, .{ .size = .md, .tone = s.tone orelse colors[i % colors.len], .color = s.color }));
        item.leaf(.label, s.label);
        if (comptime @hasDecl(Renderer, "value")) {
            const value = item.child(.value, "");
            defer value.close();
            renderer.value(g, s);
        } else item.leaf(.value, s.value_text orelse number(g, s.value));
        if (comptime @hasDecl(Renderer, "extra")) {
            renderer.extra(g, s);
        } else if (s.extra) |extra| item.leaf(.extra, extra);
    }
}

fn number(g: *kit.Gui, v: f64) []const u8 {
    return if (std.math.isFinite(v)) g.fmt("{d}", .{v}) else "—";
}

test "比例条：间距之外按数量分宽，读屏包含零值，切换图例与重排时按键保留身份" {
    const Demo = struct {
        rows: [3]Segment = .{
            .{ .key = "a", .label = "已确认", .value = 0.25, .tone = .success, .value_text = "四分之一" },
            .{ .key = "b", .label = "暂缓", .value = 0 },
            .{ .key = "c", .label = "待定", .value = 0.75, .color = 0x3e63ddff, .extra = "等回复" },
        },
        show: bool = true,
        fn build(g: *kit.Gui, d: *@This()) void {
            g.proportionBar("工单池", &d.rows, .{ .legend = d.show, .raw = .{ .width_px = 202 } });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 300, .height = 100 });
    try h.frame();
    const t = std.testing;
    const bar = try h.get(.{ .role = .image });
    try t.expectEqualStrings("工单池：已确认 0.25，暂缓 0，待定 0.75", bar.node.props.a11y.label.?);
    try t.expectEqual(@as(f32, 12), bar.box.h);
    const segments = try h.all(.{ .part = "segment" });
    try t.expectEqual(2, segments.len);
    try t.expectEqual(@as(f32, 50), segments[0].box.w);
    try t.expectEqual(@as(f32, 150), segments[1].box.w);
    try t.expectEqual(@as(f32, 2), segments[1].box.x - (segments[0].box.x + segments[0].box.w));
    try t.expectEqual(ui.Color.success, segments[0].node.props.look.background);
    try t.expectEqual(@as(?u32, 0x3e63ddff), segments[1].node.props.raw.background_rgba);
    try t.expectEqual(3, (try h.all(.{ .role = .listitem })).len);
    _ = try h.get(.{ .part = "value", .text = "四分之一" });
    _ = try h.get(.{ .part = "extra", .text = "等回复" });
    const first_id = segments[0].id();
    const last_id = segments[1].id();
    std.mem.swap(Segment, &d.rows[0], &d.rows[2]);
    d.show = false;
    try h.frame();
    try t.expect(h.find(.{ .role = .list }) == null);
    try t.expectEqual(last_id, (try h.get(.{ .part = "segment" })).id());
    try t.expectEqual(first_id, (try h.get(.{ .part = "segment", .nth = 1 })).id());
    d.rows[0].value = std.math.floatMax(f64);
    d.rows[2].value = std.math.floatMax(f64);
    try h.frame();
    try t.expectEqual(@as(f32, 100), (try h.get(.{ .part = "segment" })).box.w);
    d.rows[0].value = -1;
    d.rows[2].value = std.math.nan(f64);
    try h.frame();
    try t.expect(h.find(.{ .part = "segment" }) == null);
    try t.expectEqualStrings("工单池：待定 -1，暂缓 0，已确认 —", (try h.get(.{ .part = "bar" })).node.props.a11y.label.?);
}

test "比例条：窄视口图例换行，自定义数量与附注不替换读屏摘要" {
    const Demo = struct {
        pub fn value(_: @This(), g: *kit.Gui, s: Segment) void {
            _ = g.text(g.fmt("{d} GB", .{s.value}), .{});
        }
        pub fn extra(_: @This(), g: *kit.Gui, s: Segment) void {
            if (s.value == 0) _ = g.small("未分配", .{});
        }
        fn build(g: *kit.Gui, d: @This()) void {
            g.proportionBarWith("预算", &.{ .{ .key = "a", .label = "纹理", .value = 4 }, .{ .key = "b", .label = "设备缓存", .value = 0 } }, .{ .size = .sm, .raw = .{ .width_px = 100 } }, d);
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(kit.Gui, Demo).init(&g, .{}, Demo.build, .{});
    try h.frame();
    const bar = try h.get(.{ .part = "bar" });
    try std.testing.expectEqualStrings("预算：纹理 4，设备缓存 0", bar.node.props.a11y.label.?);
    try std.testing.expectEqual(@as(f32, 8), bar.box.h);
    const items = try h.all(.{ .role = .listitem });
    try std.testing.expect(items[1].box.y > items[0].box.y);
    _ = try h.get(.{ .text = "4 GB" });
    _ = try h.get(.{ .text = "未分配" });
}
