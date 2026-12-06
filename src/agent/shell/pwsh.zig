//! pwsh：常驻 PowerShell，按名字复用会话（变量、当前目录、导入的模块都留着）。同 Rust 版 mat 的 shell/pwsh.rs：
//! 新起一个 pwsh 要约 1 秒，常驻会话里跑一条命令是毫秒级。
//!
//! 每条命令 base64 编码成一行送进 `pwsh -Command -`，在当前作用域执行（cd、变量都生效），输出和错误合并成文字；
//! 最后打印带随机编号的结束标记（成败、$LASTEXITCODE、当前目录），读到它就是这条命令结束了。
//! 超时：结束这个会话的进程（下次自动重建），报告已有的输出。输出长了折叠同类的重复行（只有引号里的内容、路径、数字不同），
//! 超过 64 KB 只留最后的。后台跑、没指定会话时用一次性会话（从 default 会话的当前目录开始，跑完就关），不占 default。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("../tool.zig");
const tasks = @import("../tasks.zig");
const procs = @import("procs.zig");

pub const Args = struct {
    command: []const u8,
    session: ?[]const u8 = null,
    timeout_ms: ?u64 = null,
    cwd: ?[]const u8 = null,
    reset: bool = false,
    background: ?bool = null,

    pub const docs = .{
        .command = "PowerShell to run (can be multi-line). Runs in the session's current scope: cd and variables persist.",
        .session = "Session name (default \"default\"). Different names are separate processes, e.g. one per long-lived job.",
        .timeout_ms = "Timeout in ms. In the foreground default 120000, max 600000; in the background default 3600000 (1 h), max 14400000 (4 h). On timeout the session is killed and recreated next time.",
        .cwd = "Set the working directory before running (relative to the project root or absolute).",
        .reset = "Kill and recreate the session before running.",
        .background = "Run as a background task: the call returns at once and the result arrives later as a notification. Default: on for builds, tests, type checks and installs, off otherwise. Without `session` a background run gets its own one-off session starting in the default session's current directory.",
    };
};

pub const definition = tool.define(.{
    .name = "pwsh",
    .title = "PowerShell",
    .description = "Run PowerShell in a persistent named session (variables and the current directory persist; no ~1 s startup per command). Output and errors are merged; long runs of same-kind lines are folded; builds and tests run as background tasks.",
    .destructive = true,
}, Args, run);

const foreground_default_ms: u64 = 120_000;
const foreground_max_ms: u64 = 600_000;
const background_default_ms: u64 = 3_600_000;
const background_max_ms: u64 = 4 * 3_600_000;
const max_output: usize = 64 * 1024;
const marker_prefix = "<<MAT-END-";
const fold_min_run: usize = 6;
const fold_threshold: usize = 12 * 1024;

// ───────────── 输出的折叠 ─────────────

