//! 按钮。外观 = variant × tone × size × radius，写法和 vue-tsx-pro 的 Button 对应。
//!
//!   if (ui.button("保存", .{ .icon = .save }).clicked) save();
//!   _ = ui.button("删除", .{ .tone = .danger, .variant = .soft });
//!
//! 外观的优先级：显式写的 > 所在 ButtonGroup 写的 > 主题的 button.defaults > Look 里的默认值。
const std = @import("std");
const ui = @import("../ui/root.zig");

pub const Part = enum {
    root,
    icon,
    label,
    icon_end,
    spinner,
    pub const component = "button";
};

pub const Variant = enum { solid, soft, surface, outline, ghost, link };
pub const Tone = enum { neutral, accent, info, success, warning, danger };
/// 字号档位；inherit 表示跟着上下文的字号
pub const Size = enum { inherit, xs, sm, md, lg };
pub const Icon = enum { save, close, search, play, plus, trash };

/// 外观档位（配方的选择）：字段的默认值就是组件自己的默认外观
pub const Look = struct {
    variant: Variant = .solid,
    tone: Tone = .accent,
    size: Size = .inherit,
    radius: ui.Radius = .md,
};

pub const Options = struct {
    // 外观字段写成可空：null 表示"没写"，交给按钮组、主题、默认值
    variant: ?Variant = null,
    tone: ?Tone = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    icon: ?Icon = null,
    icon_end: ?Icon = null,
    disabled: bool = false,
    loading: bool = false,
    sx: ui.Sx = .{},
    parts: ui.PartStyles(Part) = .{},

    pub const docs = .{
        .variant = "样式：solid 实底、soft 浅底、surface 浅底加描边、outline 描边、ghost 悬停才有底、link 像链接",
        .tone = "色调，与 Badge、Alert 同一套",
        .size = "字号档位，内部尺寸随之缩放；不写时跟上下文",
        .radius = "圆角",
        .icon = "文字前的图标",
        .icon_end = "文字后的图标",
        .disabled = "禁用：不响应点击",
        .loading = "加载中：显示转圈、文字透明但保留宽度，点击无效",
        .sx = "改根部件的样式",
        .parts = "改任意部件的样式（按状态分 base / hover / pressed / focus / disabled）",
    };
};

/// 按钮组交给组里按钮的外观
pub const Group = struct { look: ui.Partial(Look) };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .base = .{ .direction = .row, .align_items = .center, .justify = .center, .gap = .sm, .height = .control, .padding_x = .lg, .weight = .medium, .border_width = .xxs, .border = .transparent },
            .focus = .{ .ring = .accent },
            .disabled = .{ .foreground = .text_muted },
        },
        .icon = .{ .base = .{ .height = .sm } },
        .icon_end = .{ .base = .{ .height = .sm } },
        .spinner = .{ .base = .{ .height = .sm } },
    },
    .variants = .{
        .variant = .{ .link = .{ .root = .{ .base = .{ .height = .auto, .padding_x = .none } } } },
        .size = ui.axisTable(Part, .root, "text_size", Size),
        .radius = ui.axisTable(Part, .root, "radius", ui.Radius),
    },
    .compound = &tone_compounds,
};

/// 样式 × 色调的 36 条组合：按 token 的命名规律在编译期生成（vue-tsx-pro 里是手写的 36 条）。
/// 少了某个 token（比如新加的色调没配 *_soft_hover）就编译不过。
const tone_compounds = blk: {
    const C = ui.Recipe(Part, Look).Compound;
    var list: [@typeInfo(Variant).@"enum".field_names.len * @typeInfo(Tone).@"enum".field_names.len]C = undefined;
    var i = 0;
    for (@typeInfo(Variant).@"enum".field_names) |v| for (@typeInfo(Tone).@"enum".field_names) |t| {
        const tok = struct {
            fn c(comptime suffix: []const u8) ui.Color {
                return @field(ui.Color, t ++ suffix);
            }
        }.c;
        const root: ui.Style = switch (@field(Variant, v)) {
            .solid => .{ .base = .{ .background = tok(""), .foreground = tok("_contrast") }, .hover = .{ .background = tok("_hover") } },
            .soft => .{ .base = .{ .background = tok("_soft"), .foreground = tok("_text") }, .hover = .{ .background = tok("_soft_hover") } },
            .surface => .{ .base = .{ .background = tok("_soft"), .foreground = tok("_text"), .border = tok("_border") }, .hover = .{ .background = tok("_soft_hover") } },
            .outline => .{ .base = .{ .background = .transparent, .foreground = tok("_text"), .border = tok("_border") }, .hover = .{ .background = tok("_soft") } },
            .ghost => .{ .base = .{ .background = .transparent, .foreground = tok("_text") }, .hover = .{ .background = tok("_soft") } },
            .link => .{ .base = .{ .foreground = tok("_text") } },
        };
        list[i] = .{ .when = .{ .variant = @field(Variant, v), .tone = @field(Tone, t) }, .styles = .{ .root = root } };
        i += 1;
    };
    break :blk list;
};

/// 加载中：文字透明但保留占位
const hidden_label: ui.Style = .{ .base = .{ .transparent = .on } };

pub fn button(u: *ui.Ui, label: []const u8, o: Options) ui.Response {
    const group: ui.Partial(Look) = if (u.inject(Group)) |g| g.look else .{};
    const look = ui.resolveLook(Look, o, &.{ group, u.themeDefaults(@This()) });
    const el = u.open(Part, label, u.recipeParts(@TypeOf(recipe), &recipe, look), o.sx, o.parts);
    defer el.close();
    el.setDisabled(o.disabled or o.loading);
    if (o.icon) |i| el.leaf(.icon, @tagName(i));
    el.leafWith(.label, label, if (o.loading) &hidden_label else null);
    if (o.icon_end) |i| el.leaf(.icon_end, @tagName(i));
    if (o.loading) el.leaf(.spinner, u.t(.loading));
    return el.response();
}
