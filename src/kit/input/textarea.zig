//! 多行文本框：外壳同 TextField（取 text_field 的配方），高度随内容在 rows 与 max_rows 行之间增长，超出后滚动。
//! 对照 vue-tsx-pro input/text/Textarea、CharacterCount。
//!
//!   _ = g.textarea("备注", &note, .{ .rows = 3, .max_rows = 8 });
//!   _ = g.textarea("评论", &comment, .{ .rows = 2, .max_rows = 6, .max_length = 200, .show_count = true });
//!   g.characterCount(bio_len, 30, .{});                 自己的输入组件显示字数
//!
//! 编辑同单行文本框（ui/text_edit.zig），另外：Enter 换行、粘贴保留换行；↑↓ 按上一帧的字符位置移到上一行 / 下一行
//!（连续按时保持最初的列），Home / End 到本行的开头 / 末尾；点击按位置定位、拖动选择；光标跑出可见范围时滚过去。
//! 折行和量高是内核的行内排版（输入区开 layout.inline_flow，里面一个可编辑的文字孩子），绘制按同一套行画选区和光标。
//! 外观同对面：外壳上下内边距 xs、内容从顶部开始；输入区上下内边距 xs、至少 rows 行（默认 3）、最多 max_rows 行；
//! 清空按钮贴第一行、字数贴右下角（都有时叠成一列）。在 Field 里时沿用它的出错、不可用、只读。
//!
//! fixed 是固定 rows 行高、超出滚动，右下角有拖柄上下拖改高度（同对面 resize: vertical，至少 rows 行）。
//! 和 vue-tsx-pro 的不同：没有原生 textarea，编辑、光标、拖柄由内核和组件画。
//! 未做（记下）：Ctrl+Home / End、折行处光标的亲和性（总是画在下一行首）、字数的读屏句子（现在念“12 / 200”）、
//! 超出 max_length 时拦住输入（现在只变色）、输入法组合中的预编辑文字。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");

pub const Part = enum {
    root,
    input,
    text,
    trailing,
    clear,
    count,
    /// fixed 时右下角的拖柄：上下拖改高度
    grip,
    pub const component = "textarea";
};

pub const Variant = text_field.Variant;
pub const Size = text_field.Size;
pub const Look = text_field.Look;

pub const Own = struct {
    placeholder: ?[]const u8 = null,
    /// 至少显示几行，默认 3
    rows: ?u32 = null,
    /// 最多增高到几行，之后滚动；默认不限
    max_rows: ?u32 = null,
    /// 不随内容增高，固定 rows 行（超出滚动）
    fixed: ?bool = null,
    clearable: ?bool = null,
    /// 显示字数（右下角）；有 max_length 时是“12 / 200”，超出时用危险色
    show_count: ?bool = null,
    /// 字数上限（码点数）
    max_length: ?u32 = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
    variant: ?Variant = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
};

pub const docs = .{
    .placeholder = "空的时候显示的提示",
    .rows = "至少显示几行，默认 3",
    .max_rows = "最多增高到几行，之后出现滚动；默认不限",
    .fixed = "不随内容增高，固定为 rows 行（超出滚动）；右下角有拖柄，上下拖改高度（至少 rows 行）",
    .clearable = "有内容时在右上角显示清空按钮",
    .show_count = "显示字数（右下角）；有 max_length 时超出用危险色",
    .max_length = "字数上限（按码点数）",
    .disabled = "不可用",
    .readonly = "只读：可以选中、复制，不能修改",
    .invalid = "校验未通过：危险色描边和焦点环",
    .variant = "样式：surface（默认）、soft，同 TextField",
    .size = "字号档位；inherit 跟着上下文",
    .radius = "圆角，默认 md",
};

pub const managed = .{ .input = .{ .a11y = .{ .role, .label, .value_text } } };
/// 清空按钮是 Button，字数是 CharacterCount
pub const sub = .{ .clear = button, .count = Count };
pub const Props = ui.PropsOf(@This());

