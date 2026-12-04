//! debug_*：经 DAP 驱动 CodeLLDB 调本机程序（Zig、Rust），同 Rust 版 mat 的 debug/mod.rs。
//!
//! 为少几轮来回：每次启动、单步、继续之后都等到程序停下（或结束、超时），一次给全：停在哪、为什么、附近源码、
//! 调用栈（库和运行时的帧折叠）、当前帧的局部变量、新的程序输出。断点可以在启动时一起给。
//! Zig：先编出带调试信息的程序（zig_toolchain.debug_build：自带后端在 Windows 上不写调试信息，改用 LLVM 重编），修补 PDB。
//! 有活着的调试会话时报 hold，热升级等会话结束再换。
//! 还没做的（Rust 版有）：Node / TypeScript（js-debug）、tty 模式。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const tool = @import("../tool.zig");
const procs = @import("../shell/procs.zig");
const Holds = @import("../launch.zig").Holds;
const toolchain = @import("zig_toolchain");
const session_mod = @import("session.zig");
const view_mod = @import("view.zig");
const Session = session_mod.Session;
const Lang = session_mod.Lang;
const Bp = session_mod.Bp;
const get = session_mod.get;
const str = session_mod.str;
const path = std.Io.Dir.path;

// ───────────── 会话表 ─────────────

