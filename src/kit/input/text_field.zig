//! 单行文本框：外壳里放输入区，前后可以带图标和固定文字，可以一键清空。直接改调用方的缓冲区（`*std.ArrayList(u8)`）。
//! 对照 vue-tsx-pro input/text/TextField 和 input/control（输入框外壳）。
//!
//!   _ = g.textField("名称", &name, .{ .placeholder = "输入名称", .clearable = true });
//!   _ = g.textField("预算", &budget, .{ .prefix = "¥", .suffix = "万元" });
//!   _ = g.textField("搜索", &q, .{ .icon = &kit.lucide.search, .radius = .full });
//!
//! 第一个参数是读屏名称（看得见的标签用 Field）。编辑键位同浏览器的 input（ui/text_edit.zig）：←→ Home End、Shift 选区、
//! Ctrl 按词、退格 / Delete、Ctrl+A / C / X / V；点击定位光标、拖动选择；键盘聚焦时全选（同浏览器 Tab 进输入框）。
//! 返回值：changed 文字改了，committed 按了 Enter。在 Field 里时沿用它的出错、不可用、只读。
//!
//! 外观同对面：外壳是表面色加 1px 描边、悬停描边加深、圆角 md、左右内边距 md、至少一个控件高；焦点在框里时外壳画焦点环；
//! soft 样式是浅色底没有描边；只读底色变浅、不显示悬停；出错是危险色描边和焦点环；不可用变淡。
//! 清空按钮这个部件本身是 Button：`.parts.clear` 的类型就是 `button.Props`，调用方能一路改到按钮的图标部件。
//!
//! 和 vue-tsx-pro 的不同：没有原生 input，编辑、光标、选区由内核画（ui/text_edit.zig、paint.zig）。
//! 单行文字随光标横向滚动，失焦回到开头。移动、删除和双击选词保留完整字素，撤销历史随组件保留。
//! password：文字显示成圆点（每个字素一个）、不能复制剪切、双击全选，末尾“显示密码”按钮（按下状态表示显示与否）；
//! show_count 末尾显示字数，max_length 超出的输不进去。
//! 密码框对读屏是密码（a11y.password → UIA IsPassword），“显示密码”后不是。
//! format：输入时自动分组显示（手机号 138 0000 1111、身份证号、银行卡号），调用方的缓冲里是去掉分隔的原文；光标按原文字符放回去。
//! 待补输入法预编辑和占位文字专用色。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const icon_mod = @import("../base/icon.zig");
const field_mod = @import("field.zig");

pub const Part = enum {
    root,
    input,
    icon,
    icon_end,
    prefix,
    suffix,
    clear,
    /// 密码框的“显示密码”按钮
    reveal,
    /// 字数计数
    count,
    pub const component = "text_field";
};

pub const Variant = enum { surface, soft };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { variant: Variant = .surface, size: Size = .inherit, radius: ui.Radius = .md, readonly: bool = false, invalid: bool = false };

pub const Own = struct {
    placeholder: ?[]const u8 = null,
    clearable: ?bool = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
    variant: ?Variant = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 前置图标
    icon: ?*const ui.Vector = null,
    /// 后置图标
    icon_end: ?*const ui.Vector = null,
    /// 输入区前的固定文字（如 https://、¥），不算在值里
    prefix: ?[]const u8 = null,
    /// 输入区后的固定文字（如 .com、元），不算在值里
    suffix: ?[]const u8 = null,
    /// 密码框：文字显示成圆点、不能复制，末尾有“显示密码”的按钮
    password: ?bool = null,
    /// 显示字数计数；有 max_length 时是“12 / 20”
    show_count: ?bool = null,
    /// 字数上限（码点数）：超出的输不进去（同浏览器的 maxlength）
    max_length: ?u32 = null,
    /// 显示格式：输入时自动分组（phone_format、id_card_format、bank_card_format 或自己写），值是去掉分隔的原文
    format: ?Format = null,
};

pub const docs = .{
    .placeholder = "空的时候显示的提示",
    .clearable = "有内容时显示清空按钮",
    .disabled = "不可用：不能聚焦和输入",
    .readonly = "只读：可以选中、复制，不能修改",
    .invalid = "校验未通过：危险色描边和焦点环",
    .variant = "样式：surface 表面色加描边（默认），soft 浅色底没有描边",
    .size = "字号档位，内部尺寸随之缩放；inherit 跟着上下文",
    .radius = "圆角，默认 md；搜索框常用 full",
    .icon = "前置图标",
    .icon_end = "后置图标",
    .prefix = "输入区前的固定文字（如 https://、¥），不算在值里",
    .suffix = "输入区后的固定文字（如 .com、元），不算在值里",
    .password = "密码框：文字显示成圆点、不能复制剪切，末尾“显示密码”按钮（按下时显示原文）",
    .show_count = "显示字数计数；有 max_length 时是“12 / 20”，超出用危险色",
    .max_length = "字数上限（码点数）：超出的输不进去",
    .format = "显示格式：输入时自动分组（phone_format 138 0000 1111、id_card_format、bank_card_format 或自己写 groups），值是去掉分隔的原文；只分组和过滤字符，不校验内容",
};

