//! 取色器（面板）：饱和度 / 明度的色板、色相与不透明度滑块、当前颜色预览、按写法输入、预设与最近使用。
//! 平铺在页面上（主题编辑器）或放进 ColorField 的弹出框。对照 vue-tsx-pro input/color/ColorPicker。
//!
//!   _ = g.colorPicker("品牌色", &app.brand, .{ .presets = &.{ 0x3E63DDFF, 0xE5484DFF, 0x30A46CFF } });   // brand: u32（0xRRGGBBAA）
//!   _ = g.colorPicker("遮罩色", &overlay, .{ .alpha = false });                                              不要透明度
//!
//! - 值是 sRGB 的 0xRRGGBBAA（kit.color.Rgba）；内部按 HSV 记着，拖到灰色、黑色时色相不丢（调用方改了值才重算）。
//! - 色板：按下即跳过去并接着拖（按上一帧色板的位置换算），松开时记进最近使用；把手聚焦后 ←→ 改饱和度、↑↓ 改明度（Shift 一次 10%），
//!   读屏念“饱和度 80%，明度 45%”。
//! - 色相、不透明度是 Slider（同一套键盘与读屏），轨道画成渐变（色相彩虹；棋盘格上从透明到当前颜色）。
//! - 写法在 HEX、RGB、HSL 之间切（ToggleGroup），输入框里写任何 CSS 颜色都认，Enter 或失焦时生效并记进最近使用；
//!   写不成颜色时恢复成当前颜色的写法。正在输入时颜色变了不打断。
//! - 最近使用：同一个界面里的取色器共用，最多 recent_limit 个（默认 8），拖完一次、选了预设、键盘改了、输入后记下。
//! 外观同对面：竖排、间距 sm、宽 16rem；色板 4:3、圆角 md、十字光标；把手 1em、白色 2px 边加一圈 30% 的黑；
//! 预览 2em、圆角 md；预设和最近使用的色格 1.5rem、圆角 sm、间距 0.25rem；色块都垫棋盘格、内描边是正文色的 14%。
//! 返回值：changed 颜色改了；committed 一次修改结束（松开色板、按键、选了预设、输入生效）。在 Field 里时沿用它的不可用。
//!
//! 和 vue-tsx-pro 的不同：值是整数（对面是 #hex 字符串，写法由 model.format 换算）。
//! 把手白边内外各一圈 1px 30% 黑（外圈 halo、内圈 thumb_ring）；色格悬停放大到 1.1 倍（raw.scale）。
//! 未做（记下）：吸管（对面只在支持 EyeDropper 的浏览器里出现；这边要从屏幕取像素，平台层还没有）、
//! 最近使用跨界面保留（现在没有取色器的界面里会清掉）。
const std = @import("std");
const ui = @import("ui");
const tween = @import("../motion/tween.zig");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const model = @import("color.zig");
const slider = @import("slider.zig");
const toggle_group = @import("toggle_group.zig");
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");
const Rgba = model.Rgba;

pub const Part = enum {
    root,
    /// 饱和度 / 明度色板
    area,
    /// 色板上的把手（role slider）
    thumb,
    /// 滑块、预览那一排
    tools,
    /// 两个滑块的外层
    sliders,
    hue,
    alpha,
    /// 当前颜色
    preview,
    /// 写法切换和输入框那一排
    fields,
    format,
    input,
    /// 一组颜色（标题 + 一排）
    group,
    /// 一排颜色的标题（预设、最近使用）
    label,
    swatches,
    swatch,
    /// 把手白边里面的一圈暗边
    thumb_ring,
    pub const component = "color_picker";
};

pub const Look = struct {};

pub const Own = struct {
    /// 有不透明度滑块，默认 true
    alpha: ?bool = null,
    /// 预设的颜色（品牌色、主题色）
    presets: ?[]const Rgba = null,
    /// 显示最近使用的颜色，默认 true
    recent: ?bool = null,
    /// 输入框一开始的写法，默认 hex
    format: ?model.Format = null,
    /// 最近使用最多记几个（同一个界面里的取色器共用一份），默认 8
    recent_limit: ?u8 = null,
    disabled: ?bool = null,
};

