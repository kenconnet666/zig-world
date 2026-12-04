//! term_*：交互终端（同 Rust 版 mat 的 shell/term）。在伪终端里跑要交互的命令（npm init、确认提示、向导、登录、REPL、TUI），
//! 看屏幕、打字、按键；自带的 Bash / PowerShell 工具碰到要交互的命令只会卡住，这里程序以为自己在真终端里。
//! 每次启动、输入之后都等到：程序退出、屏幕上出现 `until`、或者输出停下来一会儿，然后给出屏幕快照（和滚出屏幕的新行）。
//! 终端会话开着时工具不热升级（报给启动器的 hold）。伪终端和屏幕模拟在 term 包（src/plugins/term）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("../tool.zig");
const regex = @import("../files/regex.zig");
const pwsh = @import("pwsh.zig");
const Holds = @import("../launch.zig").Holds;
const term = @import("term");

// ───────────── 会话表 ─────────────

const Term = struct {
    id: []const u8,
    command: []const u8,
    started: std.Io.Timestamp,
    pty: *term.Pty,
    /// 会话表一份，正在用它的调用各一份；减到 0 时释放
    refs: std.atomic.Value(u32) = .init(1),

    fn release(t: *Term, gpa: Allocator) void {
        if (t.refs.fetchSub(1, .acq_rel) != 1) return;
        t.pty.deinit();
        gpa.free(t.id);
        gpa.free(t.command);
        gpa.destroy(t);
    }

    fn status(t: *Term, a: Allocator) []const u8 {
        return if (t.pty.exitCode()) |code| a.print("已退出，退出码 {d}", .{code}) catch "已退出" else a.print("运行中（进程 {d}）", .{t.pty.pid}) catch "运行中";
    }
};

