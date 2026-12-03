//! 滑块：在一个范围里拖动选值（音量、强度、价格）。WAI-ARIA 的 Slider 模式。对照 vue-tsx-pro input/choice/Slider。
//!
//!   _ = g.slider("音量", &app.volume, .{});                                       // 单值：*f32
//!   if (g.slider("价格", &price, .{ .min = 0, .max = 1000, .step = 50 }).committed) save();
//!   _ = g.slider("价格", &range, .{ .marks = &.{ .{ .value = 0 }, .{ .value = 500, .label = "500" } } });  // 范围：*[2]f32
//!   _ = g.slider("音量", &v, .{ .orientation = .vertical });                       // 竖向：底端是最小值，高 10em
//!
//! 第一个参数是读屏名称。点在轨道任意位置直接跳过去并接着拖；按住拖动时值实时写回，松开（或按键）时 committed 为真
//!（保存、发请求放在那里）。键盘同对面：方向键 ±step（左 / 下减、右 / 上加），Page Up / Page Down ±big_step，Home / End 到两端。
//! 范围（值是 [低, 高]）：两个滑块各自可聚焦、可拖动，不能交叉；点轨道移动离得近的那个（重合时往高处去的拿高的）；
//! 读屏名称后面加“最小值”“最大值”，取值范围互相限制（同 WAI-ARIA 多滑块），Home / End 到各自能去的两头。
//! 刻度（marks）：轨道里的小圆点（在已选范围里的换成色调上的对比色），有文字时写在下方（竖向时右侧），组件留出位置。
//! 外观同对面：轨道是填充色、粗 0.375em、圆角 full；已选范围和滑块描边是色调色（状态色用它的文字色，同对面 toneFillStyles）；
//! 滑块直径 1.25em（lg + xs）、表面色、2px 描边、阴影 sm；两端各留半个滑块的边距（滑块在最小、最大值时不伸出组件的盒子）；
//! 点击区域至少 24px。在 Field 里时沿用它的不可用、只读。
//!
//! 和 vue-tsx-pro 的不同：值是 f32 指针（单值）或 [2]f32 指针（范围），读屏的取值文字是这一帧写好的 value_text / value_texts（对面是函数）。
//! 未做（记下）：从右到左排版。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const field_mod = @import("field.zig");

pub const Part = enum {
    root,
    /// 轨道和滑块所在的一条（滑块、刻度文字按它定位）
    rail,
    track,
    range,
    thumb,
    /// 轨道里的刻度点
    mark,
    /// 刻度文字
    mark_label,
    pub const component = "slider";
};

pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Orientation = enum { horizontal, vertical };
/// 轨道上的一个刻度
pub const Mark = struct {
    value: f32,
    /// 刻度下方（竖向时右侧）的文字
    label: ?[]const u8 = null,
};
pub const Look = struct { tone: Tone = .accent, size: Size = .inherit, orientation: Orientation = .horizontal };

pub const Own = struct {
    tone: ?Tone = null,
    size: ?Size = null,
    /// 方向：horizontal 横向（默认），vertical 竖向（底端是最小值，高 10em）
    orientation: ?Orientation = null,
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
    /// 刻度：值和可选的文字；有文字时下方（竖向时右侧）留出位置
    marks: ?[]const Mark = null,
    /// 读屏念的取值文字；不写时念数字
    value_text: ?[]const u8 = null,
    /// 范围时两个滑块各自念的取值文字（低、高）；不写时用 value_text 或数字
    value_texts: ?[2][]const u8 = null,
};

pub const docs = .{
    .tone = "已选范围与滑块描边的色调，默认 accent",
    .size = "字号档位，滑块与轨道随之缩放；inherit 跟着上下文",
    .orientation = "方向：horizontal 横向（默认），vertical 竖向（底端是最小值，高 10em）",
    .min = "最小值，默认 0",
    .max = "最大值，默认 100",
    .step = "步长，默认 1；取值总是对齐到 min + n × step",
    .big_step = "Page Up / Page Down 的步长，默认范围的十分之一（至少一个 step）",
    .disabled = "不可用",
    .readonly = "只读：能聚焦，拖动和按键不改值",
    .marks = "刻度：`.{ .value = 50, .label = \"50\" }` 的列表；有文字时下方（竖向时右侧）留出位置",
    .value_text = "读屏念的取值文字；不写时念数字",
    .value_texts = "范围时两个滑块各自念的取值文字（低、高）",
};