const tf = text_field.recipe;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 外壳：同 TextField，多行时内容从顶部开始、上下也留内边距（对面 control 的 multiline 档）
        .root = blk: {
            var d = tf.base.root;
            d.layout.align_items = .stretch;
            d.layout.padding.y = .xs;
            break :blk d;
        },
        // 输入区：行内排版（里面是可编辑的文字），上下内边距 xs，超出最大行数时滚动
        .input = .{
            .layout = .{ .inline_flow = .on, .grow = .on, .min_width = .none, .padding = .{ .y = .xs }, .overflow = .scroll_y },
            .text = .{ .line_height = .normal },
            .input = .{ .focusable = .on, .cursor = .text },
            .a11y = .{ .role = .textbox },
            .look = .{ .scrollbar = .hover },
        },
        .text = .{},
        // 清空与计数都有时叠在结束边的同一列（清空在上、计数在下）
        .trailing = .{ .layout = .{ .direction = .column, .align_items = .end, .justify = .between, .shrink = .off } },
        // 清空按钮贴第一行；字数贴右下角
        .clear = blk: {
            var d = tf.base.clear;
            d.layout.align_self = .start;
            d.layout.margin.top = .xs;
            break :blk d;
        },
        .count = .{ .layout = .{ .align_self = .end, .padding = .{ .bottom = .xs } } },
        // 拖柄：贴着外壳的右下角、两道斜线（同浏览器 textarea 的 resize: vertical），只给指针用
        .grip = .{ .layout = .{ .position = .absolute, .inset = .{ .right = .xxs, .bottom = .xxs } }, .look = .{ .foreground = .text_muted }, .input = .{ .cursor = .resize_y }, .a11y = .{ .hidden = .on }, .raw = .{ .width_em = 0.75, .height_em = 0.75 } },
    },
    .variants = .{
        .variant = .{ .surface = .{}, .soft = .{ .root = tf.variants.variant.soft.root } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .readonly = .{ .true = .{ .root = tf.variants.readonly.true.root } },
        .invalid = .{ .true = .{ .root = tf.variants.invalid.true.root } },
    },
};

/// 字数计数：“12 / 100”，超出上限时用危险色（同对面 CharacterCount：小一号、次要色、等宽数字、不换行）。主题里单独写 character_count
pub const Count = struct {
    pub const Part = enum {
        root,
        pub const component = "character_count";
    };
    pub const Look = struct { over: bool = false };
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(Count.Part, Count.Look) = .{
        .base = .{ .root = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm, .tabular = .on, .wrap = .off } } },
        .variants = .{ .over = .{ .true = .{ .root = .{ .look = .{ .foreground = .danger_text } } } } },
    };
};

/// 字数计数：max 为 null 时只显示字数。看得见的是“12 / 100”，读屏念完整的句子“已输入 12 个字符，最多 100 个”
///（同对面：数字 aria-hidden、句子在 VisuallyHidden 里）
pub fn characterCount(g: *Gui, count: usize, max: ?usize, o: Count.Props) void {
    const m = g.resolve(Count, o);
    const text = if (max) |mx| g.fmt("{d} / {d}", .{ count, mx }) else g.fmt("{d}", .{count});
    const el = g.open(Count, text, &m, g.recipeParts(@TypeOf(Count.recipe), &Count.recipe, .{ .over = max != null and count > max.? }));
    const label = if (max) |mx| g.tf(.character_count_max, &.{ g.fmt("{d}", .{count}), g.fmt("{d}", .{mx}) }) else g.tf(.character_count, &.{g.fmt("{d}", .{count})});
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    el.close();
}

const placeholder_look: ui.KitDiv = .{ .look = .{ .foreground = .text_muted } };

