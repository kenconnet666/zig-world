//! 原地编辑：平时是一段文字，点一下（或聚焦后按 Enter、F2）就地变成输入框，回车保存、Esc 取消。标题、备注、
//! 属性面板里的一个值、场景树里的名称，不必为改一个字弹出对话框。对照 vue-tsx-pro input/text/InlineEdit。
//!
//!   _ = g.inlineEdit("任务标题", &task.title, .{ .size = .lg });
//!   _ = g.inlineEdit("备注", &note, .{ .multiline = true, .placeholder = "添加备注" });
//!
//!   // 保存要请求后端：deferred 时组件不写回，把草稿交给调用方；调用方请求期间传 pending，失败传 err，成功自己写回值
//!   const r = g.inlineEdit("仓库名称", &name, .{ .deferred = true, .pending = busy, .err = failure });
//!   if (r.submit) |draft| startSave(draft);
//!
//! - 保存：单行时 Enter，多行（multiline）时 Ctrl + Enter；失去焦点时默认也保存（submit_on_blur = false 时是取消）。
//! - deferred：交出草稿后等调用方。pending 时输入框不能改、旁边转圈；pending 结束时有 err 就留在编辑状态、下面写出原因，
//!   值等于草稿（调用方写回了）就结束编辑。没有改动时保存等于取消，不交出草稿。保存、取消后焦点回到文字上。
//! - 文字是一个按钮（读屏念“名称，当前值”，空着时念占位文字），右边一支笔（悬停、聚焦时出现）。
//! 外观同对面：显示时和输入框一样的内边距与高度（切换时文字不跳）、悬停浅底、圆角 md；占位文字次要色；错误是危险色、小一号。
//!
//! - render_value：自定义显示（在文字按钮里画：标签、链接样式、带单位的数），读屏名称仍是“名称，当前值”；空着时照旧是占位文字。
//! - 输入法选词期间的 Enter 是选词，不保存：宿主（ImeInput）组字时把按键留给输入法，组件收不到这次 Enter。
//!
//! 和 vue-tsx-pro 的不同：值是 `*std.ArrayList(u8)`；异步保存是 deferred + pending / err（对面 onSave 返回 Promise）；
//! renderValue 是函数指针 render_value（同 TagsInput 的 render_option）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const text_field = @import("text_field.zig");
const textarea_mod = @import("textarea.zig");
const field_mod = @import("field.zig");

pub const Part = enum {
    root,
    /// 显示时的按钮
    view,
    /// 显示的文字
    value,
    /// 空着时的文字
    placeholder,
    /// 笔
    icon,
    /// 编辑时外面那层（输入框和转圈）
    editor,
    /// 单行时的输入框
    field,
    /// 多行时的输入框
    textarea,
    /// 保存失败的原因
    err,
    pub const component = "inline_edit";
};

pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { size: Size = .inherit };

pub const Own = struct {
    placeholder: ?[]const u8 = null,
    /// 多行：编辑时是 Textarea，Ctrl + Enter 保存
    multiline: ?bool = null,
    disabled: ?bool = null,
    size: ?Size = null,
    /// 失去焦点时保存（默认）；false 时失去焦点等于取消
    submit_on_blur: ?bool = null,
    /// 保存交给调用方：不写回，返回值的 submit 是草稿
    deferred: ?bool = null,
    /// 调用方正在保存：输入框不能改、旁边转圈
    pending: ?bool = null,
    /// 保存失败的原因：pending 结束时有它就留在编辑状态并写出来
    err: ?[]const u8 = null,
    /// 自定义显示（不在编辑时、值不空时在文字按钮里画）；不写时是值的文字
    render_value: ?*const fn (g: *Gui, value: []const u8) void = null,
};

pub const docs = .{
    .placeholder = "空着时显示的文字，也是输入框的占位文字",
    .multiline = "多行：编辑时是 Textarea，Ctrl + Enter 保存",
    .disabled = "不可用：只显示文字，不能编辑（不写时取 Field 的）",
    .size = "字号档位；inherit 跟着上下文",
    .submit_on_blur = "失去焦点时保存（默认 true）；false 时失去焦点等于取消",
    .deferred = "保存交给调用方：不写回，返回值的 submit 是草稿；调用方成功时自己写回值",
    .pending = "调用方正在保存：输入框不能改、旁边转圈",
    .err = "保存失败的原因：pending 结束时有它就留在编辑状态并写出来，值不改",
    .render_value = "自定义显示（不在编辑时、值不空时在文字按钮里画，读屏名称仍是“名称，当前值”）；不写时是值的文字",
};

