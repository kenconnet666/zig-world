//! 渐变编辑：一条颜色渐变由几个色标（位置 0～1、颜色）定——粒子的颜色随寿命、热力图的色带、主题的背景渐变。
//! 对照 vue-tsx-pro input/color/GradientField。
//!
//!   var fade: kit.gradient_field.Gradient = .init(&.{ .{ .offset = 0, .color = 0xffe680ff }, .{ .offset = 1, .color = 0x33333300 } });
//!   const r = g.gradientField("颜色随寿命", &fade, .{});
//!   if (r.committed) history.record(fade);         // 一次操作结束（松开、按键、加删、改颜色）：拖动中不记，撤销一步回到拖之前
//!
//! 同对面：上面是渐变条（透明的地方露出棋盘格），下面是色标；选中的色标在最下面改颜色（ColorField，带透明度）和位置（NumberField，百分数），
//! 还有删除按钮（至少留一个）。拖色标改位置（按 step 对齐，越过别的色标时重新排序、选中跟着它），双击渐变条在那里加一个色标
//!（颜色取渐变在那一点的颜色）。色标按顺序各占一个 Tab 位置（role slider，读屏念“色标 N”和“位置%，颜色”）；
//! ←→↑↓ 按 step 挪（Shift 十倍）、Home / End 到两端、Delete / Backspace 删除、Insert 在这个和下一个中间加一个。外观：渐变条高 1.25em、圆角 sm、细描边、“复制”光标；
//! 色标 1em 见方、圆角 sm、粗描边，选中是品牌色描边加一圈；轨道两头各留半个色标。
//!
//! 和 vue-tsx-pro 的不同：值是定长的 `Gradient`（最多 16 个色标，颜色是 0xRRGGBBAA 整数；不用分配器、能整个复制给撤销），
//! 对面是 GradientStop 数组和 #hex 字符串；结果是这一帧的 changed / committed（对面是 onValueCommit）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const field_mod = @import("field.zig");

pub const Part = enum {
    root,
    /// 渐变条（双击加色标）
    bar,
    /// 渐变条里的一段（相邻两个色标之间的两色渐变，或两头的纯色）
    segment,
    /// 放色标的轨道
    stops,
    stop,
    /// 选中色标的编辑行（颜色、位置、删除）
    editor,
    pub const component = "gradient_field";
};

pub const Look = struct { disabled: bool = false, locked: bool = false };

pub const Own = struct {
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
    /// 色标位置对齐的步长（拖动、方向键）
    step: ?f32 = null,
    /// 能改透明度
    alpha: ?bool = null,
};

pub const docs = .{
    .disabled = "不可用",
    .readonly = "只读：能聚焦、读屏念色标，拖动与按键不改值",
    .invalid = "校验未通过（跟着所在的 Field）",
    .step = "色标位置对齐的步长（拖动、方向键），默认 0.01",
    .alpha = "能改透明度（取色器里的不透明度滑块），默认 true",
};

pub const managed = .{ .root = .{ .a11y = .{.role} }, .stop = .{ .a11y = .{ .role, .label, .value_text } } };
pub const Props = ui.PropsOf(@This());

/// 色标边长（em）：轨道两头各留一半
const stop_em: f32 = 1;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xs, .width = .fill, .min_width = .none }, .a11y = .{ .role = .group } },
        // 透明的地方露出棋盘格（对面 10px 的图块、一格 5px）
        .bar = .{
            .layout = .{ .width = .fill, .overflow = .clip },
            .look = .{ .radius = .{ .all = .sm }, .border = .{ .width = .xxs, .color = .border } },
            .input = .{ .cursor = .copy },
            .raw = .{ .height_em = 1.25, .checker_em = 0.36 },
        },
        .segment = .{ .layout = .{ .position = .absolute, .height = .fill }, .a11y = .{ .hidden = .on } },
        // 两头各留半个色标（外边距，同对面：绝对定位的色标按轨道的内边距盒算百分比），色标在 0、1 时不伸出去
        .stops = .{ .layout = .{ .align_self = .stretch }, .raw = .{ .height_em = stop_em, .margin_x_em = stop_em / 2 } },
        .stop = .{
            .layout = .{ .position = .absolute },
            .look = .{ .radius = .{ .all = .sm }, .border = .{ .width = .xs, .color = .border } },
            .input = .{ .focusable = .on, .cursor = .resize_x },
            .a11y = .{ .role = .slider },
            .states = .{ .focus = .{ .ring = .accent } },
            .raw = .{ .width_em = stop_em, .height_em = stop_em, .margin_left_em = -stop_em / 2 },
        },
        .editor = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .wrap = .on } },
    },
    .variants = .{
        .disabled = .{ .@"true" = .{ .root = .{ .look = .{ .opacity = .disabled } } } },
        .locked = .{ .@"true" = .{ .bar = .{ .input = .{ .cursor = .default } }, .stop = .{ .input = .{ .cursor = .default } } } },
    },
};

