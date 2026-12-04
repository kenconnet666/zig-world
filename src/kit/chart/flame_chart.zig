//! 火焰图：一帧里 CPU / GPU 各段计时的嵌套时间条。按泳道（主线程、渲染线程、GPU 队列）分块，块里按嵌套深度一行，
//! 横轴是毫秒。没有 vue-tsx-pro 对应（自己定的形状，参照 Chrome 开发者工具的 Performance 火焰图、Tracy、PIX）。
//!
//!   const r = g.flameChart("第 1024 帧", &.{ "CPU 主线程", "GPU" }, &.{
//!       .{ .name = "Frame", .start = 0, .duration = 14.2 },
//!       .{ .name = "Update", .start = 0.1, .duration = 4.3, .depth = 1 },
//!       .{ .name = "阴影", .lane = 1, .start = 6.2, .duration = 2.8 },
//!   }, .{ .budget = 16.67 });
//!   if (r.clicked) |i| inspect(spans[i]);
//!
//! - 每段一个圆角方块，宽度是耗时（至少 1px），放得下时里面写名字（放不下截短）；颜色按名字的散列取六种浅底
//!  （同名的段总是同一种颜色，文字是正文色，亮暗主题都读得清），也可以按段给 color。
//! - 顶上是毫秒刻度和竖的网格线；budget 是预算线（一帧 16.67 ms），危险色虚线。
//! - 滚轮以指针为中心缩放、拖动平移、双击复原；悬停一段描一圈正文色，提示框写耗时、自身耗时（减去下一层的子段）、起点；
//!   点一段选中（品牌色描边，结果的 clicked）。每段带读屏名称（名字和耗时）。
//! - 键盘：图能聚焦，← / → 平移看的范围的一成，+ / − 以中间为中心缩放一档（1.2 倍），0 复原。
//! - 类别：段写了 category 时按类别取色（按第一次出现的顺序轮着用六种色调，不撞色），图例列出各类，点一项藏起那一类。
//! - 跨帧对比：compare 给基准帧的段（按泳道、深度、名字对上）：慢了一成以上的段描危险色边、快了一成以上的描成功色边，
//!   提示框写比基准多了多少（基准里没有的写“基准里没有”）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const frame = @import("frame.zig");
const scale = @import("scale.zig");
const number = @import("../input/number_field.zig");

pub const Part = enum {
    root,
    /// 左边的泳道名
    lane_label,
    /// 泳道之间的分隔线
    lane_rule,
    grid,
    tick,
    span,
    span_label,
    budget_line,
    budget_label,
    pub const component = "flame_chart";
};

pub const Look = struct {};

/// 一段计时
pub const Span = struct {
    name: []const u8,
    /// 开始（毫秒，相对这一帧的起点）
    start: f64,
    /// 耗时（毫秒）
    duration: f64,
    /// 嵌套深度（0 是最外层）
    depth: u8 = 0,
    /// 所在的泳道（lanes 的下标）
    lane: usize = 0,
    /// 颜色（浅底的色调）；不写时按类别（没有类别按名字的散列）取
    tone: ?Tone = null,
    /// 类别（渲染、物理、脚本、IO）：同类同色，图例列出各类
    category: ?[]const u8 = null,
};

pub const Tone = enum { accent, info, success, warning, danger, neutral };

pub const Own = struct {
    /// 预算线（毫秒）：一帧 16.67 ms
    budget: ?f64 = null,
    /// 每行的高度（逻辑像素）
    row_height: ?f32 = null,
    tooltip: ?bool = null,
    empty_text: ?[]const u8 = null,
    /// 基准帧的段（跨帧对比）
    compare: ?[]const Span = null,
};

pub const docs = .{
    .budget = "预算线（毫秒）：危险色的竖虚线，如一帧 16.67",
    .row_height = "每行（一层嵌套）的高度（逻辑像素），默认 20",
    .tooltip = "悬停时的提示框，默认 true",
    .empty_text = "没有数据时的说明，默认“暂无数据”",
    .compare = "基准帧的段（跨帧对比，按泳道、深度、名字对上）：慢了一成以上的段描危险色边、快了一成以上的描成功色边，提示框写比基准多了多少",
};

