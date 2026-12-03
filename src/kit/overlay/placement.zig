//! 浮层组件（Tooltip、Popover、Menu……）共用：贴着锚点的 12 个方向（同 vue-tsx-pro 的 FloatingPlacement）、
//! 把它写进浮层根的 `layout.placement`（排版时按它走 ui/overlay/floating.zig）、给触发器标上展开状态。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

/// 触发器的展开状态：配方的 open 样式、读屏的 expanded（触发器在这一帧已经建了；按 id 找，节点表会变长，不留指针）
pub fn markTrigger(g: *Gui, id: u64, open: bool) void {
    const n = g.core.nodeById(id) orelse return;
    n.flags.open = open;
    const a = g.core.arena().create(ui.Div) catch @panic("OOM");
    a.* = n.props.*;
    a.a11y.expanded = if (open) .yes else .no;
    n.props = a;
}

pub const Placement = enum { top, top_start, top_end, bottom, bottom_start, bottom_end, left, left_start, left_end, right, right_start, right_end };

/// 浮层根按 p 贴着锚点放（el 是组件的根 `ui.El(...)`）
pub fn apply(el: anytype, p: Placement) void {
    el.patchRoot(&.{ .layout = .{ .placement = switch (p) {
        inline else => |x| @field(ui.Placement, @tagName(x)),
    } } });
}