const Self = @This();

/// 一个色标：位置（0～1）、颜色（0xRRGGBBAA）
pub const Stop = struct { offset: f32, color: u32 };

pub const max_stops = 16;

/// 一条渐变：色标按 offset 从小到大，至少一个、最多 16 个
pub const Gradient = struct {
    buf: [max_stops]Stop = undefined,
    len: u8 = 0,

    /// 白 → 黑（同对面的默认值）
    pub const default: Gradient = .init(&.{ .{ .offset = 0, .color = 0xffffffff }, .{ .offset = 1, .color = 0x000000ff } });

    /// 从任意顺序的色标建（排好序、位置夹到 0～1、多于 16 个的丢掉）
    pub fn init(stops: []const Stop) Gradient {
        var out: Gradient = .{};
        for (stops[0..@min(stops.len, max_stops)]) |s| _ = out.insert(s);
        return out;
    }

    pub fn items(g: *const Gradient) []const Stop {
        return g.buf[0..g.len];
    }

    /// 按位置插入（同位置的插在后面），返回下标；满了返回 null
    pub fn insert(g: *Gradient, stop: Stop) ?usize {
        if (g.len >= max_stops) return null;
        var s = stop;
        s.offset = std.math.clamp(s.offset, 0, 1);
        var at: usize = g.len;
        for (g.items(), 0..) |x, i| if (x.offset > s.offset) {
            at = i;
            break;
        };
        @memmove(g.buf[at + 1 .. g.len + 1], g.buf[at..g.len]);
        g.buf[at] = s;
        g.len += 1;
        return at;
    }

    pub fn remove(g: *Gradient, index: usize) void {
        if (index >= g.len) return;
        @memmove(g.buf[index .. g.len - 1], g.buf[index + 1 .. g.len]);
        g.len -= 1;
    }

    /// 改第 index 个色标；位置变了重新排序，返回它的新下标
    pub fn update(g: *Gradient, index: usize, stop: Stop) usize {
        g.remove(index);
        return g.insert(stop).?;
    }

    /// 渐变在 offset 处的颜色（色标范围外取两头的颜色）：相邻两个色标按 sRGB 线性插值（含透明度），同 CSS 的渐变
    pub fn sample(g: *const Gradient, offset: f32) u32 {
        const s = g.items();
        if (s.len == 0) return 0;
        if (offset <= s[0].offset) return s[0].color;
        if (offset >= s[s.len - 1].offset) return s[s.len - 1].color;
        var i: usize = 0;
        while (s[i + 1].offset < offset) i += 1;
        const a = s[i];
        const b = s[i + 1];
        const u = if (b.offset > a.offset) (offset - a.offset) / (b.offset - a.offset) else 0;
        return mix(a.color, b.color, u);
    }
};

/// 两个 0xRRGGBBAA 按通道线性插值（四舍五入）
pub fn mix(a: u32, b: u32, u: f32) u32 {
    var out: u32 = 0;
    inline for (.{ 24, 16, 8, 0 }) |sh| {
        const ca: f32 = @floatFromInt((a >> sh) & 0xff);
        const cb: f32 = @floatFromInt((b >> sh) & 0xff);
        const c: u32 = @intFromFloat(@round(std.math.clamp(ca + (cb - ca) * u, 0, 255)));
        out |= c << sh;
    }
    return out;
}

pub const Result = struct {
    id: u64,
    /// 这一帧值变了（拖动中每帧都算）
    changed: bool = false,
    /// 一次操作结束（松开、按键、加删、改颜色或位置）：撤销按它记
    committed: bool = false,
};

/// 跨帧：上一帧渐变条、轨道、各色标的 id；选中的色标、正在拖的（重排后跟着它）、焦点要不要跟过去
const State = struct {
    bar: u64 = 0,
    track: u64 = 0,
    stops: [max_stops]u64 = @splat(0),
    selected: usize = 0,
    dragging: ?usize = null,
    moved: bool = false,
    refocus: bool = false,
};

