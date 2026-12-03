//! 动画：颜色过渡（motion.transition = colors / all）。节点的 look 颜色（底色、文字色、边框色、焦点环）
//! 变了就从当前显示的颜色缓到新颜色；过渡途中又变了，从途中的颜色重新开始（同 CSS transition）。
//! 状态按节点 id 存，这一帧没画到的节点清掉。减少动效时直接到位。
//!
//! 时长和缓动取自 vue-tsx-pro（tokens.ts 的 durations / easings，参考 Material 3）：
//! fast 120 ms（悬停的颜色变化）、normal 200 ms、slow 300 ms；standard / enter / exit 三条三次贝塞尔曲线。
const std = @import("std");
const t = @import("../style/tokens.zig");
const values = @import("../style/values.zig");
const Rgba = values.Rgba;

pub fn durationSeconds(d: t.Duration) f32 {
    return switch (d) {
        .unset, .instant => 0,
        .fast => 0.12,
        .normal => 0.2,
        .slow => 0.3,
    };
}

/// 三次贝塞尔缓动（控制点 (x1, y1)、(x2, y2)，两端 (0,0)、(1,1)）：按 x 解出参数再求 y
pub fn ease(e: t.Easing, x: f32) f32 {
    const c: [4]f32 = switch (e) {
        .unset, .standard => .{ 0.2, 0, 0, 1 },
        .enter => .{ 0.05, 0.7, 0.1, 1 },
        .exit => .{ 0.3, 0, 0.8, 0.15 },
    };
    if (x <= 0) return 0;
    if (x >= 1) return 1;
    // 牛顿迭代解 bx(s) = x（曲线单调，几步就够）
    var s = x;
    for (0..8) |_| {
        const f = bez(c[0], c[2], s) - x;
        const d = bezDeriv(c[0], c[2], s);
        if (@abs(f) < 1e-5 or d == 0) break;
        s = std.math.clamp(s - f / d, 0, 1);
    }
    return bez(c[1], c[3], s);
}

fn bez(p1: f32, p2: f32, s: f32) f32 {
    const u = 1 - s;
    return 3 * u * u * s * p1 + 3 * u * s * s * p2 + s * s * s;
}

fn bezDeriv(p1: f32, p2: f32, s: f32) f32 {
    const u = 1 - s;
    return 3 * u * u * p1 + 6 * u * s * (p2 - p1) + 3 * s * s * (1 - p2);
}

/// 两个 sRGB 颜色按 k 混合（预乘透明度后插值，同 CSS：透明和不透明之间过渡时颜色不发灰）
pub fn mix(a: Rgba, b: Rgba, k: f32) Rgba {
    const ca = unpack(a);
    const cb = unpack(b);
    const alpha = ca[3] + (cb[3] - ca[3]) * k;
    var out: [4]f32 = undefined;
    for (0..3) |i| {
        const pa = ca[i] * ca[3];
        const pb = cb[i] * cb[3];
        const p = pa + (pb - pa) * k;
        out[i] = if (alpha > 0) p / alpha else 0;
    }
    out[3] = alpha;
    return pack(out);
}

fn unpack(c: Rgba) [4]f32 {
    return .{ @floatFromInt(c >> 24), @floatFromInt((c >> 16) & 0xFF), @floatFromInt((c >> 8) & 0xFF), @as(f32, @floatFromInt(c & 0xFF)) / 255 };
}

fn pack(c: [4]f32) Rgba {
    const r: u32 = @intFromFloat(std.math.clamp(@round(c[0]), 0, 255));
    const g: u32 = @intFromFloat(std.math.clamp(@round(c[1]), 0, 255));
    const b: u32 = @intFromFloat(std.math.clamp(@round(c[2]), 0, 255));
    const a: u32 = @intFromFloat(std.math.clamp(@round(c[3] * 255), 0, 255));
    return (r << 24) | (g << 16) | (b << 8) | a;
}

/// 过渡的颜色通道
pub const Channel = enum { background, foreground, border, ring };