/// 终端会话们（共享服务）
pub const Terms = struct {
    gpa: Allocator,
    io: std.Io,
    lock: std.Io.Mutex = .init,
    list: std.ArrayList(*Term) = .empty,
    next: u32 = 1,

    pub fn init(gpa: Allocator, io: std.Io) Terms {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(s: *Terms) void {
        for (s.list.items) |t| t.release(s.gpa);
        s.list.deinit(s.gpa);
    }

    /// 按名字找（null 是最新的一个）；拿到的要 release
    fn find(s: *Terms, id: ?[]const u8) ?*Term {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        const t = if (id) |name| for (s.list.items) |t| {
            if (std.mem.eql(u8, t.id, name)) break t;
        } else null else s.list.last();
        if (t) |found| _ = found.refs.fetchAdd(1, .acq_rel);
        return t;
    }

    fn remove(s: *Terms, t: *Term) void {
        s.lock.lockUncancelable(s.io);
        const idx = std.mem.findScalar(*Term, s.list.items, t);
        if (idx) |i| _ = s.list.orderedRemove(i);
        s.lock.unlock(s.io);
        if (idx != null) t.release(s.gpa);
    }

    /// 结束了的旧终端清掉
    fn sweep(s: *Terms) void {
        s.lock.lockUncancelable(s.io);
        var dead: std.ArrayList(*Term) = .empty;
        defer dead.deinit(s.gpa);
        var i: usize = 0;
        while (i < s.list.items.len) {
            const t = s.list.items[i];
            if (t.pty.exitCode() != null) {
                dead.append(s.gpa, s.list.orderedRemove(i)) catch {};
            } else i += 1;
        }
        s.lock.unlock(s.io);
        for (dead.items) |t| t.release(s.gpa);
    }

    /// 一行一个：给 mat_info 和启动器的 hold
    pub fn summary(s: *Terms, a: Allocator, only_running: bool) []const []const u8 {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        var out: std.ArrayList([]const u8) = .empty;
        for (s.list.items) |t| {
            if (only_running and t.pty.exitCode() != null) continue;
            const secs = @divTrunc(t.started.untilNow(s.io, .awake).nanoseconds, std.time.ns_per_s);
            out.append(a, a.print("终端 {s}：{s}，{s}，已开 {d} 秒", .{ t.id, t.command, t.status(a), secs }) catch continue) catch {};
        }
        return out.items;
    }
};

/// 有终端开着就别换版
fn refreshHold(ctx: *tool.Ctx) void {
    const h = ctx.services.peek(Holds) orelse return;
    Holds.set(h, "term", ctx.service(Terms).summary(ctx.arena, true));
}

// ───────────── 参数 ─────────────

const wait_docs = .{
    .until = "Wait until this regex matches the screen, e.g. \"> $\", \"\\\\? $\", \"package name:\". Multi-line (^ and $ match at each line); the cursor line keeps its spaces up to the cursor, so prompts ending in a space match. Without it: until output has been quiet for quiet_ms.",
    .quiet_ms = "Quiet time that counts as \"done\", ms. Default 600 (raise it for slow programs).",
    .wait_ms = "Max wait, ms. Default 10000 for term_start, 5000 otherwise.",
};

pub const StartArgs = struct {
    command: []const u8,
    shell: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    env: ?std.json.ArrayHashMap([]const u8) = null,
    cols: u16 = 120,
    rows: u16 = 30,
    name: ?[]const u8 = null,
    until: ?[]const u8 = null,
    quiet_ms: u64 = 600,
    wait_ms: ?u64 = null,

    pub const docs = .{
        .command = "Command line to run, e.g. \"npm init\", \"pnpm create vite\", \"python\", \"git rebase -i HEAD~3\", \"pwsh\" (an interactive shell).",
        .shell = "How to run `command`: \"pwsh\" (default, PowerShell syntax), \"cmd\", or \"none\" (split into program and arguments, no shell).",
        .cwd = "Working directory. Default: project root.",
        .env = "Extra environment variables.",
        .cols = "Terminal width. Default 120.",
        .rows = "Terminal height. Default 30.",
        .name = "Name for the session (default t1, t2, …).",
        .until = wait_docs.until,
        .quiet_ms = wait_docs.quiet_ms,
        .wait_ms = wait_docs.wait_ms,
    };
};

pub const SendArgs = struct {
    session: ?[]const u8 = null,
    text: ?[]const u8 = null,
    keys: []const []const u8 = &.{},
    cols: ?u16 = null,
    rows: ?u16 = null,
    until: ?[]const u8 = null,
    quiet_ms: u64 = 600,
    wait_ms: ?u64 = null,

    pub const docs = .{
        .session = "Session id. Default: the latest.",
        .text = "Text to type (\\n is Enter). Sent before `keys`.",
        .keys = "Keys to press after the text, e.g. [\"Enter\"], [\"Down\", \"Down\", \"Space\", \"Enter\"], [\"Ctrl+C\"], [\"Esc\", \":wq\", \"Enter\"]. Names: Enter, Tab, Shift+Tab, Esc, Backspace, Space, Up/Down/Left/Right, Home/End, PageUp/PageDown, Insert/Delete, F1–F12, Ctrl+X, Alt+X; a single character is typed as is.",
        .cols = "Resize the terminal first: width.",
        .rows = "Resize the terminal first: height.",
        .until = wait_docs.until,
        .quiet_ms = wait_docs.quiet_ms,
        .wait_ms = wait_docs.wait_ms,
    };
};

pub const ViewArgs = struct {
    session: ?[]const u8 = null,
    until: ?[]const u8 = null,
    quiet_ms: u64 = 600,
    wait_ms: ?u64 = null,

    pub const docs = .{
        .session = "Session id. Default: the latest.",
        .until = wait_docs.until,
        .quiet_ms = wait_docs.quiet_ms,
        .wait_ms = "Max wait, ms. Without `until` or `wait_ms` the screen is shown at once.",
    };
};

pub const StopArgs = struct {
    session: ?[]const u8 = null,
    all: bool = false,

    pub const docs = .{
        .session = "Session id. Default: the latest.",
        .all = "End every terminal session.",
    };
};

pub const start_definition = tool.define(.{
    .name = "term_start",
    .title = "开终端",
    .description = "Run a command in a pseudo terminal (ConPTY) for programs that wait for input — prompts, wizards, y/n confirmations, logins, REPLs, TUIs — then wait (until a regex shows on screen, output goes quiet, or the program exits) and return a screen snapshot. Continue with term_send; end with term_stop.",
    .destructive = true,
}, StartArgs, start);

pub const send_definition = tool.define(.{
    .name = "term_send",
    .title = "终端输入",
    .description = "Type text and/or press keys in a terminal session (and optionally resize it), wait like term_start, and return the new screen.",
    .destructive = true,
}, SendArgs, send);

pub const view_definition = tool.define(.{
    .name = "term_view",
    .title = "看终端",
    .description = "Show a terminal session's screen (optionally waiting for `until` or `wait_ms`) and list all sessions.",
    .read_only = true,
}, ViewArgs, view);

pub const stop_definition = tool.define(.{
    .name = "term_stop",
    .title = "关终端",
    .description = "End a terminal session (the program and its child processes), or all of them.",
    .destructive = true,
}, StopArgs, stop);

// ───────────── 工具 ─────────────

const Wait = struct { until: ?[]const u8, quiet_ms: u64, wait_ms: ?u64 };

/// 正则判断屏幕文字（给 Pty.wait 的 Matcher）
const RegexMatcher = struct {
    re: regex.Regex,
    vm: regex.Vm,

    fn f(p: *const anyopaque, text: []const u8) bool {
        const m: *RegexMatcher = @ptrCast(@alignCast(@constCast(p)));
        return m.re.isMatch(&m.vm, text);
    }
};

fn doWait(ctx: *tool.Ctx, t: *Term, w: Wait, fresh: bool, default_max: u64) !term.pty.WaitResult {
    var m: RegexMatcher = undefined;
    var matcher: ?term.pty.Matcher = null;
    if (w.until) |u| {
        m.re = regex.Regex.compile(ctx.gpa, u, .{ .multi_line = true }, null) catch return ctx.fail("until 不是合法的正则：{s}", .{u});
        m.vm = regex.Vm.init(ctx.gpa, &m.re) catch {
            m.re.deinit();
            return error.OutOfMemory;
        };
        matcher = .{ .ctx = &m, .f = RegexMatcher.f };
    }
    defer if (matcher != null) {
        m.vm.deinit();
        m.re.deinit();
    };
    return t.pty.wait(matcher, fresh, w.quiet_ms, w.wait_ms orelse default_max);
}

fn start(ctx: *tool.Ctx, args: StartArgs) ![]const u8 {
    const a = ctx.arena;
    const terms = ctx.service(Terms);
    terms.sweep();
    const id = if (args.name) |n| n else try a.print("t{d}", .{@atomicRmw(u32, &terms.next, .Add, 1, .monotonic)});
    if (terms.find(id)) |old| {
        old.release(ctx.gpa);
        return ctx.fail("已经有终端 {s}：换个 name，或者先 term_stop", .{id});
    }
    const shell = args.shell orelse "pwsh";
    var cmd: term.pty.Command = .{ .argv = &.{}, .cols = args.cols, .rows = args.rows, .cwd = if (args.cwd) |c| try ctx.ws.resolve(a, c) else ctx.ws.root };
    if (std.mem.eql(u8, shell, "pwsh") or std.mem.eql(u8, shell, "powershell")) {
        cmd.argv = try a.dupe([]const u8, &.{ ctx.service(pwsh.Shells).shellExe(), "-NoLogo", "-NoProfile", "-Command", args.command });
    } else if (std.mem.eql(u8, shell, "cmd")) {
        // cmd 不按 argv 的规矩拆引号：命令原样放进 /s /c "…"
        cmd.argv = &.{"cmd.exe"};
        cmd.raw_cmdline = try a.print("cmd.exe /d /s /c \"{s}\"", .{args.command});
    } else if (std.mem.eql(u8, shell, "none")) {
        cmd.argv = splitWords(a, args.command) catch return ctx.fail("command 里的双引号没配对", .{});
        if (cmd.argv.len == 0) return ctx.fail("command 是空的", .{});
    } else return ctx.fail("不认识的 shell：{s}（pwsh、cmd、none）", .{shell});
    if (args.env) |env| {
        var list: std.ArrayList(term.pty.EnvVar) = .empty;
        var it = env.map.iterator();
        while (it.next()) |e| try list.append(a, .{ .name = e.key_ptr.*, .value = e.value_ptr.* });
        cmd.env = list.items;
    }
    const p = term.Pty.spawn(ctx.gpa, cmd) catch |e| return ctx.fail("起不来 {s}：{t}", .{ args.command, e });
    const t = try ctx.gpa.create(Term);
    t.* = .{ .id = try ctx.gpa.dupe(u8, id), .command = try ctx.gpa.dupe(u8, args.command), .started = std.Io.Clock.awake.now(ctx.io), .pty = p };
    {
        terms.lock.lockUncancelable(terms.io);
        defer terms.lock.unlock(terms.io);
        try terms.list.append(ctx.gpa, t);
        _ = t.refs.fetchAdd(1, .acq_rel);
    }
    defer t.release(ctx.gpa);
    refreshHold(ctx);
    const waited = try doWait(ctx, t, .{ .until = args.until, .quiet_ms = args.quiet_ms, .wait_ms = args.wait_ms }, true, 10_000);
    refreshHold(ctx);
    return render(ctx, t, waited);
}

fn send(ctx: *tool.Ctx, args: SendArgs) ![]const u8 {
    const a = ctx.arena;
    const terms = ctx.service(Terms);
    const t = terms.find(args.session) orelse return noTerm(ctx, args.session);
    defer t.release(ctx.gpa);
    if (t.pty.exitCode() != null) return ctx.fail("终端 {s} 里的程序已经退出：{s}", .{ t.id, t.status(a) });
    if (args.cols != null or args.rows != null) {
        const size = t.pty.size();
        t.pty.resize(args.cols orelse size.cols, args.rows orelse size.rows) catch |e| return ctx.fail("改不了终端大小：{t}", .{e});
    }
    var bytes: std.ArrayList(u8) = .empty;
    if (args.text) |text| try bytes.appendSlice(a, try term.keys.text(a, text));
    const app_cursor = t.pty.appCursor();
    for (args.keys) |k| try bytes.appendSlice(a, term.keys.bytes(a, k, app_cursor) catch |e| switch (e) {
        error.UnknownKey => return ctx.fail("不认识的按键：{s}（Enter、Tab、Esc、Backspace、Space、Up/Down/Left/Right、Home/End、PageUp/PageDown、Delete、F1–F12、Ctrl+X、Alt+X）", .{k}),
        else => |x| return x,
    });
    if (bytes.items.len == 0 and args.cols == null and args.rows == null) return ctx.fail("text 和 keys 都没给", .{});
    if (bytes.items.len > 0) t.pty.write(bytes.items) catch |e| return ctx.fail("写不进终端：{t}", .{e});
    const waited = try doWait(ctx, t, .{ .until = args.until, .quiet_ms = args.quiet_ms, .wait_ms = args.wait_ms }, true, 5_000);
    refreshHold(ctx);
    return render(ctx, t, waited);
}

fn view(ctx: *tool.Ctx, args: ViewArgs) ![]const u8 {
    const a = ctx.arena;
    const terms = ctx.service(Terms);
    const t = terms.find(args.session) orelse return if (args.session == null) "没有终端会话。" else noTerm(ctx, args.session);
    defer t.release(ctx.gpa);
    // 只看时默认不等；给了 until 或 wait_ms 才等
    const waited: ?term.pty.WaitResult = if (args.until != null or args.wait_ms != null) try doWait(ctx, t, .{ .until = args.until, .quiet_ms = args.quiet_ms, .wait_ms = args.wait_ms }, false, 5_000) else null;
    refreshHold(ctx);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, try render(ctx, t, waited));
    const all = terms.summary(a, false);
    if (all.len > 1) {
        try out.appendSlice(a, "── 所有终端\n");
        for (all) |l| try out.print(a, "{s}\n", .{l});
    }
    return out.items;
}

