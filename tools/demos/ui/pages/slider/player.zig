// 播放器：value_text 是读屏念的值（“1:12 / 4:05”）；点轨道任意位置直接跳过去并接着拖
const kit = @import("kit");
pub const source = @embedFile("player.zig");

const duration: f32 = 245;

const State = struct { volume: f32 = 60, muted: bool = false, position: f32 = 72, brightness: f32 = 0.8 };

fn clock(g: *kit.Gui, seconds: f32) []const u8 {
    const s: u32 = @intFromFloat(@round(seconds));
    return g.core.fmt("{d}:{d:0>2}", .{ s / 60, s % 60 });
}

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer c.end();
        _ = g.slider("播放进度", &s.position, .{ .max = duration, .value_text = g.core.fmt("{s} / {s}", .{ clock(g, s.position), clock(g, duration) }) });
        const r = g.flex(.{ .layout = .{ .justify = .between } });
        defer r.end();
        _ = g.text(clock(g, s.position), .{ .size = .sm, .tone = .muted });
        _ = g.text(g.core.fmt("-{s}", .{clock(g, duration - s.position)}), .{ .size = .sm, .tone = .muted });
    }
    {
        const r = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
        defer r.end();
        const icon = if (s.muted or s.volume == 0) &L.volume_x else if (s.volume < 50) &L.volume_1 else &L.volume_2;
        if (g.iconButton(if (s.muted) "取消静音" else "静音", icon, .{}).clicked) s.muted = !s.muted;
        // 静音时显示 0；拖了就取消静音
        var shown: f32 = if (s.muted) 0 else s.volume;
        if (g.slider("音量", &shown, .{ .value_text = g.core.fmt("音量 {d}%", .{shown}) }).changed) {
            s.volume = shown;
            s.muted = false;
        }
    }
    const r = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
    defer r.end();
    _ = g.icon(&L.sun, .{});
    _ = g.slider("亮度", &s.brightness, .{ .min = 0, .max = 1, .step = 0.05, .tone = .warning, .value_text = g.core.fmt("{d}%", .{@round(s.brightness * 100)}) });
}
