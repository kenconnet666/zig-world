//! 进度：条形（默认）或环形。有 value 时是完成比例，没有时是不确定进度（条形一段色块来回扫、环形一段弧一直转）。
//! 对照 vue-tsx-pro feedback/Progress。
//!
//!   _ = g.progress(.{ .value = 38, .label = "上传中" });                      上方一行：标签和百分比
//!   _ = g.progress(.{ .value = 38.6, .max = 50, .label = "存储空间", .value_label = "38.6 / 50 GB" });
//!   _ = g.progress(.{ .label = "正在准备" });                                  不确定进度
//!   _ = g.progress(.{ .shape = .circle, .value = 72, .target = 80, .label = "本月销售完成率" });
//!   _ = g.progress(.{ .value = used, .max = quota, .label = "磁盘占用", .bands = &.{ .{ .to = 70, .tone = .success }, .{ .to = 90, .tone = .warning }, .{ .to = 100, .tone = .danger } } });
//!
//! 外观同对面：轨道是填充色、高 0.375em（xs × 1.5）、圆角 full，进度是色调的文字色（neutral 是次要文字色）；
//! 标签行小一号（0.93em），标签在左、数值在右（次要色）。环形直径 5em，线宽是直径的 1/10，中间是数值（半粗），
//! 有 label 时标签在下方（次要色）。size 是字号档位，粗细、直径随之缩放。
//! target 是目标值：条上一条 2px 的竖线、环上一道刻度，读屏念成“60%，目标 80%”。
//! bands 是量表的用法（HTML 的 meter）：值落在哪一段就用哪一段的色调，读屏角色换成 meter——它量的是一个数（占用、
//! 评分、强度），不是任务做到哪了。
//! 读屏：role progressbar（或 meter），值念百分比（或 value_text）。
//!
//! 和 vue-tsx-pro 的不同：值是 f32（对面支持 bigint、Decimal）；value_text 是一段文字（对面是函数）；
//! 环形的线头总是圆的（对面 radius = none 时是平的）；环形不确定进度一圈 0.8 秒（对面 1 秒，这边用内核统一的旋转）。
//! 进度变化时条的宽度、环的弧长 0.2 秒标准缓动过去（文字和读屏用终值）。
//! 未做（记下）：减少动效时不确定进度放慢。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const motion = @import("../motion/tween.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    header,
    label,
    value_label,
    track,
    indicator,
    target,
    circle,
    ring_track,
    ring_indicator,
    ring_target,
    pub const component = "progress";
};

pub const Shape = enum { bar, circle };
pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { shape: Shape = .bar, tone: Tone = .accent, size: Size = .inherit, radius: ui.Radius = .full };

/// 量表的一段区间：从上一段的终点（第一段从 0）到 to
pub const Band = struct {
    /// 终点（和 value 同一单位）
    to: f32,
    /// 值落在这一段时的色调
    tone: Tone,
};

pub const Own = struct {
    shape: ?Shape = null,
    tone: ?Tone = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 当前值；不写时是不确定进度
    value: ?f32 = null,
    /// 最大值，默认 100
    max: ?f32 = null,
    /// 目标值（和 value 同一单位）：条上画竖线、环上画刻度，读屏念在进度后面
    target: ?f32 = null,
    /// 量表的区间（按 to 从小到大）：值落在哪一段就用哪一段的色调（盖过 tone），读屏角色是 meter
    bands: ?[]const Band = null,
    /// 标签：条形在上方、环形在下方（同时是读屏名称）
    label: ?[]const u8 = null,
    /// 数值文字，替换默认的百分比（只是显示）
    value_label: ?[]const u8 = null,
    /// 读屏念的取值文字；默认是百分比
    value_text: ?[]const u8 = null,
    /// 显示数值：条形在标签行右侧（有 label 或 value_label 时默认显示），环形在中间（默认显示）；不确定进度时不显示
    show_value_label: ?bool = null,
};