/// 输入区的角色、名称、值由组件管
pub const managed = .{ .input = .{ .a11y = .{ .role, .label, .value_text } } };
/// 清空、显示密码是 Button 组件，字数是计数组件
pub const sub = .{ .clear = button, .reveal = button, .count = @import("textarea.zig").Count };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 外壳：边框、悬停、焦点环、出错都画在这里，输入区透明（同对面 inputRecipe 的 root）
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .min_width = .none, .min_height = .control, .padding = .{ .x = .md } },
            // 焦点在框里时外壳的焦点环压住边框（对面 focusRingStyles.within）
            .look = .{ .background = .surface, .foreground = .text, .border = .{ .width = .xxs, .color = .border }, .ring_place = .within },
            .text = .{ .line_height = .normal },
            .input = .{ .cursor = .text },
            .motion = .{ .transition = .colors, .duration = .fast },
            .states = .{ .hover = .{ .border_color = .border_strong }, .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
        },
        // 输入区：占满剩余宽度，窄的时候至少留几个字（对面 min-width 4ch）；单行、超出裁掉
        .input = .{
            .layout = .{ .grow = .on, .padding = .{ .y = .xs }, .overflow = .clip },
            .text = .{ .wrap = .off },
            .input = .{ .focusable = .on, .cursor = .text },
            .a11y = .{ .role = .textbox },
            .raw = .{ .min_width_em = 2 },
        },
        .icon = .{ .layout = icon_mod.box.layout, .look = .{ .foreground = .text_muted }, .a11y = .{ .hidden = .on } },
        .icon_end = .{ .layout = icon_mod.box.layout, .look = .{ .foreground = .text_muted }, .a11y = .{ .hidden = .on } },
        // 前后缀：次要颜色、不换行；放不下时它先缩
        .prefix = .{ .look = .{ .foreground = .text_muted }, .text = .{ .wrap = .off }, .layout = .{ .min_width = .none, .overflow = .clip } },
        .suffix = .{ .look = .{ .foreground = .text_muted }, .text = .{ .wrap = .off }, .layout = .{ .min_width = .none, .overflow = .clip } },
        // 框里的小按钮：比独立的图标按钮紧凑（对面写死的值：width / min-height max(1.5em, 24px)、左右外边距 -xs）
        .clear = .{
            .layout = .{ .min_height = .auto, .padding = .{ .x = .none } },
            .look = .{ .foreground = .text_muted },
            .raw = .{ .width_em = 1.5, .height_em = 1.5, .min_width_px = 24, .min_height_px = 24, .margin_x_em = -0.25 },
        },
        // 显示密码：同清空按钮（对面 s.button 是同一个部件）
        .reveal = .{
            .layout = .{ .min_height = .auto, .padding = .{ .x = .none } },
            .look = .{ .foreground = .text_muted },
            .raw = .{ .width_em = 1.5, .height_em = 1.5, .min_width_px = 24, .min_height_px = 24, .margin_x_em = -0.25 },
        },
        .count = .{ .layout = .{ .shrink = .off } },
    },
    .variants = .{
        .variant = .{
            .surface = .{},
            // 浅色底、没有描边；悬停时底色加深一档
            .soft = .{ .root = .{ .look = .{ .background = .fill, .border = .{ .color = .transparent } }, .states = .{ .hover = .{ .border_color = .transparent, .background = .fill_hover } } } },
        },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        // 只读：底色变浅、描边变淡、不显示悬停
        .readonly = .{ .true = .{ .root = .{ .look = .{ .background = .fill, .border = .{ .color = .border_muted } }, .states = .{ .hover = .{ .border_color = .border_muted } } } } },
        // 出错：危险色描边和焦点环（排在样式、只读之后）
        .invalid = .{ .true = .{ .root = .{ .look = .{ .border = .{ .color = .danger } }, .states = .{ .hover = .{ .border_color = .danger }, .focus = .{ .ring = .danger } } } } },
    },
};

const placeholder_look: ui.KitDiv = .{ .look = .{ .foreground = .text_muted } };

/// 光标闪烁：亮 0.53 秒、灭 0.53 秒（同 Windows 的默认）
const blink = 0.53;

/// 只读时还能用的编辑键：移动、选择、复制
fn readonlyKey(p: ui.text_edit.Press) bool {
    return switch (p.key) {
        .left, .right, .home, .end, .select_all, .copy => true,
        else => false,
    };
}

