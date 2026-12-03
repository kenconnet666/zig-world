//! 浮层组件（Tooltip、Popover、Menu……）共用：贴着锚点的 12 个方向（同 vue-tsx-pro 的 FloatingPlacement）、
//! 把它写进浮层根的 `layout.placement`（排版时按它走 ui/floating.zig）、给触发器标上展开状态。
const std = @import("std");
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

/// 下拉面板（Select、Combobox、TagsInput、TreeSelect）：不窄于触发框（anchor）；最高到视口里上下更宽裕的一侧
/// （放不下时浮层翻到上方；离锚点 6、离视口边缘 8，同 ui/frame/arrange.zig 的 place），至少 80。触发框还没排过版时不动
pub fn fitDropdown(g: *Gui, panel: anytype, anchor: u64) void {
    const rect = g.core.lastRect(anchor) orelse return;
    const md = g.core.media;
    const below = md.viewport_px[1] - (rect[1] + rect[3]);
    const room = @max(below, rect[1]) - 14 * md.scale;
    panel.patchRoot(&.{ .raw = .{ .min_width_px = rect[2] / md.scale, .max_height_px = if (std.math.isFinite(room)) @max(room / md.scale, 80) else null } });
}

/// 打开下拉面板（Select、TreeSelect、Combobox、TagsInput；el 的组件要有 panel 部件）：固定的 key（触发框里的孩子——标签、
/// 清空按钮——数量变了，面板和选项的 id 也不变，按下、松开落在同一个 id 上），再按触发框限宽限高（fitDropdown）。`defer panel.close()`
pub fn openDropdown(g: *Gui, el: anytype, label: []const u8, anchor: u64) @TypeOf(el) {
    _ = g.core.key(0x9A4E);
    const panel = el.child(.panel, label);
    fitDropdown(g, panel, anchor);
    return panel;
}

/// 浮层的最大高度限制在视口剩余的空间里（同 vue-tsx-pro anchorFloating 的 fitHeight；菜单、弹出框用，浮层自己设滚动）：
/// 上下弹出时取锚点上下更宽裕的一侧，左右弹出（侧向子菜单）可用整个视口高度。已经写了 em 或档位上限的不动
pub fn fitHeight(g: *Gui, el: anytype, anchor: u64) void {
    const d = el.node().props;
    if (d.raw.max_height_em != null or d.layout.max_height != .unset) return;
    const media = g.core.media;
    if (!std.math.isFinite(media.viewport_px[1])) return;
    const height = media.viewport_px[1] / media.scale;
    var room = height - 16;
    switch (d.layout.placement) {
        .left, .left_start, .left_end, .right, .right_start, .right_end => {},
        else => {
            const rect = if (el.node().anchor_point) |p| [4]f32{ p[0], p[1], 0, 0 } else g.core.lastRect(anchor) orelse return;
            room = @max(rect[1] / media.scale, height - (rect[1] + rect[3]) / media.scale) - 14;
        },
    }
    el.patchRoot(&.{ .raw = .{ .max_height_px = @min(d.raw.max_height_px orelse std.math.inf(f32), @max(0, room)) } });
}

/// 浮层根按 p 贴着锚点放（el 是组件的根 `ui.El(...)`）
pub fn apply(el: anytype, p: Placement) void {
    el.patchRoot(&.{ .layout = .{ .placement = switch (p) {
        inline else => |x| @field(ui.Placement, @tagName(x)),
    } } });
}