pub const docs = .{
    .alpha = "有不透明度滑块，默认 true；false 时值总是不透明的",
    .presets = "预设的颜色（品牌色、主题色），0xRRGGBBAA",
    .recent = "显示最近使用的颜色，默认 true",
    .format = "输入框一开始的写法：hex（默认）、rgb、hsl",
    .recent_limit = "最近使用最多记几个（同一个界面里的取色器共用一份），默认 8",
    .disabled = "不可用（不写时取 Field 的）",
};

pub const managed = .{ .thumb = .{ .a11y = .{ .role, .label, .value_text } }, .swatch = .{ .a11y = .{ .role, .label, .checked } } };
pub const sub = .{ .hue = slider, .alpha = slider, .format = toggle_group, .input = text_field };
pub const Props = ui.PropsOf(@This());

/// 一排：滑块、预览；写法切换与输入框
const row: ui.KitDiv = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm } };

/// 色块：棋盘格垫底、内描边是正文色的 14%（同 vue-tsx-pro swatchStyles；描边画在色块边上，盖住那 1px 的颜色）
fn swatchDiv(size: ui.Raw, radius: ui.Radius) ui.KitDiv {
    var d: ui.KitDiv = .{ .look = .{ .radius = .{ .all = radius }, .border = .{ .width = .xs, .color = .swatch_ring } }, .layout = .{ .shrink = .off } };
    d.raw = size;
    d.raw.checker_em = 0.25;
    return d;
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .sm, .max_width = .fill }, .raw = .{ .width_px = 256 } },
        .area = .{ .look = .{ .radius = .{ .all = .md } }, .input = .{ .cursor = .crosshair }, .raw = .{ .aspect_ratio = 4.0 / 3.0 } },
        .thumb = .{
            .look = .{ .radius = .{ .all = .full }, .border = .{ .width = .sm } },
            .input = .{ .focusable = .on, .cursor = .crosshair },
            .a11y = .{ .role = .slider },
            .states = .{ .focus = .{ .ring = .accent } },
            .raw = .{ .width_em = 1, .height_em = 1, .translate_pct = .{ -50, -50 }, .border_rgba = 0xFFFFFFFF, .halo_rgba = 0x0000004D },
        },
        // 把手白边里面一圈 1px 30% 黑（同对面 box-shadow 的 inset 0 0 0 1px）：铺满白边里面，点不到、对读屏隐藏
        .thumb_ring = .{
            .look = .{ .radius = .{ .all = .full }, .border = .{ .width = .xxs } },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
            .raw = .{ .left_pct = 0, .top_pct = 0, .width_pct = 100, .height_pct = 100, .border_rgba = 0x0000004D },
        },
        .tools = row,
        .sliders = .{ .layout = .{ .direction = .column, .gap = .xs, .grow = .on, .min_width = .none } },
        .hue = .{},
        .alpha = .{},
        .preview = swatchDiv(.{ .width_em = 2, .height_em = 2 }, .md),
        .fields = row,
        .format = .{},
        .input = .{},
        .group = .{ .layout = .{ .direction = .column }, .a11y = .{ .role = .group } },
        .label = .{ .text = .{ .size = .xs }, .look = .{ .foreground = .text_muted } },
        // 色格与间距按 rem（像素）：都落在整像素上，一排看着齐（同对面）
        .swatches = .{ .layout = .{ .direction = .row, .wrap = .on }, .raw = .{ .gap_px = 4 } },
        .swatch = blk: {
            var d = swatchDiv(.{ .width_px = 24, .height_px = 24 }, .sm);
            d.input = .{ .focusable = .on, .cursor = .pointer };
            d.a11y.role = .button;
            d.states = .{ .focus = .{ .ring = .accent } };
            break :blk d;
        },
    },
};

/// 同一个界面里的取色器共用的最近使用（最新的在前）
const Recent = struct {
    items: [32]Rgba = undefined,
    len: u8 = 0,

    fn remember(r: *Recent, c: Rgba, limit: u8) void {
        const cap = @max(@min(limit, r.items.len), 1);
        var keep: [32]Rgba = undefined;
        keep[0] = c;
        var n: usize = 1;
        for (r.items[0..r.len]) |x| if (x != c and n < cap) {
            keep[n] = x;
            n += 1;
        };
        @memcpy(r.items[0..n], keep[0..n]);
        r.len = @intCast(n);
    }
};
const recent_key: u64 = 0xC010_4EC3_7000_0001;

