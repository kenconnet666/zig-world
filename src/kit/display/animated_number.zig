//! 会滚动的数字：值变化时从旧值过渡到新值（标准缓动，默认 0.3 秒），按格式显示，等宽数字不抖动。
//! 统计卡片的数值、金额、百分比、计数器。对照 vue-tsx-pro display/data/AnimatedNumber。
//!
//!   _ = g.animatedNumber(revenue, .{ .decimals = 2, .prefix = "¥" });
//!   _ = g.animatedNumber(0.123, .{ .percent = true, .decimals = 1, .trend = true });   按正负着色
//!
//! 读屏只读终值（滚动中的数字对读屏隐藏）。中间帧按终值的小数位取整（整数不会滚出一串小数）。
//! 状态按调用位置记：循环里用时先 `g.core.key(...)`。
//!
//! 和 vue-tsx-pro 的不同：值是 f64（对面还支持 bigint、Decimal）；格式展开成几个参数（小数位、百分比、缩放、带符号），
//! 不是 Intl.NumberFormat 的选项；金额的币种符号写在 prefix 里。减少动效时不跳过过渡（界面代码拿不到这个设置，记下）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const number_field = @import("../input/number_field.zig");

pub const Part = enum {
    root,
    prefix,
    value,
    suffix,
    pub const component = "animated_number";
};

pub const Tone = enum { inherit, neutral, muted, accent, danger, success, warning, info };
pub const Duration = enum { md, lg, xl };
pub const Look = struct { tone: Tone = .inherit };

pub const Own = struct {
    /// 最多几位小数（末尾的 0 去掉）；不写时数字 3 位、百分比 0 位
    decimals: ?u8 = null,
    /// 至少几位小数（金额的 2 位）
    min_decimals: ?u8 = null,
    /// 按百分比显示（0.12 → 12%）
    percent: ?bool = null,
    /// 缩放：值以元给出、按万元显示时写 10000
    scale: ?f64 = null,
    /// 正数也带符号（+12%，变化量用）
    signed: ?bool = null,
    /// 数字前的文字（¥、“较上周 ”）
    prefix: ?[]const u8 = null,
    /// 数字后的文字（“ / 5”、“人”）
    suffix: ?[]const u8 = null,
    /// 按正负着色：正数成功色、负数危险色
    trend: ?bool = null,
    /// 文字色调；给了 trend 时由正负决定
    tone: ?Tone = null,
    /// 过渡的时长档位：md 0.2 秒、lg 0.3 秒（默认）、xl 0.5 秒
    duration: ?Duration = null,
    /// 第一次出现时从这个值滚到 value；不写时直接显示 value
    from: ?f64 = null,
};

pub const docs = .{
    .decimals = "最多几位小数（末尾的 0 去掉）；不写时数字 3 位、百分比 0 位",
    .min_decimals = "至少几位小数（金额的 2 位）",
    .percent = "按百分比显示（0.12 → 12%）",
    .scale = "缩放：值以元给出、按万元显示时写 10000",
    .signed = "正数也带符号（+12%）",
    .prefix = "数字前的文字",
    .suffix = "数字后的文字",
    .trend = "按正负着色：正数成功色、负数危险色",
    .tone = "文字色调；给了 trend 时由正负决定",
    .duration = "过渡的时长：md 0.2 秒、lg 0.3 秒（默认）、xl 0.5 秒",
    .from = "第一次出现时从这个值滚到 value",
};

pub const managed = .{ .root = .{ .a11y = .{.label} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 等宽数字：滚动时宽度不跳
        .root = .{ .layout = .{ .direction = .row, .align_items = .baseline, .shrink = .off }, .text = .{ .tabular = .on, .wrap = .off } },
        .value = .{ .a11y = .{ .hidden = .on } },
        .prefix = .{ .a11y = .{ .hidden = .on } },
        .suffix = .{ .a11y = .{ .hidden = .on } },
    },
    .variants = .{ .tone = .{
        .inherit = .{},
        .neutral = .{ .root = .{ .look = .{ .foreground = .text } } },
        .muted = .{ .root = .{ .look = .{ .foreground = .text_muted } } },
        .accent = .{ .root = .{ .look = .{ .foreground = .accent_text } } },
        .danger = .{ .root = .{ .look = .{ .foreground = .danger_text } } },
        .success = .{ .root = .{ .look = .{ .foreground = .success_text } } },
        .warning = .{ .root = .{ .look = .{ .foreground = .warning_text } } },
        .info = .{ .root = .{ .look = .{ .foreground = .info_text } } },
    } },
};

