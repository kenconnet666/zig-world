//! 数值过渡和骨架换回内容的淡入（组件按时间自己算，节点和它的状态不换）：
//! - `step`：值变了从当前显示的值缓到新值（同 vue-tsx-pro 的 CSS transition）。AnimatedNumber 的数字、Progress 的宽度和圆弧用；
//! - `reveal`：出现过骨架之后，换回内容时淡入（同对面 shimmerStyles.reveal：lg 300 ms、enter 缓动）；一开始就有内容的不播。Card、Stat 用。
//! 状态由调用方存（`g.state(tween.State, key, .{})`）。减少动效时直接到位。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

/// 跨帧：过渡的起点、终点和开始的时刻
pub const State = struct { from: f64 = 0, to: f64 = 0, start: f64 = 0, init: bool = false };

pub const Options = struct {
    /// 时长（秒），默认 0.2（同对面 durations.md）
    duration: f64 = 0.2,
    easing: ui.Easing = .standard,
    /// 第一次见到时从这个值缓过去；不写时第一次直接是 value
    from: ?f64 = null,
};

/// 这一帧显示的值：value 变了就从当前显示的值重新开始缓；缓的时候要下一帧
pub fn step(g: *Gui, s: *State, value: f64, o: Options) f64 {
    const now = g.input().time;
    if (!s.init) s.* = .{ .from = o.from orelse value, .to = value, .start = now, .init = true };
    if (g.core.reduced_motion) {
        s.* = .{ .from = value, .to = value, .start = now, .init = true };
        return value;
    }
    const k: f32 = @floatCast(std.math.clamp((now - s.start) / o.duration, 0, 1));
    const current = s.from + (s.to - s.from) * ui.ease(o.easing, k);
    if (value != s.to) {
        s.* = .{ .from = current, .to = value, .start = now, .init = true };
        g.core.wakeAt(now + 1.0 / 60.0);
        return current;
    }
    if (k < 1) g.core.wakeAt(now + 1.0 / 60.0);
    return current;
}

/// 骨架换回内容的淡入时长（同对面 durations.lg）
pub const reveal_s: f64 = 0.3;

/// 跨帧：出现过骨架；换回内容的时刻
pub const Reveal = struct { had_skeleton: bool = false, since: ?f64 = null };

/// 内容这一帧要乘的不透明度：skeleton 是这一帧显示着骨架；不在淡入时是 null
pub fn reveal(g: *Gui, s: *Reveal, skeleton: bool) ?f32 {
    const now = g.input().time;
    if (skeleton) {
        s.* = .{ .had_skeleton = true };
        return null;
    }
    if (!s.had_skeleton or g.core.reduced_motion) return null;
    const since = s.since orelse blk: {
        s.since = now;
        break :blk now;
    };
    const k: f32 = @floatCast((now - since) / reveal_s);
    if (k >= 1) {
        s.* = .{};
        return null;
    }
    g.core.wakeAt(now + 1.0 / 60.0);
    return ui.ease(.enter, k);
}

// ───────────── 测试 ─────────────

test "缓动：第一次直接是值；变了从当前显示的值缓过去，0.2 秒到位；骨架换回内容时 0.3 秒淡入，一开始就有内容的不播" {
    const kit = @import("../root.zig");
    const D = struct {
        value: f64 = 10,
        skeleton: bool = false,
        shown: f64 = 0,
        opacity: ?f32 = null,
        fn build(g: *Gui, d: *@This()) void {
            d.shown = step(g, g.state(State, 1, .{}), d.value, .{});
            d.opacity = reveal(g, g.state(Reveal, 2, .{}), d.skeleton);
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try t.expectEqual(@as(f64, 10), d.shown);
    try t.expect(d.opacity == null);
    d.value = 20;
    try h.frame();
    try t.expectEqual(@as(f64, 10), d.shown);
    try h.advance(0.1);
    try t.expect(d.shown > 10 and d.shown < 20);
    try h.advance(0.15);
    try t.expectEqual(@as(f64, 20), d.shown);
    d.skeleton = true;
    try h.frame();
    d.skeleton = false;
    try h.frame();
    try t.expectEqual(@as(f32, 0), d.opacity.?);
    try h.advance(0.15);
    try t.expect(d.opacity.? > 0 and d.opacity.? < 1);
    try h.advance(0.2);
    try t.expect(d.opacity == null);
}
