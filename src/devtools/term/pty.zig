//! 伪终端（Windows 的 ConPTY）+ 屏幕模拟（vt.zig）：程序以为自己在真终端里（isatty 为真，方向键菜单、密码输入、
//! 颜色、进度条都按交互方式工作），我们看到的是“屏幕上现在显示什么”。同 Rust 版 mat 的 shell/term/pty.rs
//!（那边用 portable-pty + vt100；ConPTY 的标志和起进程的写法照 portable-pty）。
//!
//! `Pty` 只管进程、输入、屏幕和等待，不管怎么展示：agent 的 term_* 工具、以后 IDE 的终端工具窗口都用它。
//! 一个读线程把输出喂给屏幕（ConPTY 开头问光标位置 `ESC [ 6 n`，要回答，不然程序起不来），一个线程等进程退出。
const std = @import("std");
const Allocator = std.mem.Allocator;
const windows = std.os.windows;
const HANDLE = windows.HANDLE;
const BOOL = windows.BOOL;
const vt = @import("vt.zig");

const Coord = extern struct { x: i16, y: i16 };

const StartupInfoEx = extern struct {
    info: windows.STARTUPINFOW,
    attributes: ?*anyopaque,
};

const ProcessInformation = extern struct {
    process: HANDLE,
    thread: HANDLE,
    pid: u32,
    tid: u32,
};