pub const managed = .{ .view = .{ .a11y = .{ .role, .label } } };
pub const sub = .{ .field = text_field, .textarea = textarea_mod };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xxs, .min_width = .none } },
        // 和输入框一样的内边距与高度：切换时文字不跳
        .view = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .width = .fill, .min_height = .control, .padding = .{ .x = .md } },
            .look = .{ .radius = .{ .all = .md }, .background = .transparent },
            .text = .{ .@"align" = .start },
            .input = .{ .focusable = .on, .cursor = .text },
            .a11y = .{ .role = .button },
            .states = .{ .hover = .{ .background = .fill_hover }, .focus = .{ .ring = .accent } },
        },
        // 自定义显示（render_value）时是一行的容器
        .value = .{ .layout = .{ .min_width = .none, .direction = .row, .align_items = .center, .gap = .xs } },
        .placeholder = .{ .look = .{ .foreground = .text_muted } },
        // 笔：靠右，悬停、键盘聚焦时才出现
        .icon = .{
            .layout = .{ .shrink = .off, .push_end = .on },
            .look = .{ .foreground = .text_muted, .opacity = .hidden },
            .input = .{ .follow_parent = .on },
            .a11y = .{ .hidden = .on },
            .states = .{ .hover = .{ .opacity = .full }, .focus = .{ .opacity = .full } },
            .raw = .{ .width_em = 1, .height_em = 1 },
        },
        .editor = .{ .layout = .{ .direction = .row, .align_items = .start, .gap = .xs, .min_width = .none } },
        .field = .{},
        .textarea = .{},
        .err = .{ .text = .{ .size = .sm }, .look = .{ .foreground = .danger_text }, .a11y = .{ .role = .alert } },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", Size) },
};

const State = struct {
    editing: bool = false,
    draft: std.ArrayList(u8) = .empty,
    /// 交出了草稿、在等调用方（deferred）
    awaiting: bool = false,
    /// 显示调用方给的错误
    show_err: bool = false,
    /// 刚开始编辑：焦点移进输入框（这一帧），下一帧全选
    focus_editor: bool = false,
    select_all: bool = false,
    /// 输入框上一帧有没有焦点（失焦时保存或取消）
    input_focused: bool = false,
    focus_view: bool = false,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.draft.deinit(gpa);
    }
};

/// 这一帧的结果
pub const Result = struct {
    id: u64,
    /// 值改了（直接写回时）
    saved: bool = false,
    /// deferred：要保存的草稿（这一帧有效）
    submit: ?[]const u8 = null,
    /// 取消了编辑（Esc、失焦且 submit_on_blur = false）
    canceled: bool = false,
};