pub const docs = .{
    .shape = "形状：bar 条形（默认，占满一行），circle 环形（中间显示数值，直径随字号缩放）",
    .tone = "色调，默认 accent",
    .size = "字号档位：粗细、直径随之缩放；不写时继承",
    .radius = "条形的圆角，默认 full",
    .value = "当前值；不写时是不确定进度",
    .max = "最大值，默认 100",
    .target = "目标值：条上画竖线、环上画刻度，读屏念成“60%，目标 80%”",
    .bands = "量表的区间（按 to 从小到大）：值落在哪一段就用哪一段的色调，读屏角色是 meter",
    .label = "标签：条形在上方、环形在下方（同时是读屏名称）",
    .value_label = "数值文字，替换默认的百分比（只是显示）",
    .value_text = "读屏念的取值文字；默认是百分比",
    .show_value_label = "显示数值：条形有 label 时默认显示，环形默认显示",
};

pub const managed = .{
    .track = .{ .a11y = .{ .role, .value_text, .label } },
    .circle = .{ .a11y = .{ .role, .value_text, .label } },
};
pub const Props = ui.PropsOf(@This());

fn toneTable() std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) {
    var t: std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) = .{};
    for (@typeInfo(Tone).@"enum".field_names) |name| {
        const c: ui.Color = if (std.mem.eql(u8, name, "neutral")) .text_muted else if (std.mem.eql(u8, name, "accent")) .accent else @field(ui.Color, name ++ "_text");
        @field(t, name) = .{ .indicator = .{ .look = .{ .background = c } }, .ring_indicator = .{ .look = .{ .foreground = c } } };
    }
    return t;
}

fn radiusTable() std.enums.EnumFieldStruct(ui.Radius, ui.PartDivs(Part), .{}) {
    var t: std.enums.EnumFieldStruct(ui.Radius, ui.PartDivs(Part), .{}) = .{};
    for (@typeInfo(ui.Radius).@"enum".field_names) |name| {
        if (std.mem.eql(u8, name, "unset")) continue;
        const r: ui.Radius = @field(ui.Radius, name);
        @field(t, name) = .{ .track = .{ .look = .{ .radius = .{ .all = r } } }, .indicator = .{ .look = .{ .radius = .{ .all = r } } } };
    }
    return t;
}

/// 环形的部件盖满圆圈（矢量画在内容盒里）
const ring_layer: ui.KitDiv = .{ .layout = .{ .position = .absolute, .inset = .{ .all = .none } }, .a11y = .{ .hidden = .on } };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .header = .{ .layout = .{ .direction = .row, .align_items = .baseline, .justify = .between, .gap = .sm }, .raw = .{ .font_scale = 0.93 } },
        .value_label = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .text_muted }, .a11y = .{ .hidden = .on }, .text = .{ .tabular = .on } },
        // 轨道高 xs × 1.5 = 0.375em；进度的位置是绝对的（不确定进度的色块从左边外面扫进来），轨道裁掉超出的
        .track = .{ .layout = .{ .width = .fill, .overflow = .clip }, .look = .{ .background = .fill }, .a11y = .{ .role = .progressbar }, .raw = .{ .height_em = 0.375 } },
        .indicator = .{ .layout = .{ .height = .fill }, .a11y = .{ .hidden = .on } },
        // 目标线：2px 宽、居中压在目标位置上，正文色
        .target = .{ .layout = .{ .height = .fill }, .look = .{ .background = .text }, .a11y = .{ .hidden = .on }, .raw = .{ .width_px = 2, .margin_px = .{ 0, 0, 0, -1 } } },
        // 环形：5em 的方块，矢量层盖满，数值在正中
        .circle = .{ .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off }, .a11y = .{ .role = .progressbar }, .raw = .{ .width_em = 5, .height_em = 5 } },
        .ring_track = merged: {
            var d = ring_layer;
            d.look.foreground = .fill;
            d.look.stroke = .lg;
            break :merged d;
        },
        .ring_indicator = merged: {
            var d = ring_layer;
            d.look.stroke = .lg;
            break :merged d;
        },
        .ring_target = merged: {
            var d = ring_layer;
            d.look.foreground = .text;
            d.look.stroke = .xs;
            break :merged d;
        },
    },
    .variants = .{
        .shape = .{
            .bar = .{ .root = .{ .layout = .{ .direction = .column, .gap = .xs, .width = .fill } } },
            .circle = .{
                .root = .{ .layout = .{ .direction = .column, .align_items = .center, .gap = .xs }, .text = .{ .@"align" = .center } },
                .value_label = .{ .look = .{ .foreground = .text }, .text = .{ .weight = .semibold }, .raw = .{ .font_scale = 0.93 } },
                .label = .{ .look = .{ .foreground = .text_muted }, .raw = .{ .font_scale = 0.93 } },
            },
        },
        .tone = toneTable(),
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = radiusTable(),
    },
};