/// 一条命令的输出：长了就折叠同类的重复行（第一行、“同类的 N 行省略了”、最后一行），超长时截掉前面。
/// 含 error / fatal / fail / panic / exception 的行不折叠，空行也不折叠；没到 12 KB 前原样攒着。
pub const Collector = struct {
    a: Allocator,
    output: std.ArrayList(u8) = .empty,
    dropped: usize = 0,
    run: ?Run = null,
    raw: std.ArrayList([]const u8) = .empty,
    raw_len: usize = 0,
    folding: bool = false,

    const Run = struct { key: []const u8, extra: usize = 0, pending: std.ArrayList([]const u8) = .empty, last: []const u8 = "" };

    pub fn push(c: *Collector, line: []const u8) void {
        if (!c.folding) {
            c.raw_len += line.len + 1;
            c.raw.append(c.a, c.a.dupe(u8, line) catch return) catch return;
            if (c.raw_len <= fold_threshold) return;
            c.folding = true;
            for (c.raw.items) |l| c.fold(l);
            c.raw.clearRetainingCapacity();
            return;
        }
        c.fold(c.a.dupe(u8, line) catch return);
    }

    fn fold(c: *Collector, line: []const u8) void {
        const key: ?[]const u8 = if (std.mem.trim(u8, line, " \t").len > 0 and !isAlarm(line)) foldKey(c.a, line) else null;
        if (key) |k| if (c.run) |*r| if (std.mem.eql(u8, k, r.key)) {
            r.extra += 1;
            if (r.pending.items.len < fold_min_run - 1) r.pending.append(c.a, line) catch {};
            r.last = line;
            return;
        };
        c.flushRun();
        c.append(line);
        c.run = if (key) |k| .{ .key = k } else null;
    }

    fn flushRun(c: *Collector) void {
        const r = c.run orelse return;
        c.run = null;
        if (r.extra + 1 >= fold_min_run) {
            c.append(c.a.print("……同类的 {d} 行省略了（只有引号里的内容、路径或数字不同）", .{r.extra - 1}) catch return);
            c.append(r.last);
        } else for (r.pending.items) |l| c.append(l);
    }

    fn append(c: *Collector, line: []const u8) void {
        c.output.appendSlice(c.a, line) catch return;
        c.output.append(c.a, '\n') catch return;
        if (c.output.items.len > max_output) {
            var cut = c.output.items.len - max_output;
            while (cut < c.output.items.len and (c.output.items[cut] & 0xC0) == 0x80) cut += 1;
            c.dropped += cut;
            c.output.replaceRangeAssumeCapacity(0, cut, "");
        }
    }

    /// 读到了上一条（被中断的）命令的结束标记：它之前收到的都是那条命令的尾巴，丢掉重来
    fn reset(c: *Collector) void {
        c.* = .{ .a = c.a };
    }

    pub fn finish(c: *Collector) []const u8 {
        if (!c.folding) for (c.raw.items) |l| c.append(l);
        c.flushRun();
        if (c.dropped > 0) return c.a.print("……前面 {d} 字节省略了\n{s}", .{ c.dropped, c.output.items }) catch c.output.items;
        return c.output.items;
    }
};

fn isAlarm(line: []const u8) bool {
    for ([_][]const u8{ "error", "fatal", "fail", "panic", "exception" }) |w| if (std.ascii.findIgnoreCase(line, w) != null) return true;
    return false;
}

/// 同类行的归一化：引号里的内容 → «Q»，带 / \ 的词（路径）→ «P»，连续数字 → #
fn foldKey(a: Allocator, line: []const u8) []const u8 {
    var unquoted: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < line.len) {
        const c = line[i];
        if (c == '\'' or c == '"') if (std.mem.findScalarPos(u8, line, i + 1, c)) |end| {
            unquoted.appendSlice(a, "«Q»") catch return line;
            i = end + 1;
            continue;
        };
        unquoted.append(a, c) catch return line;
        i += 1;
    }
    var key: std.ArrayList(u8) = .empty;
    var words = std.mem.splitScalar(u8, unquoted.items, ' ');
    var first = true;
    while (words.next()) |w| {
        if (!first) key.append(a, ' ') catch {};
        first = false;
        if (std.mem.findAny(u8, w, "/\\") != null) {
            key.appendSlice(a, "«P»") catch {};
            continue;
        }
        var in_digits = false;
        for (w) |ch| {
            if (std.ascii.isDigit(ch)) {
                if (!in_digits) key.append(a, '#') catch {};
                in_digits = true;
            } else {
                key.append(a, ch) catch {};
                in_digits = false;
            }
        }
    }
    return key.items;
}

/// 一行输出按终端那样看：回车（不跟换行）回到行首、后面的盖掉前面的，只留最后一段（进度显示原地刷新）
fn terminalLine(raw: []const u8) []const u8 {
    const t = std.mem.trimEnd(u8, raw, "\r");
    return if (std.mem.findScalarLast(u8, t, '\r')) |i| t[i + 1 ..] else t;
}