pub const Animator = struct {
    entries: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
    /// 这一帧还有没走完的过渡（宿主要接着出下一帧）
    animating: bool = false,
    frame: u64 = 0,
    /// 上一帧的窗口大小、这一帧变没变（变了时布局动画直接到位）
    viewport: [2]f32 = .{ 0, 0 },
    resized: bool = false,

    const Track = struct { from: Rgba, to: Rgba, start: f64, duration: f32, easing: t.Easing };
    /// 一圈波纹：origin 是节点局部坐标（物理像素）
    const Wave = struct { origin: [2]f32, start: f64, released: ?f64 = null };
    const Entry = struct {
        tracks: [4]?Track = @splat(null),
        /// 第一次画到的时间（进入效果从这时开始）
        appeared: ?f64 = null,
        seen: u64 = 0,
        waves: [max_waves]?Wave = @splat(null),
        /// 上一帧是不是按着（按下的那一帧开新波纹）
        held: bool = false,
        /// 图标的旋转（弧度）
        turn: ?struct { from: f32, to: f32, start: f64 } = null,
        /// 布局动画：上一帧的位置（扣掉滚动的物理像素）、这一段动画起点的偏移和时刻
        shift: ?struct { last: [2]f32, from: [2]f32 = .{ 0, 0 }, start: f64 = 0 } = null,
    };

    /// 旋转过渡的时长（vue-tsx-pro durations.sm）
    pub const turn_duration = 0.12;

    /// 节点 id 的图标这一帧转多少（弧度）：目标变了就从当前角度过渡；第一次见到直接是目标；减少动效时不过渡
    pub fn angle(a: *Animator, gpa: std.mem.Allocator, id: u64, target: f32, now: f64, reduced: bool) f32 {
        if (id == 0 or reduced) return target;
        const existing = a.entries.getPtr(id);
        // 不转、也没转过的：不建条目
        if (target == 0 and (existing == null or existing.?.turn == null)) return 0;
        const gop = a.entries.getOrPut(gpa, id) catch return target;
        if (!gop.found_existing) gop.value_ptr.* = .{};
        const e = gop.value_ptr;
        e.seen = a.frame;
        const tr = e.turn orelse {
            e.turn = .{ .from = target, .to = target, .start = now };
            return target;
        };
        if (tr.from == target and tr.to == target) return target;
        const x: f32 = @floatCast((now - tr.start) / turn_duration);
        const current = if (x >= 1) tr.to else tr.from + (tr.to - tr.from) * ease(.standard, x);
        if (tr.to != target) {
            e.turn = .{ .from = current, .to = target, .start = now };
            if (current != target) a.animating = true;
            return current;
        }
        if (x < 1) a.animating = true;
        return current;
    }

    /// 同时存在的波纹最多几圈（连续点击时旧的还在淡出）
    pub const max_waves = 3;
    /// 扩散时长（vue-tsx-pro durations.lg，标准缓动）、松开后淡出时长（durations.md，退出缓动）
    pub const ripple_expand = 0.3;
    pub const ripple_fade = 0.2;

    /// 这一帧要画的一圈波纹：progress 0～1 是半径占最大半径的比例（已按缓动），opacity 是淡出的系数
    pub const RippleSample = struct { origin: [2]f32, progress: f32, opacity: f32 };

    /// 节点 id 的波纹：held 由假变真时在 origin 开一圈（flash 时开一圈马上松开：Enter 激活），松开后淡出、淡完去掉。
    /// 减少动效时没有扩散和淡出过程（按下时直接铺满、松开就没有，同 vue-tsx-pro 的时长 token 变 0）。写进 out，返回要画的那几圈
    pub fn ripples(a: *Animator, gpa: std.mem.Allocator, id: u64, now: f64, held: bool, flash: bool, origin: [2]f32, reduced: bool, out: *[max_waves]RippleSample) []RippleSample {
        if (id == 0) return out[0..0];
        const existing = a.entries.getPtr(id);
        // 没按、也没有正在淡出的：不建条目（绝大多数节点走这里）
        if (existing == null and !held and !flash) return out[0..0];
        const gop = a.entries.getOrPut(gpa, id) catch return out[0..0];
        if (!gop.found_existing) gop.value_ptr.* = .{};
        const e = gop.value_ptr;
        e.seen = a.frame;
        if ((held and !e.held) or flash) {
            // 空位，没有就替掉最早的
            var slot: usize = 0;
            for (e.waves, 0..) |w, i| {
                if (w == null) {
                    slot = i;
                    break;
                }
                if (w.?.start < e.waves[slot].?.start) slot = i;
            }
            e.waves[slot] = .{ .origin = origin, .start = now, .released = if (flash and !held) now else null };
        }
        e.held = held;
        var n: usize = 0;
        for (&e.waves) |*slot| {
            const w = &(slot.* orelse continue);
            if (!held and w.released == null) w.released = now;
            const progress: f32 = if (reduced) 1 else ease(.standard, @floatCast((now - w.start) / ripple_expand));
            var opacity: f32 = 1;
            if (w.released) |r| {
                if (reduced or now - r >= ripple_fade) {
                    slot.* = null;
                    continue;
                }
                opacity = 1 - ease(.exit, @floatCast((now - r) / ripple_fade));
            }
            out[n] = .{ .origin = w.origin, .progress = progress, .opacity = opacity };
            n += 1;
            if (progress < 1 or w.released != null) a.animating = true;
        }
        return out[0..n];
    }

    /// 布局动画（motion.layout）：节点 id 这一帧在 pos（扣掉滚动的物理像素），返回画的时候要加的偏移：位置变了就从这一帧显示的地方
    /// （旧位置加上没走完的偏移）按缓动移到新位置；第一次见到、snap（窗口变了大小、减少动效）时直接在新位置
    pub fn layoutShift(a: *Animator, gpa: std.mem.Allocator, id: u64, pos: [2]f32, now: f64, duration: f32, easing: t.Easing, snap: bool) [2]f32 {
        if (id == 0) return .{ 0, 0 };
        const gop = a.entries.getOrPut(gpa, id) catch return .{ 0, 0 };
        if (!gop.found_existing) gop.value_ptr.* = .{};
        const e = gop.value_ptr;
        e.seen = a.frame;
        var s = e.shift orelse {
            e.shift = .{ .last = pos };
            return .{ 0, 0 };
        };
        const x: f32 = if (duration <= 0) 1 else @floatCast((now - s.start) / duration);
        const k = 1 - ease(easing, x);
        var current: [2]f32 = if (x >= 1) .{ 0, 0 } else .{ s.from[0] * k, s.from[1] * k };
        if (snap or duration <= 0) {
            current = .{ 0, 0 };
            s = .{ .last = pos };
        } else if (pos[0] != s.last[0] or pos[1] != s.last[1]) {
            // 从这一帧显示的地方开始：旧位置 + 没走完的偏移 − 新位置
            current = .{ current[0] + s.last[0] - pos[0], current[1] + s.last[1] - pos[1] };
            s = .{ .last = pos, .from = current, .start = now };
        }
        e.shift = s;
        if (current[0] != 0 or current[1] != 0) a.animating = true;
        return current;
    }

    /// 进入效果的进度（0～1，已按缓动曲线）：节点第一次画到时从 0 开始
    pub fn enterProgress(a: *Animator, gpa: std.mem.Allocator, id: u64, now: f64, duration: f32, easing: t.Easing) f32 {
        if (duration <= 0 or id == 0) return 1;
        const gop = a.entries.getOrPut(gpa, id) catch return 1;
        if (!gop.found_existing) gop.value_ptr.* = .{};
        gop.value_ptr.seen = a.frame;
        const start = gop.value_ptr.appeared orelse blk: {
            gop.value_ptr.appeared = now;
            break :blk now;
        };
        const x: f32 = @floatCast((now - start) / duration);
        if (x < 1) a.animating = true;
        return ease(easing, x);
    }

    pub fn deinit(a: *Animator, gpa: std.mem.Allocator) void {
        a.entries.deinit(gpa);
    }

    /// 一帧开始画之前调用
    pub fn beginFrame(a: *Animator) void {
        a.frame += 1;
        a.animating = false;
    }

    /// 节点 id 的某个颜色通道这一帧显示什么：目标变了就从当前显示的颜色开始过渡
    pub fn color(a: *Animator, gpa: std.mem.Allocator, id: u64, channel: Channel, target: Rgba, now: f64, duration: f32, easing: t.Easing) Rgba {
        if (duration <= 0 or id == 0) return target;
        const gop = a.entries.getOrPut(gpa, id) catch return target;
        if (!gop.found_existing) gop.value_ptr.* = .{};
        gop.value_ptr.seen = a.frame;
        const slot = &gop.value_ptr.tracks[@backingInt(channel)];
        // 第一次见到：直接是目标色（出现时不从透明渐变）
        const tr = slot.* orelse {
            slot.* = .{ .from = target, .to = target, .start = now, .duration = duration, .easing = easing };
            return target;
        };
        if (tr.from == target and tr.to == target) return target;
        const current = sample(tr, now);
        if (tr.to != target) {
            slot.* = .{ .from = current, .to = target, .start = now, .duration = duration, .easing = easing };
            if (current != target) a.animating = true;
            return current;
        }
        if (now - tr.start < tr.duration) a.animating = true;
        return current;
    }

    fn sample(tr: Track, now: f64) Rgba {
        const x: f32 = @floatCast((now - tr.start) / @max(tr.duration, 1e-6));
        if (x >= 1) return tr.to;
        return mix(tr.from, tr.to, ease(tr.easing, x));
    }

    /// 一帧画完后调用：这一帧没画到的节点不再记
    pub fn endFrame(a: *Animator, scratch: std.mem.Allocator) void {
        var stale: std.ArrayList(u64) = .empty;
        defer stale.deinit(scratch);
        var it = a.entries.iterator();
        while (it.next()) |e| if (e.value_ptr.seen != a.frame) stale.append(scratch, e.key_ptr.*) catch return;
        for (stale.items) |id| _ = a.entries.remove(id);
    }
};

