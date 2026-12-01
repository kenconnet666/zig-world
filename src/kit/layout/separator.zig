//! 分隔线。对照 vue-tsx-pro layout/Separator：默认是装饰性的（对读屏隐藏）；分开两组不同内容、要读屏感知时 decorative = false
//!（role separator）。横线可以带文字（"或者"、小节名），文字照常给读屏，两段线对读屏隐藏。
//!
//!   ui.separator(.{});
//!   ui.separator(.{ .orientation = .vertical });               在横排的弹性布局里随行高拉伸
//!   ui.separator(.{ .label = "或者" });
//!   ui.separator(.{ .label = "更改后", .label_align = .start });
const ui = @import("ui");
const Context = @import("../root.zig").Context;

pub const Part = enum {
    root,
    label,
    line_before,
    line_after,
    pub const component = "separator";
};

pub const Orientation = enum { horizontal, vertical };
pub const LabelAlign = enum { start, center, end };

pub const Look = struct { orientation: Orientation = .horizontal, labelled: bool_ = .no };
/// 档位只能是枚举：带不带文字
pub const bool_ = enum { no, yes };

pub const Own = struct {
    orientation: ?Orientation = null,
    decorative: ?bool = null,
    label: ?[]const u8 = null,
    label_align: ?LabelAlign = null,
};

pub const docs = .{
    .orientation = "方向：horizontal 横线（占满宽度，默认）、vertical 竖线（在弹性布局里随行高拉伸）",
    .decorative = "只是视觉装饰（默认 true）：对读屏隐藏；false 时是 role separator",
    .label = "线上的文字（只用于横线）",
    .label_align = "文字的位置：start 文字在前、线在后（像小节名），center 两边各一段线（默认），end",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .hidden, .label } } };
pub const Props = ui.PropsOf(@This());

/// 线：一条边框粗的实心盒子、淡边框色、不被挤压（同 vue-tsx-pro：高 borderWidths.xs、底色 borderMuted）
const line: ui.KitDiv = .{ .layout = .{ .shrink = .off, .height = .line, .grow = .on }, .look = .{ .background = .border_muted } };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .shrink = .off }, .look = .{ .background = .border_muted } },
        .label = .{ .layout = .{ .shrink = .off }, .text = .{ .wrap = .off } },
        .line_before = line,
        .line_after = line,
    },
    .variants = .{
        .orientation = .{
            .horizontal = .{ .root = .{ .layout = .{ .width = .fill, .height = .line } } },
            // 在横排的弹性布局里随行高拉伸
            .vertical = .{ .root = .{ .layout = .{ .width = .line, .align_self = .stretch } } },
        },
        // 带文字：外层不画线，两段线各自伸展；文字比所在文字小一档、次色、紧凑行高
        .labelled = .{ .yes = .{
            .root = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .md, .height = .auto }, .look = .{ .background = .transparent, .foreground = .text_muted }, .text = .{ .size = .sm, .line_height = .tight } },
        } },
    },
};

pub fn separator(u: *Context, o: Props) void {
    const m = u.resolve(@This(), o);
    const orientation = m.orientation orelse .horizontal;
    const label = if (orientation == .horizontal) m.label else null;
    const el = u.open(@This(), label orelse "", &m, u.recipeParts(@TypeOf(recipe), &recipe, .{ .orientation = orientation, .labelled = if (label != null) .yes else .no }));
    defer el.close();
    var d: ui.KitDiv = .{};
    if (m.decorative orelse true) {
        // 装饰性：整条对读屏隐藏，带文字时文字仍给读屏（文字部件不隐藏）
        if (label == null) d.a11y.hidden = .on;
    } else {
        d.a11y.role = .separator;
        d.a11y.label = label;
    }
    el.patchRoot(&d);
    const l = label orelse return;
    const al = m.label_align orelse .center;
    const hidden: ui.KitDiv = .{ .a11y = .{ .hidden = .on } };
    if (al != .start) el.leafWith(.line_before, "", &hidden);
    el.leaf(.label, l);
    if (al != .end) el.leafWith(.line_after, "", &hidden);
}