/// 跨帧：输入区、文字、清空按钮上一帧的 id，光标和选区，上次编辑的时刻，上一帧有没有焦点，
/// 连续 ↑↓ 时保持的列（x），要不要把光标滚进视野
const State = struct {
    input: u64 = 0,
    text: u64 = 0,
    clear: u64 = 0,
    edit: ui.text_edit.Edit = .{},
    active_at: f64 = 0,
    focused: bool = false,
    goal_x: ?f32 = null,
    history: ui.text_edit.History = .{},
    reveal: bool = false,
    /// 拖柄：上一帧的 id、拖过的高度（逻辑像素）、按下时的高度
    grip: u64 = 0,
    height: ?f32 = null,
    drag_from: ?f32 = null,

    pub fn deinit(s: *@This(), gpa: std.mem.Allocator) void {
        s.history.deinit(gpa);
    }
};

/// 拖柄的两道斜线（24 格的画布里靠右下角）
const grip_lines: ui.Vector = .{ .cmds = &.{ .{ .move = .{ 21, 9 } }, .{ .line = .{ 9, 21 } }, .{ .move = .{ 21, 16 } }, .{ .line = .{ 16, 21 } } } };

fn stateOf(g: *Gui, r: ui.Response) *State {
    return g.state(State, r.id ^ 0x7E47_A000, .{});
}

/// 文本区这一帧有没有焦点（在 textarea 之后调；调用方在失焦时提交：原地编辑）
pub fn hasFocus(g: *Gui, r: ui.Response) bool {
    return stateOf(g, r).focused;
}

/// 全选文本区里的文字（在 textarea 之后调）
pub fn selectAll(g: *Gui, r: ui.Response, len: usize) void {
    const s = stateOf(g, r);
    s.edit.anchor = 0;
    s.edit.caret = @intCast(len);
}

/// 光标闪烁：亮 0.53 秒、灭 0.53 秒（同 Windows 的默认）
const blink = 0.53;

fn readonlyKey(p: ui.text_edit.Press) bool {
    return switch (p.key) {
        .left, .right, .up, .down, .home, .end, .select_all, .copy => true,
        else => false,
    };
}

