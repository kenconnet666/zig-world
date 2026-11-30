//! 平台层的手动验收：开一个窗口，把收到的事件打到控制台（Z2 验收"窗口能开、事件日志对"）。
//! `zig build run-window-log`；F11 切全屏，F10 最大化 / 还原，Esc 或点关闭退出。
const std = @import("std");
const platform = @import("platform");

pub fn main(init: std.process.Init) !void {
    const w = try platform.Window.create(init.gpa, .{ .title = "zig-world 平台层事件日志", .logical_width = 800, .logical_height = 500, .background = .{ 30, 32, 38 }, .min_logical_size = .{ 320, 200 } });
    defer w.destroy();
    std.debug.print("窗口 {d}×{d}，缩放 {d:.2}\n", .{ w.size().width, w.size().height, w.scaleFactor() });
    var running = true;
    while (running) {
        platform.waitEvents(null);
        for (w.poll()) |e| {
            switch (e) {
                // 移动太多，不打
                .pointer_moved => continue,
                .close_requested => running = false,
                .key => |k| if (k.pressed and !k.repeat) switch (k.key) {
                    .escape => running = false,
                    .f11 => w.setFullscreen(!w.status().fullscreen),
                    .f10 => w.toggleMaximize(),
                    else => {},
                },
                else => {},
            }
            std.debug.print("{any}\n", .{e});
        }
    }
}
