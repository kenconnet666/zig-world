//! 关闭时先淡出、淡完再报告关闭（同 vue-tsx-pro useDismissible + presenceStyles.leaving）：提示条、横幅用。
//! 点了关闭按钮开始离场：120 ms（durations.sm）按 exit 缓动淡到 0，这期间照常画、不再响应关闭；淡完那一帧 `closed` 为真，
//! 调用方移除它（没移除就重新出现，同对面）。开始离场时焦点在它里面的，淡完时交给后面（没有就前面）能 Tab 到的元素，
//! 不丢到窗口上（同对面 focusAfterRemoval）。减少动效时直接关。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

/// 淡出时长（秒，同对面 durations.sm）
pub const duration: f32 = 0.12;

/// 跨帧：开始离场的时刻、那时焦点在不在里面
pub const State = struct { since: ?f64 = null, had_focus: bool = false };

/// 这一帧：关闭了没有（淡完了）、要乘上的不透明度（离场中）
pub const Step = struct { closed: bool = false, opacity: ?f32 = null };

/// 每帧在根打开后调一次：requested 是这一帧点了关闭
pub fn step(g: *Gui, s: *State, requested: bool) Step {
    const now = g.input().time;
    if (requested and s.since == null) s.since = now;
    const since = s.since orelse return .{};
    const k: f32 = if (g.core.reduced_motion) 1 else @floatCast((now - since) / duration);
    if (k < 1) {
        g.core.wakeAt(since + duration);
        return .{ .opacity = 1 - ui.ease(.exit, k) };
    }
    s.since = null;
    return .{ .closed = true, .opacity = 0 };
}

/// 内容（关闭按钮、操作）建完、根关上之前调：离场中记下焦点在不在里面，淡完那一帧把焦点交给相邻的元素。
/// el 是要淡出的根（`ui.El(...)`），closed 是这一帧 step 的结果
pub fn settle(g: *Gui, s: *State, el: anytype, closed: bool) void {
    if (s.since == null and !closed) return;
    if (el.contains(g.input().focused)) s.had_focus = true;
    if (!closed) return;
    if (s.had_focus) g.core.focusAfter(el.id());
    s.had_focus = false;
}
