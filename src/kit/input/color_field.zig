//! 颜色输入：前面是色块（点开取色器 ColorPicker），后面可以直接输入颜色值。主题编辑器、品牌色设置这类地方用。
//! 对照 vue-tsx-pro input/color/ColorField。
//!
//!   _ = g.colorField("品牌色", &app.brand, .{});                          // brand: u32（0xRRGGBBAA）
//!   _ = g.colorField("强调色", &accent, .{ .presets = &brand_colors });     取色器里带预设
//!
//! - 输入 rgb()、hsl()、颜色名也行，失焦或 Enter 时规范成 #hex 写回；写不成颜色时外壳标为出错，值不变，失焦后恢复成原来的值。
//! - 色块是按钮：点开的弹出框里是 ColorPicker（色板、色相、不透明度、预设与最近使用），改动马上写回；
//!   Esc 或点外面关上（Esc 时焦点回到色块）。外观在各处一样，也能选透明度（原生取色器做不到）。
//! - 在 Field 里时沿用它的出错、不可用、只读；外壳同 TextField（样式、尺寸、圆角、只读、出错一套，取自 text_field 的配方）。
//! 外观同对面：色块 1.25em、圆角 sm、垫棋盘格、内描边是正文色的 14%；输入区是等宽字体（#hex 各位对齐）。
//! 返回值：changed 值改了（输入生效或在取色器里改了）。
//!
//! 和 vue-tsx-pro 的不同：值是整数（对面是 #hex 字符串）；取色器部件写在 `.parts.picker`（类型就是 color_picker.Props）。
//! 未做（记下）：色块悬停放大 1.1 倍、表单提交（name）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const model = @import("color.zig");
const picker = @import("color_picker.zig");
const popover_mod = @import("../overlay/popover.zig");
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");
const tween = @import("../motion/tween.zig");
const Rgba = model.Rgba;

pub const Part = enum {
    root,
    /// 打开取色器的色块（按钮）
    swatch,
    input,
    popover,
    picker,
    pub const component = "color_field";
};

pub const Variant = text_field.Variant;
pub const Size = text_field.Size;
pub const Look = struct { variant: Variant = .surface, size: Size = .inherit, radius: ui.Radius = .md, readonly: bool = false, invalid: bool = false };

pub const Own = struct {
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
    variant: ?Variant = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 取色器里的预设颜色
    presets: ?[]const Rgba = null,
    /// 取色器里有不透明度滑块，默认 true
    alpha: ?bool = null,
};

pub const docs = .{
    .disabled = "不可用",
    .readonly = "只读：能看到颜色、复制取值，不能修改、不能打开取色器",
    .invalid = "校验未通过：危险色描边和焦点环（输入写不成颜色时也是）",
    .variant = "样式：surface 表面色加描边（默认），soft 浅色底没有描边",
    .size = "字号档位；inherit 跟着上下文",
    .radius = "圆角，默认 md",
    .presets = "取色器里的预设颜色，0xRRGGBBAA",
    .alpha = "取色器里有不透明度滑块，默认 true",
};

pub const managed = .{ .swatch = .{ .a11y = .{ .role, .label } }, .input = .{ .a11y = .{ .role, .label, .value_text } } };
pub const sub = .{ .popover = popover_mod, .picker = picker };
pub const Props = ui.PropsOf(@This());

const tf = text_field.recipe;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = tf.base.root,
        .swatch = .{
            .look = .{ .radius = .{ .all = .sm }, .border = .{ .width = .xs, .color = .swatch_ring } },
            .layout = .{ .shrink = .off },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .button },
            .states = .{ .focus = .{ .ring = .accent } },
            .raw = .{ .width_em = 1.25, .height_em = 1.25, .checker_em = 0.25 },
        },
        // 等宽字体：#hex 各位对齐，改一位时不跳动
        .input = blk: {
            var d = tf.base.input;
            d.text.family = .mono;
            break :blk d;
        },
        .popover = .{},
        .picker = .{},
    },
    .variants = .{
        .variant = .{ .surface = .{}, .soft = .{ .root = tf.variants.variant.soft.root } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .readonly = .{ .@"true" = .{ .root = tf.variants.readonly.@"true".root } },
        .invalid = .{ .@"true" = .{ .root = tf.variants.invalid.@"true".root } },
    },
};

