//! 构建任务：起 `zig build [步骤]` 子进程，后台线程把标准输出和标准错误都收进一份日志（编译错误在标准错误里），
//! 跑完记下退出码；界面每帧看一眼（收到新输出时叫醒界面）。`errors` 从日志里挑出 `路径:行:列: error: 说明`
//! 这样的行（同 zig 编译器的格式，note 也算），构建面板点一条跳过去。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Task = struct {
    gpa: Allocator,
    threaded: std.Io.Threaded,
    child: std.process.Child,
    readers: [2]std.Thread,
    notify: ?*const fn () void,
    lock: std.Io.Mutex = .init,
    log: std.ArrayList(u8) = .empty,
    /// 两个读线程都读到头了（子进程退了）
    open_streams: std.atomic.Value(u8) = .init(2),
    /// 退出码（wait 之后才有）
    exit: ?u8 = null,
    waited: bool = false,

    /// 在 cwd 里跑 argv
    pub fn start(gpa: Allocator, argv: []const []const u8, cwd: []const u8, notify: ?*const fn () void) !*Task {
        const t = try gpa.create(Task);
        errdefer gpa.destroy(t);
        t.* = .{ .gpa = gpa, .threaded = .init(gpa, .{ .environ = @import("rpc").inherited_environ }), .child = undefined, .readers = undefined, .notify = notify };
        errdefer t.threaded.deinit();
        const io = t.threaded.io();
        t.child = try std.process.spawn(io, .{ .argv = argv, .cwd = .{ .path = cwd }, .stdin = .ignore, .stdout = .pipe, .stderr = .pipe });
        errdefer t.child.kill(io);
        t.readers[0] = try std.Thread.spawn(.{}, readLoop, .{ t, t.child.stdout.? });
        t.readers[1] = try std.Thread.spawn(.{}, readLoop, .{ t, t.child.stderr.? });
        return t;
    }

    fn readLoop(t: *Task, file: std.Io.File) void {
        const io = t.threaded.io();
        var buf: [8192]u8 = undefined;
        while (true) {
            const n = file.readStreaming(io, &.{&buf}) catch break;
            if (n == 0) break;
            t.lock.lockUncancelable(io);
            // 界面要合法的 UTF-8（Windows 工具可能按本地代码页输出）
            @import("rpc").appendValidUtf8(t.gpa, &t.log, buf[0..n]) catch {};
            t.lock.unlock(io);
            if (t.notify) |f| f();
        }
        _ = t.open_streams.fetchSub(1, .acq_rel);
        if (t.notify) |f| f();
    }

    /// 跑完了（第一次看到时收尾：等读线程、拿退出码）
    pub fn done(t: *Task) bool {
        if (t.waited) return true;
        if (t.open_streams.load(.acquire) != 0) return false;
        for (t.readers) |r| r.join();
        const term = t.child.wait(t.threaded.io()) catch {
            t.waited = true;
            return true;
        };
        t.exit = switch (term) {
            .exited => |c| c,
            else => 255,
        };
        t.waited = true;
        return true;
    }

    /// 日志的一份拷贝（在 a 里）
    pub fn output(t: *Task, a: Allocator) []const u8 {
        const io = t.threaded.io();
        t.lock.lockUncancelable(io);
        defer t.lock.unlock(io);
        return a.dupe(u8, t.log.items) catch "";
    }

    /// 停掉（还在跑就杀掉）并释放
    pub fn deinit(t: *Task) void {
        if (!t.waited) {
            t.child.kill(t.threaded.io());
            for (t.readers) |r| r.join();
        }
        t.log.deinit(t.gpa);
        t.threaded.deinit();
        t.gpa.destroy(t);
    }
};

pub const Error = struct {
    path: []const u8,
    line: u32,
    col: u32,
    kind: Kind,
    message: []const u8,
    pub const Kind = enum { err, note };
};

/// 从编译输出里挑出错误和 note 行（路径里有盘符的冒号，从后往前找 ": error: " / ": note: "）
pub fn errors(a: Allocator, log: []const u8) []const Error {
    var out: std.ArrayList(Error) = .empty;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const kind: Error.Kind, const mark = if (std.mem.find(u8, line, ": error: ")) |i| .{ .err, i } else if (std.mem.find(u8, line, ": note: ")) |i| .{ .note, i } else continue;
        const head = line[0..mark];
        // 路径:行:列
        const c2 = std.mem.findScalarLast(u8, head, ':') orelse continue;
        const c1 = std.mem.findScalarLast(u8, head[0..c2], ':') orelse continue;
        const ln = std.fmt.parseInt(u32, head[c1 + 1 .. c2], 10) catch continue;
        const col = std.fmt.parseInt(u32, head[c2 + 1 ..], 10) catch continue;
        const msg_start = mark + (if (kind == .err) ": error: ".len else ": note: ".len);
        out.append(a, .{ .path = std.mem.trim(u8, head[0..c1], " "), .line = ln, .col = col, .kind = kind, .message = line[msg_start..] }) catch break;
    }
    return out.items;
}

test "编译输出：挑出路径、行列、error / note，盘符的冒号不算" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const log = "install\n+- compile exe\nsrc\\main.zig:12:5: error: expected ';' after declaration\r\nC:\\code\\w\\src\\a.zig:3:1: note: declared here\nerror: 1 compilation errors\n";
    const es = errors(arena.allocator(), log);
    try t.expectEqual(@as(usize, 2), es.len);
    try t.expectEqualStrings("src\\main.zig", es[0].path);
    try t.expectEqual(@as(u32, 12), es[0].line);
    try t.expectEqual(@as(u32, 5), es[0].col);
    try t.expectEqualStrings("expected ';' after declaration", es[0].message);
    try t.expectEqualStrings("C:\\code\\w\\src\\a.zig", es[1].path);
    try t.expect(es[1].kind == .note);
}
