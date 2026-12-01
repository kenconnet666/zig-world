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
const t = @import("style/tokens.zig");
const values = @import("style/values.zig");
const arrange_mod = @import("arrange.zig");
const core_mod = @import("core.zig");
const motion = @import("motion.zig");
const Box = arrange_mod.Box;
const Arranged = arrange_mod.Arranged;

pub const Axis = enum(u1) { x, y };

/// 停止滚动、指针离开后多久开始淡出；淡入淡出多久（秒）
pub const hide_delay = 0.6;
pub const fade = 0.2;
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
    const pos = std.math.clamp(offset[@intFromEnum(axis)], 0, max) / max * (track_len - len);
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
    /// 到这个时刻之前保持显示（刚滚动过、指针刚离开）
    active_until: f64 = 0,
    /// 现在的不透明度（0～1）和算它的时刻
    shown: f32 = 0,
    at: f64 = 0,
    seen: u64 = 0,
};

/// 这一帧容器 id 的滚动条显示到多少（0～1）：hovered 指针在容器上、dragging 正在拖它的滑块。
/// 还在变化或等着淡出时要求再出一帧
pub fn opacity(core: *core_mod.Core, id: u64, mode: t.ScrollbarMode, offset: [2]f32, hovered: bool, dragging: bool, now: f64, reduced: bool) f32 {
    if (mode == .none) return 0;
    if (mode == .always) return 1;
    const gop = core.scrollbars.getOrPut(core.gpa, id) catch return 1;
    if (!gop.found_existing) gop.value_ptr.* = .{ .last_offset = offset, .at = now };
    const s = gop.value_ptr;
    s.seen = core.frame_index;
    if (offset[0] != s.last_offset[0] or offset[1] != s.last_offset[1] or dragging) s.active_until = now + hide_delay;
    if (hovered and mode != .scroll) s.active_until = now + hide_delay;
    s.last_offset = offset;
    const target: f32 = if (now < s.active_until) 1 else 0;
    const dt: f32 = @floatCast(@max(now - s.at, 0));
    s.at = now;
    if (reduced) s.shown = target else if (s.shown < target) {
        s.shown = @min(target, s.shown + dt / fade);
    } else if (s.shown > target) s.shown = @max(target, s.shown - dt / fade);
    if (s.shown != target) core.motion.animating = true;
    if (target > 0 and !hovered) core.wakeAt(s.active_until);
    return s.shown;
}

/// 这一帧没画到的容器不再记
pub fn sweep(core: *core_mod.Core, scratch: std.mem.Allocator) void {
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
pub fn hit(core: *const core_mod.Core, arr: *const Arranged, p: [2]f32) ?struct { index: u32, axis: Axis, g: Geometry } {
    const nodes = core.nodes.items;
    var it = arr.hitOrder();
    while (it.next()) |i| {
        const d = nodes[i].props;
        if (d.look.scrollbar == .none) continue;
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