/// 跨帧：HSV、上一帧的部件 id、自己最后写出去的值、输入框
const State = struct {
    hsva: model.Hsva = .{},
    /// 自己最后写出去的值：调用方的值等于它时不重算 HSV（拖到灰色时色相不丢）
    emitted: ?Rgba = null,
    format: model.Format = .hex,
    format_set: bool = false,
    draft: std.ArrayList(u8) = .empty,
    /// 正在输入：颜色变了不改输入框
    typing: bool = false,
    input_focused: bool = false,
    /// 上一帧输入框里显示的颜色和写法（变了才重写）
    shown: ?struct { Rgba, model.Format } = null,
    area: u64 = 0,
    thumb: u64 = 0,
    dragging: bool = false,
    /// 上一帧的色格（预设在前、最近使用在后）：点了哪一格按它认
    swatch_ids: [64]u64 = undefined,
    swatch_colors: [64]Rgba = undefined,
    swatch_n: u8 = 0,
    /// 每格悬停放大的过渡（按格的位置）
    swatch_scale: [64]tween.State = @splat(.{}),

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.draft.deinit(gpa);
    }
};

/// 这一帧的结果
pub const Result = struct {
    id: u64,
    /// 颜色改了
    changed: bool = false,
    /// 一次修改结束（松开色板、按键、选了预设、输入生效）
    committed: bool = false,
};

/// 滑块的部件覆盖：调用方写的照留，轨道换成渐变、已选部分不画
fn trackParts(g: *Gui, base: slider.Props, track: ui.KitDiv) slider.Props {
    const Parts = @typeInfo(@typeInfo(@FieldType(slider.Props, "parts")).optional.child).pointer.child;
    const parts = g.core.arena().create(Parts) catch @panic("OOM");
    parts.* = if (base.parts) |p| p.* else .{};
    ui.apply(&parts.track, track);
    parts.range.look.background = .transparent;
    var out = base;
    out.parts = parts;
    return out;
}

