//! 按钮。外观 = variant × tone × size × radius，对应 vue-tsx-pro 的 Button。
//!
//!   if (ui.button("保存", .{ .icon = .save }).clicked) save();
//!   _ = ui.button("删除", .{ .tone = .danger, .variant = .soft, .layout = .{ .padding = .{ .x = .xl } } });
//!
//! 参数叠的顺序：主题的 button → provider（含 ButtonGroup）→ 调用方写的；角色、忙碌、禁用由按钮自己管。
const ui = @import("ui");
const Ui = @import("root.zig").Ui;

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
/// 字号档位；inherit 表示跟着上下文
pub const Size = enum { inherit, xs, sm, md, lg };
pub const Icon = enum { save, close, search, play, plus, trash };

/// 档位（配方的选择）：字段的默认值就是组件自己的默认外观
pub const Look = struct {
    variant: Variant = .solid,
    tone: Tone = .accent,
    size: Size = .inherit,
    radius: ui.Radius = .md,
};

pub const Own = struct {
    variant: ?Variant = null,
    tone: ?Tone = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    icon: ?Icon = null,
    icon_end: ?Icon = null,
    disabled: ?bool = null,
    loading: ?bool = null,
};

pub const docs = .{
    .variant = "样式：solid 实底、soft 浅底、surface 浅底加描边、outline 描边、ghost 悬停才有底、link 像链接",
    .tone = "色调，与 Badge、Alert 同一套",
    .size = "字号档位，内部尺寸随之缩放；不写时跟上下文",
    .radius = "圆角",
    .icon = "文字前的图标",
    .icon_end = "文字后的图标",
    .disabled = "禁用：不响应点击",
    .loading = "加载中：显示转圈、文字透明但保留宽度，点击无效",
};

/// 按钮自己管的：角色、忙碌（跟着 loading）、禁用（跟着 disabled / loading）
pub const managed = .{ .root = .{ .a11y = .{ .role, .busy }, .input = .{.disabled} } };

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .gap = .sm, .height = .control, .padding = .{ .x = .lg } },
            .look = .{ .border = .{ .width = .xxs, .color = .transparent } },
            .text = .{ .weight = .medium },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .button },
            .motion = .{ .transition = .colors, .duration = .fast },
            .states = .{ .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
        },
        // 图标是装饰：读屏只念文字（不然清除按钮会念成“close 清除”）
        .icon = .{ .layout = .{ .height = .sm }, .a11y = .{ .hidden = .on } },
        .icon_end = .{ .layout = .{ .height = .sm }, .a11y = .{ .hidden = .on } },
        .spinner = .{ .layout = .{ .height = .sm } },
    },
    .variants = .{
        .variant = .{ .link = .{ .root = .{ .layout = .{ .height = .auto, .padding = .{ .x = .none } }, .states = .{ .hover = .{ .decoration = .underline } } } } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
    },
    .compound = &tone_compounds,
};

/// 样式 × 色调 36 条：按 token 命名规律编译期生成（vue-tsx-pro 里手写 36 条）；少一个 token 编译不过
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
        const root: ui.KitDiv = switch (@field(Variant, v)) {
            .solid => .{ .look = .{ .background = tok(""), .foreground = tok("_contrast") }, .states = .{ .hover = .{ .background = tok("_hover") } } },
            .soft => .{ .look = .{ .background = tok("_soft"), .foreground = tok("_text") }, .states = .{ .hover = .{ .background = tok("_soft_hover") } } },
            .surface => .{ .look = .{ .background = tok("_soft"), .foreground = tok("_text"), .border = .{ .color = tok("_border") } }, .states = .{ .hover = .{ .background = tok("_soft_hover") } } },
            .outline => .{ .look = .{ .background = .transparent, .foreground = tok("_text"), .border = .{ .color = tok("_border") } }, .states = .{ .hover = .{ .background = tok("_soft") } } },
            .ghost => .{ .look = .{ .background = .transparent, .foreground = tok("_text") }, .states = .{ .hover = .{ .background = tok("_soft") } } },
            .link => .{ .look = .{ .foreground = tok("_text") } },
        };
        list[i] = .{ .when = .{ .variant = @field(Variant, v), .tone = @field(Tone, t) }, .parts = .{ .root = root } };
        i += 1;
    };
    break :blk list;
};

/// 加载中：文字透明但保留占位
const hidden_label: ui.KitDiv = .{ .look = .{ .opacity = .hidden } };

pub fn button(u: *Ui, label: []const u8, o: Props) ui.Response {
    const m = u.resolve(@This(), o);
    const el = u.open(@This(), label, &m, u.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    const loading = m.loading orelse false;
    el.setDisabled((m.disabled orelse false) or loading);
    if (m.icon) |i| el.leaf(.icon, @tagName(i));
    el.leafWith(.label, label, if (loading) &hidden_label else null);
    if (m.icon_end) |i| el.leaf(.icon_end, @tagName(i));
    if (loading) el.leaf(.spinner, u.t(.loading));
    return el.response();
}
