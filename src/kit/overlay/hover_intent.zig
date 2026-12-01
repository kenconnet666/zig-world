//! 悬停浮层（Tooltip、HoverCard）共用的开关时机，同 vue-tsx-pro utils/dom/hover-intent：
//! 指针停留 delay 后打开；刚关掉同组的一个（skip_delay 内）或同组正开着一个时直接打开；键盘聚焦触发器立即打开；
//! 按下触发器、按 Esc 时关闭，指针离开、焦点移走之前不再打开；指针离开 close_delay 后才关（可以移到浮层上，WCAG 1.4.13）；
//! 指针在浮层上、焦点在浮层里时不关；同一组同一时间只开一个（后开的顶替前一个）。
//!
//! 用法：每帧 `const open = update(g, &group, s, trigger, ...)`；开着时建浮层，建完内容后 `s.inside = inside(g, el)`。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Options = struct {
    /// 指针停留多久后打开（秒）
    delay: f64,
    /// 指针离开多久后关闭（秒）
    close_delay: f64,
    /// 刚关掉一个多久内，下一个不用等 delay（同 Radix 的 skipDelayDuration）
    skip_delay: f64 = 0.3,
    disabled: bool = false,
};

/// 一组浮层（所有提示一组、所有悬停卡片一组）：现在开着的是哪个、上次关掉的时刻
pub const Group = struct { shown: u64 = 0, last_closed: f64 = -1000 };

/// 一个浮层的状态（按触发器存）
pub const State = struct {
    open: bool = false,
    /// 指针开始停在触发器上的时刻
    hover_start: ?f64 = null,
    /// 要关掉的时刻
    leave_at: ?f64 = null,
    /// 按过触发器或 Esc：指针离开、焦点移走之前不再打开
    suppressed: bool = false,
    /// 上一帧指针在浮层上、或焦点在浮层里
    inside: bool = false,
};

/// 这一帧开不开；`key` 是这个浮层登记 Esc 用的 id
pub fn update(g: *Gui, group: *Group, s: *State, trigger: ui.Response, key: u64, o: Options) bool {
    const now = g.input().time;
    // Esc 关掉最上面的那个（上一帧登记的是它才收得到）
    if (s.open and g.core.takeEscape(key)) s.suppressed = true;
    if (trigger.pressed) s.suppressed = true;
    if (!trigger.over and !trigger.focus_visible and !s.inside) s.suppressed = false;
    const wants = !o.disabled and !s.suppressed and (trigger.over or trigger.focus_visible or s.inside);
    if (wants) {
        s.leave_at = null;
        if (!s.open) {
            const warm = group.shown != 0 or now - group.last_closed < o.skip_delay;
            if (trigger.focus_visible or warm) {
                s.open = true;
            } else {
                const start = s.hover_start orelse now;
                s.hover_start = start;
                if (now - start >= o.delay) s.open = true else g.core.wakeAt(start + o.delay);
            }
        }
    } else {
        s.hover_start = null;
        if (s.open) {
            // 按下、Esc 立即关，指针离开稍后关
            const at = if (s.suppressed) now else s.leave_at orelse (now + o.close_delay);
            s.leave_at = at;
            if (now >= at) {
                s.open = false;
                s.leave_at = null;
                group.last_closed = now;
                if (group.shown == trigger.id) group.shown = 0;
            } else g.core.wakeAt(at);
        }
    }
    // 同一时间只开一个：后打开的顶替前一个
    if (s.open and group.shown != trigger.id) {
        if (group.shown != 0 and !trigger.over and !trigger.focus_visible) {
            s.open = false;
        } else group.shown = trigger.id;
    }
    if (!s.open) s.inside = false;
    return s.open;
}

/// 指针在浮层上（按上一帧的矩形）或键盘焦点在浮层里（这一帧的子树）：建完浮层内容、关掉它之前调。
/// 鼠标点出来的焦点不算：点了卡片里的按钮再移开，卡片照常关
pub fn inside(g: *Gui, el: anytype) bool {
    const in = g.input();
    if (in.focused != 0 and in.focus_visible and el.contains(in.focused)) return true;
    const r = g.core.lastRect(el.id()) orelse return false;
    const p = in.pointer;
    return p[0] >= r[0] and p[1] >= r[1] and p[0] < r[0] + r[2] and p[1] < r[1] + r[3];
}