pub fn colorPicker(g: *Gui, label: []const u8, value: *Rgba, o: Props) Result {
    const m = g.resolve(@This(), o);
    const disabled = m.disabled orelse field_mod.stateOf(g).disabled;
    const with_alpha = m.alpha orelse true;
    const limit = m.recent_limit orelse 8;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    el.setDisabled(disabled);
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const root = el.response();
    var res: Result = .{ .id = root.id };
    const s = g.state(State, root.id ^ 0xC010_0000, .{});
    const recent = g.state(Recent, recent_key, .{});
    const in = g.input();
    if (!s.format_set) {
        s.format = m.format orelse .hex;
        s.format_set = true;
    }
    // 调用方改了值：重算 HSV
    if (s.emitted == null or s.emitted.? != value.*) {
        s.hsva = model.toHsva(value.*);
        s.emitted = value.*;
    }
    const Ops = struct {
        fn hexOf(st: *const State, a: bool) Rgba {
            var x = st.hsva;
            if (!a) x.a = 1;
            return model.fromHsva(x);
        }
        fn set(st: *State, v: *Rgba, r: *Result, next: model.Hsva, a: bool) void {
            st.hsva = next;
            const c = hexOf(st, a);
            if (c != v.*) r.changed = true;
            v.* = c;
            st.emitted = c;
        }
    };
    // ─── 色板：按下跳过去并接着拖；松开时记进最近使用 ───
    const pressing = !disabled and in.pressed != 0 and (in.pressed == s.area or in.pressed == s.thumb);
    if (pressing) {
        if (g.core.lastRect(s.area)) |rect| if (rect[2] > 0 and rect[3] > 0) {
            var next = s.hsva;
            next.s = std.math.clamp((in.pointer[0] - rect[0]) / rect[2], 0, 1);
            next.v = std.math.clamp(1 - (in.pointer[1] - rect[1]) / rect[3], 0, 1);
            Ops.set(s, value, &res, next, with_alpha);
        };
        if (in.press_started and s.thumb != 0) g.core.requestFocus(s.thumb);
    }
    if (s.dragging and !pressing) {
        recent.remember(Ops.hexOf(s, with_alpha), limit);
        res.committed = true;
    }
    s.dragging = pressing;
    // 把手的键盘：←→ 饱和度、↑↓ 明度，Shift 一次 10%
    if (!disabled and s.thumb != 0 and in.focused == s.thumb) {
        var next = s.hsva;
        var moved = false;
        for (in.edits) |e| {
            const step: f32 = if (e.shift) 0.1 else 0.01;
            switch (e.key) {
                .left => next.s -= step,
                .right => next.s += step,
                .up => next.v += step,
                .down => next.v -= step,
                else => continue,
            }
            moved = true;
        }
        if (moved) {
            next.s = std.math.clamp(next.s, 0, 1);
            next.v = std.math.clamp(next.v, 0, 1);
            Ops.set(s, value, &res, next, with_alpha);
            recent.remember(Ops.hexOf(s, with_alpha), limit);
            res.committed = true;
        }
    }

    if (!disabled) if (in.range_assign.forNode(s.thumb, 0, 100)) |requested| {
        var next = s.hsva;
        next.s = @floatCast(@round(requested) / 100);
        Ops.set(s, value, &res, next, with_alpha);
        recent.remember(Ops.hexOf(s, with_alpha), limit);
        res.committed = true;
    };

    // 色格：按上一帧的 id 认点了哪一格（在建输入框之前处理，这一帧就显示新颜色）
    if (!disabled and in.clicked != 0) for (s.swatch_ids[0..s.swatch_n], s.swatch_colors[0..s.swatch_n]) |id, c| if (id == in.clicked) {
        var next = model.toHsva(c);
        if (!with_alpha) next.a = 1;
        Ops.set(s, value, &res, next, with_alpha);
        recent.remember(Ops.hexOf(s, with_alpha), limit);
        res.committed = true;
        break;
    };
    s.swatch_n = 0;

    const opaque_color = model.opaqueOf(Ops.hexOf(s, false));
    const pct = struct {
        fn f(x: f32) u32 {
            return @intFromFloat(@round(x * 100));
        }
    }.f;
    {
        _ = g.core.key(0xA4EA);
        const pure = model.fromHsva(.{ .h = s.hsva.h, .s = 1, .v = 1 });
        // 色板：左白右纯色（饱和度），上面再压一层从下往上的黑到透明（明度）
        const area = el.childWith(.area, "", &.{ .raw = .{
            .gradient = .{ .from = 0xFFFFFFFF, .to = pure, .angle = 90 },
            .gradient_top = .{ .from = 0x000000FF, .to = 0x00000000, .angle = 0 },
        } });
        defer area.close();
        s.area = area.id();
        const thumb = area.childWith(.thumb, "", &.{
            .a11y = .{ .label = g.t(.color_area), .value_text = g.core.fmt("{s}{d}{s}{d}%", .{ g.t(.color_saturation_prefix), pct(s.hsva.s), g.t(.color_brightness_prefix), pct(s.hsva.v) }) },
            .raw = .{ .left_pct = s.hsva.s * 100, .top_pct = (1 - s.hsva.v) * 100, .background_rgba = opaque_color },
        });
        thumb.leaf(.thumb_ring, "");
        thumb.close();
        s.thumb = thumb.id();
        ui.a11y.setRange(&g.core, s.thumb, .{ .value = @floatFromInt(pct(s.hsva.s)), .min = 0, .max = 100, .small = 1, .large = 10, .readonly = disabled });
    }

    // ─── 滑块和预览 ───
    {
        _ = g.core.key(0x7001);
        const tools = el.child(.tools, "");
        defer tools.close();
        {
            const sliders = tools.child(.sliders, "");
            defer sliders.close();
            var hue = @round(s.hsva.h);
            var hp = trackParts(g, el.sub(.hue, .{ .size = .sm, .value_text = g.core.fmt("{d}°", .{hue}) }), .{
                .look = .{ .background = .transparent },
                .raw = .{ .height_em = 0.75, .gradient = .{ .kind = .hue } },
            });
            hp.min = 0;
            hp.max = 360;
            hp.step = 1;
            hp.disabled = disabled;
            if (slider.slider(g, g.t(.color_hue), &hue, hp).changed) {
                var next = s.hsva;
                next.h = hue;
                Ops.set(s, value, &res, next, with_alpha);
            }
            if (with_alpha) {
                var a = @round(s.hsva.a * 100);
                var ap = trackParts(g, el.sub(.alpha, .{ .size = .sm, .value_text = g.core.fmt("{d}%", .{a}) }), .{
                    .look = .{ .background = .transparent },
                    .raw = .{ .height_em = 0.75, .checker_em = 0.25, .gradient = .{ .from = opaque_color & 0xFFFF_FF00, .to = opaque_color, .angle = 90 } },
                });
                ap.min = 0;
                ap.max = 100;
                ap.step = 1;
                ap.disabled = disabled;
                if (slider.slider(g, g.t(.color_alpha), &a, ap).changed) {
                    var next = s.hsva;
                    next.a = a / 100;
                    Ops.set(s, value, &res, next, with_alpha);
                }
            }
        }
        tools.leafWith(.preview, "", &.{ .a11y = .{ .hidden = .on }, .raw = .{ .background_rgba = Ops.hexOf(s, with_alpha) } });
    }

    // ─── 写法和输入框 ───
    {
        _ = g.core.key(0xF1E1);
        const fields = el.child(.fields, "");
        defer fields.close();
        var fp = el.sub(.format, .{ .size = .xs });
        fp.required = true;
        var grp = toggle_group.toggleGroup(g, g.t(.color_format), fp);
        inline for (.{ .{ "HEX", model.Format.hex }, .{ "RGB", model.Format.rgb }, .{ "HSL", model.Format.hsl } }) |f| _ = grp.option(f[0], &s.format, f[1], .{});
        grp.end();

        // 输入框显示当前写法；正在输入时不打断
        const current = Ops.hexOf(s, with_alpha);
        if (!s.typing and (s.shown == null or s.shown.?[0] != current or s.shown.?[1] != s.format)) {
            var buf: [model.max_len]u8 = undefined;
            s.draft.clearRetainingCapacity();
            s.draft.appendSlice(g.gpa(), model.format(&buf, current, s.format)) catch @panic("OOM");
            s.shown = .{ current, s.format };
        }
        var tp = el.sub(.input, .{ .size = .sm, .layout = .{ .grow = .on, .min_width = .none } });
        tp.disabled = disabled;
        const r = text_field.textField(g, g.t(.color_format), &s.draft, tp);
        if (r.changed) s.typing = true;
        const focused = text_field.hasFocus(g, r);
        // Enter 或失焦：写成颜色的生效，写不成的恢复
        if ((r.committed or (s.input_focused and !focused)) and s.typing) {
            s.typing = false;
            if (model.parse(s.draft.items)) |c| {
                var next = model.toHsva(c);
                if (!with_alpha) next.a = 1;
                Ops.set(s, value, &res, next, with_alpha);
                recent.remember(Ops.hexOf(s, with_alpha), limit);
                res.committed = true;
            }
            s.shown = null;
        }
        s.input_focused = focused;
    }

    // ─── 预设和最近使用 ───
    const current = Ops.hexOf(s, with_alpha);
    if (m.presets) |p| swatchRow(g, el, s, g.t(.color_presets), p, 0x9E5E, current);
    if (m.recent orelse true) swatchRow(g, el, s, g.t(.color_recent), recent.items[0..recent.len], 0x9EC0, current);
    return res;
}

