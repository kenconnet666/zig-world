//! core：最底层（L0），不依赖任何引擎模块。句柄池、帧 arena、偏移分配器、任务系统、jsonc 和按类型读写、按字段名搬状态（含跨 DLL 的运行时类型描述）。
pub const handle = @import("handle.zig");
pub const Handle = handle.Handle;
pub const Pool = handle.Pool;

pub const FrameArena = @import("arena.zig").FrameArena;
/// 记账的分配器（次数、现存、峰值）：基准和浸泡测试看堆用
pub const Counting = @import("counting.zig").Counting;
pub const OffsetAllocator = @import("offset_allocator.zig").OffsetAllocator;

pub const tasks = @import("tasks.zig");
pub const TaskPool = tasks.Pool;

pub const jsonc = @import("jsonc.zig");
pub const typed = @import("typed.zig");
/// 最小的 PNG 编码（截图、调试输出）
pub const png = @import("png.zig");

const migration = @import("migrate.zig");
pub const migrate = migration.migrate;
pub const migrateDyn = migration.migrateDyn;
pub const migrateFrom = migration.migrateFrom;
pub const Snapshot = migration.Snapshot;
pub const Image = migration.Image;
pub const MigrateReport = migration.Report;
pub const TypeDesc = migration.TypeDesc;
pub const shapeHash = migration.shapeHash;
pub const stableName = migration.stableName;

test {
    _ = handle;
    _ = @import("arena.zig");
    _ = @import("counting.zig");
    _ = @import("offset_allocator.zig");
    _ = jsonc;
    _ = tasks;
    _ = typed;
    _ = png;
    _ = migration;
}