/// 单行输入区的编辑（TextField、NumberField 共用，同对面 control 里的原生 input）：光标和选区、闪烁、
/// 点击定位和拖动选择、编辑键、程序设值（读屏的 SetValue）。节点只借用文字，建了输入区之后不能再改 text：
/// 先 `update`（按上一帧的 id 处理输入、改好文字），再建部件、`leaf` 建输入区
pub const Editor = struct {
    /// 上一帧输入区的 id
    input: u64 = 0,
    edit: ui.text_edit.Edit = .{},
    /// 上次编辑的时刻（光标闪烁从那时算）
    active_at: f64 = 0,
    /// 上一帧有没有焦点
    focused: bool = false,
    access: enum { edit, readonly, disabled } = .edit,
    select_on_focus: ?bool = null,
    has_history: bool = false,
    /// 密码框：显示成每个字素一个“•”，点击位置和光标在两边换算；不能复制、剪切，双击全选（同浏览器的 password）
    secret: bool = false,

    pub const Frame = struct {
        focused: bool = false,
        /// 这一帧刚拿到 / 刚失去焦点
        gained: bool = false,
        lost: bool = false,
        changed: bool = false,
        /// 按了 Enter
        enter: bool = false,
    };

    pub const Options = struct {
        disabled: bool = false,
        readonly: bool = false,
        /// Home / End 交给文字（移光标）；false 时组件自己用（数字框的到 min / max）
        home_end: bool = true,
        /// ↑↓ 交给文字；false 时组件自己用（输入选择框在列表里移动高亮）
        up_down: bool = true,
        /// 粘贴的文字插进来；false 时组件自己处理（标签输入按分隔符拆成多个）
        paste: bool = true,
    };

    /// 处理这一帧对输入区的输入，改 text
    pub fn update(e: *Editor, g: *Gui, text: *std.ArrayList(u8), o: Options) Frame {
        const in = g.input();
        const now = in.time;
        const focused = in.focused == e.input and e.input != 0 and !o.disabled;
        e.access = if (o.disabled) .disabled else if (o.readonly) .readonly else .edit;
        const editable = e.access == .edit;
        var f: Frame = .{ .focused = focused, .gained = focused and !e.focused, .lost = !focused and e.focused };
        e.edit.alignToText(text.items);
        var history = if (e.has_history) g.state(ui.text_edit.History, e.input ^ 0x415_7000, .{}) else null;
        if (history) |h| if (!focused or in.press_started) {
            h.last_typing = -1;
        };
        if (f.gained) {
            // 刚拿到焦点：键盘移来的全选（同浏览器 Tab 进输入框），点出来的光标在点的地方（下面按按下处定）
            const select = e.select_on_focus orelse in.focus_visible;
            e.select_on_focus = null;
            if (select) {
                e.edit.anchor = 0;
                e.edit.caret = @intCast(text.items.len);
            } else e.edit.collapse(@intCast(text.items.len));
            e.active_at = now;
        }
        // 点在输入区上定位光标、按着拖动扩展选区
        if (e.input != 0 and in.pressed == e.input and !o.disabled) {
            if (g.core.textIndexAt(e.input, in.pointer[0])) |at| {
                const idx: u32 = if (e.secret) fromMasked(text.items, at) else @intCast(ui.text_edit.Graphemes.floor(text.items, at));
                // 同浏览器的 input：Shift+点击扩展选区，双击选词，三击全选；按着拖动扩展选区（双击、三击后不动）
                if (in.press_started) {
                    if (in.shift) e.edit.caret = idx else switch (in.click_count) {
                        2 => {
                            const w = if (e.secret) [2]u32{ 0, @intCast(text.items.len) } else ui.text_edit.wordAt(text.items, idx);
                            e.edit.anchor = w[0];
                            e.edit.caret = w[1];
                        },
                        3 => e.selectAll(text.items.len),
                        else => e.edit.collapse(idx),
                    }
                } else if (in.click_count == 1) e.edit.caret = idx;
                e.active_at = now;
            }
        }
        if (focused) {
            const keys = g.core.arena().alloc(ui.text_edit.Press, in.edits.len) catch @panic("OOM");
            var n: usize = 0;
            for (in.edits) |p| {
                if (!o.home_end and (p.key == .home or p.key == .end)) continue;
                if (!o.up_down and (p.key == .up or p.key == .down)) continue;
                if (e.secret and (p.key == .copy or p.key == .cut)) continue;
                if (editable or readonlyKey(p)) {
                    keys[n] = p;
                    n += 1;
                }
            }
            // 撤销 / 重做（Ctrl+Z / Ctrl+Y）：按输入区存的 History（不用了内核会回收）
            if (history) |hist| if (editable) for (in.edits) |p| if (p.key == .undo or p.key == .redo) {
                const did = (if (p.key == .undo) hist.undo(g.gpa(), text, &e.edit) else hist.redo(g.gpa(), text, &e.edit)) catch @panic("OOM");
                if (did) {
                    f.changed = true;
                    e.active_at = now;
                }
            };
            const typed = if (editable) in.typed else "";
            const pasted = if (editable and o.paste) in.paste else "";
            // 会改文字时先记下原样（放在这一帧的 arena），改了才进 History
            const before: ?[]const u8 = if (editable and ui.text_edit.mayChange(keys[0..n], typed)) g.core.arena().dupe(u8, text.items) catch @panic("OOM") else null;
            const before_edit = e.edit;
            const res = ui.text_edit.apply(&e.edit, g.gpa(), g.core.arena(), text, keys[0..n], typed, pasted) catch @panic("OOM");
            if (res.changed) if (before) |b| {
                if (history == null) history = g.state(ui.text_edit.History, e.input ^ 0x415_7000, .{});
                e.has_history = true;
                history.?.record(g.gpa(), b, before_edit, e.edit.caret, n == 0, now) catch @panic("OOM");
            };
            if (res.moved and !res.changed) if (history) |hist| {
                hist.last_typing = -1;
            };
            if (res.copied) |c| g.core.copyText(c);
            if (res.changed) f.changed = true;
            if (res.changed or res.moved) e.active_at = now;
            f.enter = in.enter;
        }
        if (editable and in.assign.target == e.input and e.input != 0) {
            e.set(g, text, in.assign.text);
            f.changed = true;
        }
        if (!focused) e.edit.anchor = e.edit.caret;
        e.focused = focused;
        return f;
    }

    /// 整个换掉文字，光标到末尾
    pub fn set(e: *Editor, g: *Gui, text: *std.ArrayList(u8), value: []const u8) void {
        if (!std.mem.eql(u8, text.items, value)) {
            // 调用方也可以传当前缓冲的子串；清空缓冲之前先保住它。
            const aliases = value.len > 0 and @intFromPtr(value.ptr) >= @intFromPtr(text.items.ptr) and @intFromPtr(value.ptr) < @intFromPtr(text.items.ptr) + text.items.len;
            const source = if (aliases) g.core.arena().dupe(u8, value) catch @panic("OOM") else value;
            text.replaceRange(g.gpa(), 0, text.items.len, source) catch @panic("OOM");
            if (e.has_history) {
                g.state(ui.text_edit.History, e.input ^ 0x415_7000, .{}).reset(g.gpa());
                e.has_history = false;
            }
        }
        e.edit.collapse(@intCast(text.items.len));
        e.active_at = g.input().time;
    }

    /// 全选（数字框键盘改值后）
    pub fn selectAll(e: *Editor, len: usize) void {
        e.edit.anchor = 0;
        e.edit.caret = @intCast(len);
    }

    /// 建输入区的叶子：空的时候显示提示文字（次要色）；读屏的名字是 label、值是 value_text（不写就是文字；提示文字不是值）；
    /// 光标和选区交给绘制，光标闪烁按上次编辑的时刻算、下一次亮灭时要再画一帧。extra 叠在部件上（角色、对齐）
    pub fn leaf(e: *Editor, g: *Gui, el: anytype, comptime part: anytype, text: []const u8, o: struct { placeholder: []const u8 = "", label: []const u8, value_text: ?[]const u8 = null, invalid: ?bool = null, extra: ui.KitDiv = .{} }) void {
        const now = g.input().time;
        const empty = text.len == 0;
        // 密码框：画和读屏都只有“•”，光标和选区换算到它上面
        const shown = if (e.secret) masked(g.core.arena(), text) else text;
        const caret = if (e.secret) toMasked(text, e.edit.caret) else e.edit.caret;
        const anchor = if (e.secret) toMasked(text, e.edit.anchor) else e.edit.anchor;
        const extra = g.core.arena().create(ui.KitDiv) catch @panic("OOM");
        extra.* = o.extra;
        field_mod.stateOf(g).describe(extra, o.invalid);
        if (empty and o.placeholder.len > 0) extra.look.foreground = placeholder_look.look.foreground;
        extra.a11y.label = o.label;
        extra.a11y.value_text = o.value_text orelse shown;
        // 密码框：读屏按密码处理（UIA IsPassword）；“显示密码”后就是普通文字（同对面把 input 换成 text）
        if (e.secret) extra.a11y.password = .on;
        if (g.core.next_key == null) _ = g.key(@tagName(part));
        e.input = el.leafId(part, if (empty) o.placeholder else shown, extra);
        if (e.focused) _ = g.state(ui.text_edit.HorizontalView, e.input, .{});
        if (g.core.nodeById(e.input)) |node| {
            if (e.access == .disabled) node.flags.disabled = true;
            node.value_writable = e.access == .edit;
            const phase = @mod(now - e.active_at, 2 * blink);
            node.edit = .{ .caret = if (empty) 0 else caret, .anchor = if (empty) 0 else anchor, .caret_visible = e.focused and phase < blink };
            if (e.focused) g.core.wakeAt(now + (if (phase < blink) blink - phase else 2 * blink - phase));
        }
    }
};