/// 跨帧：过渡的起点、终点和开始的时刻
const State = struct { from: f64, to: f64, start: f64 };

/// 格式化（和滚动无关）：Stat 的变化量、读屏的终值也用
pub fn format(a: std.mem.Allocator, v: f64, o: anytype) []const u8 {
    const f: number_field.Format = .{ .decimals = o.decimals, .min_decimals = o.min_decimals orelse 0, .percent = o.percent orelse false, .scale = o.scale };
    const s = number_field.display(a, v, f);
    if ((o.signed orelse false) and v > 0) return std.fmt.allocPrint(a, "+{s}", .{s}) catch s;
    return s;
}

/// 这一帧显示的值（按调用位置记过渡）
pub fn tween(g: *Gui, value: f64, duration: f64, from: ?f64) f64 {
    const now = g.input().time;
    // 按调用位置：同一个父节点下第几个孩子（同一处的几个数字各记各的）
    const s = g.state(State, g.core.scopeId(0xA1_4E6B ^ (@as(u64, g.core.childCount()) << 32)), .{ .from = from orelse value, .to = value, .start = now });
    const k: f32 = @floatCast(std.math.clamp((now - s.start) / duration, 0, 1));
    const current = s.from + (s.to - s.from) * ui.ease(.standard, k);
    if (value != s.to) s.* = .{ .from = current, .to = value, .start = now };
    const shown = if (value != s.to or s.start == now) s.from else current;
    if (shown != value) g.core.wakeAt(now + 1.0 / 60.0);
    return shown;
}

pub fn animatedNumber(g: *Gui, value: f64, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    var look = ui.lookOf(Look, m);
    if (m.trend orelse false) look.tone = if (value > 0) .success else if (value < 0) .danger else look.tone;
    const a = g.core.arena();
    const final = format(a, value, m);
    const seconds: f64 = switch (m.duration orelse .lg) {
        .md => 0.2,
        .lg => 0.3,
        .xl => 0.5,
    };
    const shown_v = tween(g, value, seconds, m.from);
    // 中间帧按终值的小数位取整
    const places = std.math.pow(f64, 10, @floatFromInt(number_field.decimalsOf(value)));
    const shown = if (shown_v == value) final else format(a, @round(shown_v * places) / places, m);
    const el = g.open(@This(), final, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    const spoken = std.mem.concat(a, u8, &.{ m.prefix orelse "", final, m.suffix orelse "" }) catch final;
    el.patchRoot(&.{ .a11y = .{ .label = spoken } });
    if (m.prefix) |p| el.leaf(.prefix, p);
    el.leaf(.value, shown);
    if (m.suffix) |p| el.leaf(.suffix, p);
    return el.response();
}

test "会滚动的数字：值变了从旧值过渡、中间帧按终值小数位取整、走完是终值；读屏是终值；trend 按正负着色；百分比带符号" {
    const D = struct {
        v: f64 = 100,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column } });
            defer col.end();
            _ = g.animatedNumber(d.v, .{ .suffix = " 人" });
            _ = g.animatedNumber(-0.042, .{ .percent = true, .decimals = 1, .trend = true, .signed = true });
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 200 });
    const t = std.testing;
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "animated_number", .part = "value", .text = "100" }));
    d.v = 200;
    try h.frame();
    try h.advance(0.1);
    const mid = (try h.get(.{ .component = "animated_number", .part = "value" })).node.text;
    const n = try std.fmt.parseInt(u32, mid, 10);
    try t.expect(n > 100 and n < 200);
    const root = try h.get(.{ .component = "animated_number", .part = "root" });
    try t.expectEqualStrings("200 人", root.node.props.a11y.label.?);
    try h.advance(0.3);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "animated_number", .part = "value", .text = "200" }));
    const down = try h.get(.{ .component = "animated_number", .part = "value", .text = "-4.2%" });
    _ = down;
    try t.expectEqual(ui.Color.danger_text, (try h.get(.{ .component = "animated_number", .part = "root", .nth = 1 })).node.props.look.foreground);
}
