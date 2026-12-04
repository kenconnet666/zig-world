//! agent 工具（mat 用 Zig 重写，用户 2026-12-04 定；docs/design/agent.md）：一套工具库，两个宿主——
//! 给 Claude Code 的 mat.exe（tools/mat）和 IDE 的 agent 插件。不依赖窗口和 GPU。
pub const tool = @import("tool.zig");
pub const workspace = @import("workspace.zig");
pub const tasks = @import("tasks.zig");

pub const Workspace = workspace.Workspace;
pub const Tool = tool.Tool;
pub const Ctx = tool.Ctx;

test {
    _ = tool;
    _ = workspace;
    _ = tasks;
}