test "布局动画：位置变了从旧位置移过去；中途再变从当前显示的地方接着移；snap 直接到位" {
    const gpa = std.testing.allocator;
    var a: Animator = .{};
    defer a.deinit(gpa);
    const t_ = std.testing;
    const e: t.Easing = .standard;
    try t_.expectEqual([2]f32{ 0, 0 }, a.layoutShift(gpa, 7, .{ 0, 100 }, 0, 0.2, e, false));
    // 往上移了 40：这一帧还画在旧位置（偏移 +40），一半时间时按缓动走了一部分，到时间 0
    try t_.expectEqual([2]f32{ 0, 40 }, a.layoutShift(gpa, 7, .{ 0, 60 }, 1, 0.2, e, false));
    try t_.expect(a.animating);
    const mid = 40 * (1 - ease(e, 0.5));
    try t_.expectApproxEqAbs(mid, a.layoutShift(gpa, 7, .{ 0, 60 }, 1.1, 0.2, e, false)[1], 0.01);
    // 中途又往下移回 100：从当前显示的地方（60 + mid）开始
    try t_.expectApproxEqAbs(mid - 40, a.layoutShift(gpa, 7, .{ 0, 100 }, 1.1, 0.2, e, false)[1], 0.01);
    try t_.expectEqual([2]f32{ 0, 0 }, a.layoutShift(gpa, 7, .{ 0, 100 }, 1.5, 0.2, e, false));
    try t_.expectEqual([2]f32{ 0, 0 }, a.layoutShift(gpa, 7, .{ 0, 0 }, 1.6, 0.2, e, true));
}

