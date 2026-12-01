// 常驻：问题解决前一直显示、不能手动关；恢复后把同一条换成成功，计时按新的 duration 重新开始
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("persistent.zig");

const L = kit.lucide;

const State = struct {
    toaster: kit.Toaster,
    offline: ?kit.Toaster.Id = null,
    pub fn deinit(s: *State, _: std.mem.Allocator) void {
        s.toaster.deinit();
    }
};

fn reconnect(s: *State) void {
    const id = s.offline orelse return;
    s.toaster.update(id, .{ .tone = .success, .icon = &L.wifi, .title = "已重新连接", .description = "离线期间的改动已同步。", .duration = 3 });
    s.offline = null;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{ .toaster = .init(g.gpa(), .{}) });
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        if (g.button("模拟断网", .{ .variant = .outline, .tone = .neutral, .icon = &L.wifi_off }).clicked and s.offline == null) {
            s.offline = s.toaster.show(.{
                .tone = .warning,
                .icon = &L.wifi_off,
                .title = "网络已断开",
                .description = "改动先保存在本机，恢复连接后自动同步。",
                // 问题没解决前一直显示，也不能手动关掉
                .duration = std.math.inf(f32),
                .closable = false,
                .action = "重试",
                .action_tone = .warning,
            });
        }
        if (g.button("恢复连接", .{ .variant = .outline, .tone = .neutral, .icon = &L.wifi, .disabled = s.offline == null }).clicked) reconnect(s);
    }
    if (g.toaster(&s.toaster, .{ .placement = .bottom_start }).action != null) reconnect(s);
}