fn stop(ctx: *tool.Ctx, args: StopArgs) ![]const u8 {
    const a = ctx.arena;
    const terms = ctx.service(Terms);
    var targets: std.ArrayList(*Term) = .empty;
    if (args.all) {
        terms.lock.lockUncancelable(terms.io);
        for (terms.list.items) |t| {
            _ = t.refs.fetchAdd(1, .acq_rel);
            targets.append(a, t) catch {};
        }
        terms.lock.unlock(terms.io);
        if (targets.items.len == 0) return "没有终端会话。";
    } else try targets.append(a, terms.find(args.session) orelse return noTerm(ctx, args.session));
    var out: std.ArrayList(u8) = .empty;
    for (targets.items) |t| {
        const was_running = t.pty.exitCode() == null;
        try out.print(a, "结束了终端 {s}（{s}）{s}\n", .{ t.id, t.command, if (was_running) "" else "，程序之前已经退出" });
        terms.remove(t);
        // 最后一份引用在这里放掉：结束程序和子进程、关伪终端
        t.release(ctx.gpa);
    }
    refreshHold(ctx);
    return out.items;
}

fn noTerm(ctx: *tool.Ctx, id: ?[]const u8) error{ToolFailed} {
    return if (id) |name| ctx.fail("没有终端 {s}", .{name}) else ctx.fail("没有终端：先用 term_start", .{});
}

