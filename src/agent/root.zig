//! agent 工具（mat 用 Zig 重写，用户 2026-12-04 定；docs/design/agent.md）：一套工具库，两个宿主——
//! 给 Claude Code 的 mat.exe（tools/mat.zig）和 IDE 的 agent 插件。不依赖窗口和 GPU。
pub const tool = @import("tool.zig");
pub const workspace = @import("workspace.zig");
pub const registry = @import("registry.zig");
pub const tasks = @import("tasks.zig");
pub const worker = @import("worker.zig");
pub const protocol = @import("protocol.zig");
pub const launch = @import("launch.zig");
pub const regex = @import("files/regex.zig");
pub const text = @import("files/text.zig");
pub const read = @import("files/read.zig");
pub const walk = @import("files/walk.zig");
pub const edit = @import("files/edit.zig");
pub const search = @import("files/search.zig");
pub const health = @import("files/health.zig");
pub const duplicates = @import("files/duplicates.zig");
pub const pwsh = @import("shell/pwsh.zig");
pub const procs = @import("shell/procs.zig");
pub const term = @import("shell/term.zig");
pub const check = @import("check/check.zig");
pub const tsc = @import("check/tsc.zig");
pub const lint = @import("check/lint.zig");
pub const refactor = @import("refactor/refactor.zig");
pub const refactor_lsp = @import("refactor/lsp.zig");
pub const refactor_edit = @import("refactor/edit.zig");
pub const zig_imports = @import("refactor/zig_imports.zig");
pub const hints = @import("refactor/hints.zig");
pub const declarations = @import("refactor/declarations.zig");
pub const move_symbol = @import("refactor/move_symbol.zig");
pub const debug = @import("debug/debug.zig");
pub const debug_session = @import("debug/session.zig");
pub const debug_view = @import("debug/view.zig");
pub const ide = @import("ide.zig");

/// 全部工具（tools/list 的顺序）：后面各阶段把文件、命令、检查、重构、调试的工具加进来
pub const catalog = [_]tool.Tool{
    search.definition,
    read.definition,
    edit.definition,
    health.definition,
    duplicates.definition,
    pwsh.definition,
    procs.ports_definition,
    procs.kill_definition,
    term.start_definition,
    term.send_definition,
    term.view_definition,
    term.stop_definition,
    check.definition,
    lint.definition,
    refactor.definition,
    debug.start_definition,
    debug.step_definition,
    debug.input_definition,
    debug.view_definition,
    debug.eval_definition,
    debug.breakpoints_definition,
    debug.stop_definition,
    ide.definition,
    tasks.definition,
    worker.info_tool,
};

pub const Workspace = workspace.Workspace;
pub const Tool = tool.Tool;
pub const Ctx = tool.Ctx;

test {
    _ = tool;
    _ = workspace;
    _ = registry;
    _ = tasks;
    _ = worker;
    _ = protocol;
    _ = launch;
    _ = regex;
    _ = text;
    _ = read;
    _ = walk;
    _ = edit;
    _ = search;
    _ = health;
    _ = duplicates;
    _ = pwsh;
    _ = procs;
    _ = term;
    _ = check;
    _ = tsc;
    _ = lint;
    _ = refactor;
    _ = refactor_lsp;
    _ = refactor_edit;
    _ = zig_imports;
    _ = hints;
    _ = declarations;
    _ = move_symbol;
    _ = debug;
    _ = debug_session;
    _ = debug_view;
}
