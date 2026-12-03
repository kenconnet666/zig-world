//! 统计数值：指标名、数值与单位、可选的图标与环比变化。仪表盘顶部的一排卡片、详情页的关键指标。
//! 只是内容，放进 Card、Grid 里组合。对照 vue-tsx-pro display/data/Stat、StatGroup。
//!
//!   g.stat("实际销售额", .{ .value = 910.36, .unit = "万元", .icon = &kit.lucide.wallet, .change = 0.123, .change_label = "较上月" }).end();
//!   var s = g.stat("测算销售", .{ .value = a, .unit = "万元" });
//!   defer s.end();
//!   s.body();    _ = g.progress(.{ .value = 81 });                    数值下面占满整宽的补充内容
//!   s.footer();  _ = g.small("年度目标 2,000 万元", .{});          底栏：上方一条分隔线，放两项时分别靠两端
//!
//! 排版同对面：第一行是图标与指标名（次要色、小一号）、结束边是变化量（窄时换到下一行）；第二行是数值（xxl 粗体、等宽）和单位
//!（xs 次要色）；再下面是说明、补充内容、底栏。数值变化时滚动（AnimatedNumber）；变化量按正负着色并带箭头，
//! invert_change 时下降是好事。loading 时数值与变化量换成扫光的骨架（很快完成不闪），指标名照常显示。
//! 一排几个指标用 statGroup：按宽度换行，同一行里指标之间一条竖线。读屏按“名称、数值”念（整块是一组）。
//!
//! 和 vue-tsx-pro 的不同：数值是 f64（或 value_text 原样显示）；格式展开成 decimals / min_decimals / percent / scale；
//! 变化量默认百分比一位小数，change_absolute 时是带符号的数；补充内容和底栏是作用域上开的段。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const animated = @import("animated_number.zig");
const icon_mod = @import("../base/icon.zig");
const skeleton = @import("../feedback/skeleton.zig");
const tween = @import("../motion/tween.zig");
const delayed_loading = @import("../motion/delayed_loading.zig");

pub const Part = enum {
    root,
    label,
    icon,
    icon_glyph,
    label_text,
    value,
    number,
    unit,
    change,
    change_icon,
    change_label,
    description,
    body,
    footer,
    pub const component = "stat";
};

pub const Tone = enum { inherit, neutral, muted, accent, danger, success, warning, info };
pub const Look = struct { tone: Tone = .inherit };

pub const Own = struct {
    /// 数值（变化时滚动）
    value: ?f64 = null,
    /// 文字数值，原样显示（“—”、“98.5%”）；写了就不用 value
    value_text: ?[]const u8 = null,
    /// 最多几位小数
    decimals: ?u8 = null,
    /// 至少几位小数
    min_decimals: ?u8 = null,
    /// 按百分比显示
    percent: ?bool = null,
    /// 缩放：值以元给出、按万元显示时写 10000 并配 unit = "万元"
    scale: ?f64 = null,
    /// 单位，跟在数值后面、字号小一档
    unit: ?[]const u8 = null,
    /// 指标名前面的图标（装饰）
    icon: ?*const ui.Vector = null,
    /// 数值的色调：超时、缺漏这类要引起注意的数用 danger、warning
    tone: ?Tone = null,
    /// 变化量（环比、同比）：正数向上、负数向下；默认按百分比显示（0.12 → +12%）
    change: ?f64 = null,
    /// 变化量是绝对数：显示成带符号的数（+58）
    change_absolute: ?bool = null,
    /// 变化量后面的说明，如“较上月”
    change_label: ?[]const u8 = null,
    /// 下降是好事（成本、耗时、故障数）：下降显示成功色、上升显示危险色
    invert_change: ?bool = null,
    /// 数值下面的补充说明（一行小字）
    description: ?[]const u8 = null,
    /// 加载中：数值与变化量换成扫光的骨架
    loading: ?bool = null,
};

