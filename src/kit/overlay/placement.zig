//! 浮层组件（Tooltip、Popover、Menu……）共用：贴着锚点的 12 个方向（同 vue-tsx-pro 的 FloatingPlacement），
//! 和把它写进浮层根的 `layout.placement`（排版时按它走 ui/floating.zig）。
const ui = @import("ui");

pub const Placement = enum { top, top_start, top_end, bottom, bottom_start, bottom_end, left, left_start, left_end, right, right_start, right_end };

/// 浮层根按 p 贴着锚点放（el 是组件的根 `ui.El(...)`）
pub fn apply(el: anytype, p: Placement) void {
    el.patchRoot(&.{ .layout = .{ .placement = switch (p) {
        inline else => |x| @field(ui.Placement, @tagName(x)),
    } } });
}
