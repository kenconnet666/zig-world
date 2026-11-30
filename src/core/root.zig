//! core：最底层（L0），不依赖任何引擎模块。句柄池、帧 arena、jsonc 和按类型读写。
pub const handle = @import("handle.zig");
pub const Handle = handle.Handle;
pub const Pool = handle.Pool;

pub const FrameArena = @import("arena.zig").FrameArena;

pub const jsonc = @import("jsonc.zig");
pub const typed = @import("typed.zig");

const migration = @import("migrate.zig");
pub const migrate = migration.migrate;
pub const MigrateReport = migration.Report;

test {
    _ = handle;
    _ = @import("arena.zig");
    _ = jsonc;
    _ = typed;
    _ = migration;
}