pub const docs = .{
    .value = "数值（变化时滚动）",
    .value_text = "文字数值，原样显示（“—”、“98.5%”）",
    .decimals = "最多几位小数",
    .min_decimals = "至少几位小数",
    .percent = "按百分比显示",
    .scale = "缩放：值以元给出、按万元显示时写 10000 并配 unit = “万元”",
    .unit = "单位，跟在数值后面、字号小一档",
    .icon = "指标名前面的图标（装饰，对读屏隐藏）",
    .tone = "数值的色调；不写时是正文色",
    .change = "变化量：正数向上、负数向下；默认按百分比显示",
    .change_absolute = "变化量是绝对数：显示成带符号的数",
    .change_label = "变化量后面的说明，如“较上月”",
    .invert_change = "下降是好事：下降显示成功色、上升显示危险色",
    .description = "数值下面的补充说明",
    .loading = "加载中：数值与变化量换成扫光的骨架",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .busy } } };
pub const Props = ui.PropsOf(@This());

fn toneOf(t: Tone) ui.Color {
    return switch (t) {
        .inherit, .neutral => .text,
        .muted => .text_muted,
        .accent => .accent_text,
        .danger => .danger_text,
        .success => .success_text,
        .warning => .warning_text,
        .info => .info_text,
    };
}

const full_row: ui.KitDiv = .{ .layout = .{ .width = .fill } };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 可换行的一行：第一行指标名与变化量，其余各占一整行（卡片窄时变化量换到下一行）
        .root = .{ .layout = .{ .direction = .row, .wrap = .on, .align_items = .center, .gap = .sm, .row_gap = .xs, .min_width = .none }, .a11y = .{ .role = .group } },
        .label = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .grow = .on, .min_width = .none }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        .icon = .{ .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off }, .look = .{ .background = .accent_soft, .foreground = .accent_text, .radius = .{ .all = .md } }, .a11y = .{ .hidden = .on }, .raw = .{ .width_em = 1.75, .height_em = 1.75 } },
        .icon_glyph = icon_mod.box,
        .value = .{ .layout = .{ .direction = .row, .align_items = .baseline, .wrap = .on, .gap = .xs, .width = .fill } },
        .number = .{ .text = .{ .size = .xxl, .weight = .bold, .line_height = .tight, .tabular = .on }, .look = .{ .foreground = .text } },
        .unit = .{ .text = .{ .size = .xs }, .look = .{ .foreground = .text_muted } },
        .change = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs }, .text = .{ .size = .xs, .wrap = .off } },
        .change_icon = icon_mod.box,
        .change_label = .{ .look = .{ .foreground = .text_muted } },
        .description = .{ .layout = .{ .width = .fill }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs } },
        .body = .{ .layout = .{ .direction = .column, .width = .fill, .min_width = .none } },
        // 底栏：两项时分别靠两端，多了换行
        .footer = .{
            .layout = .{ .direction = .row, .wrap = .on, .align_items = .baseline, .justify = .between, .gap = .md, .row_gap = .xs, .width = .fill, .margin = .{ .top = .xs }, .padding = .{ .top = .sm } },
            .look = .{ .foreground = .text_muted, .border = .{ .width = .xxs, .color = .border_muted, .sides = .top } },
            .text = .{ .size = .xs },
        },
    },
    .variants = .{ .tone = .{
        .inherit = .{},
        .neutral = .{},
        .muted = .{ .number = .{ .look = .{ .foreground = .text_muted } } },
        .accent = .{ .number = .{ .look = .{ .foreground = .accent_text } } },
        .danger = .{ .number = .{ .look = .{ .foreground = .danger_text } } },
        .success = .{ .number = .{ .look = .{ .foreground = .success_text } } },
        .warning = .{ .number = .{ .look = .{ .foreground = .warning_text } } },
        .info = .{ .number = .{ .look = .{ .foreground = .info_text } } },
    } },
};

const Self = @This();

/// 在 statGroup 里：指标之间画竖线
pub const InGroup = struct {};