fn waitedText(w: term.pty.WaitResult) []const u8 {
    return switch (w) {
        .exited => "程序退出了",
        .matched => "屏幕上出现了 until",
        .quiet => "输出停了",
        .timeout => "等到超时（还在输出，或者没出现 until）",
    };
}

/// 状态行 + 屏幕：先是滚出屏幕的新行，再是当前屏幕（带行号，▶ 标出光标那一行）
fn render(ctx: *tool.Ctx, t: *Term, waited: ?term.pty.WaitResult) ![]const u8 {
    const a = ctx.arena;
    const size = t.pty.size();
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "终端 {s} · {s} · {s} · {d}×{d}", .{ t.id, t.command, t.status(a), size.cols, size.rows });
    if (waited) |w| try out.print(a, " · {s}", .{waitedText(w)});
    try out.append(a, '\n');
    try renderScreen(a, &out, try t.pty.snapshot(a, 200));
    return out.items;
}

/// 屏幕快照写成文字：先是滚出屏幕的新行，再是当前屏幕（带行号，▶ 标出光标那一行）。debug_* 的 tty 模式也用
pub fn renderScreen(a: Allocator, out: *std.ArrayList(u8), snap: term.pty.Snapshot) !void {
    if (snap.scrolled.len > 0) {
        try out.print(a, "── 滚出屏幕的 {d} 行", .{snap.scrolled.len});
        if (snap.scrolled_skipped > 0) try out.print(a, "（更早的 {d} 行没给）", .{snap.scrolled_skipped});
        try out.append(a, '\n');
        for (snap.scrolled) |l| try out.print(a, "{s}\n", .{l});
    }
    try out.print(a, "── 屏幕{s}（光标在第 {d} 行第 {d} 列）\n", .{ if (snap.alternate) "（全屏程序）" else "", snap.cursor.row + 1, snap.cursor.col + 1 });
    // 光标可能停在末尾的空行上：显示到光标那一行为止
    const n = @max(snap.lines.len, @as(usize, snap.cursor.row) + 1);
    for (0..n) |i| {
        const line = if (i < snap.lines.len) snap.lines[i] else "";
        try out.print(a, "{s}{d:>3}│{s}\n", .{ if (i == snap.cursor.row) "▶" else " ", i + 1, line });
    }
}