/// 密码框里代替每个字素的圆点（U+2022，UTF-8 三个字节）
const bullet = "\u{2022}";

fn graphemeCount(text: []const u8, end: usize) usize {
    var it: ui.text_edit.Graphemes = .{ .bytes = text[0..end] };
    var n: usize = 0;
    while (it.next() != null) n += 1;
    return n;
}

/// 遮住的显示文字：每个字素一个圆点
fn masked(a: std.mem.Allocator, text: []const u8) []const u8 {
    const n = graphemeCount(text, text.len);
    const out = a.alloc(u8, n * bullet.len) catch @panic("OOM");
    for (0..n) |i| @memcpy(out[i * bullet.len ..][0..bullet.len], bullet);
    return out;
}

/// 真实文字里的字节位置 → 遮住的文字里的字节位置
fn toMasked(text: []const u8, at: u32) u32 {
    return @intCast(graphemeCount(text, @min(at, text.len)) * bullet.len);
}

/// 遮住的文字里的字节位置 → 真实文字里对应的字素边界
fn fromMasked(text: []const u8, at: usize) u32 {
    var k = at / bullet.len;
    var it: ui.text_edit.Graphemes = .{ .bytes = text };
    while (k > 0) : (k -= 1) if (it.next() == null) break;
    return @intCast(it.index);
}

/// 跨帧的状态：输入区的编辑、清空按钮上一帧的 id
const State = struct {
    editor: Editor = .{},
    clear: u64 = 0,
    /// 密码框：显示着原文
    revealed: bool = false,
    /// 有 format 时输入框里显示的文字（分好组的）；编辑在它上面做，改完取出原文写回调用方的缓冲
    shown: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.shown.deinit(gpa);
    }
};

