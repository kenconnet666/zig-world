//! 桌面文档站：桌面宿主（src/host）里跑文档站的界面（panel.zig）。
//! `zig build run-ui-demo -- [--capture x.bmp] [--seconds N] [--theme tools/demos/ui/theme.jsonc] [--page icons] [--tip] [--dark | --light]`。
//! `-Dhot=true`：panel.zig 编成 DLL，后台 `zig build hot-ui-demo --watch -fincremental`，改了源码自动换库、状态保留。
const std = @import("std");
const host = @import("host");
const build_options = @import("build_options");

pub const std_options: std.Options = .{ .log_level = .info };

pub fn main(init: std.process.Init) !void {
    try host.run(@import("panel"), init, .{
        .title = "zig-world ui",
        .app_name = "ui-demo",
        .escape_quits = true,
        .hot = build_options.hot,
        .hot_step = "hot-ui-demo",
        .hot_args = build_options.hot_args,
        .zig_exe = build_options.zig_exe,
    });
}
