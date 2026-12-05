//! LSP、DAP 共用的消息传输：起一个子进程（ZLS、CodeLLDB），经它的标准输入 / 输出收发 `Content-Length` 分帧的 JSON。
//! 输出在后台线程读、切成一条条消息放进队列，并调 `notify`（IDE 传 platform.wake，叫醒睡着的界面）；
//! 界面线程每帧 `take` 取走、`send` 发出，不等子进程。
//!
//!   const t = try rpc.Transport.spawn(gpa, &.{ zls_path }, .{ .notify = platform.wake });
//!   defer t.deinit();
//!   try t.send("{\"jsonrpc\":\"2.0\",...}");
//!   for (t.take(arena)) |body| handle(body);
const std = @import("std");
const Allocator = std.mem.Allocator;

/// 按 `Content-Length` 切消息：字节一段段喂进来，凑齐一条就交出正文（LSP 和 DAP 的分帧一样）
pub const Framer = struct {
    buf: std.ArrayList(u8) = .empty,

    pub fn deinit(f: *Framer, gpa: Allocator) void {
        f.buf.deinit(gpa);
    }

    pub fn push(f: *Framer, gpa: Allocator, bytes: []const u8) Allocator.Error!void {
        try f.buf.appendSlice(gpa, bytes);
    }

    /// 下一条完整消息的正文（调用方用 gpa 释放）；还没凑齐是 null，头部没有 Content-Length 是错误
    pub fn next(f: *Framer, gpa: Allocator) error{ OutOfMemory, BadHeader }!?[]u8 {
        const end = std.mem.find(u8, f.buf.items, "\r\n\r\n") orelse return null;
        var len: ?usize = null;
        var lines = std.mem.splitSequence(u8, f.buf.items[0..end], "\r\n");
        while (lines.next()) |line| {
            const colon = std.mem.findScalar(u8, line, ':') orelse continue;
            if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, line[0..colon], " "), "content-length")) continue;
            len = std.fmt.parseInt(usize, std.mem.trim(u8, line[colon + 1 ..], " "), 10) catch return error.BadHeader;
        }
        const n = len orelse return error.BadHeader;
        const start = end + 4;
        if (f.buf.items.len < start + n) return null;
        const body = try gpa.dupe(u8, f.buf.items[start .. start + n]);
        const rest = f.buf.items.len - (start + n);
        @memmove(f.buf.items[0..rest], f.buf.items[start + n ..]);
        f.buf.shrinkRetainingCapacity(rest);
        return body;
    }
};

/// 一条消息加上头部
fn framed(gpa: Allocator, body: []const u8) Allocator.Error![]u8 {
    return gpa.print("Content-Length: {d}\r\n\r\n{s}", .{ body.len, body });
}

/// 子进程继承本进程的环境变量：给 `std.Io.Threaded.init(gpa, .{ .environ = rpc.inherited_environ })`。
/// Threaded 默认的 environ 是空的，起的子进程没有任何环境变量（实测 CodeLLDB 因此起不来套接字：Windows 的套接字要 SystemRoot）。
/// Windows 上直接用进程的环境块；别的平台要从 main 的 `init.minimal.environ` 传进来（还没做，只实现这台机器）。
pub const inherited_environ: std.process.Environ = if (@import("builtin").os.tag == .windows) .{ .block = .global } else .empty;

/// 子进程原样输出的字节进界面前要过一遍：不合法的 UTF-8 换成 U+FFFD（界面的文字层假定文字是合法的 UTF-8，
/// 实测被调试程序的输出里有半个字符时 IDE 直接 panic）。切在半个字符上的末尾也换掉（调用方按块喂时可能切开一个字，少见，不值得缓存半个字）
pub fn appendValidUtf8(gpa: Allocator, out: *std.ArrayList(u8), bytes: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (i < bytes.len) {
        const n = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 0;
        if (n > 0 and i + n <= bytes.len and std.unicode.utf8ValidateSlice(bytes[i .. i + n])) {
            try out.appendSlice(gpa, bytes[i .. i + n]);
            i += n;
        } else {
            try out.appendSlice(gpa, "\u{FFFD}");
            i += 1;
        }
    }
}