/// 输入时自动分组显示的格式（同 vue-tsx-pro text-format.ts）：值是去掉分隔的原文（13800001111），
/// 输入框里显示分好组的文字（138 0000 1111）。只按位置分组、过滤字符，不校验内容（号段、校验位）。
/// 手机号、身份证号、银行卡号有现成的（phone_format、id_card_format、bank_card_format）。
pub const Format = struct {
    /// 各组的长度：{ 3, 4, 4 } 是 3-4-4；最后一组之后的字符再按最后一组的长度接着分
    groups: []const u8,
    /// 接受哪些字符，默认数字
    accept: Accept = .digits,
    /// 原文最长几位；不写是各组加起来
    max_length: ?u32 = null,
    /// 组之间的分隔，默认一个空格
    separator: []const u8 = " ",
    /// 字母转成大写（身份证的 X）
    uppercase: bool = false,

    pub const Accept = enum { digits, digits_x, alphanumeric };

    fn accepts(f: Format, c: u8) bool {
        return switch (f.accept) {
            .digits => std.ascii.isDigit(c),
            .digits_x => std.ascii.isDigit(c) or c == 'X' or c == 'x',
            .alphanumeric => std.ascii.isAlphanumeric(c),
        };
    }

    fn maxLen(f: Format) usize {
        if (f.max_length) |m| return m;
        var sum: usize = 0;
        for (f.groups) |n| sum += n;
        return sum;
    }

    /// 输入框里的文字 → 原文：去掉分隔、过滤掉不接受的字符、截到最长
    pub fn parse(f: Format, a: std.mem.Allocator, text: []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        for (text) |c| {
            if (out.items.len >= f.maxLen()) break;
            if (!f.accepts(c)) continue;
            out.append(a, if (f.uppercase) std.ascii.toUpper(c) else c) catch @panic("OOM");
        }
        return out.items;
    }

    /// 原文 → 显示的文字
    pub fn display(f: Format, a: std.mem.Allocator, raw: []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        var rest = raw;
        var k: usize = 0;
        while (rest.len > 0) : (k += 1) {
            const size = @max(1, f.groups[@min(k, f.groups.len - 1)]);
            if (k > 0) out.appendSlice(a, f.separator) catch @panic("OOM");
            const n = @min(size, rest.len);
            out.appendSlice(a, rest[0..n]) catch @panic("OOM");
            rest = rest[n..];
        }
        return out.items;
    }

    /// 原文里第 count 个字符之后，对应显示文字里的位置：重新格式化之后把光标放回原来那个字符的后面
    fn displayPosition(f: Format, shown: []const u8, count: usize) u32 {
        if (count == 0) return 0;
        var seen: usize = 0;
        for (shown, 0..) |c, i| {
            if (f.accepts(c)) seen += 1;
            if (seen == count) return @intCast(i + 1);
        }
        return @intCast(shown.len);
    }

    /// 显示文字里光标前面有几个原文字符
    fn countBefore(f: Format, text: []const u8, at: usize) usize {
        var n: usize = 0;
        for (text[0..@min(at, text.len)]) |c| if (f.accepts(c)) {
            n += 1;
        };
        return @min(n, f.maxLen());
    }
};

/// 中国大陆手机号：3-4-4，11 位数字
pub const phone_format: Format = .{ .groups = &.{ 3, 4, 4 } };
/// 居民身份证号：6-8-4（地区、出生日期、顺序码与校验位），最后一位可以是 X
pub const id_card_format: Format = .{ .groups = &.{ 6, 8, 4 }, .accept = .digits_x, .uppercase = true };
/// 银行卡号：每 4 位一组，最长 19 位
pub const bank_card_format: Format = .{ .groups = &.{4}, .max_length = 19 };

/// 超出上限的码点截掉（断在字素边界上），光标和选区夹回来
fn clampLength(text: *std.ArrayList(u8), edit: *ui.text_edit.Edit, max: u32) bool {
    var it: std.unicode.Utf8Iterator = .{ .bytes = text.items, .i = 0 };
    var n: u32 = 0;
    while (n < max) : (n += 1) if (it.nextCodepoint() == null) return false;
    if (it.i >= text.items.len) return false;
    const cut = ui.text_edit.Graphemes.floor(text.items, it.i);
    text.shrinkRetainingCapacity(cut);
    edit.caret = @min(edit.caret, @as(u32, @intCast(cut)));
    edit.anchor = @min(edit.anchor, @as(u32, @intCast(cut)));
    return true;
}