pub const Props = ui.PropsOf(@This());

/// 刻度那一行的高度
const ruler_h: f32 = 22;
/// 泳道名最宽多少
const label_max: f32 = 140;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .width = .fill, .height = .fill, .overflow = .clip },
            .look = .{ .radius = .{ .all = .sm } },
            .input = .{ .cursor = .default, .capture_wheel = .on, .focusable = .on },
            .states = .{ .focus = .{ .ring = .accent } },
            .a11y = .{ .role = .group },
        },
        .lane_label = .{ .layout = .{ .position = .absolute }, .look = .{ .foreground = .text }, .text = .{ .size = .xs, .weight = .medium, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
        .lane_rule = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .border_muted }, .a11y = .{ .hidden = .on } },
        .grid = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .border_muted }, .a11y = .{ .hidden = .on } },
        .tick = .{ .layout = .{ .position = .absolute }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
        .span = .{ .layout = .{ .position = .absolute, .direction = .row, .align_items = .center, .overflow = .clip, .padding = .{ .x = .xs } }, .look = .{ .radius = .{ .all = .xs }, .border = .{ .width = .xxs } }, .a11y = .{ .role = .image } },
        .span_label = .{ .look = .{ .foreground = .text }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
        .budget_line = .{ .layout = .{ .position = .absolute }, .look = .{ .border = .{ .width = .xxs, .color = .danger, .sides = .left, .dashed = .on } }, .a11y = .{ .hidden = .on } },
        .budget_label = .{ .layout = .{ .position = .absolute }, .look = .{ .foreground = .danger }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
    },
};

const Self = @This();

/// 跨帧：看的范围（null 是全部）、拖动平移的起点、选中的段
const State = struct {
    view: ?[2]f64 = null,
    drag: ?struct { x: f32, view: [2]f64 } = null,
    selected: ?usize = null,
    root: u64 = 0,
};

pub const Result = struct {
    /// 这一帧点了的段
    clicked: ?usize = null,
    hovered: ?usize = null,
};

fn place(x: f32, y: f32, w: f32, h: f32) ui.KitDiv {
    return .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = .{ x, y }, .width_px = @max(0, w), .height_px = @max(0, h) } };
}

/// 浅底和描边：同一种色调的 soft / border
fn toneColors(t: Tone) struct { ui.Color, ui.Color } {
    return switch (t) {
        .accent => .{ .accent_soft, .accent_border },
        .info => .{ .info_soft, .info_border },
        .success => .{ .success_soft, .success_border },
        .warning => .{ .warning_soft, .warning_border },
        .danger => .{ .danger_soft, .danger_border },
        .neutral => .{ .neutral_soft, .neutral_border },
    };
}

const tones = [_]Tone{ .accent, .info, .success, .warning, .danger, .neutral };

/// 段的色调：写了 tone 用它；有类别时按类别在 categories 里的位置轮着取；否则按名字的散列
fn toneOf(sp: Span, categories: []const []const u8) Tone {
    if (sp.tone) |t| return t;
    if (sp.category) |c| if (categoryIndex(categories, c)) |k| return tones[k % tones.len];
    return tones[std.hash.Wyhash.hash(0xF1A3, sp.name) % tones.len];
}

fn categoryIndex(categories: []const []const u8, c: []const u8) ?usize {
    for (categories, 0..) |x, k| if (std.mem.eql(u8, x, c)) return k;
    return null;
}

/// 基准帧里对应的段（同泳道、同深度、同名）的耗时
pub fn baselineOf(base: []const Span, sp: Span) ?f64 {
    for (base) |b| if (b.lane == sp.lane and b.depth == sp.depth and std.mem.eql(u8, b.name, sp.name)) return b.duration;
    return null;
}