/// 命令里有弯引号（“ ” ‘ ’）而且不在 here-string 里：PowerShell 把它们当引号，字符串会提前结束
fn curlyQuoteNote(command: []const u8) []const u8 {
    var in_here: ?u8 = null;
    var lines = std.mem.splitScalar(u8, command, '\n');
    var outside_has = false;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (in_here) |q| {
            if (line.len >= 2 and line[0] == q and line[1] == '@') in_here = null;
            continue;
        }
        const t = std.mem.trimEnd(u8, line, " \t");
        if (std.mem.endsWith(u8, t, "@'") or std.mem.endsWith(u8, t, "@\"")) {
            in_here = t[t.len - 1];
            if (hasCurly(t[0 .. t.len - 2])) outside_has = true;
            continue;
        }
        if (hasCurly(line)) outside_has = true;
    }
    return if (outside_has) "注意：命令里有弯引号（“ ” ‘ ’），PowerShell 把它们当作引号，写在 '…' 或 \"…\" 里会提前结束字符串；文本里要用它们时先写进文件再读（如 git commit -F 文件）\n" else "";
}

fn hasCurly(s: []const u8) bool {
    for ([_][]const u8{ "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}" }) |q| if (std.mem.find(u8, s, q) != null) return true;
    return false;
}

// ───────────── 会话 ─────────────