pub fn textField(g: *Gui, label: []const u8, text: *std.ArrayList(u8), o: Props) ui.Response {
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);

    var r = el.response();
    const s = g.state(State, r.id, .{});
    const in = g.input();
    const gpa = g.gpa();
    const arena = g.core.arena();
    const editable = !disabled and !readonly;
    const password = m.password orelse false;
    s.editor.secret = password and !s.revealed;
    // 有 format：编辑显示的文字（分好组的）；原文被别处改了就重新格式化
    const buf: *std.ArrayList(u8) = if (m.format) |ft| blk: {
        if (!std.mem.eql(u8, ft.parse(arena, s.shown.items), text.items)) {
            s.shown.clearRetainingCapacity();
            s.shown.appendSlice(gpa, ft.display(arena, text.items)) catch @panic("OOM");
            s.editor.edit.clamp(s.shown.items.len);
        }
        break :blk &s.shown;
    } else text;
    const f = s.editor.update(g, buf, .{ .disabled = disabled, .readonly = readonly });
    if (f.changed) r.changed = true;
    if (f.changed) if (m.format) |ft| {
        // 取出原文写回，再按格式显示，光标放回刚才那个字符的后面（同对面 onFormattedInput）
        const before = ft.countBefore(s.shown.items, s.editor.edit.caret);
        const raw = ft.parse(arena, s.shown.items);
        text.replaceRange(gpa, 0, text.items.len, raw) catch @panic("OOM");
        s.shown.clearRetainingCapacity();
        s.shown.appendSlice(gpa, ft.display(arena, raw)) catch @panic("OOM");
        s.editor.edit.collapse(ft.displayPosition(s.shown.items, before));
    } else if (m.max_length) |max| {
        _ = clampLength(text, &s.editor.edit, max);
    };
    // 点在外壳的空白处（内边距、图标、前后缀）：焦点交给输入区
    if (r.clicked and !f.focused and s.editor.input != 0) g.core.requestFocus(s.editor.input);
    if (editable and in.clicked == s.clear and s.clear != 0 and text.items.len > 0) {
        s.editor.set(g, buf, "");
        text.clearRetainingCapacity();
        g.core.requestFocus(s.editor.input);
        r.changed = true;
    }
    r.committed = f.focused and f.enter;

    if (m.icon) |v| el.vectorLeaf(.icon, v, null);
    if (m.prefix) |p| el.leaf(.prefix, p);
    s.editor.leaf(g, el, .input, buf.items, .{ .placeholder = m.placeholder orelse "", .label = label, .invalid = m.invalid });
    if (m.suffix) |sx| el.leaf(.suffix, sx);
    s.clear = 0;
    if ((m.clearable orelse false) and text.items.len > 0 and editable) {
        // 组件给清空按钮的默认 ← 配方里 clear 部件的 Div ← 调用方（含主题、provider）对 clear 的覆盖；button 再叠它自己的主题、provider 和配方
        const clear_props = el.sub(.clear, .{ .size = .sm, .radius = .full });
        s.clear = g.clearButton(clear_props).id;
    }
    // 显示密码：名称不变、按下状态表示显示与否（同对面 aria-pressed：名称跟着变会和按下状态打架）
    if (password) {
        _ = g.core.key(0x2E7E);
        if (g.iconButton(g.t(.password_show), if (s.revealed) &kit.lucide.eye_off else &kit.lucide.eye, el.sub(.reveal, .{ .size = .sm, .radius = .full, .disabled = disabled, .a11y = .{ .checked = if (s.revealed) .yes else .no } })).clicked) s.revealed = !s.revealed;
    }
    if (m.show_count orelse false) {
        _ = g.core.key(0xC0_7E);
        @import("textarea.zig").characterCount(g, std.unicode.utf8CountCodepoints(text.items) catch text.items.len, if (m.max_length) |x| x else null, el.sub(.count, .{}));
    }
    if (m.icon_end) |v| el.vectorLeaf(.icon_end, v, null);
    el.reflectChildren();
    return r;
}

/// 文本框的输入区这一帧有没有焦点（在 textField 之后调；调用方在失焦时提交：取色器、颜色输入的输入框）
pub fn hasFocus(g: *Gui, r: ui.Response) bool {
    return g.state(State, r.id, .{}).editor.focused;
}

/// 把焦点交给新编辑器。在输入处理前设定选区，直接打字开始编辑时光标接在已输入的文字后。
pub fn focusForEditing(g: *Gui, r: ui.Response, select: bool) void {
    g.state(State, r.id, .{}).editor.select_on_focus = select;
    g.core.focusFirstIn(r.id);
}

/// 全选文本框里的文字（在 textField 之后调；开始原地编辑时，同对面 input.select()）
pub fn selectAll(g: *Gui, r: ui.Response, len: usize) void {
    g.state(State, r.id, .{}).editor.selectAll(len);
}

/// 搜索框这一帧该不该查：停手 delay、回车、清空时，同一个词不重复
const SearchState = struct { changed_at: ?f64 = null, last: u64 = 0, searched_once: bool = false };

/// 搜索框：带搜索图标、清空按钮，读屏名称和占位文字默认是“搜索”。对照 vue-tsx-pro SearchField。
/// text 每敲一个字都更新（本地过滤直接用它）；返回值的 committed 只在该查的时候为真——停手 0.3 秒、按回车、清空，
/// 同一个词不重复（同对面的 onSearch；发请求用它）。
///
///   if (g.searchField(&q, .{ .placeholder = "搜索零件" }).committed) request(q.items);
pub fn searchField(g: *Gui, text: *std.ArrayList(u8), o: Props) ui.Response {
    var p = o;
    if (p.icon == null) p.icon = &kit.lucide.search;
    if (p.clearable == null) p.clearable = true;
    if (p.placeholder == null) p.placeholder = g.t(.search);
    const label = if (p.a11y.label) |l| l else g.t(.search);
    var r = textField(g, label, text, p);
    const s = g.state(SearchState, r.id ^ 0x5EA5_C000, .{});
    const now = g.input().time;
    const delay = 0.3;
    if (r.changed) s.changed_at = now;
    const h = std.hash.Wyhash.hash(0, text.items);
    // 回车、清空（变成空）立即查；停手够久再查；同一个词不重复
    var due = r.committed or (r.changed and text.items.len == 0);
    if (s.changed_at) |t| {
        if (now - t >= delay) due = true else g.core.wakeAt(t + delay);
    }
    r.committed = false;
    if (due) {
        s.changed_at = null;
        if (!s.searched_once or h != s.last) {
            s.last = h;
            s.searched_once = true;
            r.committed = true;
        }
    }
    return r;
}

