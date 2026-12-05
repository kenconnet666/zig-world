//! 运动算例的回放：一行时间轴（播放 / 暂停、拖到某个时刻、机构和驱动后的自由度、各驱动当时的力 / 力矩、能量），
//! 和当前时刻各零件的实例（交给 View3d 画）。时间跟界面时钟走（播放时每帧按真实经过的时间前进，到头回到开始）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit");
const assembly = @import("assembly.zig");
const view3d = @import("view3d.zig");

pub const Playback = struct {
    /// 当前时刻（s）
    t: f32 = 0,
    playing: bool = false,
    /// 上一帧的界面时间（播放时算经过了多久）
    last: ?f64 = null,
};

/// 时间轴；推进播放的时间（播放时要求下一帧接着画）
pub fn bar(g: *kit.Gui, p: *Playback, r: *const assembly.Result, doc: ?*const assembly.Assembly) void {
    const drivers: []const assembly.DriverDoc = if (doc) |x| x.drivers else &.{};
    const actuators: []const assembly.ActuatorDoc = if (doc) |x| x.actuators else &.{};
    const now = g.input().time;
    const end: f32 = if (r.frames.len > 0) @floatCast(r.frames[r.frames.len - 1].t) else 0;
    if (p.playing) {
        if (p.last) |l| p.t += @floatCast(now - l);
        if (p.t > end) p.t = 0;
        p.last = now;
        g.core.wakeAt(now + 1.0 / 120.0);
    } else p.last = null;
    const row = g.flex(.{ .layout = .{ .direction = .row, .gap = .sm, .padding = .{ .x = .sm, .y = .xxs }, .align_items = .center, .shrink = .off } });
    defer row.end();
    {
        const b = g.iconButton(if (p.playing) "暂停" else "播放", if (p.playing) &kit.lucide.pause else &kit.lucide.play, .{ .variant = .ghost, .size = .sm });
        if (b.clicked) {
            p.playing = !p.playing;
            p.last = null;
        }
    }
    {
        const w = g.flex(.{ .layout = .{ .grow = .on, .min_width = .none } });
        defer w.end();
        if (g.slider("时刻", &p.t, .{ .min = 0, .max = @max(end, 1e-3), .step = 0.001 }).changed) p.playing = false;
    }
    var text: std.Io.Writer.Allocating = .init(g.core.arena());
    const wr = &text.writer;
    wr.print("{d:.2} / {d:.2} s · 自由度 {d}（机构 {d}）", .{ p.t, end, r.dof, r.mobility }) catch {};
    if (r.frameAt(p.t)) |f| {
        for (f.efforts, 0..) |e, i| {
            const d = if (i < drivers.len) drivers[i] else null;
            const unit = if (d != null and d.?.coordinate == .displacement) "N" else "N·m";
            wr.print(" · {s} {d:.3} {s}", .{ if (d) |x| x.joint else "驱动", e, unit }) catch {};
        }
        for (f.actuator_efforts, 0..) |e, i| {
            const ad = if (i < actuators.len) actuators[i] else null;
            const unit = if (ad != null and ad.?.coordinate == .displacement) "N" else "N·m";
            wr.print(" · {s}（作用器）{d:.3} {s}", .{ if (ad) |x| x.joint else "?", e, unit }) catch {};
        }
        wr.print(" · 能量 {d:.3} J", .{f.energy}) catch {};
    }
    _ = g.text(text.written(), .{ .size = .sm, .tone = .muted, .mono = true });
}

/// 时刻 t 各零件的实例（arena 分配）；没有帧时 null
pub fn instances(a: Allocator, r: *const assembly.Result, t: f32) ?[]const view3d.Instance {
    const f = r.frameAt(t) orelse return null;
    const out = a.alloc(view3d.Instance, r.part_body.len) catch return null;
    for (out, r.part_body, 0..) |*o, body, i| o.* = .{ .body = @intCast(body), .transform = assembly.transform(f, i) };
    return out;
}