const Session = struct {
    gpa: Allocator,
    threaded: std.Io.Threaded,
    child: std.process.Child,
    readers: [2]std.Thread,
    /// 读线程收到的行（gpa 分配，取走的人释放）
    lock: std.Io.Mutex = .init,
    lines: std.ArrayList([]const u8) = .empty,
    open_streams: std.atomic.Value(u8) = .init(2),
    /// 一次只跑一条命令
    busy: std.Io.Mutex = .init,
    started: std.Io.Timestamp,
    runs: u64 = 0,
    /// 开会话（或上次跟着换）时的项目根目录
    root: []const u8,

    fn io(s: *Session) std.Io {
        return s.threaded.io();
    }

    fn spawn(gpa: Allocator, exe: []const u8, root: []const u8) !*Session {
        const s = try gpa.create(Session);
        errdefer gpa.destroy(s);
        s.* = .{ .gpa = gpa, .threaded = .init(gpa, .{ .environ = @import("devtools").rpc.inherited_environ }), .child = undefined, .readers = undefined, .started = undefined, .root = try gpa.dupe(u8, root) };
        errdefer s.threaded.deinit();
        const sio = s.io();
        s.started = std.Io.Clock.awake.now(sio);
        s.child = try std.process.spawn(sio, .{
            .argv = &.{ exe, "-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", "-" },
            .cwd = .{ .path = root },
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .pipe,
            .create_no_window = true,
        });
        errdefer s.child.kill(sio);
        s.readers[0] = try std.Thread.spawn(.{}, readLoop, .{ s, s.child.stdout.?, false });
        s.readers[1] = try std.Thread.spawn(.{}, readLoop, .{ s, s.child.stderr.?, true });
        // 输出用 UTF-8（不带 BOM：管道给原生程序时 BOM 会写在最前面），不显示进度条；cd 时 .NET 的当前目录也跟着换。
        // 标准输入换成 NUL（SetStdHandle，用 Reflection.Emit 的 P/Invoke，不用 Add-Type 编 C#）：进程的标准输入是送命令的管道，
        // 原生程序继承它就会把后面的命令当输入读走（不带参数的 mat.exe、findstr 这类读标准输入的会一直卡着）。
        // pwsh 自己读命令的流已经拿着原来的句柄，不受影响；之后起的原生程序继承到 NUL，一读就是结尾
        var buf: [4096]u8 = undefined;
        const init = try std.mem.print(&buf, "$__mb = [Reflection.Emit.AssemblyBuilder]::DefineDynamicAssembly([Reflection.AssemblyName]::new('mat_stdin'), 'Run').DefineDynamicModule('m'); $__tb = $__mb.DefineType('MatStdin', 'Public'); [void]$__tb.DefinePInvokeMethod('SetStdHandle', 'kernel32.dll', 'Public,Static,PinvokeImpl', 'Standard', [bool], [Type[]]@([int], [IntPtr]), 'Winapi', 'Auto'); $global:__mat_nul = [IO.File]::Open('NUL', 'Open', 'ReadWrite'); [void]$__tb.CreateType()::SetStdHandle(-10, $global:__mat_nul.SafeFileHandle.DangerousGetHandle()); Remove-Variable __mb, __tb; [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); $OutputEncoding = [Text.UTF8Encoding]::new($false); $ProgressPreference = 'SilentlyContinue'; $ErrorActionPreference = 'Continue'; $ExecutionContext.InvokeCommand.LocationChangedAction = {{ if ($_.NewPath.Provider.Name -eq 'FileSystem') {{ [Environment]::CurrentDirectory = $_.NewPath.ProviderPath }} }}; Set-Location -LiteralPath '{s}'", .{root});
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        _ = try s.runLine(arena.allocator(), init, .{ .limit_ms = 30_000 });
        if (try zigPathLine(arena.allocator(), sio, root)) |line| _ = try s.runLine(arena.allocator(), line, .{ .limit_ms = 30_000 });
        return s;
    }

    /// Zig 项目：把项目要的 zig（build.zig.zon 的版本，和 check 找的同一个）所在目录放到 PATH 最前面。
    /// 客户端起 mat 时的环境里常常没有 zig（实际碰到：重开 Claude 后 `zig build` 报不认识 zig），命令里直接写 zig 就能跑
    fn zigPathLine(a: Allocator, io_: std.Io, root: []const u8) !?[]const u8 {
        const locate = @import("devtools").toolchain.locate;
        if (locate.projectRoot(a, io_, root) == null) return null;
        const exe = locate.zigExe(a, io_, root) catch |e| switch (e) {
            error.ZigNotFound => return null,
            else => |x| return x,
        };
        const dir = std.Io.Dir.path.dirname(exe) orelse return null;
        const quoted = try std.mem.replaceOwned(u8, a, dir, "'", "''");
        return try std.fmt.allocPrint(a, "$env:PATH = '{s};' + $env:PATH", .{quoted});
    }

    fn readLoop(s: *Session, file: std.Io.File, is_err: bool) void {
        const sio = s.io();
        var buf: [16 * 1024]u8 = undefined;
        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(s.gpa);
        while (true) {
            const n = file.readStreaming(sio, &.{&buf}) catch break;
            if (n == 0) break;
            pending.appendSlice(s.gpa, buf[0..n]) catch break;
            while (std.mem.findScalar(u8, pending.items, '\n')) |nl| {
                s.pushLine(pending.items[0..nl], is_err);
                pending.replaceRangeAssumeCapacity(0, nl + 1, "");
            }
        }
        if (pending.items.len > 0) s.pushLine(pending.items, is_err);
        _ = s.open_streams.fetchSub(1, .acq_rel);
    }

    fn pushLine(s: *Session, raw: []const u8, is_err: bool) void {
        var valid: std.ArrayList(u8) = .empty;
        @import("devtools").rpc.appendValidUtf8(s.gpa, &valid, terminalLine(raw)) catch return;
        const line = if (is_err) std.mem.concat(s.gpa, u8, &.{ "[stderr] ", valid.items }) catch return else valid.toOwnedSlice(s.gpa) catch return;
        if (is_err) valid.deinit(s.gpa);
        const sio = s.io();
        s.lock.lockUncancelable(sio);
        defer s.lock.unlock(sio);
        s.lines.append(s.gpa, line) catch s.gpa.free(line);
    }

    fn takeLine(s: *Session) ?[]const u8 {
        const sio = s.io();
        s.lock.lockUncancelable(sio);
        defer s.lock.unlock(sio);
        if (s.lines.items.len == 0) return null;
        return s.lines.orderedRemove(0);
    }

    /// 结束进程（连子进程一起）、等读线程退出
    fn destroy(s: *Session) void {
        const sio = s.io();
        if (procs.pidOf(&s.child)) |pid| procs.killTree(s.gpa, sio, pid);
        s.child.kill(sio);
        for (s.readers) |r| r.join();
        for (s.lines.items) |l| s.gpa.free(l);
        s.lines.deinit(s.gpa);
        s.gpa.free(s.root);
        s.threaded.deinit();
        s.gpa.destroy(s);
    }

    const RunOptions = struct {
        limit_ms: u64,
        /// 后台时的上限（跑到一半转了后台就按它）
        background_ms: ?u64 = null,
        progress: ?*tasks.Tasks = null,
    };
    const RunResult = struct { output: []const u8, ok: bool, exit_code: ?i64, timed_out: bool, location: ?[]const u8 };

    /// 送一段命令进去，读到结束标记为止
    fn runLine(s: *Session, a: Allocator, script: []const u8, o: RunOptions) !RunResult {
        const sio = s.io();
        s.runs += 1;
        const id = std.hash.Wyhash.hash(s.runs, std.mem.asBytes(&std.Io.Clock.awake.now(sio).nanoseconds));
        const marker = try a.print("{s}{x}", .{ marker_prefix, id });
        const encoded = try a.alloc(u8, std.base64.standard.Encoder.calcSize(script.len));
        _ = std.base64.standard.Encoder.encode(encoded, script);
        // 成败：错误真的输出了（转成 ERROR: 行）或抛了异常才算失败；原生程序的标准错误（RemoteException）原样显示，成败看退出码
        const line = try a.print("$global:__mat_ok = $true; $global:LASTEXITCODE = $null; try {{ . ([ScriptBlock]::Create([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{s}')))) 2>&1 | ForEach-Object {{ if ($_ -is [System.Management.Automation.ErrorRecord]) {{ if ($_.Exception -is [System.Management.Automation.RemoteException]) {{ $_.ToString() }} else {{ $global:__mat_ok = $false; 'ERROR: ' + $_.ToString() }} }} else {{ $_ }} }} | Out-String -Stream -Width 400 }} catch {{ $global:__mat_ok = $false; 'ERROR: ' + $_.ToString() }}; [Console]::Out.WriteLine('{s}|' + $global:__mat_ok + '|' + $global:LASTEXITCODE + '|' + (Get-Location).ProviderPath + '>>'); [Console]::Out.Flush()\n", .{ encoded, marker });
        s.child.stdin.?.writeStreamingAll(sio, line) catch return error.SessionGone;
        const started = std.Io.Clock.awake.now(sio);
        var c: Collector = .{ .a = a };
        while (true) {
            const limit = if (o.background_ms != null and tasks.inBackground()) o.background_ms.? else o.limit_ms;
            if (started.untilNow(sio, .awake).nanoseconds > @as(i96, limit) * std.time.ns_per_ms)
                return .{ .output = c.finish(), .ok = false, .exit_code = null, .timed_out = true, .location = null };
            const l = s.takeLine() orelse {
                if (s.open_streams.load(.acquire) == 0) {
                    std.log.warn("pwsh: process exited", .{});
                    return error.SessionGone;
                }
                sio.sleep(.fromMilliseconds(5), .awake) catch {};
                continue;
            };
            defer s.gpa.free(l);
            if (std.mem.startsWith(u8, l, marker)) {
                var parts = std.mem.splitScalar(u8, std.mem.trimEnd(u8, std.mem.trimStart(u8, l[marker.len..], "|"), ">"), '|');
                const ok = std.ascii.eqlIgnoreCase(parts.next() orelse "", "true");
                const code = std.fmt.parseInt(i64, std.mem.trim(u8, parts.next() orelse "", " "), 10) catch null;
                const loc_raw = std.mem.trim(u8, parts.rest(), " ");
                return .{ .output = c.finish(), .ok = ok, .exit_code = code, .timed_out = false, .location = if (loc_raw.len > 0) try a.dupe(u8, loc_raw) else null };
            }
            if (std.mem.startsWith(u8, l, marker_prefix)) {
                c.reset();
                continue;
            }
            if (o.progress) |p| p.progress(l);
            c.push(l);
        }
    }
};