const invalid_root: ui.KitDiv = tf.variants.invalid.@"true".root;

const State = struct {
    editor: text_field.Editor = .{},
    /// 正在输入的文字：写成颜色之前不写回值
    draft: std.ArrayList(u8) = .empty,
    /// 输入框跟着的值（调用方改了值、取色器改了值时重写文字）；null 是空值
    synced: ?Rgba = null,
    synced_once: bool = false,
    open: bool = false,
    swatch: u64 = 0,
    swatch_scale: tween.State = .{},

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.draft.deinit(gpa);
    }
};

pub const Result = struct {
    id: u64,
    changed: bool = false,
};

fn setDraft(g: *Gui, s: *State, c: ?Rgba) void {
    var buf: [model.max_len]u8 = undefined;
    s.editor.set(g, &s.draft, if (c) |x| model.format(&buf, x, .hex) else "");
    s.synced = c;
    s.synced_once = true;
}

/// value 是 `*Rgba` 或 `*?Rgba`（可空时空值显示空的输入框、色块只有棋盘格；写不成颜色，标为出错）
pub fn colorField(g: *Gui, label: []const u8, value: anytype, o: Props) Result {
    const optional = comptime @typeInfo(@typeInfo(@TypeOf(value)).pointer.child) == .optional;
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);
    const root = el.response();
    var res: Result = .{ .id = root.id };
    const s = g.state(State, root.id ^ 0xC01F_0000, .{});
    const in = g.input();
    // 值变了（调用方或取色器改的）：文字跟着（正在输入时不打断）
    if (!s.synced_once or (s.synced != @as(?Rgba, value.*) and !s.editor.focused)) setDraft(g, s, value.*);
    const f = s.editor.update(g, &s.draft, .{ .disabled = disabled, .readonly = readonly });
    // Enter 或失焦：写成颜色的写回（规范成 #hex），写不成的恢复
    if (f.enter or f.lost) {
        if (model.parse(s.draft.items)) |c| if (@as(?Rgba, value.*) != c) {
            value.* = c;
            res.changed = true;
        };
        setDraft(g, s, value.*);
    }
    // 写不成颜色：外壳标为出错（同 invalid）
    if (!(m.invalid orelse false) and model.parse(s.draft.items) == null) el.patchRoot(&invalid_root);
    // 点在外壳的空白处：焦点交给输入区
    if (root.clicked and !f.focused and s.editor.input != 0) g.core.requestFocus(s.editor.input);

    // 色块：打开取色器
    _ = g.core.key(0x5A7C);
    const locked = disabled or readonly;
    // 悬停时略微放大到 1.1 倍（同对面 swatchStyles.interactive）；按上一帧的 id 认悬停
    const hovered = !locked and s.swatch != 0 and in.hovered == s.swatch;
    const k: f32 = @floatCast(tween.step(g, &s.swatch_scale, if (hovered) 1.1 else 1, .{ .duration = 0.12 }));
    s.swatch = el.leafId(.swatch, "", &.{
        .a11y = .{ .label = g.t(.color_pick) },
        .input = .{ .focusable = if (locked) .off else .on, .cursor = if (locked) .default else .pointer },
        .raw = .{ .background_rgba = value.*, .scale = if (k != 1) k else null },
    });
    var trigger: ui.Response = .{ .id = s.swatch, .clicked = !locked and in.clicked == s.swatch and s.swatch != 0 };
    if (locked) {
        s.open = false;
        trigger.clicked = false;
    }
    if (popover_mod.popover(g, trigger, &s.open, el.sub(.popover, .{ .label = g.t(.color_pick) }))) |p| {
        defer p.end();
        var pp = el.sub(.picker, .{ .presets = m.presets, .alpha = m.alpha });
        pp.disabled = disabled;
        // 空值时取色器从黑色开始，改了才写回
        var c: Rgba = if (optional) value.* orelse 0x000000FF else value.*;
        if (picker.colorPicker(g, label, &c, pp).changed) {
            value.* = c;
            res.changed = true;
        }
        // 取色器改了值：文字马上跟着
        if (s.synced != @as(?Rgba, value.*) and !f.focused) setDraft(g, s, value.*);
    }

    s.editor.leaf(g, el, .input, s.draft.items, .{ .label = label, .invalid = m.invalid });
    el.reflectChildren();
    return res;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "颜色输入：显示 #hex；输入颜色名回车规范成 #hex；写坏了标出错、失焦恢复；点色块打开取色器、点预设写回；只读打不开" {
    const D = struct {
        c: Rgba = 0x3E63DDFF,
        ro: Rgba = 0x12A594FF,
        empty: ?Rgba = null,
        changes: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md }, .raw = .{ .padding_px = .{ 10, 10, 10, 10 } } });
            defer col.end();
            if (g.colorField("背景色", &d.c, .{ .presets = &.{0xE5484DFF} }).changed) d.changes += 1;
            _ = g.colorField("只读", &d.ro, .{ .readonly = true });
            _ = g.colorField("可空", &d.empty, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 800 });
    try h.frame();
    try h.frame();
    const input_q: ui.Query = .{ .component = "color_field", .part = "input" };
    try testing.expectEqualStrings("#3e63dd", (try h.get(input_q)).node.text);
    try testing.expectEqual(ui.Family.mono, (try h.get(input_q)).node.props.text.family);
    // 可空的空值：输入框是空的、标为出错；输入后写回
    try testing.expectEqualStrings("", (try h.get(.{ .component = "color_field", .part = "input", .nth = 2 })).node.text);
    try testing.expectEqual(ui.Color.danger, (try h.get(.{ .component = "color_field", .part = "root", .nth = 2 })).node.props.look.border.color);
    try h.click(.{ .component = "color_field", .part = "input", .nth = 2 });
    try h.typeText("#123");
    try h.press(.enter);
    try testing.expectEqual(@as(?Rgba, 0x112233FF), d.empty);
    // 颜色名 + 回车：规范成 #hex
    try h.click(input_q);
    try h.press(.select_all);
    try h.typeText("tomato");
    try h.press(.enter);
    try testing.expectEqual(@as(Rgba, 0xFF6347FF), d.c);
    try testing.expectEqualStrings("#ff6347", (try h.get(input_q)).node.text);
    try testing.expectEqual(@as(u32, 1), d.changes);
    // 写坏了：外壳出错；失焦恢复，值不变
    try h.press(.select_all);
    try h.typeText("zz");
    try testing.expectEqual(ui.Color.danger, (try h.get(.{ .component = "color_field" })).node.props.look.border.color);
    try h.press(.tab);
    try h.frame();
    try testing.expectEqualStrings("#ff6347", (try h.get(input_q)).node.text);
    try testing.expectEqual(@as(Rgba, 0xFF6347FF), d.c);
    // 色块悬停放大到 1.1 倍
    try h.hover(.{ .component = "color_field", .part = "swatch" });
    try h.advance(0.2);
    try testing.expectApproxEqAbs(@as(f32, 1.1), (try h.get(.{ .component = "color_field", .part = "swatch" })).node.props.raw.scale.?, 0.001);
    // 点色块：弹出取色器；点预设写回，输入框跟着
    try h.click(.{ .component = "color_field", .part = "swatch" });
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "color_picker", .part = "root" }));
    try h.click(.{ .component = "color_picker", .part = "swatch", .nth = 0 });
    try testing.expectEqual(@as(Rgba, 0xE5484DFF), d.c);
    try h.frame();
    try testing.expectEqualStrings("#e5484d", (try h.get(input_q)).node.text);
    // Esc 关上
    try h.press(.escape);
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "color_picker", .part = "root" }));
    // 只读：点色块打不开
    try h.click(.{ .component = "color_field", .part = "swatch", .nth = 1 });
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "color_picker", .part = "root" }));
}