pub const Sessions = struct {
    gpa: Allocator,
    io: std.Io,
    lock: std.Io.Mutex = .init,
    list: std.ArrayList(*Session) = .empty,
    next: u32 = 1,

    pub fn init(gpa: Allocator, io: std.Io) Sessions {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(s: *Sessions) void {
        for (s.list.items) |x| x.release();
        s.list.deinit(s.gpa);
    }

    /// 按名字找（null 是最新的）；拿到的要 release
    fn find(s: *Sessions, id: ?[]const u8) ?*Session {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        const found = if (id) |name| for (s.list.items) |x| {
            if (std.mem.eql(u8, x.id, name)) break x;
        } else null else s.list.last();
        if (found) |x| _ = x.refs.fetchAdd(1, .acq_rel);
        return found;
    }

    fn remove(s: *Sessions, x: *Session) void {
        s.lock.lockUncancelable(s.io);
        const idx = std.mem.findScalar(*Session, s.list.items, x);
        if (idx) |i| _ = s.list.orderedRemove(i);
        s.lock.unlock(s.io);
        if (idx != null) x.release();
    }

    /// 结束了的旧会话清掉
    fn sweep(s: *Sessions) void {
        s.lock.lockUncancelable(s.io);
        var dead: std.ArrayList(*Session) = .empty;
        defer dead.deinit(s.gpa);
        var i: usize = 0;
        while (i < s.list.items.len) {
            if (!s.list.items[i].alive()) dead.append(s.gpa, s.list.orderedRemove(i)) catch {} else i += 1;
        }
        s.lock.unlock(s.io);
        for (dead.items) |x| x.release();
    }

    pub fn summary(s: *Sessions, a: Allocator, only_alive: bool) []const []const u8 {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        var out: std.ArrayList([]const u8) = .empty;
        for (s.list.items) |x| {
            if (only_alive and !x.alive()) continue;
            out.append(a, a.print("调试会话 {s}：{s} {s}，{s}，已开 {d} 秒", .{ x.id, x.lang.name(), x.target, view_mod.stateText(a, x), x.ageSeconds() }) catch continue) catch {};
        }
        return out.items;
    }
};

fn refreshHold(ctx: *tool.Ctx) void {
    const h = ctx.services.peek(Holds) orelse return;
    Holds.set(h, "debug", ctx.service(Sessions).summary(ctx.arena, true));
}

fn noSession(ctx: *tool.Ctx, id: ?[]const u8) error{ToolFailed} {
    return if (id) |name| ctx.fail("没有调试会话 {s}", .{name}) else ctx.fail("没有调试会话：先用 debug_start", .{});
}

// ───────────── 参数 ─────────────

pub const BpSpec = struct {
    path: []const u8,
    line: u32,
    condition: ?[]const u8 = null,
    hit: ?[]const u8 = null,
    log: ?[]const u8 = null,
    pub const docs = .{
        .path = "Source file (relative to the project root or absolute).",
        .line = "1-based line.",
        .condition = "Only stop when this expression is true (LLDB expression).",
        .hit = "Stop only on this hit count, e.g. \"3\" or \">= 5\".",
        .log = "Logpoint: print this message instead of stopping; {expr} is interpolated.",
    };
};

pub const StartArgs = struct {
    program: ?[]const u8 = null,
    cargo: ?[]const u8 = null,
    zig: ?[]const u8 = null,
    lang: ?[]const u8 = null,
    args: []const []const u8 = &.{},
    cwd: ?[]const u8 = null,
    env: ?std.json.ArrayHashMap([]const u8) = null,
    breakpoints: []const BpSpec = &.{},
    stop_on_entry: bool = false,
    break_on: ?[]const u8 = null,
    attach_pid: ?u32 = null,
    attach_port: ?u16 = null,
    config: ?Value = null,
    wait_ms: u64 = 20_000,
    depth: u32 = 0,
    stdin: ?[]const u8 = null,
    stdin_eof: bool = false,
    tty: bool = false,

    pub const docs = .{
        .tty = "Run the program in a real pseudo terminal (isatty true): for programs that need a terminal (raw-mode key menus, password prompts, TUIs, color/progress that only shows on a TTY). Views then show the terminal screen; debug_input can press keys.",
        .program = "What to debug: a native .exe (Zig or Rust), or a .ts/.js/.mjs file (Node; TypeScript runs on Node's type stripping, source maps also work). For native code you can leave it out and give `zig` or `cargo` to build first.",
        .cargo = "Rust: build with cargo first and debug the built executable, e.g. \"build\", \"build --bin mat\", \"test --lib\". (--message-format and, for test, --no-run are added.) Default when no program is given and the directory has Cargo.toml: \"build\".",
        .zig = "Zig: build first and debug the result, e.g. \"build-exe src/main.zig\", \"test src/foo.zig\" (test binary), or \"build build-test-physics\" / \"build test-physics\" (a build step: its compile command from `--verbose` is re-run on LLVM into .zig-cache/ide-debug, so test steps are debuggable with debug info). build-exe/test are forced onto LLVM (the self-hosted backend writes no debug info on Windows). Default when no program is given and the directory has build.zig: \"build\".",
        .lang = "\"rust\", \"zig\" or \"node\". Usually inferred from program/cargo/zig.",
        .args = "Program arguments.",
        .cwd = "Working directory of the program. Default: project root.",
        .env = "Extra environment variables for the program.",
        .breakpoints = "Breakpoints to set before the program starts.",
        .stop_on_entry = "Stop at the program entry.",
        .break_on = "When to stop on errors: native \"panic\" (default) or \"none\" (Zig panics stop by themselves in debug builds); Node \"uncaught\" (default), \"all\" (also caught exceptions) or \"none\".",
        .attach_pid = "Attach to a running native process by pid instead of launching.",
        .attach_port = "Attach to a running Node process started with --inspect (port, usually 9229) instead of launching.",
        .config = "Extra launch configuration merged in as-is (CodeLLDB or js-debug keys), e.g. {\"runtimeExecutable\":\"pnpm\",\"runtimeArgs\":[\"vitest\",\"run\",\"x.test.ts\"]}.",
        .wait_ms = "How long to wait for the first stop or exit, ms. Default 20000 (an interactive program waiting for input just shows as running).",
        .depth = "Expand variables this many levels. Default 0 (values are already summarized).",
        .stdin = "Text written to the program's standard input right after it starts (use \\n between lines). More later with debug_input.",
        .stdin_eof = "Close standard input after `stdin` (the program then reads EOF).",
    };
};

pub const StepArgs = struct {
    session: ?[]const u8 = null,
    action: []const u8,
    path: ?[]const u8 = null,
    line: ?u32 = null,
    thread: ?i64 = null,
    wait_ms: ?u64 = null,
    depth: u32 = 0,
    pub const docs = .{
        .session = "Session id (e.g. \"d1\"). Default: the latest.",
        .action = "continue | next (step over) | step_in | step_out | pause | run_to (needs path and line).",
        .thread = "Thread id. Default: the stopped thread.",
        .wait_ms = "How long to wait for the next stop, ms. Default 20000 for continue/run_to, 10000 for steps.",
    };
};

pub const InputArgs = struct {
    session: ?[]const u8 = null,
    text: []const u8 = "",
    newline: bool = true,
    eof: bool = false,
    keys: []const []const u8 = &.{},
    wait_ms: u64 = 3000,
    depth: u32 = 0,
    pub const docs = .{
        .text = "Text to write to the program's standard input. A newline is added unless it already ends with one or newline=false.",
        .newline = "Add a trailing newline. Default true.",
        .eof = "Close standard input after writing (the program reads EOF; in tty mode this sends Ctrl+Z Enter).",
        .keys = "Keys to press after the text (mainly for tty mode): Enter, Tab, Esc, Backspace, Space, Up/Down/Left/Right, Home/End, PageUp/PageDown, Delete, F1–F12, Ctrl+X, Alt+X.",
        .wait_ms = "How long to wait afterwards for the program to stop or exit, ms. Default 3000; the new output is shown either way.",
    };
};

pub const ViewArgs = struct {
    session: ?[]const u8 = null,
    frame: ?usize = null,
    depth: u32 = 0,
    all_scopes: bool = false,
    wait_ms: ?u64 = null,
    pub const docs = .{
        .frame = "Frame index from the stack list (#n) to show source and variables for. Default: the first frame in your code.",
        .depth = "Expand variables this many levels. Default 0.",
        .all_scopes = "Also show global/static/register scopes.",
        .wait_ms = "Wait this long for the program to stop or exit first, ms (for a running program).",
    };
};

pub const EvalArgs = struct {
    session: ?[]const u8 = null,
    expressions: []const []const u8,
    frame: ?usize = null,
    depth: u32 = 1,
    context: ?[]const u8 = null,
    pub const docs = .{
        .expressions = "Expressions to evaluate in the stopped frame: field access, indexing, deref and arithmetic like `a.x`, `v[0]`, `*p`, `p.x * 2` (falls back to a native LLDB expression automatically). Prefix `/nat ` or `/py ` to force native LLDB or Python. Context \"repl\" runs an LLDB command (e.g. \"frame variable -T\").",
        .frame = "Frame index (#n). Default: the first frame in your code.",
        .depth = "Expand results this many levels. Default 1.",
        .context = "\"watch\" (default for native), \"repl\" (default for Node), or \"hover\".",
    };
};

pub const RemoveSpec = struct { path: []const u8, line: ?u32 = null };

pub const BreakpointsArgs = struct {
    session: ?[]const u8 = null,
    set: []const BpSpec = &.{},
    remove: []const RemoveSpec = &.{},
    pub const docs = .{
        .set = "Add or replace breakpoints (same path and line replaces).",
        .remove = "Remove breakpoints: a path with a line removes that one, a path without a line removes all in that file.",
    };
};

pub const StopArgs = struct {
    session: ?[]const u8 = null,
    all: bool = false,
    pub const docs = .{ .all = "End every debug session." };
};

pub const start_definition = tool.define(.{ .name = "debug_start", .title = "开始调试", .description = "Debug a native program (Zig or Rust) with CodeLLDB: build first (zig / cargo) or give the .exe, set breakpoints up front, then wait for the first stop or exit and show where it stopped, why, nearby source, the call stack (library frames folded), local variables and new program output.", .destructive = true }, StartArgs, start);
pub const step_definition = tool.define(.{ .name = "debug_step", .title = "单步", .description = "continue / next / step_in / step_out / pause / run_to in a debug session, then wait for the next stop and show it like debug_start.", .destructive = true }, StepArgs, step);
pub const input_definition = tool.define(.{ .name = "debug_input", .title = "调试输入", .description = "Write a line (or EOF) to the debugged program's standard input, wait briefly, and show the session.", .destructive = true }, InputArgs, input);
pub const view_definition = tool.define(.{ .name = "debug_view", .title = "看调试", .description = "Show a debug session again: another frame, deeper variables, other scopes; optionally wait for a running program to stop.", .read_only = true }, ViewArgs, viewTool);
pub const eval_definition = tool.define(.{ .name = "debug_eval", .title = "求值", .description = "Evaluate several expressions in a stopped frame (field access, indexing, deref, arithmetic; native LLDB fallback) and expand the results.", .read_only = true }, EvalArgs, eval);
pub const breakpoints_definition = tool.define(.{ .name = "debug_breakpoints", .title = "断点", .description = "Add, replace or remove breakpoints of a running debug session (conditions, hit counts, logpoints) and list them with their status.", .destructive = true }, BreakpointsArgs, breakpoints);
pub const stop_definition = tool.define(.{ .name = "debug_stop", .title = "停止调试", .description = "End a debug session (and the debugged program), or all of them.", .destructive = true }, StopArgs, stop);

// ───────────── 工具 ─────────────

fn env(a: Allocator, key: []const u8) ?[]const u8 {
    return @import("rpc").inherited_environ.getAlloc(a, key) catch null;
}

fn exists(io: std.Io, p: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return true;
}

/// 调试适配器装在哪：my-agent-tools 的 scripts/adapters.ps1 装的（%LOCALAPPDATA%\my-agent-tools\adapters，MAT_ADAPTERS 覆盖）
fn adaptersDir(a: Allocator) ?[]const u8 {
    if (env(a, "MAT_ADAPTERS")) |d| return d;
    const lad = env(a, "LOCALAPPDATA") orelse return null;
    return path.join(a, &.{ lad, "my-agent-tools", "adapters" }) catch null;
}

fn codelldbExe(a: Allocator) ?[]const u8 {
    return path.join(a, &.{ adaptersDir(a) orelse return null, "codelldb", "extension", "adapter", "codelldb.exe" }) catch null;
}

fn jsDebugServer(a: Allocator) ?[]const u8 {
    return path.join(a, &.{ adaptersDir(a) orelse return null, "js-debug", "js-debug", "src", "dapDebugServer.js" }) catch null;
}

fn toBp(ctx: *tool.Ctx, base: []const u8, spec: BpSpec) !struct { path: []const u8, bp: Bp } {
    const p = try path.resolveAlloc(ctx.arena, &.{ base, spec.path });
    if (!exists(ctx.io, p)) return ctx.fail("断点的文件不存在：{s}", .{spec.path});
    return .{ .path = p, .bp = .{ .line = spec.line, .condition = spec.condition, .hit = spec.hit, .log = spec.log } };
}

fn start(ctx: *tool.Ctx, args: StartArgs) ![]const u8 {
    const a = ctx.arena;
    const sessions = ctx.service(Sessions);
    sessions.sweep();
    const cwd = if (args.cwd) |c| try ctx.ws.resolve(a, c) else ctx.ws.root;
    if (!exists(ctx.io, cwd)) return ctx.fail("工作目录不存在：{s}", .{cwd});
    const lang = try inferLang(ctx, args, cwd);
    if (lang == .node) return startNode(ctx, args, cwd);
    var notes: std.ArrayList([]const u8) = .empty;
    const codelldb = codelldbExe(a) orelse "";
    if (!exists(ctx.io, codelldb)) return ctx.fail("没装 CodeLLDB（{s}）：用 my-agent-tools 的 scripts/adapters.ps1 装", .{codelldb});

    // LLDB 的显示格式：Zig 的切片、可空、错误联合（zig_toolchain.lldb_script）
    var pre_run: std.ArrayList([]const u8) = .empty;
    if (lang == .zig) {
        const lad = env(a, "LOCALAPPDATA") orelse ".";
        const script = try path.join(a, &.{ lad, "zig-world", "mat", "lldb_zig.py" });
        if (path.dirname(script)) |d| std.Io.Dir.cwd().createDirPath(ctx.io, d) catch {};
        std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = script, .data = toolchain.lldb_script }) catch {};
        const fwd = try a.dupe(u8, script);
        std.mem.replaceScalar(u8, fwd, '\\', '/');
        try pre_run.append(a, try a.print("command script import \"{s}\"", .{fwd}));
    }
    const break_on = args.break_on orelse "panic";
    // Rust 的 panic：函数断点会跳过序言、落进不执行的内联代码，改在入口处下（-K false 不跳过序言）；Zig 的 panic 不用下：
    // 调试构建里 std.process.abort 发现有调试器就自己 @breakpoint()
    if (lang == .rust and !std.mem.eql(u8, break_on, "none")) try pre_run.append(a, "breakpoint set -r \"rust_panic$\" -K false");

    var target: []const u8 = undefined;
    var config: std.json.ObjectMap = .empty;
    try config.put(a, "type", .{ .string = "lldb" });
    try config.put(a, "preRunCommands", try strArray(a, pre_run.items));
    try config.put(a, "sourceLanguages", if (lang == .rust) try strArray(a, &.{"rust"}) else try strArray(a, &.{}));
    if (args.attach_pid) |pid| {
        target = try a.print("进程 {d}", .{pid});
        try config.put(a, "request", .{ .string = "attach" });
        try config.put(a, "pid", .{ .integer = pid });
    } else {
        const program = if (args.program) |p| blk: {
            const full = try path.resolveAlloc(a, &.{ cwd, p });
            if (!exists(ctx.io, full)) return ctx.fail("找不到程序 {s}", .{p});
            break :blk full;
        } else if (lang == .zig) try zigBuild(ctx, cwd, args.zig orelse "build", &notes) else try cargoBuild(ctx, cwd, args.cargo orelse "build", &notes);
        if (lang == .zig and args.program != null) {
            const pdb = try std.mem.concat(a, u8, &.{ program[0 .. program.len - path.extension(program).len], ".pdb" });
            if (!exists(ctx.io, pdb)) {
                try notes.append(a, try a.print("{s} 旁边没有 .pdb：多半是自带后端编的（Windows 上不写调试信息），断点和变量都不会有。用 LLVM 后端编（-fllvm），或给 zig 让这里编", .{ctx.ws.show(a, program)}));
            } else _ = toolchain.pdb.patchFile(ctx.gpa, ctx.io, pdb) catch |e| try notes.append(a, try a.print("修补 {s} 失败（返回 void 的函数会没有函数名和变量）：{t}", .{ ctx.ws.show(a, pdb), e }));
        }
        target = ctx.ws.show(a, program);
        try config.put(a, "request", .{ .string = "launch" });
        try config.put(a, "program", .{ .string = program });
        try config.put(a, "args", try strArray(a, args.args));
        try config.put(a, "cwd", .{ .string = cwd });
        var env_obj: std.json.ObjectMap = .empty;
        if (args.env) |e| {
            var it = e.map.iterator();
            while (it.next()) |kv| try env_obj.put(a, kv.key_ptr.*, .{ .string = kv.value_ptr.* });
        }
        try config.put(a, "env", .{ .object = env_obj });
        // tty：CodeLLDB 叫我们在终端里起 codelldb-launch，程序跑在它的控制台（我们的伪终端）里
        try config.put(a, "terminal", .{ .string = if (args.tty) "integrated" else "console" });
        try config.put(a, "stopOnEntry", .{ .bool = args.stop_on_entry });
    }
    return launchSession(ctx, args, cwd, lang, target, &.{codelldb}, Value{ .object = config }, &.{}, notes.items);
}