pub fn inlineEdit(g: *Gui, label: []const u8, value: *std.ArrayList(u8), o: Props) Result {
    const m = g.resolve(@This(), o);
    const disabled = m.disabled orelse field_mod.stateOf(g).disabled;
    const pending = m.pending orelse false;
    const deferred = m.deferred orelse false;
    const multiline = m.multiline orelse false;
    const placeholder = m.placeholder orelse "";
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    const root = el.response();
    var res: Result = .{ .id = root.id };
    const s = g.state(State, root.id ^ 0x111E_0000, .{});
    const in = g.input();

    const Ops = struct {
        fn finish(st: *State) void {
            st.editing = false;
            st.awaiting = false;
            st.show_err = false;
            st.input_focused = false;
            st.focus_view = true;
        }
    };
    // 等调用方：pending 结束时有错误就留下并写出来，值等于草稿（调用方写回了）就结束
    if (s.editing and s.awaiting and !pending) {
        s.awaiting = false;
        if (m.err != null) {
            s.show_err = true;
            // 保存期间输入框禁用会失焦。失败后继续编辑；用户已移到别处时保留那个焦点。
            s.focus_editor = in.focused == 0;
        } else if (std.mem.eql(u8, value.items, s.draft.items)) {
            res.saved = true;
            Ops.finish(s);
        }
    }
    if (disabled and s.editing) Ops.finish(s);

    if (!s.editing) {
        // 显示：点一下、Enter（按钮的点击）或 F2 开始编辑
        _ = g.core.key(0x71E0);
        const shown = if (value.items.len > 0) value.items else placeholder;
        const view = el.childWith(.view, "", &.{
            .a11y = .{ .label = g.core.fmt("{s}，{s}", .{ label, shown }) },
            .input = if (disabled) .{ .focusable = .off, .cursor = .default } else .{},
            .states = if (disabled) .{ .hover = .{ .background = .transparent } } else .{},
        });
        defer view.close();
        if (s.focus_view) {
            if (!disabled) g.core.requestFocus(view.id());
            s.focus_view = false;
        }
        const start = !disabled and (view.response().clicked or (in.rename and in.focused == view.id()));
        if (value.items.len == 0) {
            view.leaf(.placeholder, placeholder);
        } else if (m.render_value) |draw| {
            const custom = view.child(.value, "");
            defer custom.close();
            draw(g, value.items);
        } else view.leaf(.value, value.items);
        if (!disabled) view.vectorLeaf(.icon, &kit.lucide.pencil_line, null);
        if (start) {
            s.draft.clearRetainingCapacity();
            s.draft.appendSlice(g.gpa(), value.items) catch @panic("OOM");
            s.editing = true;
            s.show_err = false;
            s.awaiting = false;
            s.focus_editor = true;
            s.select_all = false;
        }
        return res;
    }

    // ─── 编辑 ───
    _ = g.core.key(0x71E1);
    const editor = el.child(.editor, "");
    var r: ui.Response = undefined;
    var focused = false;
    {
        defer editor.close();
        const invalid = s.show_err;
        if (multiline) {
            var tp = el.sub(.textarea, .{ .placeholder = placeholder, .layout = .{ .grow = .on } });
            tp.disabled = pending;
            tp.invalid = invalid;
            r = textarea_mod.textarea(g, label, &s.draft, tp);
            focused = textarea_mod.hasFocus(g, r);
            if (s.select_all and focused) textarea_mod.selectAll(g, r, s.draft.items.len);
        } else {
            var fp = el.sub(.field, .{ .placeholder = placeholder, .layout = .{ .grow = .on } });
            fp.disabled = pending;
            fp.invalid = invalid;
            r = text_field.textField(g, label, &s.draft, fp);
            focused = text_field.hasFocus(g, r);
            if (s.select_all and focused) text_field.selectAll(g, r, s.draft.items.len);
        }
        if (focused) s.select_all = false;
        if (pending) g.spinner(.{});
    }
    if (s.focus_editor) {
        g.core.focusFirstIn(r.id);
        s.focus_editor = false;
        s.select_all = true;
    }
    if (s.show_err) if (m.err) |e| el.leaf(.err, e);

    if (pending or s.awaiting) {
        s.input_focused = focused;
        return res;
    }
    // Esc 取消；Enter（多行时 Ctrl + Enter）保存；失焦时保存或取消
    const esc = g.core.takeEscape(editor.id());
    const enter = focused and in.enter and (!multiline or in.ctrl);
    const blurred = s.input_focused and !focused;
    s.input_focused = focused;
    if (esc) {
        res.canceled = true;
        Ops.finish(s);
    } else if (enter or (blurred and (m.submit_on_blur orelse true))) {
        if (std.mem.eql(u8, s.draft.items, value.items)) {
            Ops.finish(s);
        } else if (deferred) {
            res.submit = s.draft.items;
            s.awaiting = true;
            s.show_err = false;
        } else {
            value.clearRetainingCapacity();
            value.appendSlice(g.gpa(), s.draft.items) catch @panic("OOM");
            res.saved = true;
            Ops.finish(s);
        }
    } else if (blurred) {
        res.canceled = true;
        Ops.finish(s);
    }
    return res;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "原地编辑：点一下变输入框并全选、Enter 保存、Esc 取消、F2 开始；多行 Ctrl+Enter 保存；失焦保存" {
    const D = struct {
        title: std.ArrayList(u8) = .empty,
        note: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            _ = g.inlineEdit("标题", &d.title, .{});
            _ = g.inlineEdit("备注", &d.note, .{ .multiline = true, .placeholder = "添加备注" });
            _ = g.button("别处", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.title.deinit(testing.allocator);
    defer d.note.deinit(testing.allocator);
    try d.title.appendSlice(testing.allocator, "核对报价");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 500 });
    try h.frame();
    const view = try h.get(.{ .component = "inline_edit", .part = "view" });
    try testing.expectEqualStrings("标题，核对报价", view.node.props.a11y.label.?);
    try testing.expectEqualStrings("添加备注", (try h.get(.{ .component = "inline_edit", .part = "placeholder" })).node.text);
    // 点一下：变成输入框，焦点进去、全选；打字替换
    try h.click(.{ .component = "inline_edit", .part = "view" });
    try h.frame();
    try h.frame();
    try h.typeText("核对供应商报价");
    try h.press(.enter);
    try h.frame();
    try testing.expectEqualStrings("核对供应商报价", d.title.items);
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "inline_edit", .part = "view" }));
    // 焦点回到重新建好的文字按钮：F2 再编辑，Esc 取消
    try h.frame();
    try testing.expectEqual((try h.get(.{ .component = "inline_edit", .part = "view" })).id(), h.input.focused);
    try h.press(.f2);
    try h.frame();
    try h.frame();
    try testing.expectEqual(1, h.count(.{ .component = "text_field", .part = "input" }));
    try h.typeText("x");
    try h.press(.escape);
    try h.frame();
    try testing.expectEqualStrings("核对供应商报价", d.title.items);
    // 多行：Enter 换行，Ctrl+Enter 保存
    try h.click(.{ .component = "inline_edit", .part = "view", .nth = 1 });
    try h.frame();
    try h.frame();
    try h.typeText("第一行");
    try h.press(.enter);
    try h.typeText("第二行");
    try h.press(.ctrl_enter);
    try h.frame();
    try testing.expectEqualStrings("第一行\n第二行", d.note.items);
    // 失焦保存
    try h.click(.{ .component = "inline_edit", .part = "view" });
    try h.frame();
    try h.frame();
    try h.typeText("新标题");
    try h.press(.tab);
    try h.frame();
    try testing.expectEqualStrings("新标题", d.title.items);
}

