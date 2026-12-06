//! Windows 实现（Win32）。对外只有窗口、唤醒；其余文件是实现细节。
const window = @import("window.zig");
pub const Window = window.Window;
pub const waitEvents = @import("wake.zig").waitEvents;
pub const wake = @import("wake.zig").wake;
pub const systemSettings = @import("settings.zig").read;
pub const localDate = @import("settings.zig").localDate;
pub const monitorWorkAreas = @import("frame.zig").monitorWorkAreas;
pub const Collator = @import("collation.zig").Collator;
pub const FileWatcher = @import("watch.zig").FileWatcher;
pub const systemFonts = @import("fonts.zig").systemFonts;
pub const lookupFamily = @import("fonts.zig").lookupFamily;
pub const DynLib = @import("process.zig").DynLib;
pub const spawnDaemon = @import("process.zig").spawnDaemon;
pub const lastSpawnError = @import("process.zig").lastSpawnError;
pub const processRunning = @import("process.zig").processRunning;
pub const killProcessTree = @import("process.zig").killProcessTree;
pub const processTreeCpu = @import("process.zig").processTreeCpu;
pub const copyFile = @import("process.zig").copyFile;
pub const longPath = @import("process.zig").longPath;

test {
    _ = @import("win32.zig");
    _ = @import("keymap.zig");
    _ = @import("frame.zig");
    _ = @import("settings.zig");
    _ = @import("clipboard.zig");
    _ = @import("collation.zig");
    _ = @import("cursors.zig");
    _ = @import("watch.zig");
    _ = @import("gesture.zig");
    _ = @import("shell.zig");
    _ = @import("drop.zig");
    _ = @import("fonts.zig");
    _ = @import("uia.zig");
    _ = @import("process.zig");
    _ = @import("tests.zig");
}
