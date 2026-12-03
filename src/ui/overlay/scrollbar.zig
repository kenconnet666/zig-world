//! 浮层滚动条：滚动容器（layout.overflow 能滚的方向）自带，不另建节点。对照 vue-tsx-pro layout/ScrollArea 的 OverlayScrollbar：
//! - 半透明、浮在内容上面，出现和消失都不占位、不改排版；内容没超出时没有。
//! - 什么时候显示（look.scrollbar）：hover（默认）指针在容器上或刚滚动过；scroll 只在滚动时；always 一直；none 不画。
//!   停止滚动、指针离开 0.6 秒后在 0.2 秒里淡出（vue-tsx-pro hideDelay 600、durations.md）。
//! - 尺寸：轨道粗 0.5em + 两侧各一条 xs 边框宽（14px 字号时 11px），滑块离轨道两边各一条 xs 边框宽、全圆角、最短 20px；
//!   颜色是次要文字色的 50%，指针在滑块上时 75%。两个方向都有时各自让出右下角。
//! - 交互（interact.zig 调）：拖滑块（位移按"可滚动距离 / 滑块可移动距离"换算）、点轨道空白处朝那边翻 0.9 屏；
//!   滚轮落在轨道上照样滚这个容器（命中的是容器）。
//! 和 vue-tsx-pro 的不同：没有从右到左；视口获得焦点后用方向键滚动等组件需要时再加。
const std = @import("std");
const t = @import("../style/tokens.zig");
const values = @import("../style/values.zig");
const arrange_mod = @import("../frame/arrange.zig");
const node_tree = @import("../node_tree.zig");
const motion = @import("../frame/motion.zig");
const Box = arrange_mod.Box;
const Arranged = arrange_mod.Arranged;

pub const Axis = enum(u1) { x, y };

/// 停止滚动、指针离开后多久开始淡出；淡入淡出多久（秒）
pub const hide_delay = 0.6;
pub const fade = 0.2;

/// 只有显式指定停留时间的容器才存这份配置。
pub const Timing = struct { delay: f64 };
/// 滑块最短（逻辑像素）
pub const min_thumb = 20;

pub const Geometry = struct {
    track: Box,
    thumb: Box,
    /// 能滚的最大距离、视口长度（物理像素）
    max: f32,
    view: f32,
    /// 滑块每移动 1 像素滚多少
    ratio: f32,
};

/// 滚动条用到的尺寸（排版时从 Metrics 取好放进 Arranged：交互用的是上一帧的排版）
pub const Sizes = struct {
    /// 轨道的粗细里随字号缩放的部分（em）：space.sm
    bar_em: f32 = 0.5,
    /// 滑块离轨道两边的距离（物理像素）：border xs
    edge: f32 = 2,
    /// 滑块最短（物理像素）
    min_thumb: f32 = min_thumb,

    pub fn of(m: *const values.Metrics) Sizes {
        return .{ .bar_em = m.space_em.get(.sm), .edge = m.border_px.get(.xs) * m.scale, .min_thumb = min_thumb * m.scale };
    }
};

/// 节点 i 在某个方向上的滚动条（这个方向不能滚、内容没超出时 null）。d 是节点的属性，offset 是现在的滚动偏移
pub fn geometry(arr: *const Arranged, d: anytype, i: usize, axis: Axis, offset: [2]f32) ?Geometry {
    const m = arr.scrollbar;
    const axes = Arranged.scrollAxes(d);
    const l = arr.layouts[i];
    const max_x = if (axes[0]) l.scrollWidth() else 0;
    const max_y = if (axes[1]) l.scrollHeight() else 0;
    const max = if (axis == .x) max_x else max_y;
    if (max <= 1) return null;
    const pad = arrange_mod.paddingBox(arr.boxes[i], l);
    const edge = m.edge;
    const bar = m.bar_em * arr.font_px[i] + 2 * edge;
    // 另一个方向也有滚动条：让出右下角
    const both = (if (axis == .x) max_y else max_x) > 1;
    const track: Box = if (axis == .y)
        .{ .x = pad.x + pad.w - bar, .y = pad.y, .w = bar, .h = pad.h - (if (both) bar else 0) }
    else
        .{ .x = pad.x, .y = pad.y + pad.h - bar, .w = pad.w - (if (both) bar else 0), .h = bar };
    const view = if (axis == .y) pad.h else pad.w;
    const track_len = if (axis == .y) track.h else track.w;
    const len = @min(track_len, @max(m.min_thumb, view / (view + max) * track_len));
    const pos = std.math.clamp(offset[@backingInt(axis)], 0, max) / max * (track_len - len);
    const thumb: Box = if (axis == .y)
        .{ .x = track.x + edge, .y = track.y + pos, .w = track.w - 2 * edge, .h = len }
    else
        .{ .x = track.x + pos, .y = track.y + edge, .w = len, .h = track.h - 2 * edge };
    return .{ .track = track, .thumb = thumb, .max = max, .view = view, .ratio = if (track_len > len) max / (track_len - len) else 0 };
}

pub fn inside(b: Box, p: [2]f32) bool {
    return p[0] >= b.x and p[1] >= b.y and p[0] < b.x + b.w and p[1] < b.y + b.h;
}

