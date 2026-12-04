//! Zig 工具链的封装（不碰界面）：Zig 插件和 agent 工具（src/agent 的 debug_* / check）共用。
//! - build_task：后台跑 zig 子进程、收输出、挑出编译错误；
//! - debug_build：编出带调试信息的程序（build-<名字> --verbose 取命令 → LLVM 重编 → 修补 PDB）；
//! - pdb：修补 Zig 0.17 LLVM 后端写出的 PDB；
//! - lldb_script：CodeLLDB 的 Zig 显示格式（launch 的 preRunCommands 导入）。
pub const build_task = @import("build_task.zig");
pub const debug_build = @import("debug_build.zig");
pub const pdb = @import("pdb.zig");
pub const lldb_script = @embedFile("lldb_zig.py");

test {
    _ = build_task;
    _ = debug_build;
    _ = pdb;
}
