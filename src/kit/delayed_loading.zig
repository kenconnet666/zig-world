//! 加载指示防闪烁：很快完成的加载不出现指示，出现了就至少显示一段时间（同 vue-tsx-pro utils/motion/delayed-loading、
//! Ant Design Spin 的 delay）。只管视觉：忙碌状态、禁止点击等仍按真实的 loading 立即生效。
//! 第一次见到时已经在加载就立即显示（没有内容可看，空白比指示更糟）。
//!
//!   const shown = delayed_loading.shown(u, el.id(), loading);   // 渲染里用它决定显示转圈、骨架
const Context = @import("root.zig").Context;

/// 开始加载后过多久才显示（秒）
pub const delay = 0.2;
/// 显示后至少保持多久（秒）
pub const min_duration = 0.5;

const State = struct {
    shown: bool,
    /// 显示出来的时刻
    shown_at: f64,
    /// 这一轮加载开始的时刻（没在加载时为 null）
    started: ?f64,
};

/// id 的加载指示这一帧要不要显示；要在某个时刻变化时请内核到时再跑一帧
pub fn shown(u: *Context, id: u64, loading: bool) bool {
    const now = u.input().time;
    const s = u.state(State, id ^ 0x6c6f6164, .{ .shown = loading, .shown_at = now, .started = if (loading) now else null });
    if (loading) {
        const start = s.started orelse blk: {
            s.started = now;
            break :blk now;
        };
        if (!s.shown) {
            if (now - start >= delay) {
                s.shown = true;
                s.shown_at = now;
            } else u.core.wakeAt(start + delay);
        }
    } else {
        s.started = null;
        if (s.shown) {
            if (now - s.shown_at >= min_duration) s.shown = false else u.core.wakeAt(s.shown_at + min_duration);
        }
    }
    return s.shown;
}