pub fn textarea(g: *Gui, label: []const u8, text: *std.ArrayList(u8), o: Props) ui.Response {
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);
    var r = el.response();
    const s = stateOf(g, r);
    const in = g.input();
    const now = in.time;
    const focused = in.focused == s.input and s.input != 0 and !disabled;
    const editable = !disabled and !readonly;
    s.edit.alignToText(text.items);
    if (!focused or in.press_started) s.history.last_typing = -1;
    if (focused and !s.focused) {
        // 键盘移来的全选（同浏览器 Tab 进文本框……textarea 其实不全选：光标放在末尾）
        s.edit.collapse(@intCast(text.items.len));
        s.active_at = now;
    }
    // 点在输入区上按位置定位光标、按着拖动扩展选区
    if (s.input != 0 and in.pressed == s.input and !disabled) {
        if (g.core.textIndexAtPoint(s.text, in.pointer[0], in.pointer[1])) |at| {
            const idx: u32 = @intCast(ui.text_edit.Graphemes.floor(text.items, at));
            // 同浏览器的 textarea：Shift+点击扩展选区，双击选词，三击选一段（换行之间）；按着拖动扩展选区
            if (in.press_started) {
                if (in.shift) s.edit.caret = idx else switch (in.click_count) {
                    2 => {
                        const w = ui.text_edit.wordAt(text.items, idx);
                        s.edit.anchor = w[0];
                        s.edit.caret = w[1];
                    },
                    3 => {
                        const t = text.items;
                        s.edit.anchor = if (std.mem.findScalarLast(u8, t[0..idx], '\n')) |k| @intCast(k + 1) else 0;
                        s.edit.caret = if (std.mem.findScalarPos(u8, t, idx, '\n')) |k| @intCast(k) else @intCast(t.len);
                    },
                    else => s.edit.collapse(idx),
                }
            } else if (in.click_count == 1) s.edit.caret = idx;
            s.active_at = now;
            s.goal_x = null;
        }
    }
    if (r.clicked and !focused and s.input != 0) g.core.requestFocus(s.input);
    if (focused) {
        const add_newline = editable and in.enter and !in.ctrl;
        const keys = g.core.arena().alloc(ui.text_edit.Press, in.edits.len + @intFromBool(add_newline)) catch @panic("OOM");
        var n: usize = 0;
        for (in.edits) |p| {
            if (!(editable or readonlyKey(p))) continue;
            switch (p.key) {
                // ↑↓：按上一帧的字符位置移到上一行 / 下一行，连续按时保持最初的列
                .up, .down => {
                    if (s.goal_x == null) if (g.core.caretRect(s.text, s.edit.caret)) |cr| {
                        s.goal_x = cr[0];
                    };
                    if (g.core.textIndexVertical(s.text, s.edit.caret, if (p.key == .up) -1 else 1, s.goal_x)) |to| {
                        s.edit.caret = to;
                        if (!p.shift) s.edit.anchor = to;
                        s.active_at = now;
                        s.reveal = true;
                    }
                    continue;
                },
                // Home / End：本行的开头 / 末尾
                .home, .end => if (g.core.textLineBounds(s.text, s.edit.caret)) |b| {
                    s.edit.caret = if (p.word) (if (p.key == .home) 0 else @intCast(text.items.len)) else if (p.key == .home) b[0] else b[1];
                    s.reveal = true;
                    if (!p.shift) s.edit.anchor = s.edit.caret;
                    s.active_at = now;
                    s.goal_x = null;
                    continue;
                },
                else => {},
            }
            s.goal_x = null;
            keys[n] = p;
            n += 1;
        }
        // Enter 换行；Ctrl+Enter 是提交（committed，不换行）
        if (in.enter and in.ctrl) r.committed = true;
        if (add_newline) {
            keys[n] = .{ .key = .newline };
            n += 1;
            s.goal_x = null;
        }
        // 撤销 / 重做（同 TextField：按文本区存的 History）
        const hist = &s.history;
        if (editable) for (in.edits) |p| if (p.key == .undo or p.key == .redo) {
            const did = (if (p.key == .undo) hist.undo(g.gpa(), text, &s.edit) else hist.redo(g.gpa(), text, &s.edit)) catch @panic("OOM");
            if (did) {
                r.changed = true;
                s.active_at = now;
                s.reveal = true;
            }
        };
        const typed = if (editable) in.typed else "";
        const before: ?[]const u8 = if (editable and ui.text_edit.mayChange(keys[0..n], typed)) g.core.arena().dupe(u8, text.items) catch @panic("OOM") else null;
        const before_edit = s.edit;
        const res = ui.text_edit.applyWith(&s.edit, g.gpa(), g.core.arena(), text, keys[0..n], typed, if (editable) in.paste else "", .{ .multiline = true }) catch @panic("OOM");
        if (res.changed) if (before) |b| hist.record(g.gpa(), b, before_edit, s.edit.caret, n == 0, now) catch @panic("OOM");
        if (res.moved and !res.changed) hist.last_typing = -1;
        if (res.copied) |c| g.core.copyText(c);
        if (res.changed) r.changed = true;
        if (res.changed or res.moved) {
            s.active_at = now;
            s.reveal = true;
        }
        if (in.typed.len > 0) s.goal_x = null;
    }
    if (editable and in.assign.target == s.input and s.input != 0) {
        if (!std.mem.eql(u8, text.items, in.assign.text)) {
            text.replaceRange(g.gpa(), 0, text.items.len, in.assign.text) catch @panic("OOM");
            s.history.reset(g.gpa());
        }
        s.edit.collapse(@intCast(text.items.len));
        r.changed = true;
    }
    if (editable and in.clicked == s.clear and s.clear != 0 and text.items.len > 0) {
        text.clearRetainingCapacity();
        s.history.reset(g.gpa());
        s.edit.collapse(0);
        g.core.requestFocus(s.input);
        r.changed = true;
    }
    if (!focused) s.edit.anchor = s.edit.caret;
    s.focused = focused;
    // 光标跑出输入区的可见范围：滚过去（按上一帧的位置）
    if (s.reveal and focused) if (g.core.lastRect(s.input)) |box| if (g.core.caretRect(s.text, s.edit.caret)) |cr| {
        const pad = 4 * g.core.media.scale;
        if (cr[1] < box[1] + pad) g.core.scrollBy(s.input, 0, cr[1] - box[1] - pad) else if (cr[1] + cr[2] > box[1] + box[3] - pad) g.core.scrollBy(s.input, 0, cr[1] + cr[2] - (box[1] + box[3] - pad));
        s.reveal = false;
    };

    // ─── 节点 ───
    const rows: f32 = @floatFromInt(m.rows orelse 3);
    const fixed = m.fixed orelse false;
    const line_em = 1.5;
    const pad_em = 0.5;
    // 拖柄：按住上下拖，高度 = 按下时的实际高度 + 指针移了多少；低于 rows 行时排版按 min_height_em 夹住
    if (fixed and s.grip != 0) {
        const scale = g.core.media.scale;
        if (in.pressed == s.grip) {
            if (s.drag_from == null) s.drag_from = if (g.core.lastRect(s.input)) |rect| rect[3] / scale else null;
            if (s.drag_from) |h0| s.height = @max(0, h0 + (in.pointer[1] - in.press_point[1]) / scale);
        } else s.drag_from = null;
    }
    _ = g.core.key(0x1A);
    const input = el.child(.input, "");
    {
        defer input.close();
        var patch: ui.KitDiv = .{
            .a11y = .{ .label = label, .value_text = text.items },
            .raw = .{
                // 至少 rows 行（加上下内边距），最多 max_rows 行（同对面：最大高度含内边距）；固定时就是 rows 行
                .min_height_em = rows * line_em + pad_em,
                .max_height_em = if (fixed) (if (s.height == null) rows * line_em + pad_em else null) else if (m.max_rows) |mr| @as(f32, @floatFromInt(mr)) * line_em else null,
                // 拖过拖柄：就是拖出来的高度
                .height_px = if (fixed) s.height else null,
            },
        };
        field_mod.stateOf(g).describe(&patch, m.invalid);
        input.patchRoot(&patch);
        input.setDisabled(disabled);
        input.node().value_writable = editable;
        s.input = input.id();
        const empty = text.items.len == 0;
        const placeholder = m.placeholder orelse "";
        const shown = if (empty) placeholder else text.items;
        s.text = input.leafId(.text, shown, if (empty and placeholder.len > 0) &placeholder_look else null);
        if (g.core.nodeById(s.text)) |node| {
            const phase = @mod(now - s.active_at, 2 * blink);
            node.edit = .{ .caret = if (empty) 0 else s.edit.caret, .anchor = if (empty) 0 else s.edit.anchor, .caret_visible = focused and phase < blink };
            if (focused) g.core.wakeAt(now + (if (phase < blink) blink - phase else 2 * blink - phase));
        }
    }
    const clearable = (m.clearable orelse false) and text.items.len > 0 and editable;
    const show_count = m.show_count orelse false;
    s.clear = 0;
    if (clearable or show_count) {
        _ = g.core.key(0x7A);
        const trailing = el.child(.trailing, "");
        defer trailing.close();
        // 只有字数时它贴底、只有清空时它贴顶，都有时一上一下
        trailing.patchRoot(&.{ .layout = .{ .justify = if (clearable and show_count) .between else if (show_count) .end else .start } });
        if (clearable) s.clear = g.clearButton(el.sub(.clear, .{ .size = .sm, .radius = .full })).id;
        if (show_count) characterCount(g, std.unicode.utf8CountCodepoints(text.items) catch text.items.len, if (m.max_length) |x| x else null, el.sub(.count, .{}));
    }
    s.grip = 0;
    if (fixed and !disabled) {
        _ = g.core.key(0x6219);
        s.grip = el.vectorLeafId(.grip, &grip_lines, null);
    }
    el.reflectChildren();
    return r;
}

