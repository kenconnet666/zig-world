//! 表单字段：标签 + 控件 + 说明 + 错误信息，并把字段的状态（出错、必填、不可用、只读）交给里面的控件。对照 vue-tsx-pro form/Field。
//!
//!   const f = g.field("通知方式", .{ .description = "至少选一种", .err = if (none) "请至少选一种" else null });
//!   defer f.end();
//!   ...控件...
//!
//! 标签在上（md、medium、紧凑行高），必填时文字后一个星号；说明、错误在控件下方（sm、正文行高；错误是危险色加图标）。
//! 有错误时字段算出错：里面的勾选类控件描边变红（控件上自己写了的优先）。
//!
//! 和 vue-tsx-pro 的不同：作用域写法，标签在开的时候画、说明和错误在 end 时画；状态经上下文 `State` 给控件
//!（对面是 useFieldControl）。放在 kit/input（自己定的：form 目录现在只有它一个）。
//! 未做（记下）：标签在起始边（labelPlacement = start，标签一列、控件一列按基线对齐）、只给读屏的标签（labelHidden）、
//! 和 Form 的联动（name、错误汇总、失焦）。点标签聚焦字段内第一个可聚焦的控件；说明和错误文字由 UIA 控件提供。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    label,
    required,
    description,
    err,
    err_icon,
    err_text,
    pub const component = "field";
};

pub const Look = struct {};

pub const Own = struct {
    /// 控件下方的说明
    description: ?[]const u8 = null,
    /// 错误信息：给了就显示，并把控件标为出错
    err: ?[]const u8 = null,
    /// 校验未通过；不写时有错误信息就算出错
    invalid: ?bool = null,
    required: ?bool = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
};

pub const docs = .{
    .description = "控件下方的说明",
    .err = "错误信息：给了就显示（危险色加图标），并把控件标为出错",
    .invalid = "校验未通过；不写时有错误信息就算出错",
    .required = "必填：标签后加星号",
    .disabled = "不可用：交给里面的控件",
    .readonly = "只读：交给里面的控件",
};

pub const Props = ui.PropsOf(@This());

/// 字段交给里面控件的状态（控件上显式写的优先）
pub const State = struct {
    label: ?[]const u8 = null,
    invalid: bool = false,
    required: bool = false,
    disabled: bool = false,
    readonly: bool = false,
    description: ?[]const u8 = null,

    /// 把字段信息交给实际接收焦点的控件，UIA 在控件上查询这些属性。
    pub fn describe(s: State, patch: *ui.KitDiv, invalid: ?bool) void {
        if (s.required) patch.a11y.required = .on;
        if (invalid orelse s.invalid) patch.a11y.invalid = .on;
        if (patch.a11y.description == null) patch.a11y.description = s.description;
    }
};

/// 说明和错误：比标签小一档、正文行高
const hint: ui.KitDiv = .{ .text = .{ .size = .sm, .line_height = .normal } };

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{ .layout = .{ .direction = .column, .gap = .xs, .min_width = .none } },
    // 标签和控件里的文字一样大、字重高一档（说明小一档、弱化色：层级不只靠颜色）
    .label = .{ .layout = .{ .direction = .row, .gap = .xs }, .text = .{ .size = .md, .weight = .medium, .line_height = .tight }, .look = .{ .foreground = .text } },
    .required = .{ .layout = .{ .align_self = .start }, .look = .{ .foreground = .danger_text }, .raw = .{ .width_em = 0.7, .height_em = 0.7 }, .a11y = .{ .hidden = .on } },
    .description = .{ .text = hint.text, .look = .{ .foreground = .text_muted } },
    .err = .{ .layout = .{ .direction = .row, .gap = .xs, .align_items = .start }, .text = hint.text, .look = .{ .foreground = .danger_text }, .a11y = .{ .role = .alert } },
    .err_icon = .{ .layout = .{ .shrink = .off, .margin = .{ .y = .xs } }, .raw = .{ .width_em = 1, .height_em = 1 }, .a11y = .{ .hidden = .on } },
} };

const Self = @This();

pub const Field = struct {
    el: ui.El(Self),
    description: ?[]const u8,
    err: ?[]const u8,
    show_err: bool,

    /// 画说明和错误，关掉字段
    pub fn end(f: Field) void {
        if (f.description) |d| f.el.leaf(.description, d);
        if (f.show_err) {
            const e = f.el.child(.err, "");
            defer e.close();
            e.vectorLeaf(.err_icon, &kit.lucide.circle_alert, null);
            e.leaf(.err_text, f.err.?);
        }
        f.el.close();
    }
};