test "波纹：按下的那一帧开一圈，300ms 扩到头；松开后 200ms 淡完去掉；减少动效时没有过程；Enter 闪一下" {
    const gpa = std.testing.allocator;
    var a: Animator = .{};
    defer a.deinit(gpa);
    var out: [Animator.max_waves]Animator.RippleSample = undefined;
    try std.testing.expectEqual(@as(usize, 0), a.ripples(gpa, 9, 0, false, false, .{ 0, 0 }, false, &out).len);
    var s = a.ripples(gpa, 9, 1.0, true, false, .{ 5, 6 }, false, &out);
    try std.testing.expectEqual(@as(usize, 1), s.len);
    try std.testing.expectEqual(@as(f32, 0), s[0].progress);
    s = a.ripples(gpa, 9, 1.15, true, false, .{ 99, 99 }, false, &out);
    try std.testing.expect(s[0].progress > 0.5 and s[0].progress < 1); // 按着不开新的，原点不变
    try std.testing.expectEqual([2]f32{ 5, 6 }, s[0].origin);
    s = a.ripples(gpa, 9, 1.4, false, false, .{ 0, 0 }, false, &out);
    try std.testing.expectEqual(@as(f32, 1), s[0].progress);
    try std.testing.expectEqual(@as(f32, 1), s[0].opacity); // 刚松开
    s = a.ripples(gpa, 9, 1.5, false, false, .{ 0, 0 }, false, &out);
    try std.testing.expect(s[0].opacity < 1 and s[0].opacity > 0);
    try std.testing.expectEqual(@as(usize, 0), a.ripples(gpa, 9, 1.61, false, false, .{ 0, 0 }, false, &out).len);
    // 减少动效：按下就铺满，松开就没有
    try std.testing.expectEqual(@as(f32, 1), a.ripples(gpa, 9, 2, true, false, .{ 0, 0 }, true, &out)[0].progress);
    try std.testing.expectEqual(@as(usize, 0), a.ripples(gpa, 9, 2.01, false, false, .{ 0, 0 }, true, &out).len);
    // Enter：开一圈马上松开，淡出完了就没有
    try std.testing.expectEqual(@as(usize, 1), a.ripples(gpa, 9, 3, false, true, .{ 0, 0 }, false, &out).len);
    try std.testing.expectEqual(@as(usize, 1), a.ripples(gpa, 9, 3.1, false, false, .{ 0, 0 }, false, &out).len);
    try std.testing.expectEqual(@as(usize, 0), a.ripples(gpa, 9, 3.21, false, false, .{ 0, 0 }, false, &out).len);
}

