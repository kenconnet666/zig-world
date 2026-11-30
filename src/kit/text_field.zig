//! 输入框：直接改调用方的缓冲区（`*std.ArrayList(u8)`）。清除按钮这个部件本身是 Button：
//! `.parts.clear` 的类型就是 `button.Props`，调用方能一路改到按钮的图标部件。
//!
//!   _ = ui.textField("名称", &name, .{ .clearable = true, .parts = .{ .clear = .{ .tone = .danger } } });
const std = @import("std");
const ui = @import("ui");
const Ui = @import("root.zig").Ui;
const button = @import("button.zig");

pub const Part = enum {
    root,
    label,
    input,
    placeholder,
    clear,
    pub const component = "text_field";
};

pub const Look = struct { size: ui.Size = .control };

pub const Own = struct {
    placeholder: ?[]const u8 = null,
    clearable: ?bool = null,
    disabled: ?bool = null,
    size: ?ui.Size = null,
};

pub const docs = .{
    .placeholder = "空的时候显示的提示",
    .clearable = "有内容时显示清除按钮",
    .disabled = "禁用：不能聚焦和输入",
    .size = "控件高度档位",
};

/// 输入区的角色由组件管
pub const managed = .{ .input = .{ .a11y = .{.role} } };
/// 清除按钮是 Button 组件
pub const sub = .{ .clear = button };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .row, .gap = .sm, .align_items = .center }, .a11y = .{ .role = .group } },
        .label = .{ .look = .{ .foreground = .text_muted } },
        .input = .{
            .layout = .{ .padding = .{ .x = .sm }, .grow = .on },
            .look = .{ .radius = .{ .all = .sm }, .background = .surface_alt, .border = .{ .width = .xxs, .color = .border } },
            .input = .{ .focusable = .on, .cursor = .text },
            .a11y = .{ .role = .textbox },
            .states = .{ .hover = .{ .border_color = .accent }, .focus = .{ .ring = .accent } },
        },
        .placeholder = .{ .look = .{ .foreground = .text_muted } },
        // 清除按钮：配方给它的是 Div 属性，按同名分组叠到 button.Props 上
        .clear = .{ .layout = .{ .padding = .{ .x = .xs } } },
    },
    .variants = .{ .size = ui.axisTable(Part, .input, "layout", "height", ui.Size) },
};

pub fn textField(u: *Ui, label: []const u8, text: *std.ArrayList(u8), o: Props) ui.Response {
    const m = u.resolve(@This(), o);
    const el = u.open(@This(), label, &m, u.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    const disabled = m.disabled orelse false;
    el.setDisabled(disabled);
    el.leaf(.label, label);

    var r = el.response();
    const focused = u.input().focused == r.id and !disabled;
    if (focused and u.input().typed.len > 0) {
        text.appendSlice(u.gpa(), u.input().typed) catch @panic("OOM");
        r.changed = true;
    }
    r.committed = focused and u.input().enter;

    const placeholder = m.placeholder orelse "";
    if (text.items.len == 0 and placeholder.len > 0) el.leaf(.placeholder, placeholder) else el.leaf(.input, text.items);

    if ((m.clearable orelse false) and text.items.len > 0) {
        // 组件给清除按钮的默认 ← 配方里 clear 部件的 Div ← 调用方（含主题、provider）对 clear 的覆盖；
        // button 再叠它自己的主题、provider 和配方
        const clear_props = el.sub(.clear, .{ .variant = .ghost, .tone = .neutral, .icon = .close, .size = .sm });
        if (u.button(u.t(.clear), clear_props).clicked) {
            text.clearRetainingCapacity();
            r.changed = true;
        }
    }
    return r;
}
