//! 动画：颜色过渡（motion.transition = colors / all）。节点的 look 颜色（底色、文字色、边框色、焦点环）
//! 变了就从当前显示的颜色缓到新颜色；过渡途中又变了，从途中的颜色重新开始（同 CSS transition）。
//! 状态按节点 id 存，这一帧没画到的节点清掉。减少动效时直接到位。
//!
//! 时长和缓动取自 vue-tsx-pro（tokens.ts 的 durations / easings，参考 Material 3）：
//! fast 120 ms（悬停的颜色变化）、normal 200 ms、slow 300 ms；standard / enter / exit 三条三次贝塞尔曲线。
const std = @import("std");
const t = @import("style/tokens.zig");
const values = @import("style/values.zig");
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

    const Track = struct { from: Rgba, to: Rgba, start: f64, duration: f32, easing: t.Easing };
    const Entry = struct {
        tracks: [4]?Track = @splat(null),
        /// 第一次画到的时间（进入效果从这时开始）
        appeared: ?f64 = null,
        seen: u64 = 0,
    };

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
        const slot = &gop.value_ptr.tracks[@intFromEnum(channel)];
        // 第一次见到：直接是目标色（出现时不从透明渐变）
        const tr = slot.* orelse {
            slot.* = .{ .from = target, .to = target, .start = now, .duration = duration, .easing = easing };
            return target;
        };
        const current = sample(tr, now);
        if (tr.to != target) {
            slot.* = .{ .from = current, .to = target, .start = now, .duration = duration, .easing = easing };
            a.animating = true;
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