// ───────────── 测试 ─────────────

test "多行文本框 fixed：右下角的拖柄上下拖改高度，往上拖不会小于 rows 行" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.textarea("备注", &d.text, .{ .rows = 2, .fixed = true });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(t.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 400 });
    try h.frame();
    try h.frame();
    const before = try h.get(.{ .component = "textarea", .part = "input" });
    const grip = try h.get(.{ .component = "textarea", .part = "grip" });
    try t.expectEqual(ui.Cursor.resize_y, grip.node.props.input.cursor);
    // 拖柄在外壳右下角
    const root = try h.get(.{ .component = "textarea", .part = "root" });
    try t.expect(grip.box.x + grip.box.w > root.box.x + root.box.w - 6 and grip.box.y + grip.box.h > root.box.y + root.box.h - 6);
    h.pointer.x = grip.box.x + grip.box.w / 2;
    h.pointer.y = grip.box.y + grip.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.y += 60;
    try h.frame();
    try h.frame();
    const taller = try h.get(.{ .component = "textarea", .part = "input" });
    try t.expectApproxEqAbs(before.box.h + 60, taller.box.h, 1);
    // 往上拖过头：停在 rows 行
    h.pointer.y -= 200;
    try h.frame();
    try h.frame();
    try t.expectApproxEqAbs(before.box.h, (try h.get(.{ .component = "textarea", .part = "input" })).box.h, 1);
    h.pointer.down = false;
    try h.frame();
}