/// 按 Windows 的习惯拆命令行：空白分隔，双引号括起来的算一个（里面的空白保留），反斜杠是普通字符（路径里到处都是）；
/// 引号里写 `\"` 表示一个双引号
fn splitWords(a: Allocator, command: []const u8) ![]const []const u8 {
    var words: std.ArrayList([]const u8) = .empty;
    var cur: std.ArrayList(u8) = .empty;
    var in_word = false;
    var quoted = false;
    var i: usize = 0;
    while (i < command.len) : (i += 1) {
        const c = command[i];
        if (c == '\\' and quoted and i + 1 < command.len and command[i + 1] == '"') {
            try cur.append(a, '"');
            i += 1;
        } else if (c == '"') {
            quoted = !quoted;
            in_word = true;
        } else if (std.ascii.isWhitespace(c) and !quoted) {
            if (in_word) try words.append(a, try cur.toOwnedSlice(a));
            in_word = false;
        } else {
            try cur.append(a, c);
            in_word = true;
        }
    }
    if (quoted) return error.UnbalancedQuote;
    if (in_word) try words.append(a, try cur.toOwnedSlice(a));
    return words.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "按 Windows 的习惯拆命令行" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "C:\\a\\b.exe", "--connect=1" }), try splitWords(a, "C:\\a\\b.exe --connect=1"));
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "C:\\Program Files\\x.exe", "a b", "c" }), try splitWords(a, "\"C:\\Program Files\\x.exe\" \"a b\" c"));
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "echo", "say \"hi\"", "" }), try splitWords(a, "echo \"say \\\"hi\\\"\" \"\""));
    try testing.expectError(error.UnbalancedQuote, splitWords(a, "a \"b"));
}

test "term_*：cmd 里等提示符、输入、看屏幕、关掉" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    var out = start(ctx, .{ .command = "set /p N=name? & call echo hi %N%", .shell = "cmd", .until = "name\\? $", .cols = 60, .rows = 8 }) catch |e| {
        std.debug.print("{s}\n", .{ctx.message});
        return e;
    };
    try testing.expect(std.mem.find(u8, out, "终端 t1") != null);
    try testing.expect(std.mem.find(u8, out, "屏幕上出现了 until") != null);
    try testing.expect(std.mem.find(u8, out, "▶  1│name?") != null);
    out = try send(ctx, .{ .text = "zig\n", .until = "hi zig" });
    try testing.expect(std.mem.find(u8, out, "hi zig") != null);
    out = try view(ctx, .{ .wait_ms = 5000 });
    try testing.expect(std.mem.find(u8, out, "已退出，退出码 0") != null);
    out = try stop(ctx, .{});
    try testing.expect(std.mem.find(u8, out, "结束了终端 t1") != null);
    try testing.expectError(error.ToolFailed, send(ctx, .{ .text = "x" }));
}