/// 一组颜色：标题 + 一排色格（记下 id，下一帧认点击）；当前颜色那格标为按下
fn swatchRow(g: *Gui, el: ui.El(@This()), s: *State, title: []const u8, colors: []const Rgba, key: u64, current: Rgba) void {
    if (colors.len == 0) return;
    _ = g.core.key(key);
    const group = el.childWith(.group, "", &.{ .a11y = .{ .label = title } });
    defer group.close();
    group.leafWith(.label, title, &.{ .a11y = .{ .hidden = .on } });
    const row_el = group.child(.swatches, "");
    defer row_el.close();
    for (colors, 0..) |c, i| {
        _ = g.core.key(key ^ ((@as(u64, i) + 1) << 16));
        var buf: [model.max_len]u8 = undefined;
        const name = g.core.fmt("{s}", .{model.format(&buf, c, .hex)});
        // 悬停时略微放大到 1.1 倍（同对面 swatchStyles.interactive：sm 0.12 秒、标准缓动）；按这个位置上一帧的 id 认悬停
        const slot = s.swatch_n;
        const hovered = slot < s.swatch_ids.len and g.input().hovered != 0 and g.input().hovered == s.swatch_ids[slot];
        const k: f32 = if (slot < s.swatch_scale.len) @floatCast(tween.step(g, &s.swatch_scale[slot], if (hovered) 1.1 else 1, .{ .duration = 0.12 })) else 1;
        const id = row_el.leafId(.swatch, "", &.{ .a11y = .{ .label = name, .checked = if (c == current) .yes else .no }, .raw = .{ .background_rgba = c, .scale = if (k != 1) k else null } });
        if (s.swatch_n < s.swatch_ids.len) {
            s.swatch_ids[s.swatch_n] = id;
            s.swatch_colors[s.swatch_n] = c;
            s.swatch_n += 1;
        }
    }
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "取色器：拖色板改饱和度明度、松开记进最近使用；色相滑块；键盘 ←→↑↓ 与 Shift；点预设；输入框 Enter 生效、写坏了恢复" {
    const D = struct {
        c: Rgba = 0x3E63DDFF,
        commits: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            if (g.colorPicker("颜色", &d.c, .{ .presets = &.{ 0xE5484DFF, 0x30A46CFF } }).committed) d.commits += 1;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 800 });
    try h.frame();
    try h.frame();
    const area = try h.get(.{ .component = "color_picker", .part = "area" });
    // 4:3
    try testing.expectApproxEqAbs(area.box.w * 3 / 4, area.box.h, 1);
    const thumb = try h.get(.{ .component = "color_picker", .part = "thumb" });
    try testing.expectEqual(ui.Role.slider, thumb.node.props.a11y.role);
    // 右上角：纯色（色相不变）
    h.pointer.x = area.box.x + area.box.w - 1;
    h.pointer.y = area.box.y + 1;
    h.pointer.down = true;
    try h.frame();
    const hsv = model.toHsva(d.c);
    try testing.expect(hsv.s > 0.98 and hsv.v > 0.98);
    try testing.expectApproxEqAbs(@as(f32, 226), hsv.h, 1.5);
    // 拖到左下角：黑色，色相还在（把手的读屏念饱和度 0%、明度 0%）
    h.pointer.x = area.box.x;
    h.pointer.y = area.box.y + area.box.h;
    try h.frame();
    try testing.expectEqual(@as(Rgba, 0x000000FF), d.c);
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(u32, 1), d.commits);
    // 两个预设 + 最近使用里的黑色
    try testing.expectEqual(@as(usize, 3), h.count(.{ .component = "color_picker", .part = "swatch" }));
    // 键盘（按下时焦点已经给了把手）：→ 饱和度 +1%，Shift+↑ 明度 +10%
    try h.press(.right);
    try h.frameWith(.{ .edits = &.{.{ .key = .up, .shift = true }} });
    const k = model.toHsva(d.c);
    try testing.expectApproxEqAbs(@as(f32, 0.1), k.v, 0.006);
    // 暗到接近黑色时 8 位值里的色相已经不准，组件记着的色相没丢：色板右端还是原来的纯色
    const pure = (try h.get(.{ .component = "color_picker", .part = "area" })).node.props.raw.gradient.?.to;
    try testing.expectApproxEqAbs(@as(f32, 226), model.toHsva(pure).h, 1.5);
    // 色格悬停放大到 1.1 倍；把手白边里有一圈暗边
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "color_picker", .part = "thumb_ring" }));
    try h.hover(.{ .component = "color_picker", .part = "swatch", .nth = 1 });
    try h.advance(0.2);
    try testing.expectApproxEqAbs(@as(f32, 1.1), (try h.get(.{ .component = "color_picker", .part = "swatch", .nth = 1 })).node.props.raw.scale.?, 0.001);
    // 点预设
    try h.click(.{ .component = "color_picker", .part = "swatch", .nth = 0 });
    try testing.expectEqual(@as(Rgba, 0xE5484DFF), d.c);
    // 输入框：显示 #e5484d；写 rgb() 按 Enter 生效
    const input = try h.get(.{ .component = "text_field", .part = "input" });
    try testing.expectEqualStrings("#e5484d", input.node.text);
    try h.click(.{ .component = "text_field", .part = "input" });
    try h.press(.select_all);
    try h.typeText("rgb(0, 128, 255)");
    try h.press(.enter);
    try testing.expectEqual(@as(Rgba, 0x0080FFFF), d.c);
    // 写坏了：失焦后恢复成当前颜色
    try h.press(.select_all);
    try h.typeText("nope");
    try h.press(.tab);
    try h.frame();
    try testing.expectEqualStrings("#0080ff", (try h.get(.{ .component = "text_field", .part = "input" })).node.text);
    try testing.expectEqual(@as(Rgba, 0x0080FFFF), d.c);
}