/// 打开着的统计数值：`defer s.end()`（不加内容时直接 `.end()`）
pub const Stat = struct {
    el: ui.El(Self),
    section: ?ui.El(Self) = null,

    /// 数值下面占满整宽的补充内容（进度条、迷你图）：接下来建的都放进去
    pub fn body(s: *Stat) void {
        if (s.section) |sec| sec.close();
        s.section = s.el.child(.body, "");
    }

    /// 底栏：上方一条分隔线，放两项时分别靠两端
    pub fn footer(s: *Stat) void {
        if (s.section) |sec| sec.close();
        s.section = s.el.child(.footer, "");
    }

    pub fn end(s: Stat) void {
        if (s.section) |sec| sec.close();
        s.el.close();
    }
};

pub fn stat(g: *Gui, label: []const u8, o: Props) Stat {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const a = g.core.arena();
    const loading = m.loading orelse false;
    const fmt_opts = .{ .decimals = m.decimals, .min_decimals = m.min_decimals, .percent = m.percent, .scale = m.scale, .signed = @as(?bool, null) };
    const value_text = m.value_text orelse if (m.value) |v| animated.format(a, v, fmt_opts) else "—";
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    const skel = delayed_loading.shown(g, el.id(), loading);
    // 出现过骨架之后，换回数值时淡入（同对面 shimmerStyles.reveal）
    const fade = tween.reveal(g, g.state(tween.Reveal, el.id() ^ 0x2E7E_0000, .{}), skel);
    el.patchRoot(&.{ .a11y = .{
        .label = std.mem.concat(a, u8, &.{ label, "：", value_text, m.unit orelse "" }) catch label,
        .busy = if (loading) .on else .unset,
    } });
    // 在一组里：起始边一条竖线，往回叠一条线的位置（每行第一个的线被组裁掉）
    if (g.core.inject(InGroup) != null) el.patchRoot(&.{
        .layout = .{ .padding = .{ .x = .md } },
        .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .left } },
        .raw = .{ .margin_px = .{ 0, 0, 0, -1 } },
    });
    {
        const l = el.child(.label, "");
        defer l.close();
        if (m.icon) |v| {
            const ic = el.child(.icon, "");
            defer ic.close();
            ic.vectorLeaf(.icon_glyph, v, null);
        }
        l.leaf(.label_text, label);
    }
    if (m.change) |c| {
        const ch = el.child(.change, "");
        defer ch.close();
        if (fade) |op| ch.patchRoot(&.{ .raw = .{ .opacity = op } });
        if (skel) {
            g.skeleton(.{ .shape = .none, .raw = .{ .width_em = 6, .height_em = 1.5 } });
        } else {
            const up = c > 0;
            const improved = if (m.invert_change orelse false) c < 0 else up;
            const color: ui.Color = if (c == 0) .text_muted else if (improved) .success_text else .danger_text;
            const tone_patch: ui.KitDiv = .{ .look = .{ .foreground = color } };
            if (c != 0) ch.vectorLeaf(.change_icon, if (up) &kit.lucide.trending_up else &kit.lucide.trending_down, &tone_patch);
            const absolute = m.change_absolute orelse false;
            _ = animated.animatedNumber(g, c, .{ .percent = !absolute, .decimals = if (absolute) 0 else 1, .signed = true, .look = .{ .foreground = color } });
            if (m.change_label) |cl| ch.leaf(.change_label, cl);
        }
    }
    {
        const v = el.child(.value, "");
        defer v.close();
        if (fade) |op| v.patchRoot(&.{ .raw = .{ .opacity = op } });
        if (skel) {
            g.skeleton(.{ .shape = .none, .text = .{ .size = .xxl }, .raw = .{ .width_em = 4, .height_em = 1.25 } });
        } else if (m.value_text) |txt| {
            v.leaf(.number, txt);
        } else if (m.value) |val| {
            _ = animated.animatedNumber(g, val, .{
                .decimals = m.decimals,
                .min_decimals = m.min_decimals,
                .percent = m.percent,
                .scale = m.scale,
                .text = .{ .size = .xxl, .weight = .bold, .line_height = .tight },
                .look = .{ .foreground = toneOf(look.tone) },
            });
        }
        if (m.unit) |u| if (!skel) v.leaf(.unit, u);
    }
    if (m.description) |d| el.leaf(.description, d);
    return .{ .el = el };
}