/// Node / TypeScript：js-debug（Node 直接跑 TS，source map 也用）；进程由我们起（runInTerminal），交互程序也能调
fn startNode(ctx: *tool.Ctx, args: StartArgs, cwd: []const u8) ![]const u8 {
    const a = ctx.arena;
    const js = jsDebugServer(a) orelse "";
    if (!exists(ctx.io, js)) return ctx.fail("没装 js-debug（{s}）：用 my-agent-tools 的 scripts/adapters.ps1 装", .{js});
    const fwd = try a.dupe(u8, cwd);
    std.mem.replaceScalar(u8, fwd, '\\', '/');
    var config: std.json.ObjectMap = .empty;
    try config.put(a, "type", .{ .string = "pwa-node" });
    try config.put(a, "name", .{ .string = "mat" });
    try config.put(a, "cwd", .{ .string = cwd });
    try config.put(a, "skipFiles", try strArray(a, &.{"<node_internals>/**"}));
    try config.put(a, "sourceMaps", .{ .bool = true });
    try config.put(a, "outFiles", try strArray(a, &.{ try a.print("{s}/**/*.(m|c|)js", .{fwd}), "!**/node_modules/**" }));
    try config.put(a, "resolveSourceMapLocations", try strArray(a, &.{ try a.print("{s}/**", .{fwd}), "!**/node_modules/**" }));
    var target: []const u8 = "（config 指定）";
    if (args.attach_port) |port| {
        target = try a.print("端口 {d}", .{port});
        try config.put(a, "request", .{ .string = "attach" });
        try config.put(a, "port", .{ .integer = port });
        try config.put(a, "address", .{ .string = "127.0.0.1" });
    } else {
        try config.put(a, "request", .{ .string = "launch" });
        try config.put(a, "args", try strArray(a, args.args));
        var env_obj: std.json.ObjectMap = .empty;
        if (args.env) |e| {
            var it = e.map.iterator();
            while (it.next()) |kv| try env_obj.put(a, kv.key_ptr.*, .{ .string = kv.value_ptr.* });
        }
        try config.put(a, "env", .{ .object = env_obj });
        // 进程由我们起（runInTerminal），标准输入输出都是管道
        try config.put(a, "console", .{ .string = "integratedTerminal" });
        try config.put(a, "stopOnEntry", .{ .bool = args.stop_on_entry });
        if (args.program) |p| {
            const program = try path.resolveAlloc(a, &.{ cwd, p });
            if (!exists(ctx.io, program)) return ctx.fail("找不到程序 {s}", .{p});
            try config.put(a, "program", .{ .string = program });
            target = ctx.ws.show(a, program);
        } else {
            const has_runtime = if (args.config) |c| c == .object and (c.object.get("runtimeArgs") != null or c.object.get("runtimeExecutable") != null) else false;
            if (!has_runtime) return ctx.fail("Node 要给 program（.ts/.js 文件），或者在 config 里给 runtimeExecutable/runtimeArgs", .{});
        }
    }
    const break_on = args.break_on orelse "uncaught";
    const filters: []const []const u8 = if (std.mem.eql(u8, break_on, "none")) &.{} else if (std.mem.eql(u8, break_on, "all")) &.{ "all", "uncaught" } else &.{"uncaught"};
    return launchSession(ctx, args, cwd, .node, target, &.{ "node", js }, Value{ .object = config }, filters, &.{});
}

