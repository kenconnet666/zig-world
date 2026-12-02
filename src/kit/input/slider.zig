//! 滑块：在一个范围里拖动选值（音量、强度、价格）。WAI-ARIA 的 Slider 模式。对照 vue-tsx-pro input/choice/Slider。
//!
//!   _ = g.slider("音量", &app.volume, .{});
//!   if (g.slider("价格", &price, .{ .min = 0, .max = 1000, .step = 50 }).committed) save();
//!
//! 第一个参数是读屏名称。点在轨道任意位置直接跳过去并接着拖；按住拖动时值实时写回，松开（或按键）时 committed 为真
//!（保存、发请求放在那里）。键盘同对面：方向键 ±step（左 / 下减、右 / 上加），Page Up / Page Down ±big_step，Home / End 到两端。
//! 外观同对面：轨道是填充色、高 0.375em、圆角 full；已选范围和滑块描边是色调色；滑块直径 1.25em（lg + xs）、表面色、2px 描边、阴影 sm；
//! 两端各留半个滑块的边距（滑块在最小、最大值时不伸出组件的盒子）；点击区域至少 24px。
//! 在 Field 里时沿用它的不可用、只读。
//!
//! 和 vue-tsx-pro 的不同：值是 f32 指针，范围选择（[低, 高] 两个滑块）另外做。
//! 未做（记下）：范围选择、刻度（marks）、竖向、从右到左排版、value_text 以外的读屏取值格式。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const field_mod = @import("field.zig");

pub const Part = enum {
    root,
    rail,
    track,
    range,
    thumb,
    pub const component = "slider";
};

pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { tone: Tone = .accent, size: Size = .inherit };

pub const Own = struct {
    tone: ?Tone = null,
    size: ?Size = null,
    /// 最小值，默认 0
    min: ?f32 = null,
    /// 最大值，默认 100
    max: ?f32 = null,
    /// 步长，默认 1；取值总是对齐到 min + n × step
    step: ?f32 = null,
    /// Page Up / Page Down 的步长，默认范围的十分之一（至少一个 step）
    big_step: ?f32 = null,
    disabled: ?bool = null,
    /// 只读：能聚焦，拖动和按键不改值
    readonly: ?bool = null,
    /// 读屏念的取值文字；不写时念数字
    value_text: ?[]const u8 = null,
};

pub const docs = .{
    .tone = "已选范围与滑块描边的色调，默认 accent",
    .size = "字号档位，滑块与轨道随之缩放；inherit 跟着上下文",
    .min = "最小值，默认 0",
    .max = "最大值，默认 100",
    .step = "步长，默认 1；取值总是对齐到 min + n × step",
    .big_step = "Page Up / Page Down 的步长，默认范围的十分之一（至少一个 step）",
    .disabled = "不可用",
    .readonly = "只读：能聚焦，拖动和按键不改值",
    .value_text = "读屏念的取值文字；不写时念数字",
};

pub const managed = .{ .thumb = .{ .a11y = .{ .role, .label, .value_text } } };
pub const Props = ui.PropsOf(@This());

/// 滑块直径（lg + xs = 1.25em）
const thumb_em: f32 = 1.25;

fn toneTable() std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) {
    var t: std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) = .{};
    for (@typeInfo(Tone).@"enum".field_names) |name| {
        const fill: ui.Color = if (std.mem.eql(u8, name, "neutral")) .inverse_surface else @field(ui.Color, name);
        @field(t, name) = .{ .range = .{ .look = .{ .background = fill } }, .thumb = .{ .look = .{ .border = .{ .color = fill } } } };
    }
    return t;
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 两端各留半个滑块：滑块在两头时不伸出盒子；点击区域至少 24px
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .width = .fill, .min_height = .control },
            .input = .{ .cursor = .pointer },
            .states = .{ .disabled = .{ .opacity = .disabled } },
            .raw = .{ .padding_x_em = thumb_em / 2, .min_height_px = 24 },
        },
        .rail = .{ .layout = .{ .direction = .row, .align_items = .center, .grow = .on }, .input = .{ .follow_parent = .on }, .raw = .{ .height_em = thumb_em } },
        .track = .{ .layout = .{ .grow = .on, .overflow = .clip }, .look = .{ .background = .fill, .radius = .{ .all = .full } }, .raw = .{ .height_em = 0.375 } },
        .range = .{ .layout = .{ .height = .fill } },
        .thumb = .{
            .look = .{ .background = .surface, .radius = .{ .all = .full }, .shadow = .sm, .border = .{ .width = .xs } },
            .input = .{ .focusable = .on, .cursor = .grab, .cursor_pressed = .grabbing },
            .a11y = .{ .role = .slider },
            .states = .{ .focus = .{ .ring = .accent } },
            .raw = .{ .width_em = thumb_em, .height_em = thumb_em, .margin_left_em = -thumb_em / 2 },
        },
    },
    .variants = .{
        .tone = toneTable(),
        .size = ui.axisTable(Part, .root, "text", "size", Size),
    },
};

/// 跨帧：上一帧的根、滑轨、滑块的 id，上一帧有没有按着（松开时 committed）
const State = struct { root: u64 = 0, rail: u64 = 0, thumb: u64 = 0, dragging: bool = false };

fn snap(v: f32, min: f32, max: f32, step: f32) f32 {
    const s = if (step > 0) @round((v - min) / step) * step + min else v;
    return std.math.clamp(s, min, max);
}