/// 自身耗时：减去同一泳道下一层、落在它里面的子段
pub fn selfTime(spans: []const Span, i: usize) f64 {
    const p = spans[i];
    var t = p.duration;
    for (spans) |c| if (c.lane == p.lane and c.depth == p.depth + 1 and c.start >= p.start and c.start + c.duration <= p.start + p.duration + 1e-9) {
        t -= c.duration;
    };
    return @max(0, t);
}

pub fn flameChart(g: *Gui, label: []const u8, lanes: []const []const u8, spans: []const Span, o: Props) Result {
    const m = g.resolve(@This(), o);
    const a = g.core.arena();
    var result: Result = .{};
    const row_h = m.row_height orelse 20;
    const s = g.state(State, g.core.scopeId(std.hash.Wyhash.hash(0xF1A, label)), .{});

    // 每条泳道有几层（最深 + 1），上下排
    const depths = a.alloc(usize, lanes.len) catch @panic("OOM");
    @memset(depths, 0);
    var t0: f64 = std.math.inf(f64);
    var t1: f64 = -std.math.inf(f64);
    for (spans) |sp| if (sp.lane < lanes.len) {
        depths[sp.lane] = @max(depths[sp.lane], @as(usize, sp.depth) + 1);
        t0 = @min(t0, sp.start);
        t1 = @max(t1, sp.start + sp.duration);
    };
    if (m.budget) |b| t1 = @max(t1, b);
    if (!(t1 > t0)) {
        t0 = 0;
        t1 = 1;
    }
    t0 = @min(t0, 0);
    const lane_top = a.alloc(f32, lanes.len + 1) catch @panic("OOM");
    lane_top[0] = ruler_h;
    for (depths, 0..) |d, k| lane_top[k + 1] = lane_top[k] + @as(f32, @floatFromInt(@max(d, 1))) * row_h + 4;

    // 类别：按第一次出现的顺序，图例一类一项（色块是这类的描边色），点一项藏起那一类（最多 64 类）
    var categories: std.ArrayList([]const u8) = .empty;
    for (spans) |sp| if (sp.category) |c| if (categoryIndex(categories.items, c) == null and categories.items.len < 64) categories.append(a, c) catch @panic("OOM");
    const legend = a.alloc(frame.LegendItem, categories.items.len) catch @panic("OOM");
    for (categories.items, legend, 0..) |c, *item, k| item.* = .{ .label = c, .paint = .{ .token = toneColors(tones[k % tones.len])[1] } };
    const f = frame.open(g, label, .{ .legend = legend, .hidden = &s.root, .height_px = lane_top[lanes.len], .empty = spans.len == 0, .empty_text = m.empty_text }, .{});
    defer f.end();
    if (f.state != .plot) return result;

    _ = g.core.key(0xF1A4);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const px = g.core.media.scale;
    var tip: ?struct { x: f32, y: f32, width: f32, i: usize } = null;
    draw: {
        const rect = g.core.lastRect(el.id()) orelse {
            g.core.wakeAt(g.input().time);
            break :draw;
        };
        const width = rect[2] / px;
        var widest: f32 = 0;
        for (lanes) |l| widest = @max(widest, frame.textWidth(l, frame.text_px) + 4);
        const x0 = @min(label_max, widest) + 12;
        const x1 = @max(x0 + 1, width - 8);
        const in = g.input();
        const pointer_x = (in.pointer[0] - rect[0]) / px;

        // ─── 看的范围：滚轮以指针为中心缩放、拖动平移、双击复原 ───
        var view = s.view orelse [2]f64{ t0, t1 };
        const span_w = view[1] - view[0];
        const toTime = struct {
            fn at(x: f32, v: [2]f64, a0: f32, a1: f32) f64 {
                return v[0] + @as(f64, (x - a0) / (a1 - a0)) * (v[1] - v[0]);
            }
        }.at;
        if (in.wheel_target == el.id() and in.scroll != 0) {
            const at = toTime(std.math.clamp(pointer_x, x0, x1), view, x0, x1);
            const k = std.math.pow(f64, 1.2, in.scroll);
            const w = std.math.clamp(span_w * k, (t1 - t0) / 1000, t1 - t0);
            const frac = (at - view[0]) / span_w;
            view = .{ at - frac * w, at + (1 - frac) * w };
            g.core.wakeAt(in.time);
        }
        if (in.press_started and in.pressed == el.id()) s.drag = .{ .x = pointer_x, .view = view };
        if (s.drag) |d| {
            if (in.pressed == 0) s.drag = null else {
                const dt = @as(f64, (pointer_x - d.x) / (x1 - x0)) * (d.view[1] - d.view[0]);
                view = .{ d.view[0] - dt, d.view[1] - dt };
            }
        }
        if (in.clicked == el.id() and in.click_count == 2) view = .{ t0, t1 };
        // 键盘：← / → 平移一成，+ / − 以中间为中心缩放一档，0 复原
        if (in.focused == el.id()) {
            const vw = view[1] - view[0];
            if (in.arrow[0] != 0) {
                const dt = @as(f64, @floatFromInt(in.arrow[0])) * vw * 0.1;
                view = .{ view[0] + dt, view[1] + dt };
            }
            for (in.typed) |ch| {
                const k: ?f64 = switch (ch) {
                    '+', '=' => 1.0 / 1.2,
                    '-', '_' => 1.2,
                    else => null,
                };
                if (k) |factor| {
                    const mid = (view[0] + view[1]) / 2;
                    const half = std.math.clamp((view[1] - view[0]) * factor, (t1 - t0) / 1000, t1 - t0) / 2;
                    view = .{ mid - half, mid + half };
                }
                if (ch == '0') view = .{ t0, t1 };
            }
        }
        // 不平移出全部的范围
        const w = view[1] - view[0];
        if (view[0] < t0) view = .{ t0, t0 + w };
        if (view[1] > t1) view = .{ t1 - w, t1 };
        s.view = if (view[0] <= t0 and view[1] >= t1) null else view;
        const xs = struct {
            v: [2]f64,
            r0: f32,
            r1: f32,
            fn at(sc: @This(), t: f64) f32 {
                return sc.r0 + @as(f32, @floatCast((t - sc.v[0]) / (sc.v[1] - sc.v[0]))) * (sc.r1 - sc.r0);
            }
        }{ .v = view, .r0 = x0, .r1 = x1 };
        const bottom = lane_top[lanes.len];

        // ─── 刻度与网格线（毫秒） ───
        const ticks = scale.linearTicks(a, view[0], view[1], @max(2, @round((x1 - x0) / 90))) catch @panic("OOM");
        for (ticks, 0..) |t, k| {
            const x = @round(xs.at(t));
            _ = g.core.key(0x9D1D_0000 + @as(u64, k));
            el.leafWith(.grid, "", &place(x, ruler_h - 4, 1, bottom - ruler_h + 4));
            var d = place(x, 4, 0, 0);
            d.raw.width_px = null;
            d.raw.height_px = null;
            d.raw.translate_pct = .{ -50, 0 };
            _ = g.core.key(0x71C0_0000 + @as(u64, k));
            el.leafWith(.tick, g.core.fmt("{s} ms", .{number.display(a, t, .{ .decimals = 2, .grouping = false })}), &d);
        }
        // ─── 泳道：名字和分隔线 ───
        for (lanes, 0..) |l, k| {
            var d = place(0, lane_top[k] + 4, 0, 0);
            d.raw.width_px = null;
            d.raw.height_px = null;
            _ = g.core.key(0x1AB_0000 + @as(u64, k));
            el.leafWith(.lane_label, frame.truncate(a, l, label_max, frame.text_px), &d);
            _ = g.core.key(0x1AC_0000 + @as(u64, k));
            el.leafWith(.lane_rule, "", &place(0, lane_top[k + 1] - 2, width, 1));
        }
        // ─── 各段：只建看得见的（缩放后大多在外面） ───
        for (spans, 0..) |sp, i| {
            if (sp.lane >= lanes.len) continue;
            if (sp.category) |c| if (categoryIndex(categories.items, c)) |k| if (s.root & (@as(u64, 1) << @intCast(k)) != 0) continue;
            if (sp.start + sp.duration < view[0] or sp.start > view[1]) continue;
            const xa = @max(x0, xs.at(sp.start));
            const xb = @min(x1, xs.at(sp.start + sp.duration));
            const bw = @max(1, xb - xa);
            var d = place(xa, lane_top[sp.lane] + @as(f32, @floatFromInt(sp.depth)) * row_h, bw, row_h - 2);
            const bg, const bd = toneColors(toneOf(sp, categories.items));
            d.look.background = bg;
            d.look.border.color = bd;
            // 跨帧对比：慢了一成以上描危险色、快了一成以上描成功色（差不到 0.05 ms 的不算）
            if (m.compare) |base| if (baselineOf(base, sp)) |was| {
                const delta = sp.duration - was;
                if (@abs(delta) >= 0.05 and @abs(delta) >= was * 0.1) d.look.border = .{ .width = .xs, .color = if (delta > 0) .danger else .success };
            };
            if (s.selected == i) d.look.border = .{ .width = .xs, .color = .accent };
            d.a11y.label = g.core.fmt("{s} {s} ms", .{ sp.name, number.display(a, sp.duration, .{ .decimals = 2 }) });
            _ = g.core.key(0x5BA_0000 + @as(u64, i));
            const span = el.childWith(.span, "", &d);
            // 放得下时里面写名字（放不下截短）
            if (bw > 24) span.leaf(.span_label, frame.truncate(a, sp.name, bw - 8, frame.text_px));
            span.close();
            if (in.hovered == el.id() or in.hovered == span.id()) {
                const py = (in.pointer[1] - rect[1]) / px;
                const top = lane_top[sp.lane] + @as(f32, @floatFromInt(sp.depth)) * row_h;
                if (pointer_x >= xa and pointer_x <= xa + bw and py >= top and py < top + row_h - 2) {
                    tip = .{ .x = pointer_x, .y = py, .width = width, .i = i };
                    result.hovered = i;
                }
            }
        }
        if (result.hovered) |hi| {
            // 悬停的一段描一圈正文色：再叠一个边框（不动它本身的子树）
            const sp = spans[hi];
            const xa = @max(x0, xs.at(sp.start));
            const xb = @min(x1, xs.at(sp.start + sp.duration));
            var ring = place(xa, lane_top[sp.lane] + @as(f32, @floatFromInt(sp.depth)) * row_h, @max(1, xb - xa), row_h - 2);
            ring.look.border = .{ .width = .xs, .color = .text };
            ring.look.radius = .{ .all = .xs };
            ring.input.passthrough = .on;
            _ = g.core.key(0x41C9);
            el.leafWith(.budget_label, "", &ring);
        }
        // 点一段选中（拖动平移过的不算）
        if (in.clicked == el.id() and in.click_count == 1 and @abs(in.pointer[0] - in.press_point[0]) < 3 * px) {
            s.selected = result.hovered;
            result.clicked = result.hovered;
        }
        // ─── 预算线 ───
        if (m.budget) |b| if (b >= view[0] and b <= view[1]) {
            const x = @round(xs.at(b));
            _ = g.core.key(0xB0D6);
            el.leafWith(.budget_line, "", &place(x, ruler_h - 4, 0, bottom - ruler_h + 4));
            const text = g.core.fmt("{s} ms", .{number.display(a, b, .{ .decimals = 2 })});
            // 靠右边放不下时放在线的左边
            const left = x + 4 + frame.textWidth(text, frame.text_px) > width;
            var lab = place(if (left) x - 4 else x + 4, ruler_h, 0, 0);
            lab.raw.width_px = null;
            lab.raw.height_px = null;
            if (left) lab.raw.translate_pct = .{ -100, 0 };
            _ = g.core.key(0xB0D7);
            el.leafWith(.budget_label, text, &lab);
        };
    }
    el.close();
    if (tip) |t| if (m.tooltip orelse true) {
        const sp = spans[t.i];
        var rows = [_]frame.TipRow{
            .{ .label = g.t(.chart_duration), .paint = null, .value = g.core.fmt("{s} ms", .{number.display(a, sp.duration, .{ .decimals = 3 })}) },
            .{ .label = g.t(.chart_self_time), .paint = null, .value = g.core.fmt("{s} ms", .{number.display(a, selfTime(spans, t.i), .{ .decimals = 3 })}) },
            .{ .label = g.t(.chart_start), .paint = null, .value = g.core.fmt("{s} ms", .{number.display(a, sp.start, .{ .decimals = 3 })}) },
            .{ .label = g.t(.chart_compare), .paint = null, .value = "" },
        };
        var shown: usize = 3;
        // 比基准：多了多少毫秒和百分之几（带正负号）；基准里没有就这么写
        if (m.compare) |base| {
            rows[3].value = if (baselineOf(base, sp)) |was| blk: {
                const delta = sp.duration - was;
                const sign: []const u8 = if (delta > 0) "+" else if (delta < 0) "−" else "";
                const ms = number.display(a, @abs(delta), .{ .decimals = 3 });
                break :blk if (was > 0) g.core.fmt("{s}{s} ms（{s}{s}%）", .{ sign, ms, sign, number.display(a, @abs(delta) / was * 100, .{ .decimals = 0 }) }) else g.core.fmt("{s}{s} ms", .{ sign, ms });
            } else g.t(.chart_compare_new);
            shown = 4;
        }
        f.tooltip(t.x, t.y, t.width, sp.name, rows[0..shown]);
    };
    return result;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const test_spans = [_]Span{
    .{ .name = "Frame", .start = 0, .duration = 14 },
    .{ .name = "Update", .start = 0.5, .duration = 4, .depth = 1 },
    .{ .name = "Render", .start = 5, .duration = 8, .depth = 1 },
    .{ .name = "阴影", .start = 6, .duration = 3, .lane = 1 },
};

test "火焰图：键盘 + / − / ← → / 0 缩放平移复原；按类别取色、图例点一项藏起那一类；跨帧对比慢了描危险色、提示框写多了多少" {
    const spans_now = [_]Span{
        .{ .name = "Frame", .start = 0, .duration = 14, .category = "帧" },
        .{ .name = "Physics", .start = 0.5, .duration = 4, .depth = 1, .category = "物理" },
        .{ .name = "Render", .start = 5, .duration = 8, .depth = 1, .category = "渲染" },
    };
    const spans_before = [_]Span{
        .{ .name = "Frame", .start = 0, .duration = 12 },
        .{ .name = "Physics", .start = 0.5, .duration = 4 },
        .{ .name = "Render", .start = 5, .duration = 6, .depth = 1 },
    };
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            _ = g.flameChart("第 2048 帧", &.{"CPU"}, &spans_now, .{ .compare = &spans_before });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 900, .height = 400 });
    for (0..3) |_| try h.frame();
    // 三类三种色调（按出现顺序 accent / info / success），图例三项
    var spans = try h.all(.{ .component = "flame_chart", .part = "span" });
    try testing.expectEqual(ui.Color.accent_soft, spans[0].node.props.look.background);
    try testing.expectEqual(ui.Color.info_soft, spans[1].node.props.look.background);
    // Render 8 比基准 6 慢 33%：危险色边；Physics 在基准里深度不同、对不上：照常
    try testing.expectEqual(ui.Color.danger, spans[2].node.props.look.border.color);
    try testing.expectEqual(ui.Color.info_border, spans[1].node.props.look.border.color);
    const w0 = spans[2].box.w;
    h.pointer.x, h.pointer.y = .{ spans[2].box.x + 10, spans[2].box.y + 5 };
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "chart", .part = "tooltip_value", .text = "+2 ms（+33%）" });
    // 聚焦后 + 放大一档、→ 平移、0 复原
    h.pointer.x, h.pointer.y = .{ 1, 1 };
    g.core.requestFocus((try h.get(.{ .component = "flame_chart", .part = "root" })).id());
    try h.frame();
    try h.typeText("+");
    for (0..2) |_| try h.frame();
    // 以中间为中心放大 1.2 倍：Render（5～13 ms）右端超出视野被裁掉一点，只看变宽了
    spans = try h.all(.{ .component = "flame_chart", .part = "span" });
    try testing.expect(spans[2].box.w > w0 * 1.1 and spans[2].box.w < w0 * 1.25);
    try h.typeText("0");
    for (0..2) |_| try h.frame();
    try testing.expectApproxEqAbs(w0, (try h.all(.{ .component = "flame_chart", .part = "span" }))[2].box.w, 0.6);
    // 图例点“渲染”：那一类藏起来
    try h.click(.{ .component = "chart", .part = "legend_item", .text = "渲染" });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "flame_chart", .part = "span" }));
}