/// 合并用户的 config、下开始的断点、起会话、等第一次停下
fn launchSession(ctx: *tool.Ctx, args: StartArgs, cwd: []const u8, lang: Lang, target: []const u8, adapter: []const []const u8, config_in: Value, exception_filters: []const []const u8, notes: []const []const u8) ![]const u8 {
    const a = ctx.arena;
    const sessions = ctx.service(Sessions);
    var config = config_in.object;
    if (args.config) |extra| if (extra == .object) {
        var it = extra.object.iterator();
        while (it.next()) |kv| try config.put(a, kv.key_ptr.*, kv.value_ptr.*);
    };
    var files: std.ArrayList(session_mod.FileBps) = .empty;
    for (args.breakpoints) |spec| {
        const b = try toBp(ctx, cwd, spec);
        const fb = for (files.items) |*f| {
            if (std.ascii.eqlIgnoreCase(f.path, b.path)) break f;
        } else blk: {
            try files.append(a, .{ .path = b.path, .list = &.{} });
            break :blk &files.items[files.items.len - 1];
        };
        var list: std.ArrayList(Bp) = .empty;
        for (fb.list) |x| if (x.line != b.bp.line) try list.append(a, x);
        try list.append(a, b.bp);
        fb.list = list.items;
    }

    const id = try a.print("d{d}", .{@atomicRmw(u32, &sessions.next, .Add, 1, .monotonic)});
    var why: []const u8 = "";
    const config_json = try std.json.Stringify.valueAlloc(a, Value{ .object = config }, .{});
    const s = Session.start(ctx.gpa, id, .{ .lang = lang, .target = target, .adapter = adapter, .config = config_json, .exception_filters = exception_filters, .breakpoints = files.items, .tty = args.tty }, &why, a) catch |e| return if (e == error.OutOfMemory) e else ctx.fail("{s}", .{if (why.len > 0) why else @errorName(e)});
    {
        sessions.lock.lockUncancelable(sessions.io);
        defer sessions.lock.unlock(sessions.io);
        try sessions.list.append(ctx.gpa, s);
        _ = s.refs.fetchAdd(1, .acq_rel);
    }
    defer s.release();
    refreshHold(ctx);
    if (args.stdin != null or args.stdin_eof) _ = s.writeStdin(args.stdin orelse "", args.stdin_eof) catch false;
    s.waitChange(0, args.wait_ms);
    refreshHold(ctx);
    var out: std.ArrayList(u8) = .empty;
    for (notes) |n| try out.print(a, "{s}\n", .{n});
    try out.appendSlice(a, try view_mod.view(a, ctx.io, ctx.ws, s, null, args.depth, false));
    return out.items;
}

fn strArray(a: Allocator, items: []const []const u8) !Value {
    var arr: std.json.Array = .init(a);
    for (items) |x| try arr.append(.{ .string = x });
    return .{ .array = arr };
}

fn inferLang(ctx: *tool.Ctx, args: StartArgs, cwd: []const u8) !Lang {
    if (args.lang) |l| {
        if (std.ascii.eqlIgnoreCase(l, "zig")) return .zig;
        if (std.ascii.eqlIgnoreCase(l, "rust") or std.ascii.eqlIgnoreCase(l, "rs") or std.ascii.eqlIgnoreCase(l, "lldb") or std.ascii.eqlIgnoreCase(l, "native")) return .rust;
        for ([_][]const u8{ "node", "ts", "typescript", "js", "javascript" }) |n| if (std.ascii.eqlIgnoreCase(l, n)) return .node;
        return ctx.fail("不认识的 lang：{s}（rust、zig 或 node）", .{l});
    }
    if (args.attach_port != null) return .node;
    if (args.zig != null) return .zig;
    if (args.cargo != null or args.attach_pid != null) return .rust;
    if (args.program) |p| {
        const ext = path.extension(p);
        for ([_][]const u8{ ".ts", ".js", ".mjs", ".cjs", ".mts", ".cts", ".tsx", ".jsx" }) |e| if (std.ascii.eqlIgnoreCase(ext, e)) return .node;
    }
    if (args.config) |c| if (c == .object and (c.object.get("runtimeArgs") != null or c.object.get("runtimeExecutable") != null)) return .node;
    // 本机程序看不出是哪种语言写的：工作目录是 Zig 项目（有 build.zig、没有 Cargo.toml）就当 Zig
    const has_cargo = exists(ctx.io, try path.join(ctx.arena, &.{ cwd, "Cargo.toml" }));
    if (!has_cargo and toolchain.locate.projectRoot(ctx.arena, ctx.io, cwd) != null) return .zig;
    if (has_cargo) return .rust;
    if (args.program != null) return .rust;
    return ctx.fail("看不出要调什么：给 program（.exe），或者 zig / cargo", .{});
}