test "多行文本框：至少 rows 行、随内容增高到 max_rows；Enter 换行；↑↓ 在行间移动、Home / End 到本行两端；字数超出变危险色" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill } });
            defer col.end();
            _ = g.textarea("备注", &d.text, .{ .rows = 2, .max_rows = 4, .show_count = true, .max_length = 5 });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(std.testing.allocator);
    // ↑↓、Home / End 按上一帧画出来的字符位置走：每帧都画
    var canvas: ui.Canvas = .init(std.testing.allocator);
    defer canvas.deinit();
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 400, .paint = .{ .canvas = &canvas, .palette = &ui.light_palette } });
    const t = std.testing;
    try h.frame();
    const input0 = try h.get(.{ .component = "textarea", .part = "input" });
    // 2 行 × 21 + 上下内边距 7 = 49（同对面）
    try t.expectApproxEqAbs(@as(f32, 49), input0.box.h, 0.5);
    try h.click(.{ .component = "textarea", .part = "input" });
    try h.typeText("ab");
    try h.press(.enter);
    try h.typeText("cd");
    try h.press(.enter);
    try h.typeText("ef");
    try t.expectEqualStrings("ab\ncd\nef", d.text.items);
    try h.frame();
    // 三行：63 + 7
    try t.expectApproxEqAbs(@as(f32, 70), (try h.get(.{ .component = "textarea", .part = "input" })).box.h, 0.5);
    // ↑ 到第二行同一列（末尾）、Home 到本行开头，插一个字
    try h.press(.up);
    try h.press(.home);
    try h.typeText("X");
    try t.expectEqualStrings("ab\nXcd\nef", d.text.items);
    try h.press(.end);
    try h.press(.down);
    try h.typeText("Y");
    try t.expectEqualStrings("ab\nXcd\nefY", d.text.items);
    // 再加两行：高度停在 max_rows = 4 行（84）
    try h.press(.enter);
    try h.typeText("g");
    try h.press(.enter);
    try h.typeText("h");
    try h.frame();
    try t.expectApproxEqAbs(@as(f32, 84), (try h.get(.{ .component = "textarea", .part = "input" })).box.h, 0.5);
    // 字数超出 5：危险色
    const count = try h.get(.{ .component = "character_count" });
    try t.expectEqual(ui.Color.danger_text, count.node.props.look.foreground);
}
