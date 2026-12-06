//! core：核心包（用户 2026-12-02 定：原来的 core、math、hot、kernel 合成一个包，其他包依赖它）。只依赖 platform（热重载装 DLL、启动后台构建要用）。
//! - `mem/`：句柄池、帧 arena、记账的分配器、偏移分配器；
//! - `data/`：jsonc 和按类型读写、按字段名搬状态（含跨 DLL 的运行时类型描述）、最小的 PNG 编解码；
//! - `tasks.zig`：任务系统；
//! - `math/`：向量、矩阵、四元数、双精度世界变换、包围盒（`core.math`）；
//! - `kernel/`：插件内核——作用域和可撤销的副作用、类型化的事件、编译期插件表和生命周期（`core.kernel`）；
//! - `hot/`：热重载——插件的二进制接口、装库搬状态、后台增量编译（`core.hot`）。
const handle_mod = @import("mem/handle.zig");
pub const handle = handle_mod;
pub const Handle = handle_mod.Handle;
pub const Pool = handle_mod.Pool;
pub const TaggedPool = handle_mod.TaggedPool;

pub const FrameArena = @import("mem/arena.zig").FrameArena;
/// 记账的分配器（次数、现存、峰值）：基准和浸泡测试看堆用
pub const Counting = @import("mem/counting.zig").Counting;
pub const OffsetAllocator = @import("mem/offset_allocator.zig").OffsetAllocator;

pub const tasks = @import("tasks.zig");
pub const TaskPool = tasks.Pool;

pub const jsonc = @import("data/jsonc.zig");
pub const typed = @import("data/typed.zig");
/// 算术表达式（参数、尺寸）
pub const expr = @import("data/expr.zig");
/// 最小的 PNG 编码（截图、调试输出）
pub const png = @import("data/png.zig");
pub const xml = @import("data/xml.zig");

const migration = @import("data/migrate.zig");
pub const migrate = migration.migrate;
pub const migrateDyn = migration.migrateDyn;
pub const migrateFrom = migration.migrateFrom;
pub const Snapshot = migration.Snapshot;
pub const Image = migration.Image;
pub const MigrateReport = migration.Report;
pub const TypeDesc = migration.TypeDesc;
pub const shapeHash = migration.shapeHash;
pub const stableName = migration.stableName;

pub const math = @import("math/root.zig");
pub const kernel = @import("kernel/root.zig");
pub const hot = @import("hot/root.zig");

test {
    _ = handle_mod;
    _ = @import("mem/arena.zig");
    _ = @import("mem/counting.zig");
    _ = @import("mem/offset_allocator.zig");
    _ = jsonc;
    _ = tasks;
    _ = typed;
    _ = expr;
    _ = png;
    _ = xml;
    _ = migration;
    _ = math;
    _ = kernel;
    _ = hot;
}