test "不合法的 UTF-8 换成 U+FFFD，合法的（含中文）原样保留" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try appendValidUtf8(gpa, &out, "a中\xffb\xe4\xb8");
    try std.testing.expectEqualStrings("a中\u{FFFD}b\u{FFFD}\u{FFFD}", out.items);
}

/// 调试适配器（CodeLLDB）写在标准错误里的自己的日志：`[3.386 ERROR codelldb::debug_session] …` 这样的行，
/// 和它的 Python 脚本报的 traceback（`Traceback (most recent call last):`、缩进的行、最后一行异常）。程序自己的输出留着
pub const AdapterLogFilter = struct {
    in_traceback: bool = false,

    pub fn keep(f: *AdapterLogFilter, raw: []const u8) bool {
        const l = std.mem.trimEnd(u8, raw, "\r\n");
        if (f.in_traceback) {
            // 缩进的是调用栈，第一行不缩进的是异常本身（也不要）
            if (!std.mem.startsWith(u8, l, " ")) f.in_traceback = false;
            return false;
        }
        if (std.mem.startsWith(u8, l, "Traceback (most recent call last):")) {
            f.in_traceback = true;
            return false;
        }
        if (l.len > 2 and l[0] == '[' and std.ascii.isDigit(l[1])) {
            const close = std.mem.findScalar(u8, l, ']') orelse return true;
            const head = l[1..close];
            for ([_][]const u8{ " ERROR ", " WARN ", " INFO ", " DEBUG ", " TRACE " }) |lv| if (std.mem.find(u8, head, lv) != null) return false;
        }
        return true;
    }
};

test "适配器日志：去掉 CodeLLDB 的日志行和 Python traceback，程序的输出留着" {
    var f: AdapterLogFilter = .{};
    try std.testing.expect(!f.keep("[3.386 ERROR codelldb::debug_session] <cancelled>\n"));
    try std.testing.expect(!f.keep("Traceback (most recent call last):\n"));
    try std.testing.expect(!f.keep("  File \"interface.py\", line 180\n"));
    try std.testing.expect(!f.keep("OSError: Signal 2 ignored due to race condition\n"));
    try std.testing.expect(f.keep("total 10\n"));
    try std.testing.expect(f.keep("[1] not a log line\n"));
}

pub const Options = struct {
    /// 子进程的工作目录；null 是继承
    cwd: ?[]const u8 = null,
    /// 后台线程收到消息、子进程退出时调（任何线程都能调的，如 platform.wake）
    notify: ?*const fn () void = null,
    /// spawnTcp：端口号后面再加的参数
    after_port: []const []const u8 = &.{},
};