// ───────────── 测试 ─────────────

const Demo = struct {
    text: std.ArrayList(u8) = .empty,
    commits: u32 = 0,

    fn build(g: *Gui, d: *Demo) void {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
        defer col.end();
        if (g.textField("名称", &d.text, .{ .placeholder = "输入名称", .clearable = true }).committed) d.commits += 1;
        _ = g.button("别处", .{});
    }
};

test "输入框：点了打字、←→ 移光标插在中间、退格；Enter 是 committed；清空按钮清掉并把焦点留在输入区" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    defer d.text.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    try h.click(.{ .component = "text_field", .part = "input" });
    try h.typeText("玄武");
    try h.press(.left);
    try h.typeText("x");
    try std.testing.expectEqualStrings("玄x武", d.text.items);
    try h.press(.end);
    try h.press(.backspace);
    try std.testing.expectEqualStrings("玄x", d.text.items);
    try h.press(.enter);
    try std.testing.expectEqual(@as(u32, 1), d.commits);
    // 外壳跟着输入区显示焦点环
    try h.frame();
    try std.testing.expect((try h.get(.{ .component = "text_field", .part = "root" })).node.flags.focus_visible);
    try h.click(.{ .component = "button", .text = "清空" });
    try std.testing.expectEqualStrings("", d.text.items);
    try h.frame();
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "text_field", .part = "input" })).id(), h.input.focused);
}

test "输入框：空值有光标，长值滚到光标，失焦保留撤销记录，连续删除超过三十二次" {
    const D = struct {
        value: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column } });
            defer col.end();
            _ = g.textField("路径", &d.value, .{ .raw = .{ .width_px = 100 } });
            _ = g.button("别处", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.value.deinit(std.testing.allocator);
    var canvas: ui.Canvas = .init(std.testing.allocator);
    defer canvas.deinit();
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .paint = .{ .canvas = &canvas, .palette = &ui.light_palette } });
    try h.frame();
    const input = (try h.get(.{ .component = "text_field", .part = "input" })).id();
    try h.frameWith(.{ .focus = input });
    const start = (g.core.caretRect(input, 0) orelse return error.MissingCaret)[0];
    const path = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";
    try h.typeText(path);
    const tail = (g.core.caretRect(input, path.len) orelse return error.MissingCaret)[0];
    try std.testing.expect(tail >= start and tail <= start + 100);
    try std.testing.expect((g.core.caretRect(input, 0) orelse return error.MissingCaret)[0] < start);
    try h.press(.home);
    try std.testing.expectApproxEqAbs(start, g.core.caretRect(input, 0).?[0], 0.01);
    try h.press(.end);
    const burst: [40]ui.text_edit.Press = @splat(.{ .key = .backspace });
    try h.frameWith(.{ .edits = &burst });
    try std.testing.expectEqualStrings(path[0 .. path.len - burst.len], d.value.items);
    try h.click(.{ .component = "button", .text = "别处" });
    try h.frame();
    try h.frameWith(.{ .focus = input });
    try h.frameWith(.{ .edits = &.{.{ .key = .undo }} });
    try std.testing.expectEqualStrings(path, d.value.items);
}

test "搜索框：停手 0.3 秒才 committed、同一个词不重复；回车立即" {
    var g = kit.testGui();
    defer g.deinit();
    const S = struct {
        q: std.ArrayList(u8) = .empty,
        searches: u32 = 0,
        fn build(gg: *Gui, s: *@This()) void {
            if (gg.searchField(&s.q, .{}).committed) s.searches += 1;
        }
    };
    var s: S = .{};
    defer s.q.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *S).init(&g, &s, S.build, .{});
    try h.frame();
    try h.click(.{ .component = "text_field", .part = "input" });
    try h.typeText("支");
    try h.advance(0.1);
    try h.typeText("架");
    try std.testing.expectEqual(@as(u32, 0), s.searches);
    try h.advance(0.35);
    try std.testing.expectEqual(@as(u32, 1), s.searches);
    try h.press(.enter);
    try std.testing.expectEqual(@as(u32, 1), s.searches);
    try h.typeText("座");
    try h.press(.enter);
    try std.testing.expectEqual(@as(u32, 2), s.searches);
}