pub fn slider(g: *Gui, label: []const u8, value: *f32, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    const fs = field_mod.stateOf(g);
    const disabled = m.disabled orelse fs.disabled;
    const readonly = m.readonly orelse fs.readonly;
    const min = m.min orelse 0;
    const max = @max(m.max orelse 100, min);
    const step = m.step orelse 1;
    const big = m.big_step orelse @max(step, (max - min) / 10);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);
    var r = el.response();
    const s = g.state(State, r.id ^ 0x511D_E400, .{});
    const in = g.input();
    const editable = !disabled and !readonly;
    const before = value.*;

    // 按在根、滑轨或滑块上：跳到指针处并接着拖（按上一帧滑轨的位置换算）
    const pressing = editable and in.pressed != 0 and (in.pressed == s.root or in.pressed == s.thumb);
    if (pressing) {
        if (g.core.lastRect(s.rail)) |rect| if (rect[2] > 0) {
            const k = (in.pointer[0] - rect[0]) / rect[2];
            value.* = snap(min + k * (max - min), min, max, step);
        };
    }
    if (pressing and in.press_started and s.thumb != 0) g.core.requestFocus(s.thumb);
    if (s.dragging and !pressing) r.committed = true;
    s.dragging = pressing;
    // 键盘：焦点在滑块上
    if (in.focused == s.thumb and s.thumb != 0 and editable) {
        var v = value.*;
        const d = @as(f32, @floatFromInt(in.arrow[0])) - @as(f32, @floatFromInt(in.arrow[1]));
        if (d != 0) v += d * step;
        if (in.page != 0) v -= @as(f32, @floatFromInt(in.page)) * big;
        for (in.edits) |e| switch (e.key) {
            .home => v = min,
            .end => v = max,
            else => {},
        };
        if (v != value.*) {
            value.* = snap(v, min, max, step);
            r.committed = true;
        }
    }
    if (editable) if (in.range_assign.forNode(s.thumb, min, max)) |requested| {
        value.* = snap(@floatCast(requested), min, max, step);
        r.committed = true;
    };
    if (value.* != before) r.changed = true;

    const pct = if (max > min) std.math.clamp((value.* - min) / (max - min) * 100, 0, 100) else 0;
    s.root = r.id;
    {
        _ = g.core.key(0x2A11);
        const rail = el.child(.rail, "");
        defer rail.close();
        s.rail = rail.id();
        {
            const track = rail.child(.track, "");
            defer track.close();
            track.leafWith(.range, "", &.{ .raw = .{ .width_pct = pct, .left_pct = 0 } });
        }
        const text = m.value_text orelse g.core.fmt("{d}", .{value.*});
        var patch: ui.KitDiv = .{ .a11y = .{ .label = label, .value_text = text }, .raw = .{ .left_pct = pct } };
        fs.describe(&patch, null);
        if (disabled) patch.input.disabled = .on;
        s.thumb = rail.leafId(.thumb, "", &patch);
        ui.a11y.setRange(&g.core, s.thumb, .{ .value = value.*, .min = min, .max = max, .small = @max(0, step), .large = @max(0, big), .readonly = !editable });
    }
    return r;
}

// ───────────── 测试 ─────────────

test "滑块：点轨道跳过去、拖动跟着走、松开 committed；方向键 ±step、Page ±big_step、Home / End；只读不改" {
    const D = struct {
        v: f32 = 50,
        ro: f32 = 30,
        commits: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .width = .fill } });
            defer col.end();
            if (g.slider("音量", &d.v, .{}).committed) d.commits += 1;
            _ = g.slider("只读", &d.ro, .{ .readonly = true });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400 });
    try h.frame();
    try h.frame();
    const thumb = try h.get(.{ .component = "slider", .part = "thumb" });
    const rail = try h.get(.{ .component = "slider", .part = "rail" });
    try std.testing.expectEqual(ui.Role.slider, thumb.node.props.a11y.role);
    // 滑块中心对准 50%
    try std.testing.expectApproxEqAbs(rail.box.x + rail.box.w / 2, thumb.box.x + thumb.box.w / 2, 1);
    // 按在轨道 25% 处：跳到 25；拖到 75%：75；松开 committed
    h.pointer.x = rail.box.x + rail.box.w * 0.25;
    h.pointer.y = rail.box.y + rail.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    try std.testing.expectApproxEqAbs(@as(f32, 25), d.v, 1);
    h.pointer.x = rail.box.x + rail.box.w * 0.75;
    try h.frame();
    try std.testing.expectApproxEqAbs(@as(f32, 75), d.v, 1);
    h.pointer.down = false;
    try h.frame();
    try std.testing.expectEqual(@as(u32, 1), d.commits);
    // 键盘（按下时焦点已经给了滑块）
    d.v = 50;
    try h.press(.right);
    try std.testing.expectEqual(@as(f32, 51), d.v);
    try h.press(.page_up);
    try std.testing.expectEqual(@as(f32, 61), d.v);
    try h.press(.home);
    try std.testing.expectEqual(@as(f32, 0), d.v);
    try h.press(.end);
    try std.testing.expectEqual(@as(f32, 100), d.v);
    // 只读：点了不变
    try h.click(.{ .component = "slider", .part = "thumb", .nth = 1 });
    try std.testing.expectEqual(@as(f32, 30), d.ro);
}