pub const Transport = struct {
    gpa: Allocator,
    threaded: std.Io.Threaded,
    child: std.process.Child,
    reader: std.Thread,
    notify: ?*const fn () void,
    lock: std.Io.Mutex = .init,
    inbox: std.ArrayList([]u8) = .empty,
    /// 子进程还在（输出读到头、分帧出错时变 false）
    alive: std.atomic.Value(bool) = .init(true),
    /// 收到消息、子进程退出就加一（waitMessage 拿它当 futex 等）
    received: std.atomic.Value(u32) = .init(0),
    /// TCP 模式（spawnTcp）：消息走套接字；子进程的标准输出是被调试程序的输出，收在 output 里（takeOutput 取）
    stream: ?std.Io.net.Stream = null,
    output: std.ArrayList(u8) = .empty,
    output_reader: ?std.Thread = null,
    /// TCP 模式：子进程的标准错误也收进 output（被调试的程序继承它；Zig 的 std.debug.print 写在这里）
    error_reader: ?std.Thread = null,
    /// 子进程的标准输出读到头了（TCP 模式下说明子进程退了）
    output_reader_done: std.atomic.Value(bool) = .init(false),
    /// 有自己的子进程（connectTcp 只连上别人起的适配器，没有）
    owns_child: bool = true,
    /// TCP 模式的端口（子连接连它）
    port: u16 = 0,

    /// 只连上本机一个已经在听的端口（不起进程）：js-debug 给每个被调试的 Node 进程开一条子连接（startDebugging）
    pub fn connectTcp(gpa: Allocator, port: u16, o: Options) !*Transport {
        const t = try gpa.create(Transport);
        errdefer gpa.destroy(t);
        t.* = .{ .gpa = gpa, .threaded = .init(gpa, .{ .environ = inherited_environ }), .child = undefined, .reader = undefined, .notify = o.notify, .owns_child = false };
        errdefer t.threaded.deinit();
        const io = t.threaded.io();
        const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
        const t0 = std.Io.Clock.awake.now(io);
        t.stream = while (true) {
            break addr.connect(io, .{ .mode = .stream }) catch |err| {
                if (t0.untilNow(io, .awake).nanoseconds > 10 * std.time.ns_per_s) return err;
                try io.sleep(.fromMilliseconds(100), .awake);
                continue;
            };
        };
        t.reader = try std.Thread.spawn(.{}, readLoop, .{t});
        return t;
    }

    /// 起子进程和读输出的线程（标准错误不要：ZLS 把日志写在那里）
    pub fn spawn(gpa: Allocator, argv: []const []const u8, o: Options) !*Transport {
        const t = try gpa.create(Transport);
        errdefer gpa.destroy(t);
        t.* = .{ .gpa = gpa, .threaded = .init(gpa, .{ .environ = inherited_environ }), .child = undefined, .reader = undefined, .notify = o.notify };
        errdefer t.threaded.deinit();
        const io = t.threaded.io();
        t.child = try std.process.spawn(io, .{
            .argv = argv,
            .cwd = if (o.cwd) |p| .{ .path = p } else .inherit,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .ignore,
        });
        errdefer t.child.kill(io);
        t.reader = try std.Thread.spawn(.{}, readLoop, .{t});
        return t;
    }

    /// 起一个经 TCP 说话的适配器（CodeLLDB 的 `--port N`：Windows 上被调试的程序继承它的标准输出，走 stdio 会和消息混在一起）：
    /// 找一个空闲端口、起进程（argv 后面接 port_flag 和端口号）、连上（最多等 10 秒；子进程退了就不等）
    pub fn spawnTcp(gpa: Allocator, argv: []const []const u8, port_flag: []const u8, o: Options) !*Transport {
        const t = try gpa.create(Transport);
        errdefer gpa.destroy(t);
        t.* = .{ .gpa = gpa, .threaded = .init(gpa, .{ .environ = inherited_environ }), .child = undefined, .reader = undefined, .notify = o.notify };
        errdefer t.threaded.deinit();
        const io = t.threaded.io();
        // 空闲端口：绑定 0 号、读出系统给的端口、关掉
        var probe: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var server = try probe.listen(io, .{});
        const port = server.socket.address.getPort();
        server.deinit(io);
        var port_buf: [8]u8 = undefined;
        const port_text = try std.mem.print(&port_buf, "{d}", .{port});
        t.port = port;
        // argv + [port_flag] + 端口 + after_port（port_flag 是空的就是位置参数，如 js-debug 的 `dapDebugServer.js <端口> 127.0.0.1`）
        var full: std.ArrayList([]const u8) = .empty;
        defer full.deinit(gpa);
        try full.appendSlice(gpa, argv);
        if (port_flag.len > 0) try full.append(gpa, port_flag);
        try full.append(gpa, port_text);
        try full.appendSlice(gpa, o.after_port);
        t.child = try std.process.spawn(io, .{ .argv = full.items, .cwd = if (o.cwd) |p| .{ .path = p } else .inherit, .stdin = .pipe, .stdout = .pipe, .stderr = .pipe });
        errdefer t.child.kill(io);
        t.output_reader = try std.Thread.spawn(.{}, outputLoop, .{ t, t.child.stdout.?, true });
        t.error_reader = std.Thread.spawn(.{}, outputLoop, .{ t, t.child.stderr.?, false }) catch null;
        // 连不上：先杀子进程（可以重复杀），它的管道关了读线程才会退
        errdefer {
            t.child.kill(io);
            t.output_reader.?.join();
            if (t.error_reader) |r| r.join();
            t.output.deinit(gpa);
        }
        const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
        // 按时间等：Windows 上连一个没人听的本机端口要重试大约 2 秒才报拒绝
        const t0 = std.Io.Clock.awake.now(io);
        t.stream = while (true) {
            break addr.connect(io, .{ .mode = .stream }) catch |err| {
                if (t.output_reader_done.load(.acquire)) return error.ProcessExited;
                if (t0.untilNow(io, .awake).nanoseconds > 10 * std.time.ns_per_s) return err;
                try io.sleep(.fromMilliseconds(100), .awake);
                continue;
            };
        };
        t.reader = try std.Thread.spawn(.{}, readLoop, .{t});
        return t;
    }

    /// TCP 模式：子进程的标准输出和标准错误（被调试程序的输出）收进 output；标准输出读到头说明子进程退了。
    /// 标准错误里还有适配器自己的日志（和程序的共用一条管道，分不开）：按行过一遍 AdapterLogFilter 再收
    fn outputLoop(t: *Transport, file: std.Io.File, is_stdout: bool) void {
        const io = t.threaded.io();
        var buf: [8192]u8 = undefined;
        var filter: AdapterLogFilter = .{};
        var line: std.ArrayList(u8) = .empty;
        defer line.deinit(t.gpa);
        while (true) {
            const n = file.readStreaming(io, &.{&buf}) catch break;
            if (n == 0) break;
            t.lock.lockUncancelable(io);
            if (is_stdout) {
                t.output.appendSlice(t.gpa, buf[0..n]) catch {};
            } else {
                for (buf[0..n]) |c| {
                    line.append(t.gpa, c) catch {};
                    if (c != '\n') continue;
                    if (filter.keep(line.items)) t.output.appendSlice(t.gpa, line.items) catch {};
                    line.clearRetainingCapacity();
                }
            }
            t.lock.unlock(io);
            if (t.notify) |f| f();
        }
        if (line.items.len > 0 and filter.keep(line.items)) {
            t.lock.lockUncancelable(io);
            t.output.appendSlice(t.gpa, line.items) catch {};
            t.lock.unlock(io);
        }
        if (is_stdout) t.output_reader_done.store(true, .release);
    }

    /// TCP 模式：取走程序的输出（拷进 a）
    pub fn takeOutput(t: *Transport, a: Allocator) []const u8 {
        const io = t.threaded.io();
        t.lock.lockUncancelable(io);
        defer t.lock.unlock(io);
        const out = a.dupe(u8, t.output.items) catch return "";
        t.output.clearRetainingCapacity();
        return out;
    }

    /// 结束子进程、等读线程退出、释放没取走的消息
    pub fn deinit(t: *Transport) void {
        const io = t.threaded.io();
        // 先杀子进程：对面关了连接，读线程读到头退出，再关自己这头
        //（反过来在读着的时候关套接字，Windows 报 CONNECTION_ABORTED，调试构建里标准库会打一大段“unexpected”）
        if (t.owns_child) {
            t.child.kill(io);
        } else if (t.stream) |s| {
            // 没有子进程可杀：关掉连接的读写，读线程读到头退出
            s.shutdown(io, .both) catch {};
        }
        t.reader.join();
        if (t.stream) |s| s.close(io);
        if (t.output_reader) |r| r.join();
        if (t.error_reader) |r| r.join();
        t.output.deinit(t.gpa);
        for (t.inbox.items) |m| t.gpa.free(m);
        t.inbox.deinit(t.gpa);
        t.threaded.deinit();
        t.gpa.destroy(t);
    }

    fn readLoop(t: *Transport) void {
        const io = t.threaded.io();
        var framer: Framer = .{};
        defer framer.deinit(t.gpa);
        var buf: [16 * 1024]u8 = undefined;
        var sock_reader = if (t.stream) |s| s.reader(io, &buf) else null;
        read: while (true) {
            // 读到头（EndOfStream）或出错：子进程没了（TCP 模式从套接字读，否则从子进程的标准输出读）
            if (sock_reader) |*r| {
                const data = r.interface.peekGreedy(1) catch break;
                framer.push(t.gpa, data) catch break;
                r.interface.toss(data.len);
            } else {
                const n = t.child.stdout.?.readStreaming(io, &.{&buf}) catch break;
                if (n == 0) break;
                framer.push(t.gpa, buf[0..n]) catch break;
            }
            while (true) {
                const body = (framer.next(t.gpa) catch break :read) orelse break;
                t.lock.lockUncancelable(io);
                t.inbox.append(t.gpa, body) catch t.gpa.free(body);
                t.lock.unlock(io);
                t.wakeWaiters();
                if (t.notify) |f| f();
            }
        }
        t.alive.store(false, .release);
        t.wakeWaiters();
        if (t.notify) |f| f();
    }

    fn wakeWaiters(t: *Transport) void {
        _ = t.received.fetchAdd(1, .release);
        t.threaded.io().futexWake(u32, &t.received.raw, std.math.maxInt(u32));
    }

    /// 同步用法（不按帧 poll 的调用方，如 agent）：等到 received 不再是 seen（来了新消息或子进程退了），最多 timeout_ms。
    /// 用法：`const seen = t.received.load(.acquire); 取消息……；没有要的就 t.waitMessage(seen, ms)`
    pub fn waitMessage(t: *Transport, seen: u32, timeout_ms: u64) void {
        if (t.received.load(.acquire) != seen) return;
        t.threaded.io().futexWaitTimeout(u32, &t.received.raw, seen, .{ .duration = .{ .raw = .fromMilliseconds(@intCast(timeout_ms)), .clock = .awake } }) catch {};
    }

    /// 发一条消息（只在一个线程里发）
    pub fn send(t: *Transport, body: []const u8) !void {
        if (!t.alive.load(.acquire)) return error.ProcessExited;
        const msg = try framed(t.gpa, body);
        defer t.gpa.free(msg);
        if (t.stream) |s| {
            var wbuf: [4096]u8 = undefined;
            var w = s.writer(t.threaded.io(), &wbuf);
            try w.interface.writeAll(msg);
            try w.interface.flush();
            return;
        }
        try t.child.stdin.?.writeStreamingAll(t.threaded.io(), msg);
    }

    /// 取走到目前为止收到的消息正文（拷进 a，队列里的释放掉）
    pub fn take(t: *Transport, a: Allocator) []const []const u8 {
        const io = t.threaded.io();
        t.lock.lockUncancelable(io);
        defer t.lock.unlock(io);
        const out = a.alloc([]const u8, t.inbox.items.len) catch return &.{};
        for (t.inbox.items, out) |m, *o| {
            o.* = a.dupe(u8, m) catch "";
            t.gpa.free(m);
        }
        t.inbox.clearRetainingCapacity();
        return out;
    }
};

test "分帧：头部不分大小写、分几段到达也能凑齐、一次来两条、先到半条时不交；没有 Content-Length 报错" {
    const gpa = std.testing.allocator;
    var f: Framer = .{};
    defer f.deinit(gpa);
    try f.push(gpa, "content-length: 7\r\nContent-Type: x\r\n\r\n{\"a\"");
    try std.testing.expect((try f.next(gpa)) == null);
    try f.push(gpa, ":1}Content-Length: 2\r\n\r\n{}");
    const one = (try f.next(gpa)).?;
    defer gpa.free(one);
    try std.testing.expectEqualStrings("{\"a\":1}", one);
    const two = (try f.next(gpa)).?;
    defer gpa.free(two);
    try std.testing.expectEqualStrings("{}", two);
    try std.testing.expect((try f.next(gpa)) == null);
    try f.push(gpa, "X-Other: 1\r\n\r\n");
    try std.testing.expectError(error.BadHeader, f.next(gpa));
    const m = try framed(gpa, "{}");
    defer gpa.free(m);
    try std.testing.expectEqualStrings("Content-Length: 2\r\n\r\n{}", m);
}