pub fn field(g: *Gui, label: []const u8, o: Props) Field {
    const m = g.resolve(@This(), o);
    const has_err = if (m.err) |e| e.len > 0 else false;
    const invalid = m.invalid orelse has_err;
    const required = m.required orelse false;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    const show_err = has_err and invalid;
    const description = if (show_err) blk: {
        if (m.description) |hint_text| if (hint_text.len != 0) break :blk g.fmt("{s} {s}", .{ hint_text, m.err.? });
        break :blk m.err;
    } else m.description;
    g.core.provide(State, .{ .label = if (label.len != 0) label else null, .invalid = invalid, .required = required, .disabled = m.disabled orelse false, .readonly = m.readonly orelse false, .description = description });
    if (label.len > 0) {
        // 点标签聚焦里面的控件（同 <label for>：按上一帧标签的 id 认点击）。标签要能被点中：写上默认光标
        const s = g.state(u64, el.id() ^ 0x1AB_E100, 0);
        if (s.* != 0 and g.input().clicked == s.*) g.core.focusFirstIn(el.id());
        // 不可用：标签（连同星号）变淡（同对面 labelRecipe 的 disabled 档）
        var d: ui.KitDiv = .{ .input = .{ .cursor = .default } };
        if (m.disabled orelse false) d.look.opacity = .disabled;
        if (required) {
            const l = el.childWith(.label, label, &d);
            defer l.close();
            s.* = l.id();
            l.leaf(.label, label);
            l.vectorLeaf(.required, &kit.lucide.asterisk, null);
        } else s.* = el.leafId(.label, label, &d);
    }
    return .{ .el = el, .description = m.description, .err = m.err, .show_err = show_err };
}

/// 控件取所在字段的状态（不在字段里时是默认值：都不是）
pub fn stateOf(g: *Gui) State {
    return if (g.core.inject(State)) |s| s.* else .{};
}

/// 输入控件接上所在字段的状态：参数里没写的 invalid / readonly 跟着字段（写进 m，配方的档位用），
/// 返回最终的（不可用, 只读）：`const disabled, const readonly = field.inherit(g, &m);`。
/// m 是带 invalid / disabled / readonly 三个 ?bool 的组件参数
pub fn inherit(g: *Gui, m: anytype) struct { bool, bool } {
    const fs = stateOf(g);
    if (m.invalid == null and fs.invalid) m.invalid = true;
    const readonly = m.readonly orelse fs.readonly;
    if (m.readonly == null and readonly) m.readonly = true;
    return .{ m.disabled orelse fs.disabled, readonly };
}

// ───────────── 测试 ─────────────

test "字段：标签、说明、错误；有错误时里面的复选框算出错，没有错误时不算" {
    const D = struct {
        on: bool = false,
        bad: bool = true,
        fn build(g: *Gui, d: *@This()) void {
            const f = g.field("通知方式", .{ .description = "至少选一种", .err = if (d.bad) "请至少选一种" else null, .required = true });
            defer f.end();
            _ = g.checkbox("邮件", &d.on, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const label = try h.get(.{ .component = "field", .part = "label", .text = "通知方式" });
    const box = try h.get(.{ .component = "choice", .part = "input" });
    const desc = try h.get(.{ .component = "field", .part = "description" });
    const err = try h.get(.{ .component = "field", .part = "err_text" });
    // 从上到下：标签、控件、说明、错误
    try std.testing.expect(label.box.y < box.box.y and box.box.y < desc.box.y and desc.box.y < err.box.y);
    try std.testing.expectEqual(ui.Color.danger, box.node.props.look.border.color);
    const checkbox = try h.get(.{ .component = "choice", .part = "root" });
    try std.testing.expectEqual(.on, checkbox.node.props.a11y.required);
    try std.testing.expectEqual(.on, checkbox.node.props.a11y.invalid);
    try std.testing.expectEqualStrings("至少选一种 请至少选一种", checkbox.node.props.a11y.description.?);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "field", .part = "required" }));
    d.bad = false;
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "field", .part = "err" }));
    try std.testing.expectEqual(ui.Color.border_strong, (try h.get(.{ .component = "choice", .part = "input" })).node.props.look.border.color);
}