fn snap(v: f32, step: f32) f32 {
    const s = if (step > 0) @round(v / step) * step else v;
    // 去掉浮点尾差（同对面的 round(v * 10000) / 10000）
    return std.math.clamp(@round(s * 10000) / 10000, 0, 1);
}

pub fn gradientField(g: *Gui, label: []const u8, value: *Gradient, o: Props) Result {
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const locked = disabled or readonly;
    const step = m.step orelse 0.01;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .disabled = disabled, .locked = locked }));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    var r: Result = .{ .id = el.id() };
    const s = g.state(State, r.id ^ 0x6AD1_E000, .{});
    const in = g.input();
    if (value.len == 0) value.* = .default;
    s.selected = @min(s.selected, value.len - 1);

    // ─── 拖色标：按下时按在哪个就拖哪个，重排后跟着它（按上一帧轨道的位置换算） ───
    if (in.press_started) for (s.stops[0..value.len], 0..) |id, i| if (id != 0 and in.pressed == id) {
        s.selected = i;
        s.dragging = if (locked) null else i;
        s.moved = false;
    };
    if (s.dragging) |i| {
        if (in.pressed == 0) {
            if (s.moved) r.committed = true;
            s.dragging = null;
            s.refocus = true;
        } else if (g.core.lastRect(s.track)) |rect| if (rect[2] > 0) {
            const offset = snap((in.pointer[0] - rect[0]) / rect[2], step);
            if (offset != value.buf[i].offset) {
                var stop = value.buf[i];
                stop.offset = offset;
                const at = value.update(i, stop);
                s.dragging = at;
                s.selected = at;
                s.moved = true;
                s.refocus = true;
                r.changed = true;
            }
        };
    }
    // ─── 双击渐变条：在那里加一个色标（颜色取那一点的渐变色） ───
    if (!locked and in.clicked != 0 and in.clicked == s.bar and in.click_count == 2) if (g.core.lastRect(s.bar)) |rect| if (rect[2] > 0) {
        const offset = snap((in.pointer[0] - rect[0]) / rect[2], 0);
        if (value.insert(.{ .offset = offset, .color = value.sample(offset) })) |at| {
            s.selected = at;
            s.refocus = true;
            r.changed = true;
            r.committed = true;
        }
    };
    // ─── 键盘：焦点在色标上（重排后焦点还没跟过去时不算：那个 id 已经是别的色标了） ───
    if (!s.refocus) for (s.stops[0..value.len], 0..) |id, i| {
        if (id == 0 or in.focused != id) continue;
        s.selected = i;
        if (locked) break;
        var shift = in.shift;
        var target: ?f32 = null;
        var remove = false;
        var add = false;
        for (in.edits) |e| {
            if (e.shift) shift = true;
            switch (e.key) {
                .home => target = 0,
                .end => target = 1,
                .delete, .backspace => remove = true,
                .insert => add = true,
                else => {},
            }
        }
        // Insert：在这个和下一个色标中间加一个（最后一个往后 0.1），颜色取那一点的渐变色
        if (add) {
            const here = value.buf[i].offset;
            const at = snap(if (i + 1 < value.len) (here + value.buf[i + 1].offset) / 2 else @min(1, here + 0.1), 0);
            if (value.insert(.{ .offset = at, .color = value.sample(at) })) |k| {
                s.selected = k;
                s.refocus = true;
                r.changed = true;
                r.committed = true;
            }
            break;
        }
        const d = @as(f32, @floatFromInt(in.arrow[0])) - @as(f32, @floatFromInt(in.arrow[1]));
        if (d != 0) target = value.buf[i].offset + d * step * @as(f32, if (shift) 10 else 1);
        if (remove and value.len > 1) {
            value.remove(i);
            s.selected = @min(i, value.len - 1);
            s.refocus = true;
            r.changed = true;
            r.committed = true;
        } else if (target) |t| {
            var stop = value.buf[i];
            stop.offset = snap(t, 0);
            if (stop.offset != value.buf[i].offset) {
                s.selected = value.update(i, stop);
                s.refocus = true;
                r.changed = true;
                r.committed = true;
            }
        }
        break;
    };

    // ─── 渐变条：相邻两个色标之间一段两色渐变，两头是纯色 ───
    const stops = value.items();
    _ = g.core.key(0xBA2);
    const bar = el.child(.bar, "");
    s.bar = bar.id();
    {
        defer bar.close();
        const first = stops[0];
        const last = stops[stops.len - 1];
        segment(g, bar, 0, 0, first.offset, first.color, first.color);
        for (stops[0 .. stops.len - 1], stops[1..], 1..) |a, b, k| segment(g, bar, k, a.offset, b.offset, a.color, b.color);
        segment(g, bar, stops.len, last.offset, 1, last.color, last.color);
    }
    if (!locked) g.tooltip(.{ .id = s.bar }, g.t(.gradient_add_hint), .{});

    // ─── 色标 ───
    _ = g.core.key(0x5709);
    const track = el.child(.stops, "");
    s.track = track.id();
    for (stops, 0..) |stop, i| {
        const pct = stop.offset * 100;
        var d: ui.KitDiv = .{
            .a11y = .{ .label = g.tf(.gradient_stop, &.{g.core.fmt("{d}", .{i + 1})}), .value_text = g.tf(.gradient_stop_value, &.{ g.core.fmt("{d}", .{@round(pct)}), g.core.fmt("#{x:0>8}", .{stop.color}) }) },
            .raw = .{ .left_pct = pct, .background_rgba = stop.color },
        };
        if (i == s.selected) {
            d.look.border = .{ .color = .accent };
            d.look.halo = .accent;
        }
        if (disabled) d.input.disabled = .on;
        _ = g.core.key(0x5700_0000 + @as(u64, i));
        s.stops[i] = track.leafId(.stop, "", &d);
        ui.a11y.setRange(&g.core, s.stops[i], .{ .value = @round(pct), .min = 0, .max = 100, .small = step * 100, .large = step * 1000, .readonly = locked });
    }
    track.close();
    // 重排、加删后焦点跟着选中的色标（它的 id 按下标算，换了位置就换了 id）
    if (s.refocus and s.dragging == null) {
        s.refocus = false;
        g.core.requestFocus(s.stops[s.selected]);
    }

    // ─── 编辑行：选中色标的颜色、位置、删除 ───
    _ = g.core.key(0xED17);
    const editor = el.child(.editor, "");
    defer editor.close();
    const i = s.selected;
    var color = value.buf[i].color;
    // 宽度同对面：原生 input 默认 size=20 撑出的 224px（字号 13 时），这边按内容收缩，写明
    if (g.colorField(g.t(.gradient_stop_color), &color, .{ .size = .sm, .alpha = m.alpha orelse true, .disabled = disabled, .readonly = readonly, .raw = .{ .width_em = 17.25 } }).changed and color != value.buf[i].color) {
        value.buf[i].color = color;
        r.changed = true;
        r.committed = true;
    }
    var offset: f64 = value.buf[i].offset;
    _ = g.numberField(g.t(.gradient_stop_offset), &offset, .{ .size = .sm, .percent = true, .min = 0, .max = 1, .step = step, .disabled = disabled, .readonly = readonly, .raw = .{ .width_em = 7 } });
    const new_offset = snap(@floatCast(offset), 0);
    if (new_offset != value.buf[i].offset) {
        var stop = value.buf[i];
        stop.offset = new_offset;
        s.selected = value.update(i, stop);
        r.changed = true;
        r.committed = true;
    }
    if (value.len > 1) {
        if (g.iconButton(g.t(.gradient_stop_remove), &kit.lucide.trash_2, .{ .size = .sm, .disabled = locked }).clicked and !locked) {
            value.remove(s.selected);
            s.selected = @min(s.selected, value.len - 1);
            r.changed = true;
            r.committed = true;
        }
    }
    return r;
}

