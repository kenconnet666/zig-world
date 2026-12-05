//! IDE 程序（docs/design/ide.md）：桌面宿主里跑 IDE 的界面应用（app.zig）。`zig build run-ide`，在仓库根目录跑，资源管理器列的是工作目录。
const std = @import("std");
const host = @import("host");

pub const std_options: std.Options = .{ .log_level = .info };

pub fn main(init: std.process.Init) !void {
    try host.run(@import("app.zig"), init, .{ .title = "zig-world ide", .app_name = "zig-world-ide", .size = .{ 1280, 800 }, .control = true });
}

test {
    _ = @import("agent.zig");
}