/// Zig：编出带调试信息的程序。`build <步骤>`：取 --verbose 打印的编译命令用 LLVM 重编（debug_build）；`build-exe` / `test`：直接 LLVM 编
fn zigBuild(ctx: *tool.Ctx, cwd: []const u8, command: []const u8, notes: *std.ArrayList([]const u8)) ![]const u8 {
    const a = ctx.arena;
    const zig = toolchain.locate.zigExe(a, ctx.io, cwd) catch return ctx.fail("找不到 zig", .{});
    const root = toolchain.locate.projectRoot(a, ctx.io, cwd) orelse cwd;
    var words = try procs.splitArgs(a, command);
    if (words.len > 0 and std.mem.eql(u8, words[0], "zig")) words = words[1..];
    if (words.len == 0) return ctx.fail("zig 是空的", .{});
    const t0 = std.Io.Clock.awake.now(ctx.io);
    if (std.mem.eql(u8, words[0], "build")) {
        if (words.len < 2) return ctx.fail("zig 要给构建步骤，比如 \"build build-test-agent\"、\"build test-physics\"（zig build -l 列出步骤）", .{});
        const b = toolchain.debug_build.Build.start(ctx.gpa, zig, root, words[1], words[2..], null) catch |e| return ctx.fail("起不了 zig：{t}", .{e});
        defer b.deinit();
        while (true) {
            switch (b.poll()) {
                .ready => break,
                .failed => return ctx.fail("zig build {s} 失败：\n{s}", .{ words[1], tail(a, b.log, 40) }),
                else => ctx.io.sleep(.fromMilliseconds(100), .awake) catch {},
            }
        }
        try notes.append(a, try a.print("编好了 {s}（{d:.1} 秒，LLVM 重编{s}）", .{ ctx.ws.show(a, b.exe), b.seconds, if (b.log.len > 0) try a.print("；{s}", .{b.log}) else "" }));
        return a.dupe(u8, b.exe);
    }
    if (!std.mem.eql(u8, words[0], "build-exe") and !std.mem.eql(u8, words[0], "test")) return ctx.fail("zig 写 \"build <步骤>\"、\"build-exe x.zig\" 或 \"test x.zig\"", .{});
    // 产物名：--name 给的，否则第一个 .zig 文件名
    var name: []const u8 = "main";
    for (words, 0..) |w, i| {
        if (std.mem.eql(u8, w, "--name") and i + 1 < words.len) {
            name = words[i + 1];
            break;
        }
        if (std.mem.endsWith(u8, w, ".zig")) {
            const base = path.basename(w);
            name = base[0 .. base.len - 4];
        }
    }
    const exe = toolchain.debug_build.outputPath(a, root, name, if (std.mem.eql(u8, words[0], "test")) "-test" else "") catch return ctx.fail("建不了 .zig-cache/ide-debug", .{});
    const argv = try toolchain.debug_build.rebuildArgs(a, zig, words, exe);
    const r = procs.capture(a, ctx.io, argv, cwd) catch |e| return ctx.fail("运行不了 zig：{t}", .{e});
    if (!r.ok) return ctx.fail("zig {s} 失败：\n{s}", .{ command, tail(a, r.stderr, 40) });
    const pdb = try std.mem.concat(a, u8, &.{ exe[0 .. exe.len - 4], ".pdb" });
    _ = toolchain.pdb.patchFile(ctx.gpa, ctx.io, pdb) catch |e| try notes.append(a, try a.print("修补 PDB 失败（返回 void 的函数会没有函数名和变量）：{t}", .{e}));
    const secs = @as(f64, @floatFromInt(t0.untilNow(ctx.io, .awake).nanoseconds)) / std.time.ns_per_s;
    try notes.append(a, try a.print("编好了 {s}（{d:.1} 秒，LLVM）", .{ ctx.ws.show(a, exe), secs }));
    return exe;
}

/// Rust：cargo 编，取 JSON 消息里最后一个可执行文件
fn cargoBuild(ctx: *tool.Ctx, cwd: []const u8, command: []const u8, notes: *std.ArrayList([]const u8)) ![]const u8 {
    const a = ctx.arena;
    var words = try procs.splitArgs(a, command);
    if (words.len > 0 and std.mem.eql(u8, words[0], "cargo")) words = words[1..];
    if (words.len == 0) words = &.{"build"};
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(a, "cargo");
    try argv.appendSlice(a, words);
    try argv.append(a, "--message-format=json");
    if (std.mem.eql(u8, words[0], "test")) try argv.append(a, "--no-run");
    const r = procs.capture(a, ctx.io, argv.items, cwd) catch |e| return ctx.fail("运行不了 cargo：{t}", .{e});
    if (!r.ok) return ctx.fail("cargo {s} 失败：\n{s}", .{ command, tail(a, r.stderr, 40) });
    var exe: ?[]const u8 = null;
    var it = std.mem.splitScalar(u8, r.stdout, '\n');
    while (it.next()) |line| {
        const msg = std.json.parseFromSliceLeaky(Value, a, line, .{}) catch continue;
        if (!std.mem.eql(u8, str(get(msg, "reason")) orelse "", "compiler-artifact")) continue;
        if (str(get(msg, "executable"))) |e| exe = e;
    }
    const found = exe orelse return ctx.fail("cargo {s} 没编出可执行文件", .{command});
    try notes.append(a, try a.print("编好了 {s}", .{ctx.ws.show(a, found)}));
    return found;
}

fn tail(a: Allocator, text: []const u8, n: usize) []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| if (std.mem.trim(u8, l, " \r").len > 0) lines.append(a, std.mem.trimEnd(u8, l, "\r")) catch {};
    return std.mem.join(a, "\n", lines.items[lines.items.len -| n ..]) catch "";
}

fn step(ctx: *tool.Ctx, args: StepArgs) ![]const u8 {
    const a = ctx.arena;
    const s = ctx.service(Sessions).find(args.session) orelse return noSession(ctx, args.session);
    defer s.release();
    const since = s.changeCount();
    const long = args.wait_ms orelse 20_000;
    const short = args.wait_ms orelse 10_000;
    var why: []const u8 = "";
    const act = args.action;
    const command: ?[]const u8 = if (eqlAny(act, &.{ "continue", "c" })) "continue" else if (eqlAny(act, &.{ "next", "over", "step_over", "n" })) "next" else if (eqlAny(act, &.{ "step_in", "in", "s" })) "stepIn" else if (eqlAny(act, &.{ "step_out", "out", "finish" })) "stepOut" else null;
    if (command) |c| {
        s.resumeWith(a, c, args.thread, &why) catch |e| return if (e == error.OutOfMemory) e else ctx.fail("{s}", .{why});
        s.waitChange(since, if (std.mem.eql(u8, c, "continue")) long else short);
    } else if (std.mem.eql(u8, act, "pause")) {
        s.pause(a, &why) catch |e| return if (e == error.OutOfMemory) e else ctx.fail("{s}", .{why});
        s.waitChange(since, short);
    } else if (std.mem.eql(u8, act, "run_to")) {
        const p = args.path orelse return ctx.fail("run_to 要给 path 和 line", .{});
        const line = args.line orelse return ctx.fail("run_to 要给 path 和 line", .{});
        const b = try toBp(ctx, ctx.ws.root, .{ .path = p, .line = line });
        var list: std.ArrayList(Bp) = .empty;
        for (try s.breakpointList(a)) |fb| if (std.ascii.eqlIgnoreCase(fb.path, b.path)) try list.appendSlice(a, fb.list);
        const had = for (list.items) |x| {
            if (x.line == line) break true;
        } else false;
        if (!had) {
            var temp = b.bp;
            temp.temp = true;
            try list.append(a, temp);
            s.updateBreakpoints(a, b.path, list.items) catch {};
        }
        s.resumeWith(a, "continue", args.thread, &why) catch |e| return if (e == error.OutOfMemory) e else ctx.fail("{s}", .{why});
        s.waitChange(since, long);
        if (!had and s.alive()) {
            var kept: std.ArrayList(Bp) = .empty;
            for (list.items) |x| if (!x.temp) try kept.append(a, x);
            s.updateBreakpoints(a, b.path, kept.items) catch {};
        }
    } else return ctx.fail("不认识的 action：{s}（continue、next、step_in、step_out、pause、run_to）", .{act});
    refreshHold(ctx);
    return view_mod.view(a, ctx.io, ctx.ws, s, null, args.depth, false);
}

