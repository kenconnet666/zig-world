//! IDE 程序（docs/design/ide.md）：桌面宿主里跑 IDE 的界面应用（`ide_app` 模块，就是 app.zig）。`zig build run-ide`，
//! 在仓库根目录跑，资源管理器列的是工作目录。`-Dhot=true`：界面应用编成 DLL（plugin.zig），后台 `zig build hot-ide
//! --watch -fincremental`，改了源码自动换库：换库前存会话、停插件，换库后重新启动、读回会话（窗口、显卡、字体不动）。
const std = @import("std");
const host = @import("host");
const build_options = @import("build_options");

pub const std_options: std.Options = .{ .log_level = .info };

pub fn main(init: std.process.Init) !void {
    try host.run(@import("ide_app"), init, .{
        .title = "zig-world ide",
        .app_name = "zig-world-ide",
        .size = .{ 1280, 800 },
        .control = true,
        .hot = build_options.hot,
        .hot_step = "hot-ide",
        .hot_args = build_options.hot_args,
        .zig_exe = build_options.zig_exe,
    });
}
