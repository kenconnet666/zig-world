//! Zig 工具链的封装（不碰界面）：Zig 插件和 agent 工具（src/agent 的 debug_* / check / lint）共用。
//! - locate：找 zig 和 zls（按项目要求的版本）、找项目根目录、看有没有某个构建步骤；
//! - diagnostics：解析编译器的诊断（源码行、note、被引用，去重）；
//! - build_task：后台跑 zig 子进程、收输出、挑出编译错误；
//! - build_watch：常驻的 `zig build --watch -fincremental`（跨调用方重启活着，增量状态不丢），按轮交出结果：热重载和 mat 的 check 用；
//! - build_graph：经构建系统协议拿构建图（顶层步骤和它们编译的单元），给文件找测试 / 运行的步骤；
//! - debug_build：编出带调试信息的程序（build-<名字> --verbose 取命令 → LLVM 重编 → 修补 PDB）；
//! - pdb：修补 Zig 0.17 LLVM 后端写出的 PDB；
//! - lldb_script：CodeLLDB 的 Zig 显示格式（launch 的 preRunCommands 导入）。
pub const locate = @import("locate.zig");
pub const diagnostics = @import("diagnostics.zig");
pub const build_task = @import("build_task.zig");
pub const build_watch = @import("build_watch.zig");
pub const build_graph = @import("build_graph.zig");
pub const debug_build = @import("debug_build.zig");
pub const pdb = @import("pdb.zig");
pub const lldb_script = @embedFile("lldb_zig.py");

test {
    _ = locate;
    _ = diagnostics;
    _ = build_task;
    _ = build_watch;
    _ = build_graph;
    _ = debug_build;
    _ = pdb;
}