/// 不确定进度：40% 宽的色块从左边外面扫到右边外面（同对面 translateX(-100%) → 250%），一趟 1.4 秒、标准缓动
const sweep = 1.4;

/// 值在 0～max 的比例（0～100），超出的夹到两端
fn percentOf(v: f32, max: f32) f32 {
    return if (max > 0) std.math.clamp(v / max * 100, 0, 100) else 0;
}

/// 值所在的那一段；超过最后一段的算最后一段
fn bandOf(bands: []const Band, v: f32) ?Band {
    if (bands.len == 0) return null;
    for (bands) |b| if (v <= b.to) return b;
    return bands[bands.len - 1];
}

pub fn progress(g: *Gui, o: Props) ui.Response {
    var m = g.resolve(@This(), o);
    if (m.bands) |bands| if (m.value) |v| if (bandOf(bands, v)) |b| {
        m.tone = b.tone;
    };
    const accessible_label = m.a11y.label orelse m.label;
    m.a11y.label = null;
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), m.label orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    const max = m.max orelse 100;
    const percent: ?f32 = if (m.value) |v| percentOf(v, max) else null;
    // 画出来的进度随值变化过渡（同对面 width / stroke-dashoffset 的 md 0.2 秒标准缓动）；文字和读屏用终值
    const drawn: ?f32 = if (percent) |p| @floatCast(motion.step(g, g.state(motion.State, el.id() ^ 0x7E3E_0000, .{}), p, .{})) else null;
    const target: ?f32 = if (m.target) |t| percentOf(t, max) else null;
    const pct_text = if (percent) |p| g.core.fmt("{d}%", .{@round(p)}) else "";
    const spoken: ?[]const u8 = if (percent == null) null else blk: {
        const s = m.value_text orelse pct_text;
        break :blk if (target) |t| g.core.fmt("{s}{s}{d}%", .{ s, g.t(.progress_target), @round(t) }) else s;
    };
    const bar_a11y: ui.KitDiv = .{ .a11y = .{ .label = accessible_label, .value_text = spoken, .role = if (m.bands != null) .meter else .progressbar } };
    const range: ?ui.a11y.RangeValue = if (m.value) |v| .{ .value = std.math.clamp(v, 0, @max(0, max)), .min = 0, .max = @max(0, max), .readonly = true } else null;
    const shown = m.value_label orelse pct_text;

    if (look.shape == .circle) {
        const c = el.child(.circle, m.label orelse "");
        {
            defer c.close();
            c.patchRoot(&bar_a11y);
            if (range) |v| ui.a11y.setRange(&g.core, c.id(), v);
            c.vectorLeaf(.ring_track, &ring_full, null);
            if (drawn) |p| {
                if (p > 0) c.vectorLeaf(.ring_indicator, arc(g, p), null);
            } else {
                c.vectorLeaf(.ring_indicator, &ring_quarter, &.{ .motion = .{ .spin = .on } });
            }
            if (target) |t| c.vectorLeaf(.ring_target, tick(g, t), null);
            if (percent != null and (m.show_value_label orelse true)) c.leaf(.value_label, shown);
        }
        if (m.label) |l| el.leaf(.label, l);
        return el.response();
    }

    const show_value = (m.show_value_label orelse (m.label != null or m.value_label != null)) and percent != null;
    if (m.label != null or show_value) {
        const h = el.child(.header, "");
        defer h.close();
        h.leaf(.label, m.label orelse "");
        if (show_value) h.leaf(.value_label, shown);
    }
    const track = el.child(.track, m.label orelse "");
    defer track.close();
    track.patchRoot(&bar_a11y);
    if (range) |v| ui.a11y.setRange(&g.core, track.id(), v);
    if (drawn) |p| {
        track.leafWith(.indicator, "", &.{ .raw = .{ .width_pct = p } });
    } else {
        // 不确定进度：按时间算色块的位置，一直要下一帧
        const now = g.input().time;
        const k = ui.ease(.standard, @floatCast(@mod(now, sweep) / sweep));
        track.leafWith(.indicator, "", &.{ .raw = .{ .width_pct = 40, .left_pct = -40 + k * 140 } });
        g.core.wakeAt(now + 1.0 / 60.0);
    }
    if (target) |t| track.leafWith(.target, "", &.{ .raw = .{ .left_pct = t } });
    return el.response();
}