/// 一排指标：按宽度换行（每个至少 min_item，默认 9rem），同一行里指标之间一条竖线
pub fn statGroup(g: *Gui, o: kit.grid.Props) ui.Scope(kit.grid) {
    var p = o;
    if (p.layout.min_item == .unset) p.layout.min_item = .item_sm;
    if (p.layout.row_gap == .unset) p.layout.row_gap = .md;
    if (p.layout.gap == .unset) p.layout.gap = .none;
    p.layout.overflow = .clip;
    const s = g.grid(p);
    g.provide(InGroup, .{});
    return s;
}

// ───────────── 测试 ─────────────

test "统计数值：指标名在上、数值在下；变化量在指标名那一行、按正负着色（invert 反过来）；读屏是“名称：数值单位”；loading 换骨架；一组里有竖线" {
    const D = struct {
        loading: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md }, .raw = .{ .width_px = 300 } });
            defer col.end();
            g.stat("订单数", .{ .value = 1284, .change = 0.123, .change_label = "较上月" }).end();
            g.stat("响应时间", .{ .value = 212, .unit = "ms", .change = -0.18, .invert_change = true, .loading = d.loading }).end();
            const grp = g.statGroup(.{});
            defer grp.end();
            g.stat("超时", .{ .value = 10, .tone = .danger }).end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 600 });
    const t = std.testing;
    try h.frame();
    const root = try h.get(.{ .component = "stat", .part = "root", .text = "订单数" });
    try t.expectEqualStrings("订单数：1,284", root.node.props.a11y.label.?);
    const label = try h.get(.{ .component = "stat", .part = "label_text", .text = "订单数" });
    const number = try h.get(.{ .component = "animated_number", .part = "value", .text = "1,284" });
    try t.expect(number.box.y > label.box.y + label.box.h - 1);
    const change = try h.get(.{ .component = "animated_number", .part = "value", .text = "+12.3%" });
    try t.expectApproxEqAbs(label.box.y + label.box.h / 2, change.box.y + change.box.h / 2, 3);
    try t.expect(change.box.x > label.box.x + label.box.w);
    // 下降是好事：成功色
    const better = try h.get(.{ .component = "animated_number", .part = "root", .text = "-18%" });
    try t.expectEqual(ui.Color.success_text, better.node.props.look.foreground);
    // 一组里：起始边竖线；tone 数值变色
    const in_group = try h.get(.{ .component = "stat", .part = "root", .text = "超时" });
    try t.expectEqual(ui.Sides.left, in_group.node.props.look.border.sides);
    try t.expectEqual(ui.Color.danger_text, (try h.get(.{ .component = "animated_number", .part = "root", .text = "10" })).node.props.look.foreground);
    // 加载中：过了延迟换成骨架
    d.loading = true;
    try h.frame();
    try h.advance(0.3);
    try t.expect(h.count(.{ .component = "skeleton", .part = "root" }) >= 2);
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "animated_number", .part = "value", .text = "212" }));
    // 加载完（骨架至少显示一会儿）：换回数值时淡入，0.3 秒后完全显示
    d.loading = false;
    try h.advance(0.6);
    try h.frame();
    // 第二个指标（响应时间）是加载的那个
    const value = (try h.all(.{ .component = "stat", .part = "value" }))[1];
    try t.expect(value.node.props.raw.opacity.? < 1);
    try h.advance(0.4);
    try t.expect((try h.all(.{ .component = "stat", .part = "value" }))[1].node.props.raw.opacity == null);
}