test "原地编辑：deferred 交出草稿、pending 转圈不能改、err 留在编辑状态并写出原因；成功时调用方写回就结束" {
    const D = struct {
        name: std.ArrayList(u8) = .empty,
        pending: bool = false,
        err: ?[]const u8 = null,
        buf: [64]u8 = undefined,
        submitted: ?[]const u8 = null,
        fn build(g: *Gui, d: *@This()) void {
            const r = g.inlineEdit("仓库名称", &d.name, .{ .deferred = true, .pending = d.pending, .err = d.err });
            if (r.submit) |draft| {
                @memcpy(d.buf[0..draft.len], draft);
                d.submitted = d.buf[0..draft.len];
                d.pending = true;
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.name.deinit(testing.allocator);
    try d.name.appendSlice(testing.allocator, "西南仓");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 300 });
    try h.frame();
    try h.click(.{ .component = "inline_edit", .part = "view" });
    try h.frame();
    try h.frame();
    try h.typeText("华东仓");
    try h.press(.enter);
    try testing.expectEqualStrings("华东仓", d.submitted.?);
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "spinner", .part = "root" }));
    try testing.expectEqualStrings("西南仓", d.name.items);
    // 失败：留在编辑状态，写出原因
    d.pending = false;
    d.err = "已经有叫“华东仓”的仓库了";
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "spinner", .part = "root" }));
    try testing.expectEqualStrings(d.err.?, (try h.get(.{ .component = "inline_edit", .part = "err" })).node.text);
    try testing.expectEqualStrings("西南仓", d.name.items);
    // 改成别的再存：成功时调用方写回，编辑结束
    d.err = null;
    try h.press(.select_all);
    try h.typeText("西北仓");
    try h.press(.enter);
    try testing.expectEqualStrings("西北仓", d.submitted.?);
    d.name.clearRetainingCapacity();
    try d.name.appendSlice(testing.allocator, "西北仓");
    d.pending = false;
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "inline_edit", .part = "view" }));
}

test "原地编辑：render_value 在文字按钮里画自定义内容，读屏名称不变；空着时仍是占位文字；点了照样编辑" {
    const Custom = struct {
        fn draw(g: *Gui, value: []const u8) void {
            _ = g.badge("优先", .{ .tone = .danger });
            _ = g.text(value, .{ .weight = .medium });
        }
    };
    const D = struct {
        title: std.ArrayList(u8) = .empty,
        empty: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column } });
            defer col.end();
            _ = g.inlineEdit("标题", &d.title, .{ .render_value = Custom.draw });
            _ = g.inlineEdit("备注", &d.empty, .{ .render_value = Custom.draw, .placeholder = "添加备注" });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.title.deinit(testing.allocator);
    try d.title.appendSlice(testing.allocator, "核对报价");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 300 });
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "badge", .part = "root" }));
    const view = try h.get(.{ .component = "inline_edit", .part = "view" });
    try testing.expectEqualStrings("标题，核对报价", view.node.props.a11y.label.?);
    try testing.expectEqualStrings("添加备注", (try h.get(.{ .component = "inline_edit", .part = "placeholder" })).node.text);
    try h.click(.{ .component = "inline_edit", .part = "view" });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "text_field", .part = "input" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "badge", .part = "root" }));
}