// ───────────── 环形的矢量 ─────────────
// 同对面 viewBox 100、半径 45、线宽 10：画布取 25（线宽档 lg 2.5 正好是 1/10），半径 11.25

const Cmd = std.meta.Child(@FieldType(ui.Vector, "cmds"));
const ring_size = 25;
const ring_c = 12.5;
const ring_r = 11.25;

/// 从正上方顺时针扫过 sweep_frac（0～1）圈的弧：每段不超过 90°，三次曲线逼近（控制柄长 4/3·tan(δ/4)·r）
fn arcCmds(out: []Cmd, sweep_frac: f32) []Cmd {
    const total = sweep_frac * std.math.tau;
    const n: usize = @max(1, @as(usize, @intFromFloat(@ceil(total / (std.math.pi / 2.0) - 1e-4))));
    const d = total / @as(f32, @floatFromInt(n));
    const k = 4.0 / 3.0 * @tan(d / 4) * ring_r;
    const start = -std.math.pi / 2.0;
    const at = struct {
        fn f(a: f32, r: f32) [2]f32 {
            return .{ ring_c + r * @cos(a), ring_c + r * @sin(a) };
        }
    }.f;
    out[0] = .{ .move = at(start, ring_r) };
    for (0..n) |i| {
        const a0 = start + d * @as(f32, @floatFromInt(i));
        const a1 = a0 + d;
        const p0 = at(a0, ring_r);
        const p1 = at(a1, ring_r);
        out[i + 1] = .{ .cubic = .{
            .{ p0[0] - k * @sin(a0), p0[1] + k * @cos(a0) },
            .{ p1[0] + k * @sin(a1), p1[1] - k * @cos(a1) },
            p1,
        } };
    }
    return out[0 .. n + 1];
}

const ring_full: ui.Vector = .{ .size = ring_size, .cmds = &(blk: {
    var buf: [5]Cmd = undefined;
    _ = arcCmds(&buf, 1);
    break :blk buf;
} ++ [_]Cmd{.close}) };

/// 不确定进度转的那段弧：四分之一圈（同对面 dashoffset 0.75 圈）
const ring_quarter: ui.Vector = .{ .size = ring_size, .cmds = &(blk: {
    var buf: [2]Cmd = undefined;
    _ = arcCmds(&buf, 0.25);
    const final = buf;
    break :blk final;
}) };

/// percent（0～100）的弧；按 0.1% 取整（画布按路径内容缓存轮廓，值抖动不会攒出太多）
fn arc(g: *Gui, percent: f32) *const ui.Vector {
    if (percent >= 100) return &ring_full;
    const frac = @round(percent * 10) / 1000;
    const buf = g.core.arena().alloc(Cmd, 5) catch @panic("OOM");
    const v = g.core.arena().create(ui.Vector) catch @panic("OOM");
    v.* = .{ .size = ring_size, .cmds = arcCmds(buf, frac) };
    return v;
}