/// 渐变条里 from～to（0～1）的一段；空的不建
fn segment(g: *Gui, bar: ui.El(Self), k: usize, from: f32, to: f32, a: u32, b: u32) void {
    if (to <= from) return;
    _ = g.core.key(0x5E60_0000 + @as(u64, k));
    bar.leafWith(.segment, "", &.{ .raw = .{ .left_pct = from * 100, .width_pct = (to - from) * 100, .gradient = .{ .from = a, .to = b, .angle = 90 } } });
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "渐变：按位置插入、改位置重排、取某一点的颜色（含透明度，范围外取两头）" {
    var gr: Gradient = .init(&.{ .{ .offset = 1, .color = 0x00000000 }, .{ .offset = 0, .color = 0xff0000ff } });
    try testing.expectEqual(@as(f32, 0), gr.items()[0].offset);
    try testing.expectEqual(@as(u32, 0x80000080), gr.sample(0.5));
    try testing.expectEqual(@as(u32, 0xff0000ff), gr.sample(-1));
    try testing.expectEqual(@as(?usize, 1), gr.insert(.{ .offset = 0.5, .color = 0x00ff00ff }));
    try testing.expectEqual(@as(u32, 0x00ff00ff), gr.sample(0.5));
    // 把中间的挪到 0.9 → 仍是第 1 个；把第一个挪到 0.95 → 变成第 1 个
    try testing.expectEqual(@as(usize, 1), gr.update(1, .{ .offset = 0.9, .color = 0x00ff00ff }));
    try testing.expectEqual(@as(usize, 1), gr.update(0, .{ .offset = 0.95, .color = 0xff0000ff }));
    try testing.expectEqual(@as(u32, 0x00ff00ff), gr.items()[0].color);
}

test "渐变编辑：每段是相邻色标的两色渐变；拖色标越过别的重排、松开 committed；双击加色标取那一点的颜色；键盘挪动、删除、Insert 加一个" {
    const D = struct {
        v: Gradient = .init(&.{ .{ .offset = 0, .color = 0xff0000ff }, .{ .offset = 0.5, .color = 0x00ff00ff }, .{ .offset = 1, .color = 0x0000ffff } }),
        commits: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            if (g.gradientField("颜色", &d.v, .{}).committed) d.commits += 1;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 414, .height = 300 });
    for (0..2) |_| try h.frame();
    const segs = try h.all(.{ .component = "gradient_field", .part = "segment" });
    try testing.expectEqual(@as(usize, 2), segs.len);
    try testing.expectEqual(@as(u32, 0xff0000ff), segs[0].node.props.raw.gradient.?.from);
    try testing.expectEqual(@as(u32, 0x00ff00ff), segs[0].node.props.raw.gradient.?.to);
    const stops = try h.all(.{ .component = "gradient_field", .part = "stop" });
    try testing.expectEqual(@as(usize, 3), stops.len);
    try testing.expectEqual(ui.Role.slider, stops[1].node.props.a11y.role);
    try testing.expectEqualStrings("色标 2", stops[1].node.props.a11y.label.?);
    try testing.expectEqualStrings("50%，#00ff00ff", stops[1].node.props.a11y.value_text.?);
    // 三个色标等距：轨道两头各留半个色标
    try testing.expectApproxEqAbs(stops[1].box.x - stops[0].box.x, stops[2].box.x - stops[1].box.x, 0.6);
    // 色标中心在轨道的 0%、50%、100%：轨道两头各留半个色标（字号 14，半个是 7）
    try testing.expectApproxEqAbs(@as(f32, 0), stops[0].box.x, 0.6);
    try testing.expectApproxEqAbs(@as(f32, 414), stops[2].box.x + stops[2].box.w, 0.6);
    const right = stops[2].box.x + stops[2].box.w + 30;
    // 把中间的（绿）拖到最右边：变成最后一个，松开 committed 一次
    h.pointer.x, h.pointer.y = stops[1].center();
    h.pointer.down = true;
    try h.frame();
    h.pointer.x = right;
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(u32, 0x00ff00ff), d.v.items()[2].color);
    try testing.expectEqual(@as(f32, 1), d.v.items()[2].offset);
    try testing.expectEqual(@as(u32, 0), d.commits);
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(u32, 1), d.commits);
    // 焦点跟着绿色标（现在是第 3 个）：← 挪一个步长（排到蓝色前面、第 2 个）、Shift+← 十个
    try h.frame();
    try h.press(.left);
    try testing.expectEqual(@as(u32, 0x00ff00ff), d.v.items()[1].color);
    try testing.expectApproxEqAbs(@as(f32, 0.99), d.v.items()[1].offset, 1e-4);
    try h.frameWith(.{ .arrow = .{ -1, 0 }, .edits = &.{.{ .key = .left, .shift = true }} });
    try testing.expectApproxEqAbs(@as(f32, 0.89), d.v.items()[1].offset, 1e-4);
    // Delete 删掉它
    try h.press(.delete);
    try testing.expectEqual(@as(u8, 2), d.v.len);
    // 双击渐变条正中：加一个色标，颜色是红蓝的中间
    try h.frame();
    try h.doubleClick(.{ .component = "gradient_field", .part = "bar" });
    try testing.expectEqual(@as(u8, 3), d.v.len);
    try testing.expectEqual(@as(u32, 0x800080ff), d.v.items()[1].color);
    // Insert：焦点在新加的（0.5）上，在它和蓝（1）中间加一个
    try h.frame();
    try h.press(.insert);
    try testing.expectEqual(@as(u8, 4), d.v.len);
    try testing.expectApproxEqAbs(@as(f32, 0.75), d.v.items()[2].offset, 1e-4);
}