fn eqlAny(x: []const u8, names: []const []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, x, n)) return true;
    return false;
}

fn input(ctx: *tool.Ctx, args: InputArgs) ![]const u8 {
    const a = ctx.arena;
    const s = ctx.service(Sessions).find(args.session) orelse return noSession(ctx, args.session);
    defer s.release();
    if (!s.alive()) return ctx.fail("会话 {s} 已经结束", .{s.id});
    if (args.text.len == 0 and !args.eof and args.keys.len == 0) return ctx.fail("text、keys、eof 都没给", .{});
    const text = if (args.newline and args.text.len > 0 and !std.mem.endsWith(u8, args.text, "\n")) try std.mem.concat(a, u8, &.{ args.text, "\n" }) else args.text;
    const since = s.changeCount();
    const connected = s.writeStdin(text, false) catch return ctx.fail("程序的标准输入已经关了", .{});
    if (args.keys.len > 0) s.press(a, args.keys) catch |e| return if (e == error.UnknownKey) ctx.fail("不认识的按键（Enter、Tab、Esc、Backspace、Space、Up/Down/Left/Right、Home/End、PageUp/PageDown、Delete、F1–F12、Ctrl+X、Alt+X）", .{}) else ctx.fail("写不进程序的标准输入（程序可能已经结束）", .{});
    if (args.eof) _ = s.writeStdin("", true) catch {};
    s.waitChange(since, args.wait_ms);
    refreshHold(ctx);
    const shown = try view_mod.view(a, ctx.io, ctx.ws, s, null, args.depth, false);
    return if (connected) shown else std.mem.concat(a, u8, &.{ "（程序还没起来，输入先攒着，起来后补写）\n", shown });
}

fn viewTool(ctx: *tool.Ctx, args: ViewArgs) ![]const u8 {
    const a = ctx.arena;
    const sessions = ctx.service(Sessions);
    const s = sessions.find(args.session) orelse return if (args.session == null) "没有调试会话。" else noSession(ctx, args.session);
    defer s.release();
    if (args.wait_ms) |ms| if (s.snapshot().state != .stopped) s.waitChange(s.changeCount(), ms);
    refreshHold(ctx);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, try view_mod.view(a, ctx.io, ctx.ws, s, args.frame, args.depth, args.all_scopes));
    const all = sessions.summary(a, false);
    if (all.len > 1) {
        try out.appendSlice(a, "\n── 所有会话\n");
        for (all) |l| try out.print(a, "{s}\n", .{l});
    }
    return out.items;
}

fn eval(ctx: *tool.Ctx, args: EvalArgs) ![]const u8 {
    const a = ctx.arena;
    const s = ctx.service(Sessions).find(args.session) orelse return noSession(ctx, args.session);
    defer s.release();
    const snap = s.snapshot();
    if (snap.state != .stopped) return ctx.fail("程序没停着，不能求值：先停在断点或 pause", .{});
    const frames = view_mod.stack(a, s, snap.stop.thread) catch |e| return ctx.fail("取不到调用栈：{t}", .{e});
    if (frames.len == 0) return ctx.fail("没有调用栈", .{});
    const index = args.frame orelse view_mod.firstUserFrame(a, frames);
    if (index >= frames.len) return ctx.fail("没有第 {d} 帧（共 {d} 帧）", .{ index, frames.len });
    const frame = frames[index];
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "在 #{d} {s} 求值\n", .{ index, view_mod.frameName(frame) });
    // CodeLLDB 在 Windows 上求值不存在的名字会直接崩掉：先对一遍当前帧的变量名。repl 是 LLDB 命令，不查
    const context = args.context orelse if (s.lang.native()) "watch" else "repl";
    const check_names = s.lang.native() and !std.mem.eql(u8, context, "repl");
    const known = if (check_names) try frameNames(a, s, frame) else &.{};
    for (args.expressions) |expr| {
        if (check_names) if (unknownName(expr, known)) |missing| {
            var shown: std.ArrayList([]const u8) = .empty;
            for (known) |k| if (shown.items.len < 30 and !std.mem.startsWith(u8, k, "::")) try shown.append(a, k);
            try out.print(a, "{s} → 当前帧没有 `{s}`（有：{s}）\n", .{ expr, missing, try std.mem.join(a, "、", shown.items) });
            continue;
        };
        var why: []const u8 = "";
        var result = s.request(a, "evaluate", .{ .expression = expr, .frameId = get(frame, "id"), .context = context }, session_mod.request_ms, &why, a);
        // CodeLLDB 的简单表达式不能透过引用取字段，原生 LLDB 表达式不能下标：简单的不行就换原生的再试
        const failed = if (result) |_| false else |e| e == error.RequestFailed;
        if (failed and s.lang.native() and std.mem.eql(u8, context, "watch") and !std.mem.startsWith(u8, std.mem.trimStart(u8, expr, " "), "/")) {
            var why2: []const u8 = "";
            const second = s.request(a, "evaluate", .{ .expression = try a.print("/nat {s}", .{expr}), .frameId = get(frame, "id"), .context = context }, session_mod.request_ms, &why2, a);
            if (second) |v| {
                result = v;
            } else |_| {}
        }
        if (result) |body| {
            const value = str(get(body, "result")) orelse "";
            const ty = if (s.lang.native()) str(get(body, "type")) orelse "" else "";
            if (ty.len > 0) try out.print(a, "{s}: {s} = {s}\n", .{ expr, ty, view_mod.oneLine(a, value, 400) }) else try out.print(a, "{s} = {s}\n", .{ expr, view_mod.oneLine(a, value, 400) });
            const ref: i64 = if (get(body, "variablesReference") == .integer) get(body, "variablesReference").integer else 0;
            if (ref > 0 and args.depth > 0 and !std.mem.startsWith(u8, value, "\"") and !std.mem.startsWith(u8, value, "'")) {
                var budget: i32 = 300;
                view_mod.vars(a, s, ref, args.depth - 1, 1, &out, &budget);
            }
        } else |_| {
            const msg = if (std.mem.startsWith(u8, why, "evaluate 失败：")) why["evaluate 失败：".len..] else why;
            var lines: std.ArrayList([]const u8) = .empty;
            // JS 的报错带调用栈、LLDB 的带一段代码框：本机的留几行，JS 只留第一行
            const keep: usize = if (s.lang.native()) 6 else 1;
            var it = std.mem.splitScalar(u8, msg, '\n');
            while (it.next()) |l| if (lines.items.len < keep and std.mem.trim(u8, l, " \r").len > 0) try lines.append(a, l);
            try out.print(a, "{s} → 出错：{s}\n", .{ expr, try std.mem.join(a, "\n    ", lines.items) });
        }
    }
    const o = try s.takeOutput(a, 40);
    try view_mod.pushOutput(a, &out, o.lines, o.skipped);
    return out.items;
}

