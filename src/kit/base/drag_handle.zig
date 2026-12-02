//! 拖动把手（按钮）：可拖动排序的列表、看板卡片、表格行前面那个握把。按下拖动，或聚焦后用键盘拿起、移动、放下。
//! 对照 vue-tsx-pro base/DragHandle。
//!
//!   const h = g.dragHandle(g.tf(.sortable_handle, &.{task.title}), .{ .pressed = grabbed });
//!
//! 只管外观与按钮本身：握把图标、抓手光标（按着时是抓紧）、悬停底色与正文色、不出波纹；拖动、键盘由用它的组件接上
//!（Sortable 用 response 里的按下、点击、焦点）。label 是读屏念的名称，写“移动 某某”（语言包的 sortable_handle）；
//! pressed 是拿起时的按下状态（读屏的 toggle），description 是操作说明（语言包的 sortable_instructions）。
//! 大小跟着所在的字号（图标 1em），各处要更大的点击区域时在 raw 里给宽高。主题里改 drag_handle，Sortable 等处的把手一起变。
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_box = @import("icon.zig").box;

pub const Part = enum {
    root,
    icon,
    pub const component = "drag_handle";
};

pub const Look = struct {};

pub const Own = struct {
    /// 图标，默认竖排的握把（grip_vertical）
    icon: ?*const ui.Vector = null,
    disabled: ?bool = null,
    /// 拿起了（读屏念“已按下”）
    pressed: ?bool = null,
    /// 读屏的操作说明
    description: ?[]const u8 = null,
};

pub const docs = .{
    .icon = "图标，默认竖排的握把（grip_vertical）",
    .disabled = "不可用：不能拖动，指针是禁止",
    .pressed = "拿起了（键盘拿起或正在拖动）：读屏念“已按下”",
    .description = "读屏的操作说明，如语言包的 sortable_instructions",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .description, .checked } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 同对面 dragHandleRecipe：居中、不收缩、圆角 sm、次要色，悬停浅底和正文色；抓手光标
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off },
            .look = .{ .radius = .{ .all = .sm }, .foreground = .text_muted },
            .input = .{ .focusable = .on, .cursor = .grab, .cursor_pressed = .grabbing },
            .a11y = .{ .role = .button },
            .motion = .{ .transition = .colors, .duration = .fast },
            .states = .{ .hover = .{ .background = .fill_hover, .foreground = .text }, .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
        },
        .icon = icon_box,
    },
};

pub fn dragHandle(g: *Gui, label: []const u8, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    const disabled = m.disabled orelse false;
    el.setDisabled(disabled);
    el.patchRoot(&.{
        .a11y = .{ .label = label, .description = m.description, .checked = if (m.pressed) |pressed| (if (pressed) .yes else .no) else .unset },
        .input = if (disabled) .{ .cursor = .not_allowed, .cursor_pressed = .not_allowed } else .{},
    });
    el.vectorLeaf(.icon, m.icon orelse &kit.lucide.grip_vertical, null);
    return el.response();
}
