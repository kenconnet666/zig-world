//! 属性的取值：全部是档位 / token 枚举，0 号成员 `unset` 表示"没写"（合并时不覆盖）。
//! 具体数值（像素、RGBA）只在 `raw` 分组里出现，组件库里不允许用。

pub const Space = enum(u4) { unset, none, xxs, xs, sm, md, lg, xl, xxl };
/// none 是 0（如 Flex 的 grow 要把最小尺寸设成 0，才能缩到比内容窄）；
/// line 是一条细边框的宽（和 border 的 xxs 一样，不随字号缩放）：分隔线的粗细
pub const Size = enum(u4) { unset, auto, fill, xs, sm, control, lg, xl, none, line };
pub const Radius = enum(u4) { unset, none, sm, md, lg, full };
pub const Direction = enum(u4) { unset, row, column };
/// 交叉轴对齐（align_items / align_self）和主轴分布（justify）共用：baseline 只对交叉轴、between / around / evenly 只对主轴有意义
pub const Align = enum(u4) { unset, start, center, end, stretch, between, around, evenly, baseline };
pub const Switch = enum(u4) { unset, off, on };
pub const Aspect = enum(u4) { unset, square, video, wide };
pub const Position = enum(u4) { unset, flow, absolute };
/// 层：raised / overlay / top 的节点脱离父节点的文档流，靠父节点放（见 placement），画在低层上面、先参与命中
pub const Layer = enum(u4) { unset, base, raised, overlay, top };
/// 浮层靠父节点放在哪里（floating-ui 的 placement）；center 是在视口里居中（对话框）
pub const Placement = enum(u4) { unset, bottom_start, bottom, bottom_end, top_start, top, top_end, right_start, left_start, center };
pub const Overflow = enum(u4) { unset, visible, clip, scroll_x, scroll_y, scroll };

pub const TextSize = enum(u4) { unset, xs, sm, md, lg, xl, xxl, xxxl };
pub const Weight = enum(u4) { unset, regular, medium, semibold, bold };
pub const Family = enum(u4) { unset, ui, mono };
pub const LineHeight = enum(u4) { unset, tight, normal, relaxed };
pub const TextAlign = enum(u4) { unset, start, center, end };

pub const Elevation = enum(u4) { unset, none, sm, md, lg };
pub const Opacity = enum(u4) { unset, full, muted, disabled, hidden };
pub const Decoration = enum(u4) { unset, none, underline, strikethrough };
/// 滚动容器的浮层滚动条什么时候显示（见 scrollbar.zig）：没写就是 hover
pub const ScrollbarMode = enum(u4) { unset, hover, scroll, always, none };
/// 矢量图标的线宽档（图标画布的单位，同 vue-tsx-pro strokeWidths）
pub const Stroke = enum(u4) { unset, xs, sm, md, lg, xl };

pub const Color = enum(u8) {
    unset,
    transparent,
    background,
    surface,
    surface_alt,
    fill,
    fill_hover,
    border,
    /// 淡一档的边框：分隔线、卡片里的分区
    border_muted,
    text,
    text_muted,
    inverse_surface,
    inverse_text,
    // 每个色调一组（与 vue-tsx-pro 的 token 同名）：实底、悬停、对比字色、浅底、浅底悬停、文字、描边
    neutral,
    neutral_hover,
    neutral_contrast,
    neutral_soft,
    neutral_soft_hover,
    neutral_text,
    neutral_border,
    accent,
    accent_hover,
    accent_contrast,
    accent_soft,
    accent_soft_hover,
    accent_text,
    accent_border,
    info,
    info_hover,
    info_contrast,
    info_soft,
    info_soft_hover,
    info_text,
    info_border,
    success,
    success_hover,
    success_contrast,
    success_soft,
    success_soft_hover,
    success_text,
    success_border,
    warning,
    warning_hover,
    warning_contrast,
    warning_soft,
    warning_soft_hover,
    warning_text,
    warning_border,
    danger,
    danger_hover,
    danger_contrast,
    danger_soft,
    danger_soft_hover,
    danger_text,
    danger_border,
};

pub const Cursor = enum(u8) { unset, default, pointer, text, grab, grabbing, resize_x, resize_y, not_allowed, busy };
pub const ArrowNav = enum(u4) { unset, none, horizontal, vertical, both };
/// Tab 顺序：不用任意数字，只分几档
pub const TabStop = enum(u4) { unset, skip, first, normal, last };
pub const FocusScope = enum(u4) { unset, none, modal, select };
pub const WindowHit = enum(u4) { unset, none, drag, maximize_button };

/// 读屏角色（同 ARIA）。text 是静态文字（没写角色的文字叶子在无障碍树里就是它），window 只给无障碍树的根
pub const Role = enum(u8) { unset, none, group, button, link, checkbox, radio, switch_, textbox, slider, listbox, option, menu, menuitem, dialog, tab, tabpanel, tree, treeitem, grid, row, cell, columnheader, heading, image, status, alert, progressbar, tooltip, separator, text, window };
pub const Live = enum(u4) { unset, off, polite, assertive };
/// 三态（读屏的勾选、展开、选中）
pub const Tri = enum(u4) { unset, no, yes, mixed };

pub const Transition = enum(u4) { unset, none, colors, all };
pub const Duration = enum(u4) { unset, instant, fast, normal, slow };
pub const Easing = enum(u4) { unset, standard, enter, exit };
pub const Effect = enum(u4) { unset, none, fade, scale, slide_up, slide_down };