/// 帧里看得见的名字：各作用域（局部、静态）的变量名
fn frameNames(a: Allocator, s: *Session, frame: Value) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var why: []const u8 = "";
    const body = s.request(a, "scopes", .{ .frameId = get(frame, "id") }, session_mod.request_ms, &why, a) catch return names.items;
    const scopes = if (get(body, "scopes") == .array) get(body, "scopes").array.items else &.{};
    for (scopes) |scope| {
        if (std.ascii.startsWithIgnoreCase(str(get(scope, "name")) orelse "", "register")) continue;
        const vb = s.request(a, "variables", .{ .variablesReference = get(scope, "variablesReference") }, session_mod.request_ms, &why, a) catch continue;
        const list = if (get(vb, "variables") == .array) get(vb, "variables").array.items else continue;
        for (list) |v| if (str(get(v, "name"))) |n| try names.append(a, n);
    }
    return names.items;
}

/// 表达式里第一个当前帧没有的名字（`/nat`、`/py` 前缀不查；成员 `.x`、路径 `a::b`、调用、关键字、数字跳过）
fn unknownName(expr: []const u8, known: []const []const u8) ?[]const u8 {
    const e = std.mem.trim(u8, expr, " \t");
    if (std.mem.startsWith(u8, e, "/") or known.len == 0) return null;
    const keywords = [_][]const u8{ "as", "true", "false", "self", "Self", "mut", "const", "sizeof", "nullptr", "null", "undefined", "i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64", "i128", "u128", "isize", "usize", "f32", "f64", "bool", "char", "int", "unsigned", "long", "short", "float", "double", "void" };
    var i: usize = 0;
    var in_str = false;
    while (i < e.len) {
        const c = e[i];
        if (c == '"' or c == '\'') {
            in_str = !in_str;
            i += 1;
            continue;
        }
        if (in_str) {
            i += 1;
            continue;
        }
        if (std.ascii.isAlphabetic(c) or c == '_' or c >= 0x80) {
            const s0 = i;
            while (i < e.len and (std.ascii.isAlphanumeric(e[i]) or e[i] == '_' or e[i] >= 0x80)) i += 1;
            const word = e[s0..i];
            var b = s0;
            while (b > 0 and e[b - 1] == ' ') b -= 1;
            var f = i;
            while (f < e.len and e[f] == ' ') f += 1;
            const member = (b > 0 and e[b - 1] == '.') or (s0 >= 2 and e[s0 - 1] == '>' and e[s0 - 2] == '-');
            const path_part = (s0 >= 2 and e[s0 - 1] == ':' and e[s0 - 2] == ':') or (i + 1 < e.len and e[i] == ':' and e[i + 1] == ':');
            const call = f < e.len and e[f] == '(';
            var is_known = false;
            for (keywords) |k| if (std.mem.eql(u8, k, word)) {
                is_known = true;
            };
            for (known) |k| if (std.mem.eql(u8, k, word) or (std.mem.endsWith(u8, k, word) and k.len > word.len + 1 and std.mem.endsWith(u8, k[0 .. k.len - word.len], "::"))) {
                is_known = true;
            };
            if (!member and !path_part and !call and !is_known) return word;
        } else if (std.ascii.isDigit(c)) {
            while (i < e.len and (std.ascii.isAlphanumeric(e[i]) or e[i] == '_' or e[i] == '.')) i += 1;
        } else i += 1;
    }
    return null;
}

fn breakpoints(ctx: *tool.Ctx, args: BreakpointsArgs) ![]const u8 {
    const a = ctx.arena;
    const s = ctx.service(Sessions).find(args.session) orelse return noSession(ctx, args.session);
    defer s.release();
    if (!s.alive()) return ctx.fail("会话 {s} 已经结束：断点在下次 debug_start 时一起给", .{s.id});
    var changed: std.ArrayList(session_mod.FileBps) = .empty;
    const current = try s.breakpointList(a);
    const entry = struct {
        fn f(al: Allocator, list: *std.ArrayList(session_mod.FileBps), cur: []const session_mod.FileBps, p: []const u8) !*session_mod.FileBps {
            for (list.items) |*x| if (std.ascii.eqlIgnoreCase(x.path, p)) return x;
            var start_list: []const Bp = &.{};
            for (cur) |x| if (std.ascii.eqlIgnoreCase(x.path, p)) {
                start_list = x.list;
            };
            try list.append(al, .{ .path = p, .list = start_list });
            return &list.items[list.items.len - 1];
        }
    }.f;
    // 先删后加：同一次里“清掉这个文件的、再下一个新的”要留下新的
    for (args.remove) |spec| {
        const p = try path.resolveAlloc(a, &.{ ctx.ws.root, spec.path });
        const fb = try entry(a, &changed, current, p);
        var kept: std.ArrayList(Bp) = .empty;
        if (spec.line) |line| for (fb.list) |x| if (x.line != line) try kept.append(a, x);
        fb.list = kept.items;
    }
    for (args.set) |spec| {
        const b = try toBp(ctx, ctx.ws.root, spec);
        const fb = try entry(a, &changed, current, b.path);
        var list: std.ArrayList(Bp) = .empty;
        for (fb.list) |x| if (x.line != b.bp.line) try list.append(a, x);
        try list.append(a, b.bp);
        fb.list = list.items;
    }
    for (changed.items) |fb| {
        const sorted = try a.dupe(Bp, fb.list);
        std.mem.sort(Bp, sorted, {}, struct {
            fn lt(_: void, x: Bp, y: Bp) bool {
                return x.line < y.line;
            }
        }.lt);
        s.updateBreakpoints(a, fb.path, sorted) catch |e| return ctx.fail("下断点失败：{t}", .{e});
    }
    ctx.io.sleep(.fromMilliseconds(300), .awake) catch {};
    return bpList(ctx, s);
}

fn bpList(ctx: *tool.Ctx, s: *Session) ![]const u8 {
    const a = ctx.arena;
    const all = try s.breakpointList(a);
    var out: std.ArrayList(u8) = .empty;
    var any = false;
    for (all) |fb| {
        for (fb.list) |b| try bpLine(ctx, s, &out, &any, fb.path, b);
    }
    if (!any) return a.print("会话 {s}：没有断点\n", .{s.id});
    return out.items;
}

fn bpLine(ctx: *tool.Ctx, s: *Session, out: *std.ArrayList(u8), any: *bool, file: []const u8, b: Bp) !void {
    const a = ctx.arena;
    {
        if (b.temp) return;
        if (!any.*) try out.print(a, "会话 {s} 的断点：\n", .{s.id});
        any.* = true;
        const st = s.statusOf(file, b.line);
        const state = if (st.verified) (if (st.actual_line != null and st.actual_line.? != b.line) try a.print("✓ 实际在第 {d} 行", .{st.actual_line.?}) else "✓") else if (st.message) |m| try a.print("… 还没生效（{s}）", .{m}) else "… 还没生效";
        try out.print(a, "  {s}:{d} {s}", .{ ctx.ws.show(a, file), b.line, state });
        if (b.condition) |c| try out.print(a, " 条件 {s}", .{c});
        if (b.hit) |h| try out.print(a, " 次数 {s}", .{h});
        if (b.log) |l| try out.print(a, " 日志 {s}", .{l});
        try out.append(a, '\n');
    }
}

