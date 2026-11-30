//! Windows 实现（Win32）。对外只有窗口、唤醒；其余文件是实现细节。
const window = @import("window.zig");
pub const Window = window.Window;
pub const waitEvents = window.waitEvents;
pub const wake = window.wake;

test {
    _ = @import("win32.zig");
    _ = @import("keymap.zig");
    _ = @import("tests.zig");
}
