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

pub const Options = struct {
    /// 子进程的工作目录；null 是继承
    cwd: ?[]const u8 = null,
    /// 后台线程收到消息、子进程退出时调（任何线程都能调的，如 platform.wake）
    notify: ?*const fn () void = null,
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
    /// TCP 模式（spawnTcp）：消息走套接字；子进程的标准输出是被调试程序的输出，收在 output 里（takeOutput 取）
    stream: ?std.Io.net.Stream = null,
    output: std.ArrayList(u8) = .empty,
    output_reader: ?std.Thread = null,

    /// 起子进程和读输出的线程（标准错误不要：ZLS 把日志写在那里）
    pub fn spawn(gpa: Allocator, argv: []const []const u8, o: Options) !*Transport {
        const t = try gpa.create(Transport);
        errdefer gpa.destroy(t);
        t.* = .{ .gpa = gpa, .threaded = .init(gpa, .{}), .child = undefined, .reader = undefined, .notify = o.notify };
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
    /// 找一个空闲端口、起进程（argv 后面接 port_flag 和端口号）、连上（最多等 10 秒）
    pub fn spawnTcp(gpa: Allocator, argv: []const []const u8, port_flag: []const u8, o: Options) !*Transport {
        const t = try gpa.create(Transport);
        errdefer gpa.destroy(t);
        t.* = .{ .gpa = gpa, .threaded = .init(gpa, .{}), .child = undefined, .reader = undefined, .notify = o.notify };
        errdefer t.threaded.deinit();
        const io = t.threaded.io();
        // 空闲端口：绑定 0 号、读出系统给的端口、关掉
        var probe: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var server = try probe.listen(io, .{});
        const port = server.socket.address.getPort();
        server.deinit(io);
        var port_buf: [8]u8 = undefined;
        const port_text = try std.mem.print(&port_buf, "{d}", .{port});
        const full = try gpa.alloc([]const u8, argv.len + 2);
        defer gpa.free(full);
        @memcpy(full[0..argv.len], argv);
        full[argv.len] = port_flag;
        full[argv.len + 1] = port_text;
        t.child = try std.process.spawn(io, .{ .argv = full, .cwd = if (o.cwd) |p| .{ .path = p } else .inherit, .stdin = .pipe, .stdout = .pipe, .stderr = .ignore });
        errdefer t.child.kill(io);
        t.output_reader = try std.Thread.spawn(.{}, outputLoop, .{t});
        const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
        var tries: u32 = 0;
        t.stream = while (true) : (tries += 1) {
            break addr.connect(io, .{ .mode = .stream }) catch |err| {
                if (tries >= 100) return err;
                try io.sleep(.fromMilliseconds(100), .awake);
                continue;
            };
        };
        t.reader = try std.Thread.spawn(.{}, readLoop, .{t});
        return t;
    }

    /// TCP 模式：子进程的标准输出（被调试程序的输出）收进 output
    fn outputLoop(t: *Transport) void {
        const io = t.threaded.io();
        var buf: [8192]u8 = undefined;
        while (true) {
            const n = t.child.stdout.?.readStreaming(io, &.{&buf}) catch break;
            if (n == 0) break;
            t.lock.lockUncancelable(io);
            t.output.appendSlice(t.gpa, buf[0..n]) catch {};
            t.lock.unlock(io);
            if (t.notify) |f| f();
        }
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
        if (t.stream) |s| s.close(io);
        t.child.kill(io);
        t.reader.join();
        if (t.output_reader) |r| r.join();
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
                if (t.notify) |f| f();
            }
        }
        t.alive.store(false, .release);
        if (t.notify) |f| f();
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