pub const managed = .{ .thumb = .{ .a11y = .{ .role, .label, .value_text } } };
pub const Props = ui.PropsOf(@This());

/// 滑块直径（lg + xs = 1.25em）
const thumb_em: f32 = 1.25;
/// 轨道粗细（xs × 1.5 = 0.375em）
const track_em: f32 = 0.375;
/// 刻度文字（sm）和组件字号（md）之比：对面按组件字号写的偏移换成刻度文字自己的 em
const label_em: f32 = 14.0 / 13.0;

/// 色调色（同对面 toneFillStyles 的 --tone-fill）：中性是反色表面，状态色用它的文字色（实底在浅色主题里太浅）
fn fillOf(comptime name: []const u8) ui.Color {
    if (std.mem.eql(u8, name, "neutral")) return .inverse_surface;
    if (std.mem.eql(u8, name, "accent")) return .accent;
    return @field(ui.Color, name ++ "_text");
}

/// 色调色上的对比色（--tone-on-fill）：已选范围里的刻度点
fn onFill(t: Tone) ui.Color {
    return switch (t) {
        .neutral => .inverse_text,
        .accent => .accent_contrast,
        else => .background,
    };
}

fn toneTable() std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) {
    var t: std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) = .{};
    for (@typeInfo(Tone).@"enum".field_names) |name| {
        const fill = fillOf(name);
        @field(t, name) = .{ .range = .{ .look = .{ .background = fill } }, .thumb = .{ .look = .{ .border = .{ .color = fill } } } };
    }
    return t;
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .align_items = .center },
            .input = .{ .cursor = .pointer },
            .states = .{ .disabled = .{ .opacity = .disabled } },
        },
        .rail = .{ .layout = .{ .align_items = .center, .grow = .on }, .input = .{ .follow_parent = .on } },
        .track = .{ .layout = .{ .grow = .on, .overflow = .clip }, .look = .{ .background = .fill, .radius = .{ .all = .full } } },
        .range = .{},
        .thumb = .{
            .look = .{ .background = .surface, .radius = .{ .all = .full }, .shadow = .sm, .border = .{ .width = .xs } },
            .input = .{ .focusable = .on, .cursor = .grab, .cursor_pressed = .grabbing },
            .a11y = .{ .role = .slider },
            .states = .{ .focus = .{ .ring = .accent } },
            .raw = .{ .width_em = thumb_em, .height_em = thumb_em },
        },
        // 中心对准取值（两个方向都是平移自身的一半）
        .mark = .{ .look = .{ .background = .border_strong, .radius = .{ .all = .full } }, .raw = .{ .width_em = 0.25, .height_em = 0.25, .translate_pct = .{ -50, -50 } } },
        .mark_label = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm, .line_height = .tight, .wrap = .off }, .a11y = .{ .hidden = .on } },
    },
    .variants = .{
        .tone = toneTable(),
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        // 两端各留半个滑块：滑块在两头时不伸出盒子；点击区域至少 24px
        .orientation = .{
            // 滑轨和轨道一样粗，滑块按负外边距居中、伸出滑轨（同对面：有刻度文字时根只比轨道多出文字的位置）
            .horizontal = .{
                .root = .{ .layout = .{ .direction = .row, .width = .fill }, .raw = .{ .padding_x_em = thumb_em / 2, .min_height_px = 24 } },
                .rail = .{ .layout = .{ .direction = .row }, .raw = .{ .height_em = track_em } },
                .track = .{ .raw = .{ .height_em = track_em } },
                .range = .{ .layout = .{ .height = .fill } },
                .thumb = .{ .raw = .{ .margin_left_em = -thumb_em / 2, .margin_top_em = -(thumb_em - track_em) / 2 } },
                // 对面：top 50% + sm、上移 0.75em（按刻度文字的字号）
                .mark_label = .{ .raw = .{ .translate_pct = .{ -50, 0 }, .margin_top_em = 1.25 * label_em - 0.75 } },
            },
            // 轨道长 10em（对面 height: 10em 加上下各半个滑块的外边距）
            .vertical = .{
                .root = .{ .layout = .{ .direction = .column }, .raw = .{ .height_em = 10 + thumb_em, .padding_y_em = thumb_em / 2, .min_width_px = 24 } },
                .rail = .{ .layout = .{ .direction = .column }, .raw = .{ .width_em = track_em } },
                .track = .{ .raw = .{ .width_em = track_em } },
                .range = .{ .layout = .{ .width = .fill } },
                .thumb = .{ .raw = .{ .margin_top_em = -thumb_em / 2, .margin_left_em = -(thumb_em - track_em) / 2 } },
                // 对面：left 50% + md、竖直居中在刻度上
                .mark_label = .{ .raw = .{ .translate_pct = .{ 0, -50 }, .margin_left_em = 0.75 * label_em } },
            },
        },
    },
};