test "显示格式：手机号输入时自动分组、值是原文；不接受的字符进不去、截到最长；中间插字光标跟在新字后面；外面改值重新格式化" {
    const D = struct {
        phone: std.ArrayList(u8) = .empty,
        id: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column } });
            defer col.end();
            _ = g.textField("手机号", &d.phone, .{ .format = phone_format });
            _ = g.textField("身份证号", &d.id, .{ .format = id_card_format });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.phone.deinit(t.allocator);
    defer d.id.deinit(t.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 300 });
    try h.frame();
    try h.click(.{ .component = "text_field", .part = "input", .nth = 0 });
    try h.typeText("138a0000-11119");
    try t.expectEqualStrings("13800001111", d.phone.items);
    try h.frame();
    try t.expectEqualStrings("138 0000 1111", (try h.get(.{ .component = "text_field", .part = "input", .nth = 0 })).node.text);
    // 光标移到“138 0|000”，删掉一位再插一位：光标跟在新字后面
    try h.press(.home);
    for (0..5) |_| try h.press(.right);
    try h.press(.backspace);
    try t.expectEqualStrings("1380001111", d.phone.items);
    try h.typeText("9");
    try t.expectEqualStrings("13890001111", d.phone.items);
    try h.typeText("7");
    try t.expectEqualStrings("13897000111", d.phone.items[0..11]);
    // 身份证：小写 x 转大写；外面改值时重新格式化
    d.id.clearRetainingCapacity();
    try d.id.appendSlice(t.allocator, "11010519491231002x");
    try h.frame();
    try t.expectEqualStrings("110105 19491231 002x", (try h.get(.{ .component = "text_field", .part = "input", .nth = 1 })).node.text);
    try h.click(.{ .component = "text_field", .part = "input", .nth = 1 });
    try h.press(.end);
    try h.press(.backspace);
    try h.typeText("x");
    try t.expectEqualStrings("11010519491231002X", d.id.items);
}

test "密码框：显示成圆点、读屏也只有圆点、不能复制；显示密码按钮切换原文（按下状态）。max_length 超出的输不进去，字数计数" {
    const D = struct {
        pw: std.ArrayList(u8) = .empty,
        code: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column } });
            defer col.end();
            _ = g.textField("密码", &d.pw, .{ .password = true });
            _ = g.textField("验证码", &d.code, .{ .max_length = 4, .show_count = true });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.pw.deinit(t.allocator);
    defer d.code.deinit(t.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 300 });
    try h.frame();
    try h.click(.{ .component = "text_field", .part = "input" });
    try h.typeText("ab密");
    try t.expectEqualStrings("ab密", d.pw.items);
    const input = (try h.all(.{ .component = "text_field", .part = "input" }))[0];
    try t.expectEqualStrings("\u{2022}\u{2022}\u{2022}", input.node.text);
    try t.expectEqualStrings("\u{2022}\u{2022}\u{2022}", input.node.props.a11y.value_text.?);
    // 读屏按密码处理（UIA IsPassword）；普通的文本框不是
    try t.expectEqual(ui.Switch.on, input.node.props.a11y.password);
    try t.expect((try h.all(.{ .component = "text_field", .part = "input" }))[1].node.props.a11y.password != .on);
    // 光标在末尾：遮住的文字里是 9 个字节
    try t.expectEqual(@as(u32, 9), input.node.edit.?.caret);
    // 显示密码：原文、按钮是按下的
    try h.click(.{ .component = "button", .part = "root", .text = "显示密码" });
    try h.frame();
    try t.expectEqualStrings("ab密", (try h.all(.{ .component = "text_field", .part = "input" }))[0].node.text);
    try t.expect((try h.all(.{ .component = "text_field", .part = "input" }))[0].node.props.a11y.password != .on);
    try t.expectEqual(ui.Tri.yes, (try h.get(.{ .component = "button", .part = "root", .text = "显示密码" })).node.props.a11y.checked);
    // 上限 4：打 6 个只进 4 个；计数“4 / 4”
    try h.click(.{ .component = "text_field", .part = "input", .nth = 1 });
    try h.typeText("123456");
    try t.expectEqualStrings("1234", d.code.items);
    try h.frame();
    _ = try h.get(.{ .component = "character_count", .part = "root" });
}

test "输入框：键盘 Tab 进来全选，打字替换；只读的不能改但能移动光标" {
    var g = kit.testGui();
    defer g.deinit();
    const R = struct {
        a: std.ArrayList(u8) = .empty,
        b: std.ArrayList(u8) = .empty,
        fn build(gg: *Gui, s: *@This()) void {
            const col = gg.flex(.{ .layout = .{ .direction = .column } });
            defer col.end();
            _ = gg.textField("可改", &s.a, .{});
            _ = gg.textField("只读", &s.b, .{ .readonly = true });
            _ = gg.textField("不可用", &s.b, .{ .disabled = true });
            _ = gg.textarea("多行只读", &s.b, .{ .readonly = true });
        }
    };
    var s: R = .{};
    defer s.a.deinit(std.testing.allocator);
    defer s.b.deinit(std.testing.allocator);
    try s.a.appendSlice(std.testing.allocator, "旧的");
    try s.b.appendSlice(std.testing.allocator, "不能改");
    var h = ui.Harness(Gui, *R).init(&g, &s, R.build, .{});
    try h.frame();
    try h.press(.tab);
    try h.frame();
    try h.typeText("新");
    try std.testing.expectEqualStrings("新", s.a.items);
    try h.press(.tab);
    try h.frame();
    try h.typeText("x");
    try h.press(.backspace);
    try std.testing.expectEqualStrings("不能改", s.b.items);

    const tr = try ui.a11y.Tree.create(std.testing.allocator);
    defer tr.release();
    try ui.a11y.build(tr, &g.core, &h.arranged.?, .{ 800, 600 }, h.input.focused);
    var fields: usize = 0;
    for (tr.nodes.items) |node| {
        if (node.role != .textbox) continue;
        fields += 1;
        try std.testing.expectEqual(std.mem.eql(u8, node.name, "可改"), node.actions.set_value);
        try std.testing.expectEqual(!std.mem.eql(u8, node.name, "不可用"), node.focusable);
    }
    try std.testing.expectEqual(4, fields);
}