fn stop(ctx: *tool.Ctx, args: StopArgs) ![]const u8 {
    const a = ctx.arena;
    const sessions = ctx.service(Sessions);
    var targets: std.ArrayList(*Session) = .empty;
    if (args.all) {
        sessions.lock.lockUncancelable(sessions.io);
        for (sessions.list.items) |x| {
            _ = x.refs.fetchAdd(1, .acq_rel);
            targets.append(a, x) catch {};
        }
        sessions.lock.unlock(sessions.io);
        if (targets.items.len == 0) return "没有调试会话。";
    } else try targets.append(a, sessions.find(args.session) orelse return noSession(ctx, args.session));
    var out: std.ArrayList(u8) = .empty;
    for (targets.items) |s| {
        s.end();
        // 让最后的输出和退出码进来
        s.waitChange(s.changeCount(), 1000);
        const snap = s.snapshot();
        try out.print(a, "结束了 {s}（{s} {s}）", .{ s.id, s.lang.name(), s.target });
        if (snap.exit_code) |c| try out.print(a, "，退出码 {d}", .{c});
        try out.append(a, '\n');
        const o = try s.takeOutput(a, 20);
        try view_mod.pushOutput(a, &out, o.lines, o.skipped);
        sessions.remove(s);
        s.release();
    }
    refreshHold(ctx);
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "求值前查名字：成员、路径、调用、关键字、数字不算" {
    const known = [_][]const u8{ "list", "n", "core::x" };
    try testing.expectEqual(@as(?[]const u8, null), unknownName("list.items[n] + 1", &known));
    try testing.expectEqual(@as(?[]const u8, null), unknownName("x", &known));
    try testing.expectEqualStrings("missing", unknownName("n * missing", &known).?);
    try testing.expectEqual(@as(?[]const u8, null), unknownName("/nat whatever", &known));
    try testing.expectEqual(@as(?[]const u8, null), unknownName("std::mem(n)", &known));
}

test "debug_*：Node 程序停在断点、看变量、求值、输入、结束（真起 js-debug）" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    if (!exists(testing.io, jsDebugServer(ctx.arena) orelse "")) return error.SkipZigTest;
    try f.write("app.js", "const x = 6 * 7;\nconsole.log('value', x);\nprocess.stdin.once('data', (d) => { console.log('got', String(d).trim()); process.exit(0); });\n");
    const out = start(ctx, .{ .program = "app.js", .breakpoints = &.{.{ .path = "app.js", .line = 2 }} }) catch |e| {
        std.debug.print("{s}\n", .{ctx.message});
        return e;
    };
    defer _ = stop(ctx, .{ .all = true }) catch {};
    errdefer std.debug.print("{s}\n", .{out});
    try testing.expect(std.mem.find(u8, out, "停住了（断点）") != null);
    try testing.expect(std.mem.find(u8, out, "x = 42") != null);
    const ev = try eval(ctx, .{ .expressions = &.{"x + 1"} });
    errdefer std.debug.print("EVAL {s}\n", .{ev});
    try testing.expect(std.mem.find(u8, ev, "x + 1 = 43") != null);
    const running = try step(ctx, .{ .action = "continue", .wait_ms = 1500 });
    errdefer std.debug.print("RUN {s}\n", .{running});
    try testing.expect(std.mem.find(u8, running, "value 42") != null);
    const done = try input(ctx, .{ .text = "hi", .wait_ms = 5000 });
    errdefer std.debug.print("DONE {s}\n", .{done});
    try testing.expect(std.mem.find(u8, done, "got hi") != null);
}

test "debug_*：tty 模式，Node 程序跑在伪终端里（isTTY、看屏幕、输入）" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    if (!exists(testing.io, jsDebugServer(ctx.arena) orelse "")) return error.SkipZigTest;
    try f.write("tty.js", "console.log('tty', process.stdout.isTTY === true);\nprocess.stdin.once('data', (d) => { console.log('got', String(d).trim()); process.exit(0); });\n");
    const out = start(ctx, .{ .program = "tty.js", .tty = true, .wait_ms = 4000 }) catch |e| {
        std.debug.print("{s}\n", .{ctx.message});
        return e;
    };
    defer _ = stop(ctx, .{ .all = true }) catch {};
    errdefer std.debug.print("{s}\n", .{out});
    try testing.expect(std.mem.find(u8, out, "程序的终端") != null);
    try testing.expect(std.mem.find(u8, out, "tty true") != null);
    const done = try input(ctx, .{ .text = "hi", .wait_ms = 5000 });
    errdefer std.debug.print("DONE {s}\n", .{done});
    try testing.expect(std.mem.find(u8, done, "got hi") != null);
}

test "debug_*：tty 模式，Zig 程序经 CodeLLDB 的 codelldb-launch 跑在伪终端里" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    if (!exists(testing.io, codelldbExe(ctx.arena) orelse "")) return error.SkipZigTest;
    try f.write("hello.zig", "const std = @import(\"std\");\npub fn main(init: std.process.Init) !void {\n    try std.Io.File.stdout().writeStreamingAll(init.io, if (try std.Io.File.stdout().isTty(init.io)) \"term-yes\\n\" else \"term-no\\n\");\n}\n");
    const out = start(ctx, .{ .zig = "build-exe hello.zig", .lang = "zig", .tty = true }) catch |e| {
        std.debug.print("{s}\n", .{ctx.message});
        return e;
    };
    defer _ = stop(ctx, .{ .all = true }) catch {};
    errdefer std.debug.print("{s}\n", .{out});
    try testing.expect(std.mem.find(u8, out, "term-yes") != null);
}

test "debug_*：Zig 程序停在断点、看变量、求值、单步、结束（真起 CodeLLDB）" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    if (!exists(testing.io, codelldbExe(ctx.arena) orelse "")) return error.SkipZigTest;
    try f.write("main.zig", "const std = @import(\"std\");\npub fn main() void {\n    var total: u32 = 0;\n    for (0..5) |i| total += @intCast(i);\n    std.debug.print(\"total {d}\\n\", .{total});\n}\n");
    const out = start(ctx, .{ .zig = "build-exe main.zig", .lang = "zig", .breakpoints = &.{.{ .path = "main.zig", .line = 5 }} }) catch |e| {
        std.debug.print("{s}\n", .{ctx.message});
        return e;
    };
    defer _ = stop(ctx, .{ .all = true }) catch {};
    errdefer std.debug.print("{s}\n", .{out});
    try testing.expect(std.mem.find(u8, out, "停住了（断点）") != null);
    try testing.expect(std.mem.find(u8, out, "→     5│") != null);
    try testing.expect(std.mem.find(u8, out, "total") != null);
    const ev = try eval(ctx, .{ .expressions = &.{ "total", "nope" } });
    errdefer std.debug.print("EVAL {s}\n", .{ev});
    try testing.expect(std.mem.find(u8, ev, "total") != null and std.mem.find(u8, ev, "10") != null);
    try testing.expect(std.mem.find(u8, ev, "当前帧没有 `nope`") != null);
    const done = try step(ctx, .{ .action = "continue" });
    errdefer std.debug.print("DONE {s}\n", .{done});
    try testing.expect(std.mem.find(u8, done, "已结束") != null);
    try testing.expect(std.mem.find(u8, done, "total 10") != null);
}
