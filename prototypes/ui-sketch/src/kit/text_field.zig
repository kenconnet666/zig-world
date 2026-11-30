//! 输入框：直接改调用方的缓冲区（`*std.ArrayList(u8)`），对应 vue-tsx-pro 的 `_value` 双向绑定。
//! 需要撤销时，调用方改副本、`committed`（回车或失焦）时再提交命令。
//!
//!   if (ui.textField("名称", &name, .{ .clearable = true }).committed) cmds.rename(name.items);
const std = @import("std");
const ui = @import("../ui/root.zig");

pub const Part = enum {
    root,
    label,
    input,
    placeholder,
    clear,
    pub const component = "text_field";
};

pub const Look = struct { size: ui.Size = .control };

pub const Options = struct {
    placeholder: []const u8 = "",
    clearable: bool = false,
    disabled: bool = false,
    size: ?ui.Size = null,
    sx: ui.Sx = .{},
    parts: ui.PartStyles(Part) = .{},

    pub const docs = .{
        .placeholder = "空的时候显示的提示",
        .clearable = "有内容时显示清除按钮",
        .disabled = "禁用：不能聚焦和输入",
        .size = "控件高度档位",
        .sx = "改根部件的样式",
        .parts = "改部件的样式",
    };
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .base = .{ .direction = .row, .gap = .sm, .align_items = .center } },
        .label = .{ .base = .{ .foreground = .text_muted } },
        .input = .{ .base = .{ .padding_x = .sm, .radius = .sm, .background = .surface_alt, .border = .border, .border_width = .xxs }, .hover = .{ .border = .accent }, .focus = .{ .ring = .accent } },
        .placeholder = .{ .base = .{ .foreground = .text_muted } },
    },
    .variants = .{ .size = ui.axisTable(Part, .input, "height", ui.Size) },
};

pub fn textField(u: *ui.Ui, label: []const u8, text: *std.ArrayList(u8), o: Options) ui.Response {
    const look = ui.resolveLook(Look, o, &.{u.themeDefaults(@This())});
    const el = u.open(Part, label, u.recipeParts(@TypeOf(recipe), &recipe, look), o.sx, o.parts);
    defer el.close();
    el.setDisabled(o.disabled);
    el.leaf(.label, label);

    var r = el.response();
    const focused = u.input.focused == r.id and !o.disabled;
    if (focused and u.input.typed.len > 0) {
        text.appendSlice(u.gpa, u.input.typed) catch @panic("OOM");
        r.changed = true;
    }
    r.committed = focused and u.input.enter;

    if (text.items.len == 0 and o.placeholder.len > 0) el.leaf(.placeholder, o.placeholder) else el.leaf(.input, text.items);
    if (o.clearable and text.items.len > 0) el.leaf(.clear, u.t(.clear));
    return r;
}