/// 会话们（共享服务）：名字 → 会话；各会话上一条命令跑完时的目录（后台命令从 default 的目录开始）
pub const Shells = struct {
    gpa: Allocator,
    io: std.Io,
    lock: std.Io.Mutex = .init,
    sessions: std.StringHashMapUnmanaged(*Session) = .empty,
    locations: std.StringHashMapUnmanaged([]const u8) = .empty,
    background_runs: std.atomic.Value(u64) = .init(0),
    exe: ?[]const u8 = null,

    pub fn init(gpa: Allocator, io: std.Io) Shells {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(s: *Shells) void {
        var it = s.sessions.iterator();
        while (it.next()) |e| {
            s.gpa.free(e.key_ptr.*);
            e.value_ptr.*.destroy();
        }
        s.sessions.deinit(s.gpa);
        var li = s.locations.iterator();
        while (li.next()) |e| {
            s.gpa.free(e.key_ptr.*);
            s.gpa.free(e.value_ptr.*);
        }
        s.locations.deinit(s.gpa);
    }

    /// 找 PowerShell：优先 pwsh（7），没有用 Windows PowerShell 5.1
    pub fn shellExe(s: *Shells) []const u8 {
        if (s.exe) |e| return e;
        const r = std.process.run(s.gpa, s.io, .{ .argv = &.{ "pwsh", "-NoLogo", "-NoProfile", "-Command", "1" } }) catch null;
        if (r) |ran| {
            s.gpa.free(ran.stdout);
            s.gpa.free(ran.stderr);
        }
        s.exe = if (r != null) "pwsh" else "powershell";
        return s.exe.?;
    }

    fn remove(s: *Shells, name: []const u8) void {
        s.lock.lockUncancelable(s.io);
        const kv = s.sessions.fetchRemove(name);
        s.lock.unlock(s.io);
        if (kv) |e| {
            s.gpa.free(e.key);
            e.value.destroy();
        }
    }

    fn setLocation(s: *Shells, name: []const u8, loc: []const u8) void {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        const gop = s.locations.getOrPut(s.gpa, name) catch return;
        if (gop.found_existing) s.gpa.free(gop.value_ptr.*) else gop.key_ptr.* = s.gpa.dupe(u8, name) catch {
            _ = s.locations.remove(name);
            return;
        };
        gop.value_ptr.* = s.gpa.dupe(u8, loc) catch "";
    }

    fn location(s: *Shells, a: Allocator, name: []const u8) ?[]const u8 {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        const l = s.locations.get(name) orelse return null;
        return a.dupe(u8, l) catch null;
    }

    /// mat_info 用：开着的会话（名字、跑过几条）
    pub fn summary(s: *Shells, a: Allocator) ?[]const u8 {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        if (s.sessions.count() == 0) return null;
        var out: std.ArrayList(u8) = .empty;
        out.appendSlice(a, "PowerShell 会话：") catch return null;
        var it = s.sessions.iterator();
        var first = true;
        while (it.next()) |e| {
            out.print(a, "{s}{s}（{d} 条）", .{ if (first) "" else "、", e.key_ptr.*, e.value_ptr.*.runs }) catch {};
            first = false;
        }
        return out.items;
    }
};

/// 跑一条命令（工具本身；别的工具借 PowerShell 干活时也调它，如 ports 用 mat-system 会话）
pub fn run(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const shells = ctx.service(Shells);
    const one_off = args.background == true and args.session == null;
    const name: []const u8 = if (args.session) |n| n else if (one_off) try a.print("后台-{d}", .{shells.background_runs.fetchAdd(1, .monotonic) + 1}) else "default";
    const start_in: ?[]const u8 = if (one_off and args.cwd == null) shells.location(a, "default") else null;
    const fg = std.math.clamp(args.timeout_ms orelse foreground_default_ms, 1_000, foreground_max_ms);
    const bg = std.math.clamp(args.timeout_ms orelse background_default_ms, 1_000, background_max_ms);
    const explicit = args.background == true;
    if (args.reset) shells.remove(name);
    var created = false;
    shells.lock.lockUncancelable(ctx.io);
    var session = shells.sessions.get(name);
    shells.lock.unlock(ctx.io);
    if (session == null) {
        const s = Session.spawn(ctx.gpa, shells.shellExe(), ctx.ws.root) catch |e| return ctx.fail("起不来 PowerShell：{t}", .{e});
        shells.lock.lockUncancelable(ctx.io);
        const key = ctx.gpa.dupe(u8, name) catch {
            shells.lock.unlock(ctx.io);
            s.destroy();
            return error.OutOfMemory;
        };
        shells.sessions.put(ctx.gpa, key, s) catch {};
        shells.lock.unlock(ctx.io);
        session = s;
        created = true;
    }
    const s = session.?;
    s.busy.lockUncancelable(ctx.io);
    var script: std.ArrayList(u8) = .empty;
    // 项目根目录换了：还在旧根目录里的会话跟着挪过去（自己 cd 到别处的不动）
    if (!std.ascii.eqlIgnoreCase(s.root, ctx.ws.root)) {
        const at = shells.location(a, name);
        const inside = if (at) |l| std.ascii.startsWithIgnoreCase(l, s.root) else true;
        if (inside) try script.print(a, "Set-Location -LiteralPath '{s}'\n'（项目根目录换成了 {s}，会话 {s} 跟过来了）'\n", .{ ctx.ws.root, ctx.ws.root, name });
        ctx.gpa.free(s.root);
        s.root = ctx.gpa.dupe(u8, ctx.ws.root) catch s.root;
    }
    const dir: ?[]const u8 = if (args.cwd) |c| try ctx.ws.resolve(a, c) else start_in;
    if (dir) |d| try script.print(a, "Set-Location -LiteralPath '{s}'\n", .{try std.mem.replaceOwned(u8, a, d, "'", "''")});
    try script.appendSlice(a, args.command);
    const t0 = std.Io.Clock.awake.now(ctx.io);
    const result = s.runLine(a, script.items, .{ .limit_ms = if (explicit) bg else fg, .background_ms = bg, .progress = ctx.services.peek(tasks.Tasks) });
    const elapsed_ms = @divTrunc(t0.untilNow(ctx.io, .awake).nanoseconds, std.time.ns_per_ms);
    const age_s = @divTrunc(s.started.untilNow(ctx.io, .awake).nanoseconds, std.time.ns_per_s);
    s.busy.unlock(ctx.io);
    const r = result catch {
        shells.remove(name);
        return ctx.fail("PowerShell 进程退出了（会话 {s} 已移除，下次重建）", .{name});
    };
    if (r.timed_out or one_off) shells.remove(name);
    if (r.location) |loc| if (!one_off) shells.setLocation(name, loc);
    const status = if (r.timed_out)
        try a.print("超时（{d} 秒），会话 {s} 已结束，下次重建", .{ @divTrunc(if (explicit or tasks.inBackground()) bg else fg, 1000), name })
    else
        try a.print("{s}{s}", .{ if (r.ok and (r.exit_code orelse 0) == 0) "成功" else "失败", if (r.exit_code) |c| try a.print("，退出码 {d}", .{c}) else "" });
    const note = if (one_off)
        try a.print("后台一次性会话（{s}，用完已关）", .{r.location orelse "项目根目录"})
    else if (created)
        try a.print("新会话 {s}", .{name})
    else
        try a.print("会话 {s}（已开 {d} 秒）", .{ name, age_s });
    const body = std.mem.trimEnd(u8, r.output, " \t\r\n");
    const text = try a.print("{s} · {d} ms · {s}\n{s}{s}", .{ status, elapsed_ms, note, curlyQuoteNote(args.command), if (body.len == 0) "（没有输出）" else body });
    // 失败、超时的带上出错标记：后台任务按它记 ✓ / ✗（原来一律是 ✓，超时被结束的也显示成功）
    if (r.timed_out or !(r.ok and (r.exit_code orelse 0) == 0)) return ctx.fail("{s}", .{text});
    return text;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "pwsh：同类的重复行折叠成首行、说明、末行；短的、报错的、空行原样" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .a = a };
    for (0..300) |i| c.push(try a.print("warning: in the working copy of 'third_party/jolt/File{d}.cpp', CRLF will be replaced by LF the next time Git touches it", .{i}));
    c.push("94ac481 物理：把 Jolt 搬进来");
    const out = c.finish();
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out, "\n"), '\n');
    var n: usize = 0;
    while (lines.next()) |_| n += 1;
    try testing.expectEqual(@as(usize, 4), n);
    try testing.expect(std.mem.find(u8, out, "同类的 298 行省略了") != null);
    try testing.expect(std.mem.find(u8, out, "File299.cpp") != null);
    var short: Collector = .{ .a = a };
    for (0..5) |i| short.push(try a.print("step {d} done", .{i}));
    try testing.expectEqual(@as(usize, 5), std.mem.count(u8, short.finish(), "\n"));
    try testing.expectEqualStrings("100%", terminalLine("5%\r50%\r100%\r"));
    try testing.expect(curlyQuoteNote("git commit -m '“今天”'").len > 0);
    try testing.expectEqualStrings("", curlyQuoteNote("$m = @'\n“今天”\n'@\ngit commit -m $m"));
}