test "缓动：两端固定、单调；standard 先快后慢" {
    try std.testing.expectEqual(@as(f32, 0), ease(.standard, 0));
    try std.testing.expectEqual(@as(f32, 1), ease(.standard, 1));
    var last: f32 = 0;
    for (1..20) |i| {
        const y = ease(.standard, @as(f32, @floatFromInt(i)) / 20);
        try std.testing.expect(y >= last);
        last = y;
    }
    try std.testing.expect(ease(.standard, 0.5) > 0.7);
}

test "过渡：目标变了从当前色开始，到时长后到位；途中改目标从途中的颜色接着过渡" {
    const gpa = std.testing.allocator;
    var a: Animator = .{};
    defer a.deinit(gpa);
    const white: Rgba = 0xFFFFFFFF;
    const black: Rgba = 0x000000FF;
    a.beginFrame();
    try std.testing.expectEqual(white, a.color(gpa, 7, .background, white, 0, 0.12, .standard));
    a.beginFrame();
    try std.testing.expectEqual(white, a.color(gpa, 7, .background, black, 1.0, 0.12, .standard));
    try std.testing.expect(a.animating);
    a.beginFrame();
    const mid = a.color(gpa, 7, .background, black, 1.06, 0.12, .standard);
    try std.testing.expect(mid != white and mid != black);
    a.beginFrame();
    // 途中改回白色：从途中的颜色开始
    try std.testing.expectEqual(mid, a.color(gpa, 7, .background, white, 1.06, 0.12, .standard));
    a.beginFrame();
    try std.testing.expectEqual(white, a.color(gpa, 7, .background, white, 2.0, 0.12, .standard));
    try std.testing.expect(!a.animating);
    // 透明 → 不透明：预乘插值不发灰
    try std.testing.expectEqual(@as(Rgba, 0xFF000080), mix(0x00000000, 0xFF0000FF, 0.5) & 0xFFFFFFFF);
}