/// 跨帧：上一帧的根、滑轨、两个滑块的 id；按着时拖的是哪个（松开时 committed）
const State = struct { root: u64 = 0, rail: u64 = 0, thumbs: [2]u64 = .{ 0, 0 }, dragging: ?u1 = null };

fn snap(v: f32, min: f32, max: f32, step: f32) f32 {
    const s = if (step > 0) @round((v - min) / step) * step + min else v;
    return std.math.clamp(s, min, max);
}

/// value 是 `*f32`（单值）或 `*[2]f32`（范围 [低, 高]）
pub fn slider(g: *Gui, label: []const u8, value: anytype, o: Props) ui.Response {
    const is_range = switch (@TypeOf(value)) {
        *f32 => false,
        *[2]f32 => true,
        else => @compileError("slider 的值是 *f32 或 *[2]f32"),
    };
    const m = g.resolve(@This(), o);
    const fs = field_mod.stateOf(g);
    const disabled = m.disabled orelse fs.disabled;
    const readonly = m.readonly orelse fs.readonly;
    const min = m.min orelse 0;
    const max = @max(m.max orelse 100, min);
    const step = m.step orelse 1;
    const big = m.big_step orelse @max(step, (max - min) / 10);
    const look = ui.lookOf(Look, m);
    const vertical = look.orientation == .vertical;
    const marks = m.marks orelse &.{};
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    el.setDisabled(disabled);
    // 有刻度文字时给它留出位置：横向在下方 1.5em，竖向在右侧 3em
    for (marks) |mk| if (mk.label != null) {
        el.patchRoot(if (vertical) &.{ .raw = .{ .padding_right_em = 3 } } else &.{ .layout = .{ .padding = .{ .bottom = .xl } } });
        break;
    };
    var r = el.response();
    const s = g.state(State, r.id ^ 0x511D_E400, .{});
    const in = g.input();
    const editable = !disabled and !readonly;
    const count: usize = if (is_range) 2 else 1;
    // 各滑块的值（单值时只有第一个）
    var vals: [2]f32 = if (is_range) value.* else .{ value.*, value.* };
    const before = vals;
    const Bounds = struct {
        fn of(v: [2]f32, range: bool, i: usize, lo: f32, hi: f32) [2]f32 {
            if (!range) return .{ lo, hi };
            return if (i == 0) .{ lo, v[1] } else .{ v[0], hi };
        }
    };

    // 按在根、滑轨或滑块上：跳到指针处并接着拖（按上一帧滑轨的位置换算）
    const on_thumb: ?u1 = if (in.pressed == 0) null else if (in.pressed == s.thumbs[0]) 0 else if (is_range and in.pressed == s.thumbs[1]) 1 else null;
    const pressing = editable and in.pressed != 0 and (in.pressed == s.root or on_thumb != null);
    if (pressing) {
        if (g.core.lastRect(s.rail)) |rect| if (rect[2] > 0 and rect[3] > 0) {
            const k = if (vertical) (rect[1] + rect[3] - in.pointer[1]) / rect[3] else (in.pointer[0] - rect[0]) / rect[2];
            const target = snap(min + std.math.clamp(k, 0, 1) * (max - min), min, max, step);
            // 刚按下：按在哪个滑块上就拖哪个，按在轨道上拖离得近的（重合时往高处去的拿高的）
            const i: u1 = s.dragging orelse on_thumb orelse if (!is_range) 0 else if (vals[0] == vals[1]) @intFromBool(target > vals[1]) else @intFromBool(@abs(target - vals[0]) > @abs(target - vals[1]));
            if (in.press_started and s.thumbs[i] != 0) g.core.requestFocus(s.thumbs[i]);
            const b = Bounds.of(vals, is_range, i, min, max);
            vals[i] = std.math.clamp(target, b[0], b[1]);
            s.dragging = i;
        };
    } else {
        if (s.dragging != null) r.committed = true;
        s.dragging = null;
    }
    // 键盘：焦点在滑块上
    for (0..count) |i| {
        const id = s.thumbs[i];
        if (id == 0 or !editable) continue;
        const b = Bounds.of(vals, is_range, i, min, max);
        if (in.focused == id) {
            var v = vals[i];
            const d = @as(f32, @floatFromInt(in.arrow[0])) - @as(f32, @floatFromInt(in.arrow[1]));
            if (d != 0) v += d * step;
            if (in.page != 0) v -= @as(f32, @floatFromInt(in.page)) * big;
            for (in.edits) |e| switch (e.key) {
                .home => v = b[0],
                .end => v = b[1],
                else => {},
            };
            if (v != vals[i]) {
                vals[i] = std.math.clamp(snap(v, min, max, step), b[0], b[1]);
                r.committed = true;
            }
        }
        if (in.range_assign.forNode(id, b[0], b[1])) |requested| {
            vals[i] = std.math.clamp(snap(@floatCast(requested), min, max, step), b[0], b[1]);
            r.committed = true;
        }
    }
    if (is_range) value.* = vals else value.* = vals[0];
    if (!std.meta.eql(vals, before)) r.changed = true;

    // 父级传入超出范围的值时按范围内显示（不改父级的值）
    const pctOf = struct {
        fn f(v: f32, lo: f32, hi: f32) f32 {
            return if (hi > lo) (std.math.clamp(v, lo, hi) - lo) / (hi - lo) * 100 else 0;
        }
    }.f;
    const start: f32 = if (is_range) pctOf(vals[0], min, max) else 0;
    const end: f32 = pctOf(if (is_range) vals[1] else vals[0], min, max);
    s.root = r.id;
    _ = g.core.key(0x2A11);
    const rail = el.child(.rail, "");
    defer rail.close();
    s.rail = rail.id();
    {
        const track = rail.child(.track, "");
        defer track.close();
        track.leafWith(.range, "", if (vertical) &.{ .raw = .{ .height_pct = end - start, .top_pct = 100 - end } } else &.{ .raw = .{ .width_pct = end - start, .left_pct = start } });
        for (marks, 0..) |mk, i| {
            const p = pctOf(mk.value, min, max);
            var d: ui.KitDiv = .{ .raw = if (vertical) .{ .left_pct = 50, .top_pct = 100 - p } else .{ .left_pct = p, .top_pct = 50 } };
            if (p >= start and p <= end) d.look.background = onFill(look.tone);
            _ = g.core.key(0x3A_0000 + @as(u64, i));
            track.leafWith(.mark, "", &d);
        }
    }
    for (0..count) |i| {
        const v = vals[i];
        const b = Bounds.of(vals, is_range, i, min, max);
        const name = if (is_range) g.core.fmt("{s} {s}", .{ label, g.t(if (i == 0) .range_min else .range_max) }) else label;
        const text = if (m.value_texts) |ts| ts[i] else m.value_text orelse g.core.fmt("{d}", .{v});
        const p = pctOf(v, min, max);
        var patch: ui.KitDiv = .{ .a11y = .{ .label = name, .value_text = text }, .raw = if (vertical) .{ .left_pct = 0, .top_pct = 100 - p } else .{ .left_pct = p } };
        fs.describe(&patch, null);
        if (disabled) patch.input.disabled = .on;
        _ = g.core.key(0x7B_0000 + @as(u64, i));
        s.thumbs[i] = rail.leafId(.thumb, "", &patch);
        ui.a11y.setRange(&g.core, s.thumbs[i], .{ .value = v, .min = b[0], .max = b[1], .small = @max(0, step), .large = @max(0, big), .readonly = !editable });
    }
    for (marks, 0..) |mk, i| {
        const text = mk.label orelse continue;
        const p = pctOf(mk.value, min, max);
        _ = g.core.key(0x3B_0000 + @as(u64, i));
        rail.leafWith(.mark_label, text, &.{ .raw = if (vertical) .{ .left_pct = 50, .top_pct = 100 - p } else .{ .left_pct = p, .top_pct = 50 } });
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

test "滑块范围：两个滑块不交叉、点轨道移动近的那个；名称加最小值 / 最大值；刻度点在范围里换对比色、文字在下方" {
    const D = struct {
        v: [2]f32 = .{ 20, 60 },
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill } });
            defer col.end();
            _ = g.slider("价格", &d.v, .{ .marks = &.{ .{ .value = 0, .label = "0" }, .{ .value = 50, .label = "50" }, .{ .value = 100, .label = "100" } } });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400 });
    try h.frame();
    try h.frame();
    const lo = try h.get(.{ .component = "slider", .part = "thumb" });
    const hi = try h.get(.{ .component = "slider", .part = "thumb", .nth = 1 });
    try t.expectEqualStrings("价格 最小值", lo.node.props.a11y.label.?);
    try t.expectEqualStrings("价格 最大值", hi.node.props.a11y.label.?);
    const rail = try h.get(.{ .component = "slider", .part = "rail" });
    try t.expectApproxEqAbs(rail.box.x + rail.box.w * 0.6, hi.box.x + hi.box.w / 2, 1);
    // 刻度：50 在 [20, 60] 里，换成对比色；0、100 不在
    const marks = try h.all(.{ .component = "slider", .part = "mark" });
    try t.expectEqual(@as(usize, 3), marks.len);
    try t.expectEqual(ui.Color.accent_contrast, marks[1].node.props.look.background);
    try t.expectEqual(ui.Color.border_strong, marks[0].node.props.look.background);
    try t.expectApproxEqAbs(rail.box.x + rail.box.w / 2, marks[1].box.x + marks[1].box.w / 2, 1);
    const label50 = try h.get(.{ .component = "slider", .part = "mark_label", .text = "50" });
    try t.expect(label50.box.y > rail.box.y + rail.box.h / 2);
    try t.expectApproxEqAbs(rail.box.x + rail.box.w / 2, label50.box.x + label50.box.w / 2, 1);
    // 点在 90%：离高的近，高的过去
    h.pointer.x = rail.box.x + rail.box.w * 0.9;
    h.pointer.y = rail.box.y + rail.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try t.expectEqual([2]f32{ 20, 90 }, d.v);
    // 焦点在低的上，End 只能到高的那里（不交叉）
    try h.click(.{ .component = "slider", .part = "thumb" });
    try h.press(.end);
    try t.expectEqual([2]f32{ 90, 90 }, d.v);
}

test "滑块竖向：底端是最小值，轨道长 10em；点上方 25% 处是 75" {
    const D = struct {
        v: f32 = 50,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.slider("音量", &d.v, .{ .orientation = .vertical });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 400 });
    try h.frame();
    try h.frame();
    const root = try h.get(.{ .component = "slider", .part = "root" });
    const rail = try h.get(.{ .component = "slider", .part = "rail" });
    try t.expectApproxEqAbs(@as(f32, 140), rail.box.h, 1);
    try t.expectApproxEqAbs(@as(f32, 140 + 17.5), root.box.h, 1);
    const thumb = try h.get(.{ .component = "slider", .part = "thumb" });
    try t.expectApproxEqAbs(rail.box.y + rail.box.h / 2, thumb.box.y + thumb.box.h / 2, 1);
    try t.expectApproxEqAbs(rail.box.x + rail.box.w / 2, thumb.box.x + thumb.box.w / 2, 1);
    h.pointer.x = rail.box.x + rail.box.w / 2;
    h.pointer.y = rail.box.y + rail.box.h * 0.25;
    h.pointer.down = true;
    try h.frame();
    try t.expectApproxEqAbs(@as(f32, 75), d.v, 1);
}