test "pwsh：Zig 项目的会话把项目要的 zig 放到 PATH 最前面（这台机器没装 zig 时跳过）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io_ = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io_, ".", a);
    try tmp.dir.writeFile(io_, .{ .sub_path = "build.zig", .data = "" });
    try tmp.dir.writeFile(io_, .{ .sub_path = "build.zig.zon", .data = ".{ .name = .x, .version = \"0.0.0\", .minimum_zig_version = \"0.17.1\", .paths = .{\"\"} }\n" });
    const line = try Session.zigPathLine(a, io_, root) orelse return error.SkipZigTest;
    try testing.expect(std.mem.startsWith(u8, line, "$env:PATH = '"));
    try testing.expect(std.mem.endsWith(u8, line, ";' + $env:PATH"));
}

test "pwsh：会话里跑命令、cd 和变量留着、退出码、错误算失败（没有 PowerShell 时跳过）" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    var out = run(ctx, .{ .command = "$x = 41; 'hello'" }) catch return error.SkipZigTest;
    try testing.expect(std.mem.startsWith(u8, out, "成功"));
    try testing.expect(std.mem.find(u8, out, "新会话 default") != null);
    try testing.expect(std.mem.find(u8, out, "hello") != null);
    out = try run(ctx, .{ .command = "$x + 1" });
    try testing.expect(std.mem.find(u8, out, "42") != null);
    // 失败的带出错标记（ToolFailed，文字在 ctx.message）：后台任务记成 ✗
    try testing.expectError(error.ToolFailed, run(ctx, .{ .command = "cmd /c exit 3" }));
    try testing.expect(std.mem.find(u8, ctx.message, "失败，退出码 3") != null);
    // 读标准输入的原生程序立刻读到结尾（不吃掉后面的命令、不卡住），会话照常可用
    // （findstr 没找到是退出码 1：这次算失败）
    try testing.expectError(error.ToolFailed, run(ctx, .{ .command = "findstr x; \"findstr $LASTEXITCODE\"" }));
    try testing.expect(std.mem.find(u8, ctx.message, "findstr 1") != null);
    out = try run(ctx, .{ .command = "$x" });
    try testing.expect(std.mem.find(u8, out, "41") != null);
    try testing.expectError(error.ToolFailed, run(ctx, .{ .command = "Write-Error 'boom'" }));
    try testing.expect(std.mem.find(u8, ctx.message, "ERROR: boom") != null);
}