/// 目标刻度：从轨道外缘外 2 到内缘内 2 的一道线（对面线宽 2.5 / 100）：画布取 40，线宽档 xs 1 正好是 1/40
fn tick(g: *Gui, percent: f32) *const ui.Vector {
    const s = 40.0 / 100.0;
    const a = -std.math.pi / 2.0 + @round(percent * 10) / 1000 * std.math.tau;
    const cmds = g.core.arena().alloc(Cmd, 2) catch @panic("OOM");
    cmds[0] = .{ .move = .{ 20 + (45 + 5 + 2) * s * @cos(a), 20 + (45 + 5 + 2) * s * @sin(a) } };
    cmds[1] = .{ .line = .{ 20 + (45 - 5 - 2) * s * @cos(a), 20 + (45 - 5 - 2) * s * @sin(a) } };
    const v = g.core.arena().create(ui.Vector) catch @panic("OOM");
    v.* = .{ .size = 40, .cmds = cmds };
    return v;
}

// ───────────── 测试 ─────────────

test "进度条：宽度按比例、读屏是 progressbar 和百分比；标签行显示百分比；不确定进度的色块随时间移动" {
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .width = .fill } });
            defer col.end();
            _ = g.progress(.{ .value = 25, .label = "上传中" });
            _ = g.progress(.{ .label = "正在准备" });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{ .width = 400 });
    try h.frame();
    const track = try h.get(.{ .component = "progress", .part = "track", .text = "上传中" });
    const ind = try h.get(.{ .component = "progress", .part = "indicator" });
    try std.testing.expectApproxEqAbs(track.box.w * 0.25, ind.box.w, 1);
    try std.testing.expectEqual(ui.Role.progressbar, track.node.props.a11y.role);
    try std.testing.expectEqualStrings("25%", track.node.props.a11y.value_text.?);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "progress", .part = "value_label", .text = "25%" }));
    const x0 = (try h.get(.{ .component = "progress", .part = "indicator", .nth = 1 })).box.x;
    try h.advance(0.5);
    const x1 = (try h.get(.{ .component = "progress", .part = "indicator", .nth = 1 })).box.x;
    try std.testing.expect(x1 > x0);
}

test "进度：量表按值落在的区间取色调、角色是 meter；目标线的位置和读屏的“目标”；环形中间是数值、标签在下方" {
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .width = .fill } });
            defer col.end();
            const bands: []const Band = &.{ .{ .to = 80, .tone = .accent }, .{ .to = 100, .tone = .warning }, .{ .to = std.math.inf(f32), .tone = .danger } };
            _ = g.progress(.{ .value = 90, .label = "流量", .bands = bands });
            _ = g.progress(.{ .value = 60, .target = 80, .label = "产量" });
            _ = g.progress(.{ .shape = .circle, .value = 86, .target = 80, .label = "一车间" });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{ .width = 400 });
    const t = std.testing;
    try h.frame();
    const meter = try h.get(.{ .component = "progress", .part = "track", .text = "流量" });
    try t.expectEqual(ui.Role.meter, meter.node.props.a11y.role);
    try t.expectEqual(ui.Color.warning_text, (try h.get(.{ .component = "progress", .part = "indicator" })).node.props.look.background);
    const track = try h.get(.{ .component = "progress", .part = "track", .text = "产量" });
    try t.expectEqualStrings("60%，目标 80%", track.node.props.a11y.value_text.?);
    const line = try h.get(.{ .component = "progress", .part = "target" });
    try t.expectApproxEqAbs(track.box.x + track.box.w * 0.8 - 1, line.box.x, 1);
    const circle = try h.get(.{ .component = "progress", .part = "circle" });
    try t.expectEqualStrings("86%，目标 80%", circle.node.props.a11y.value_text.?);
    try t.expectApproxEqAbs(circle.box.w, circle.box.h, 0.5);
    const value = try h.get(.{ .component = "progress", .part = "value_label", .text = "86%" });
    try t.expectApproxEqAbs(circle.box.x + circle.box.w / 2, value.box.x + value.box.w / 2, 1);
    const label = try h.get(.{ .component = "progress", .part = "label", .text = "一车间" });
    try t.expect(label.box.y >= circle.box.y + circle.box.h);
}
