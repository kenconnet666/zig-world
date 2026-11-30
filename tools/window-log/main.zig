//! 平台层的手动验收：开一个窗口，把收到的事件打到控制台（Z2 验收"窗口能开、事件日志对"）。
//! `zig build run-window-log`（加 `-- --borderless` 开无边框窗口：顶上 40 像素是拖动区域，右上角 50 像素是最大化按钮；
//! 加 `-- --watch <目录>` 把那个目录（含子目录）的文件变化也打出来）。
//! F11 切全屏，F10 最大化 / 还原，Ctrl+C 往剪贴板写一段文字，Ctrl+V 打出剪贴板内容，
//! Ctrl+S 弹保存对话框（只打印选的路径），Ctrl+L 用浏览器打开 ziglang.org，Esc 或点关闭退出。
const std = @import("std");
const platform = @import("platform");

pub fn main(init: std.process.Init) !void {
    var borderless = false;
    var watch_dir: ?[]const u8 = null;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args, 0..) |a, i| {
        if (std.mem.eql(u8, a, "--borderless")) borderless = true;
        if (std.mem.eql(u8, a, "--watch") and i + 1 < args.len) watch_dir = args[i + 1];
    }
    const watcher = try platform.FileWatcher.create(init.gpa);
    defer watcher.destroy();
    if (watch_dir) |d| _ = try watcher.add(d, .{ .recursive = true });
    const w = try platform.Window.create(init.gpa, .{ .title = "zig-world 平台层事件日志", .logical_width = 800, .logical_height = 500, .background = .{ 30, 32, 38 }, .min_logical_size = .{ 320, 200 }, .decorations = !borderless });
    defer w.destroy();
    std.debug.print("窗口 {d}×{d}，缩放 {d:.2}\n系统设置 {any}\n", .{ w.size().width, w.size().height, w.scaleFactor(), platform.systemSettings() });
    const areas = try platform.monitorWorkAreas(init.gpa);
    defer init.gpa.free(areas);
    for (areas, 0..) |a, i| std.debug.print("显示器 {d} 工作区 {any}\n", .{ i, a });
    if (borderless) setChrome(w);

    var running = true;
    while (running) {
        platform.waitEvents(null);
        for (watcher.poll()) |e| std.debug.print("文件 {t} {s}\n", .{ e.kind, e.path });
        for (w.poll()) |e| {
            switch (e) {
                // 移动太多，不打
                .pointer_moved => continue,
                .close_requested => running = false,
                .resized => if (borderless) setChrome(w),
                // 演示：拖进来的东西都接（复制）
                .drag_entered => w.setDropEffect(.copy),
                .dropped => |d| {
                    var it = d.data.paths();
                    while (it.next()) |p| std.debug.print("拖进来的文件 {s}\n", .{p});
                },
                .key => |k| if (k.pressed and !k.repeat) switch (k.key) {
                    .escape => running = false,
                    .f11 => w.setFullscreen(!w.status().fullscreen),
                    .f10 => w.toggleMaximize(),
                    .c => if (k.modifiers.ctrl) w.clipboardSet("zig-world 剪贴板\n第二行 😀") catch |err| std.debug.print("写剪贴板失败 {t}\n", .{err}),
                    .s => if (k.modifiers.ctrl) w.requestSavePath(1, "事件日志", "txt") catch |err| std.debug.print("保存对话框 {t}\n", .{err}),
                    .l => if (k.modifiers.ctrl) w.openUrl("https://ziglang.org") catch |err| std.debug.print("打开链接 {t}\n", .{err}),
                    .v => if (k.modifiers.ctrl) {
                        if (w.clipboardGet(init.gpa)) |text| {
                            defer init.gpa.free(text);
                            std.debug.print("剪贴板：{s}\n", .{text});
                        } else |err| std.debug.print("读剪贴板失败 {t}\n", .{err});
                    },
                    else => {},
                },
                else => {},
            }
            std.debug.print("{any}\n", .{e});
        }
    }
}

/// 无边框演示：顶上一条是标题栏（拖动），右上角是最大化按钮
fn setChrome(w: *platform.Window) void {
    const k = w.scaleFactor();
    const width: f32 = @floatFromInt(w.size().width);
    const bar = 40 * k;
    const button = 50 * k;
    w.setChrome(.{
        .drag = &.{.{ .width = width - button, .height = bar }},
        .maximize_button = .{ .x = width - button, .width = button, .height = bar },
    });
}