extern "kernel32" fn CreatePseudoConsole(size: Coord, input: HANDLE, output: HANDLE, flags: u32, pc: *HANDLE) callconv(.winapi) i32;
extern "kernel32" fn ResizePseudoConsole(pc: HANDLE, size: Coord) callconv(.winapi) i32;
extern "kernel32" fn ClosePseudoConsole(pc: HANDLE) callconv(.winapi) void;
extern "kernel32" fn CreatePipe(read: *HANDLE, write: *HANDLE, attributes: ?*anyopaque, size: u32) callconv(.winapi) BOOL;
extern "kernel32" fn InitializeProcThreadAttributeList(list: ?*anyopaque, count: u32, flags: u32, size: *usize) callconv(.winapi) BOOL;
extern "kernel32" fn UpdateProcThreadAttribute(list: *anyopaque, flags: u32, attribute: usize, value: ?*anyopaque, size: usize, previous: ?*anyopaque, returned: ?*usize) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteProcThreadAttributeList(list: *anyopaque) callconv(.winapi) void;
extern "kernel32" fn CreateProcessW(app: ?[*:0]const u16, cmd: ?[*:0]u16, pa: ?*anyopaque, ta: ?*anyopaque, inherit: BOOL, flags: u32, env: ?*anyopaque, cwd: ?[*:0]const u16, si: *StartupInfoEx, pi: *ProcessInformation) callconv(.winapi) BOOL;
extern "kernel32" fn ReadFile(file: HANDLE, buf: [*]u8, len: u32, read: *u32, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(file: HANDLE, buf: [*]const u8, len: u32, written: *u32, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: u32) callconv(.winapi) u32;
extern "kernel32" fn GetExitCodeProcess(h: HANDLE, code: *u32) callconv(.winapi) BOOL;
extern "kernel32" fn TerminateProcess(h: HANDLE, code: u32) callconv(.winapi) BOOL;

const PSEUDOCONSOLE_INHERIT_CURSOR: u32 = 0x1;
const PSEUDOCONSOLE_RESIZE_QUIRK: u32 = 0x2;
const PSEUDOCONSOLE_WIN32_INPUT_MODE: u32 = 0x4;
const PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE: usize = 0x00020016;
const EXTENDED_STARTUPINFO_PRESENT: u32 = 0x00080000;
const CREATE_UNICODE_ENVIRONMENT: u32 = 0x00000400;
const STARTF_USESTDHANDLES: u32 = 0x00000100;
const INFINITE: u32 = 0xFFFFFFFF;

/// 要在伪终端里跑的命令
pub const Command = struct {
    /// 程序和参数（argv[0] 按 PATH 找，同 CreateProcess 的规矩）
    argv: []const []const u8,
    /// 原样用的命令行（不按 argv 拼）：cmd 的 `/c "…"` 不按 argv 的规矩拆引号
    raw_cmdline: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    /// 另加 / 改的环境变量（值为 null 的删掉）；其余继承本进程的
    env: []const EnvVar = &.{},
    cols: u16 = 120,
    rows: u16 = 30,
};

pub const EnvVar = struct { name: []const u8, value: ?[]const u8 };

pub const WaitResult = enum { exited, matched, quiet, timeout };

/// 等屏幕上出现某段文字的判断（调用方给正则之类）
pub const Matcher = struct {
    ctx: *const anyopaque,
    f: *const fn (ctx: *const anyopaque, screen_text: []const u8) bool,
};

/// 屏幕快照：给人看的文字，不带控制字符（在调用方的 arena 里）
pub const Snapshot = struct {
    lines: []const []const u8,
    scrolled: []const []const u8,
    scrolled_skipped: usize,
    cursor: vt.Pos,
    alternate: bool,
};

pub const Pty = struct {
    gpa: Allocator,
    threaded: std.Io.Threaded,
    pid: u32,
    process: HANDLE,
    console: HANDLE,
    input: ?HANDLE,
    output: HANDLE,
    reader: std.Thread,
    waiter: std.Thread,
    lock: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    screen: vt.Screen,
    exit_code: ?u32 = null,
    reader_done: bool = false,
    /// 全部输出的字节数（判断“有没有新输出”）
    bytes: u64 = 0,
    last_output: std.Io.Timestamp,
    input_lock: std.Io.Mutex = .init,

    pub fn spawn(gpa: Allocator, cmd: Command) !*Pty {
        const cols = @max(cmd.cols, 20);
        const rows = @max(cmd.rows, 5);
        const p = try gpa.create(Pty);
        errdefer gpa.destroy(p);
        p.* = .{
            .gpa = gpa,
            .threaded = .init(gpa, .{ .environ = @import("../rpc.zig").inherited_environ }),
            .pid = 0,
            .process = undefined,
            .console = undefined,
            .input = null,
            .output = undefined,
            .reader = undefined,
            .waiter = undefined,
            .screen = try vt.Screen.init(gpa, cols, rows),
            .last_output = undefined,
        };
        errdefer p.threaded.deinit();
        errdefer p.screen.deinit();
        p.last_output = std.Io.Clock.awake.now(p.threaded.io());

        // 两条管道：我们写 → 程序读（in_read 给 ConPTY）；程序写 → 我们读（out_write 给 ConPTY）
        var in_read: HANDLE = undefined;
        var in_write: HANDLE = undefined;
        var out_read: HANDLE = undefined;
        var out_write: HANDLE = undefined;
        if (CreatePipe(&in_read, &in_write, null, 0) == .FALSE) return error.PipeFailed;
        if (CreatePipe(&out_read, &out_write, null, 0) == .FALSE) {
            _ = CloseHandle(in_read);
            _ = CloseHandle(in_write);
            return error.PipeFailed;
        }
        // ConPTY 自己复制了它那一端：这边建完就关
        defer _ = CloseHandle(in_read);
        defer _ = CloseHandle(out_write);
        errdefer _ = CloseHandle(in_write);
        errdefer _ = CloseHandle(out_read);
        if (CreatePseudoConsole(.{ .x = @intCast(cols), .y = @intCast(rows) }, in_read, out_write, PSEUDOCONSOLE_INHERIT_CURSOR | PSEUDOCONSOLE_RESIZE_QUIRK | PSEUDOCONSOLE_WIN32_INPUT_MODE, &p.console) != 0)
            return error.PseudoConsoleFailed;
        errdefer ClosePseudoConsole(p.console);

        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        // 属性表：把伪终端交给子进程
        var list_size: usize = 0;
        _ = InitializeProcThreadAttributeList(null, 1, 0, &list_size);
        const list = try a.alignedAlloc(u8, .of(usize), list_size);
        if (InitializeProcThreadAttributeList(list.ptr, 1, 0, &list_size) == .FALSE) return error.AttributeListFailed;
        defer DeleteProcThreadAttributeList(list.ptr);
        if (UpdateProcThreadAttribute(list.ptr, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, p.console, @sizeOf(HANDLE), null, null) == .FALSE) return error.AttributeListFailed;

        var si: StartupInfoEx = .{ .info = std.mem.zeroes(windows.STARTUPINFOW), .attributes = list.ptr };
        si.info.cb = @sizeOf(StartupInfoEx);
        // 明确给无效的标准句柄：不然本进程的标准输入输出被重定向时（mat 就是），子进程会继承那些而不是伪终端（portable-pty 的注释）
        si.info.dwFlags = STARTF_USESTDHANDLES;
        si.info.hStdInput = windows.INVALID_HANDLE_VALUE;
        si.info.hStdOutput = windows.INVALID_HANDLE_VALUE;
        si.info.hStdError = windows.INVALID_HANDLE_VALUE;

        const cmdline = try std.unicode.wtf8ToWtf16LeAllocZ(a, cmd.raw_cmdline orelse try commandLine(a, cmd.argv));
        const cwd: ?[:0]const u16 = if (cmd.cwd) |d| try std.unicode.wtf8ToWtf16LeAllocZ(a, d) else null;
        const env: ?[]u16 = if (cmd.env.len > 0) try envBlock(a, cmd.env) else null;
        var pi: ProcessInformation = undefined;
        if (CreateProcessW(null, cmdline.ptr, null, null, .FALSE, EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT, if (env) |e| e.ptr else null, if (cwd) |c| c.ptr else null, &si, &pi) == .FALSE)
            return error.SpawnFailed;
        _ = CloseHandle(pi.thread);
        p.process = pi.process;
        p.pid = pi.pid;
        p.input = in_write;
        p.output = out_read;
        p.reader = try std.Thread.spawn(.{}, readLoop, .{p});
        p.waiter = try std.Thread.spawn(.{}, waitLoop, .{p});
        return p;
    }

    fn io(p: *Pty) std.Io {
        return p.threaded.io();
    }

    fn readLoop(p: *Pty) void {
        var buf: [16384]u8 = undefined;
        while (true) {
            var n: u32 = 0;
            if (ReadFile(p.output, &buf, buf.len, &n, null) == .FALSE or n == 0) break;
            var reply: [64]u8 = undefined;
            var reply_len: usize = 0;
            {
                p.lock.lockUncancelable(p.io());
                defer p.lock.unlock(p.io());
                p.screen.feed(buf[0..n]) catch {};
                p.bytes += n;
                p.last_output = std.Io.Clock.awake.now(p.io());
                reply_len = @min(p.screen.replies.items.len, reply.len);
                @memcpy(reply[0..reply_len], p.screen.replies.items[0..reply_len]);
                p.screen.replies.clearRetainingCapacity();
                p.changed.broadcast(p.io());
            }
            if (reply_len > 0) p.write(reply[0..reply_len]) catch {};
        }
        p.lock.lockUncancelable(p.io());
        p.reader_done = true;
        p.changed.broadcast(p.io());
        p.lock.unlock(p.io());
    }

    fn waitLoop(p: *Pty) void {
        _ = WaitForSingleObject(p.process, INFINITE);
        // 让最后的输出先到
        p.io().sleep(.fromMilliseconds(150), .awake) catch {};
        var code: u32 = 0;
        _ = GetExitCodeProcess(p.process, &code);
        p.lock.lockUncancelable(p.io());
        p.exit_code = code;
        p.changed.broadcast(p.io());
        p.lock.unlock(p.io());
    }

    /// 写进程序的输入
    pub fn write(p: *Pty, data: []const u8) !void {
        p.input_lock.lockUncancelable(p.io());
        defer p.input_lock.unlock(p.io());
        const h = p.input orelse return error.InputClosed;
        var rest = data;
        while (rest.len > 0) {
            var n: u32 = 0;
            if (WriteFile(h, rest.ptr, @intCast(@min(rest.len, 1 << 20)), &n, null) == .FALSE) return error.WriteFailed;
            rest = rest[n..];
        }
    }

    pub fn resize(p: *Pty, cols: u16, rows: u16) !void {
        const c = @max(cols, 20);
        const r = @max(rows, 5);
        if (ResizePseudoConsole(p.console, .{ .x = @intCast(c), .y = @intCast(r) }) != 0) return error.ResizeFailed;
        p.lock.lockUncancelable(p.io());
        defer p.lock.unlock(p.io());
        try p.screen.resize(c, r);
    }

    pub fn size(p: *Pty) struct { cols: u16, rows: u16 } {
        p.lock.lockUncancelable(p.io());
        defer p.lock.unlock(p.io());
        return .{ .cols = p.screen.cols, .rows = p.screen.rows };
    }

    pub fn exitCode(p: *Pty) ?u32 {
        p.lock.lockUncancelable(p.io());
        defer p.lock.unlock(p.io());
        return p.exit_code;
    }

    pub fn appCursor(p: *Pty) bool {
        p.lock.lockUncancelable(p.io());
        defer p.lock.unlock(p.io());
        return p.screen.app_cursor;
    }

    /// 等：程序退出、屏幕上出现 until、或者输出停了 quiet_ms（从现在起算，没有新输出也算），最多 max_ms。
    /// fresh：until 只认这之后的新输出——刚输入完时屏幕上还是旧的提示符，不能马上算等到了
    pub fn wait(p: *Pty, until: ?Matcher, fresh: bool, quiet_ms: u64, max_ms: u64) WaitResult {
        const io_ = p.io();
        const start = std.Io.Clock.awake.now(io_);
        p.lock.lockUncancelable(io_);
        defer p.lock.unlock(io_);
        const bytes_at_start = p.bytes;
        var scratch: std.heap.ArenaAllocator = .init(p.gpa);
        defer scratch.deinit();
        while (true) {
            if (p.exit_code != null) return .exited;
            if (until) |m| if (!fresh or p.bytes > bytes_at_start) {
                _ = scratch.reset(.retain_capacity);
                const text = p.screen.matchText(scratch.allocator()) catch "";
                if (m.f(m.ctx, text)) return .matched;
            };
            const now = std.Io.Clock.awake.now(io_);
            const elapsed_ms = msBetween(start, now);
            // 没给 until 时：输出停了 quiet 这么久就算好了（刚发完、还没输出的，也等满 quiet）
            const since_ms: u64 = if (p.bytes > bytes_at_start) msBetween(start, p.last_output) else 0;
            if (until == null and elapsed_ms >= since_ms + quiet_ms) return .quiet;
            if (elapsed_ms >= max_ms) return .timeout;
            const next_ms = if (until == null) @min(since_ms + quiet_ms, max_ms) else @min(max_ms, elapsed_ms + 200);
            const sleep_ms = @max(next_ms -| elapsed_ms, 10);
            p.changed.waitTimeout(io_, &p.lock, .{ .duration = .{ .raw = .fromMilliseconds(@intCast(sleep_ms)), .clock = .awake } }) catch {};
        }
    }

    fn msBetween(a: std.Io.Timestamp, b: std.Io.Timestamp) u64 {
        const ns = a.durationTo(b).nanoseconds;
        return if (ns <= 0) 0 else @intCast(@divTrunc(ns, std.time.ns_per_ms));
    }

    /// 屏幕快照（在 a 里）；scrolled 给上次以来滚出去的行（最多 limit 行）
    pub fn snapshot(p: *Pty, a: Allocator, limit: usize) Allocator.Error!Snapshot {
        p.lock.lockUncancelable(p.io());
        defer p.lock.unlock(p.io());
        const sc = try p.screen.takeScrolled(a, limit);
        const ls = try p.screen.lines(a);
        return .{ .lines = ls, .scrolled = sc.lines, .scrolled_skipped = sc.skipped, .cursor = p.screen.cursor, .alternate = p.screen.alt_active };
    }

    /// 关掉输入：程序读到 EOF
    pub fn closeInput(p: *Pty) void {
        p.input_lock.lockUncancelable(p.io());
        defer p.input_lock.unlock(p.io());
        if (p.input) |h| _ = CloseHandle(h);
        p.input = null;
    }

    /// 结束程序（连同子进程）、关掉伪终端、释放
    pub fn deinit(p: *Pty) void {
        if (p.exitCode() == null) {
            killTree(p.gpa, p.io(), p.pid);
            _ = TerminateProcess(p.process, 1);
        }
        p.closeInput();
        // 关伪终端会让读线程读到头（ConPTY 关掉输出管道）
        ClosePseudoConsole(p.console);
        p.reader.join();
        p.waiter.join();
        _ = CloseHandle(p.output);
        _ = CloseHandle(p.process);
        p.screen.deinit();
        p.threaded.deinit();
        p.gpa.destroy(p);
    }
};

/// 结束进程和它的子进程（taskkill /T /F）
fn killTree(gpa: Allocator, io: std.Io, pid: u32) void {
    var buf: [16]u8 = undefined;
    const s = std.mem.print(&buf, "{d}", .{pid}) catch return;
    const r = std.process.run(gpa, io, .{ .argv = &.{ "taskkill", "/PID", s, "/T", "/F" } }) catch return;
    gpa.free(r.stdout);
    gpa.free(r.stderr);
}

/// 按 Windows 的规矩把参数拼成命令行（CommandLineToArgvW 能原样拆回来）：有空白、引号或空的参数加引号，引号前的反斜杠加倍
pub fn commandLine(a: Allocator, argv: []const []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (argv, 0..) |arg, i| {
        if (i > 0) try out.append(a, ' ');
        if (arg.len > 0 and std.mem.findAny(u8, arg, " \t\n\"") == null) {
            try out.appendSlice(a, arg);
            continue;
        }
        try out.append(a, '"');
        var backslashes: usize = 0;
        for (arg) |c| {
            if (c == '\\') {
                backslashes += 1;
                continue;
            }
            if (c == '"') {
                try out.appendNTimes(a, '\\', backslashes * 2 + 1);
            } else try out.appendNTimes(a, '\\', backslashes);
            backslashes = 0;
            try out.append(a, c);
        }
        try out.appendNTimes(a, '\\', backslashes * 2);
        try out.append(a, '"');
    }
    return out.items;
}

/// 环境块：本进程的环境变量加上改动（UTF-16，`名=值\0…\0`）
fn envBlock(a: Allocator, changes: []const EnvVar) ![]u16 {
    var map = try @import("../rpc.zig").inherited_environ.createMap(a);
    for (changes) |c| {
        if (c.value) |v| try map.put(c.name, v) else _ = map.swapRemove(c.name);
    }
    var out: std.ArrayList(u16) = .empty;
    var it = map.iterator();
    while (it.next()) |e| {
        const kv = try a.print("{s}={s}", .{ e.key_ptr.*, e.value_ptr.* });
        try out.appendSlice(a, try std.unicode.wtf8ToWtf16LeAlloc(a, kv));
        try out.append(a, 0);
    }
    try out.append(a, 0);
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "命令行：按 CommandLineToArgvW 的规矩加引号" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("C:\\a\\b.exe --x=1", try commandLine(a, &.{ "C:\\a\\b.exe", "--x=1" }));
    try testing.expectEqualStrings("\"C:\\Program Files\\x.exe\" \"a b\" \"\"", try commandLine(a, &.{ "C:\\Program Files\\x.exe", "a b", "" }));
    // 不在引号前的反斜杠原样，结尾的反斜杠（后面紧跟着加上的引号）加倍
    try testing.expectEqualStrings("echo \"say \\\"hi\\\"\" \"a\\\\b c\" \"C:\\my dir\\\\\"", try commandLine(a, &.{ "echo", "say \"hi\"", "a\\\\b c", "C:\\my dir\\" }));
}

test "伪终端：真起 cmd，等提示符、打字、看屏幕、退出码" {
    const Re = struct {
        fn f(_: *const anyopaque, text: []const u8) bool {
            return std.mem.find(u8, text, "name? ") != null;
        }
        fn hello(_: *const anyopaque, text: []const u8) bool {
            return std.mem.find(u8, text, "hello zig") != null;
        }
    };
    // %N% 在解析整行时就展开了；call 再展开一次才拿到 set /p 读到的值
    const p = Pty.spawn(testing.allocator, .{ .argv = &.{ "cmd.exe", "/d", "/q", "/c", "set /p N=name? & call echo hello %N% & exit 3" }, .cols = 60, .rows = 10 }) catch return error.SkipZigTest;
    defer p.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    errdefer if (p.snapshot(arena.allocator(), 100)) |s| {
        for (s.lines) |l| std.debug.print("│{s}\n", .{l});
    } else |_| {};
    try testing.expectEqual(WaitResult.matched, p.wait(.{ .ctx = undefined, .f = Re.f }, false, 600, 10_000));
    try p.write("zig\r");
    const w = p.wait(.{ .ctx = undefined, .f = Re.hello }, true, 600, 10_000);
    try testing.expect(w == .matched or w == .exited);
    try testing.expectEqual(WaitResult.exited, p.wait(null, false, 600, 10_000));
    try testing.expectEqual(@as(?u32, 3), p.exitCode());
    const snap = try p.snapshot(arena.allocator(), 100);
    var found = false;
    for (snap.lines) |l| if (std.mem.find(u8, l, "hello zig") != null) {
        found = true;
    };
    try testing.expect(found);
}