/// 一个容器的滚动条显隐（按节点 id 跨帧存，在 Core 里）
pub const State = struct {
    last_offset: [2]f32 = .{ 0, 0 },
    held: bool = false,
    active: bool = false,
    /// 到这个时刻之前保持显示（刚滚动过、指针刚离开）
    active_until: f64 = 0,
    /// 现在的不透明度（0～1）和算它的时刻
    shown: f32 = 0,
    at: f64 = 0,
    seen: u64 = 0,
};

/// 这一帧容器 id 的滚动条显示到多少（0～1）：hovered 指针在容器上、dragging 正在拖它的滑块。
/// 还在变化或等着淡出时要求再出一帧
pub fn opacity(core: *node_tree.Core, id: u64, mode: t.ScrollbarMode, offset: [2]f32, hovered: bool, dragging: bool, now: f64, reduced: bool) f32 {
    if (mode == .none) return 0;
    if (mode == .always) return 1;
    const gop = core.scrollbars.getOrPut(core.gpa, id) catch return 1;
    if (!gop.found_existing) gop.value_ptr.* = .{ .last_offset = offset, .at = now };
    const s = gop.value_ptr;
    s.seen = core.frame_index;
    const held = dragging or (hovered and mode != .scroll);
    if (held or s.held or offset[0] != s.last_offset[0] or offset[1] != s.last_offset[1]) {
        const timing = core.currentState(Timing, id);
        s.active_until = now + if (timing) |config| config.delay else hide_delay;
    }
    s.held = held;
    s.last_offset = offset;
    const active = held or now < s.active_until;
    const target: f32 = if (active) 1 else 0;
    // 等待期间宿主可以停画。淡出从期限开始计时，新出现的滑块从收到事件时开始淡入。
    const since = if (!active) @max(s.at, s.active_until) else if (!s.active) now else s.at;
    const dt: f32 = @floatCast(@max(now - since, 0));
    s.active = active;
    s.at = now;
    if (reduced) s.shown = target else if (s.shown < target) {
        s.shown = @min(target, s.shown + dt / fade);
    } else if (s.shown > target) s.shown = @max(target, s.shown - dt / fade);
    if (s.shown != target) core.motion.animating = true;
    if (active and !held) core.wakeAt(s.active_until);
    return s.shown;
}

test "滚动条：指针停在 scroll 区也按期淡出，悬停静置很久后离开重新计时" {
    var core: node_tree.Core = .init(std.testing.allocator);
    defer core.deinit();
    const id: u64 = 1;
    core.state(Timing, id, .{ .delay = 0.4 }).* = .{ .delay = 0.4 };
    try std.testing.expectEqual(@as(f32, 0), opacity(&core, id, .scroll, .{ 0, 0 }, true, false, 0, false));
    _ = opacity(&core, id, .scroll, .{ 0, 12 }, true, false, 1, false);
    try std.testing.expectEqual(@as(?f64, 1.4), core.wake_at);
    try std.testing.expectEqual(@as(f32, 1), opacity(&core, id, .scroll, .{ 0, 12 }, true, false, 1.25, false));
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), opacity(&core, id, .scroll, .{ 0, 12 }, true, false, 1.5, false), 0.001);
    try std.testing.expect(!core.scrollbars.get(id).?.active);
    _ = opacity(&core, id, .hover, .{ 0, 12 }, true, false, 2, true);
    try std.testing.expectEqual(@as(f32, 1), opacity(&core, id, .hover, .{ 0, 12 }, false, false, 20, true));
    try std.testing.expectEqual(@as(f32, 1), opacity(&core, id, .hover, .{ 0, 12 }, false, false, 20.3, true));
    try std.testing.expectEqual(@as(f32, 0), opacity(&core, id, .hover, .{ 0, 12 }, false, false, 20.5, true));
}

/// 这一帧没画到的容器不再记
pub fn sweep(core: *node_tree.Core, scratch: std.mem.Allocator) void {
    var stale: std.ArrayList(u64) = .empty;
    defer stale.deinit(scratch);
    var it = core.scrollbars.iterator();
    while (it.next()) |e| if (e.value_ptr.seen != core.frame_index) stale.append(scratch, e.key_ptr.*) catch return;
    for (stale.items) |id| _ = core.scrollbars.remove(id);
}

/// 拖动滑块（Interaction 跨帧存）
pub const Drag = struct {
    id: u64,
    axis: Axis,
    start_pointer: f32,
    start_offset: f32,
    ratio: f32,
};

/// 指针下的滚动条（高层先、同层画在上面的先）：返回容器下标、方向和几何
pub fn hit(core: *const node_tree.Core, arr: *const Arranged, p: [2]f32) ?struct { index: u32, axis: Axis, g: Geometry } {
    const nodes = core.nodes.items;
    var it = arr.hitOrder();
    while (it.next()) |i| {
        const d = nodes[i].props;
        if (d.look.scrollbar == .none) continue;
        if (d.look.scrollbar == .scroll) {
            const state = core.scrollbars.get(nodes[i].id) orelse continue;
            if (!state.active) continue;
        }
        const axes = Arranged.scrollAxes(d);
        if (!axes[0] and !axes[1]) continue;
        if (!inside(arr.clips[i], p) or !arr.reachable(nodes, i)) continue;
        const off = core.scrollOffset(nodes[i].id);
        inline for (.{ Axis.y, Axis.x }) |ax| {
            if (geometry(arr, d, i, ax, off)) |g| if (inside(g.track, p)) return .{ .index = i, .axis = ax, .g = g };
        }
    }
    return null;
}