test "火焰图：按泳道和深度排、宽度是耗时、预算线；自身耗时减去子段；悬停提示框、点击选中；滚轮放大、双击复原" {
    const D = struct {
        last: Result = .{},
        fn build(g: *Gui, d: *@This()) void {
            d.last = g.flameChart("第 1024 帧", &.{ "CPU 主线程", "GPU" }, &test_spans, .{ .budget = 16 });
        }
    };
    try testing.expectApproxEqAbs(@as(f64, 2), selfTime(&test_spans, 0), 1e-9);
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 900, .height = 400 });
    for (0..3) |_| try h.frame();
    const spans = try h.all(.{ .component = "flame_chart", .part = "span" });
    try testing.expectEqual(@as(usize, 4), spans.len);
    // Update 在 Frame 下面一行；Render 宽度是 Update 的两倍；GPU 泳道在 CPU 两层下面
    try testing.expectApproxEqAbs(spans[0].box.y + 20, spans[1].box.y, 0.6);
    try testing.expectApproxEqAbs(spans[1].box.w * 2, spans[2].box.w, 1);
    try testing.expect(spans[3].box.y > spans[1].box.y + 20);
    // 查到的节点只在这一帧有效：后面要用的先记下
    const w0 = spans[2].box.w;
    const render_at: [2]f32 = .{ spans[2].box.x + 10, spans[2].box.y + 5 };
    _ = try h.get(.{ .component = "flame_chart", .part = "budget_label", .text = "16 ms" });
    _ = try h.get(.{ .component = "flame_chart", .part = "span_label", .text = "Render" });
    // 悬停 Frame：提示框写耗时和自身耗时
    h.pointer.x, h.pointer.y = .{ spans[0].box.x + 4, spans[0].box.y + 5 };
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "chart", .part = "tooltip_title", .text = "Frame" });
    _ = try h.get(.{ .component = "chart", .part = "tooltip_value", .text = "2 ms" });
    // 点击选中
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(?usize, 0), d.last.clicked);
    // 在 Render 上滚轮放大：Render 变宽
    h.pointer.x, h.pointer.y = render_at;
    h.pointer.scroll = -3;
    try h.frame();
    h.pointer.scroll = 0;
    for (0..2) |_| try h.frame();
    const zoomed = (try h.all(.{ .component = "flame_chart", .part = "span" }))[2];
    // 放大后 Render 的右端超出视野被裁掉：只看变宽了
    try testing.expect(zoomed.box.w > w0 * 1.2);
    // 双击复原
    try h.doubleClick(.{ .component = "flame_chart", .part = "root" });
    for (0..2) |_| try h.frame();
    try testing.expectApproxEqAbs(w0, (try h.all(.{ .component = "flame_chart", .part = "span" }))[2].box.w, 0.6);
}
