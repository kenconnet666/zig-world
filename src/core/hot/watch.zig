//! 后台构建：`zig build <步骤> --watch -fincremental`（不走安装步骤）做成**常驻进程**，从它的输出里认出两件事：
//! - 插件编好了：构建脚本里的 `cmd /c echo zw-hot-ready <DLL 路径>` 在每次编成功后打印一行；
//! - 编译失败：`Build Summary: ... failed` 之前出现的 `error:` 行，攒起来给界面出横幅（旧代码继续跑）。
//!
//! 为什么常驻：Zig 0.17 的增量编译结果只在常驻编译器进程的内存里（`.zcs` 只写不读），编译器一退出，
//! 下次源码没改也要从头编（IDE 的插件 100～150 秒）。所以后台构建不跟着程序退出：程序下次启动时它还活着、参数也一样，
//! 就接上它（读它的日志），不再起新的；只有开机后第一次、参数变了、它没了才重起。
//!
//! 状态目录（宿主给，每个程序一个，如 `.zig-cache/hot/hot-ide`）里：
//! - `cache/`：这个后台构建自己的本地缓存（`--cache-dir`）。`--watch` 监视着配置步骤的输入，同一个缓存里别的
//!   `zig build`（IDE 启动时的 `zig build -l`、读构建图的 `--listen=-`、别的程序的后台构建）一碰它，watch 就重新配置、
//!   丢掉增量编译器、从头再编（2026-12-05 实测），分开缓存后互不干扰；
//! - `watch.log`：常驻进程的标准输出和错误；`watch.pid`：第一行进程号，第二行完整命令（判断参数变了没有）。
const std = @import("std");
const platform = @import("platform");

pub const ready_marker = "zw-hot-ready ";

/// `poll` 的结果：文字活到下一次 `poll`
pub const Event = union(enum) {
    ready: []const u8,
    failed: []const u8,
};

pub const BuildWatch = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// 完整命令（含 `--cache-dir`）和它连成的一行（写进 watch.pid 比较用）
    argv: []const []const u8,
    command: []u8,
    log_path: []u8,
    pid_path: []u8,
    pid: u32 = 0,
    /// 从日志的哪里读起：接上已有的常驻进程时从现在的末尾（之前的输出是上一个程序的事）
    offset: u64 = 0,
    reader: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    mutex: std.Io.Mutex = .init,
    /// 下面三个在锁里：这一轮构建攒下的错误行、等着交出去的结果
    errors: std.ArrayList(u8) = .empty,
    ready: ?[]u8 = null,
    failed: ?[]u8 = null,
    /// 上一次 poll 交出去的文字（下一次 poll 时释放）
    handed: ?[]u8 = null,
    /// 这次是接上了已有的常驻进程（没有新起）
    attached: bool = false,

    const max_error_bytes = 4096;

    /// 起或接上后台构建。argv 是 `zig build <步骤> --watch ...`（不含 `--cache-dir`，这里按状态目录加）
    pub fn start(gpa: std.mem.Allocator, io: std.Io, argv: []const []const u8, dir: []const u8) !*BuildWatch {
        try std.Io.Dir.cwd().createDirPath(io, dir);
        const w = try gpa.create(BuildWatch);
        errdefer gpa.destroy(w);
        const cache = try std.Io.Dir.path.join(gpa, &.{ dir, "cache" });
        errdefer gpa.free(cache);
        const full = try gpa.alloc([]const u8, argv.len + 2);
        errdefer gpa.free(full);
        @memcpy(full[0..argv.len], argv);
        full[argv.len] = "--cache-dir";
        full[argv.len + 1] = cache;
        const command = try std.mem.join(gpa, " ", full);
        errdefer gpa.free(command);
        const log_path = try std.Io.Dir.path.join(gpa, &.{ dir, "watch.log" });
        errdefer gpa.free(log_path);
        const pid_path = try std.Io.Dir.path.join(gpa, &.{ dir, "watch.pid" });
        errdefer gpa.free(pid_path);
        w.* = .{ .gpa = gpa, .io = io, .argv = full, .command = command, .log_path = log_path, .pid_path = pid_path };
        if (w.existing()) |pid| {
            w.pid = pid;
            w.attached = true;
            const file = try std.Io.Dir.cwd().openFile(io, log_path, .{});
            defer file.close(io);
            w.offset = file.length(io) catch 0;
            std.log.info("hot reload: attached to the running build (pid {d})", .{pid});
        } else try w.spawn();
        w.reader = try std.Thread.spawn(.{}, tailLoop, .{w});
        return w;
    }

    /// 停：只停读日志，常驻进程留着给下次（要停它：结束 watch.pid 里的进程树）
    pub fn stop(w: *BuildWatch) void {
        w.stopping.store(true, .release);
        if (w.reader) |t| t.join();
        w.errors.deinit(w.gpa);
        if (w.ready) |s| w.gpa.free(s);
        if (w.failed) |s| w.gpa.free(s);
        if (w.handed) |s| w.gpa.free(s);
        w.gpa.free(w.argv[w.argv.len - 1]);
        w.gpa.free(w.argv);
        w.gpa.free(w.command);
        w.gpa.free(w.log_path);
        w.gpa.free(w.pid_path);
        w.gpa.destroy(w);
    }

    /// watch.pid 里记的常驻进程还在跑、命令也一样：返回它的进程号。在跑但命令不一样（换了 -Dllvm 这类）就结束它
    fn existing(w: *BuildWatch) ?u32 {
        var buf: [4096]u8 = undefined;
        const text = std.Io.Dir.cwd().readFile(w.io, w.pid_path, &buf) catch return null;
        var lines = std.mem.splitScalar(u8, text, '\n');
        const pid = std.fmt.parseInt(u32, std.mem.trim(u8, lines.first(), " \r"), 10) catch return null;
        const command = std.mem.trim(u8, lines.rest(), " \r\n");
        if (!platform.processRunning(pid, "zig.exe")) return null;
        if (std.mem.eql(u8, command, w.command)) return pid;
        platform.killProcessTree(w.gpa, w.io, pid);
        return null;
    }

    /// 起一个新的常驻进程（日志清空、从头读），记进 watch.pid
    fn spawn(w: *BuildWatch) !void {
        w.pid = try platform.spawnDaemon(w.gpa, w.argv, w.log_path);
        w.offset = 0;
        var buf: [4096 + 32]u8 = undefined;
        const line = std.mem.print(&buf, "{d}\n{s}\n", .{ w.pid, w.command }) catch return;
        std.Io.Dir.cwd().writeFile(w.io, .{ .sub_path = w.pid_path, .data = line }) catch {};
        std.log.info("hot reload: started the background build (pid {d}): {s}", .{ w.pid, w.command });
    }

    /// 取最新的结果（编好了优先：同一轮里先失败后又编好的只报编好）
    pub fn poll(w: *BuildWatch) ?Event {
        if (w.handed) |s| w.gpa.free(s);
        w.handed = null;
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        if (w.ready) |s| {
            w.ready = null;
            if (w.failed) |f| w.gpa.free(f);
            w.failed = null;
            w.handed = s;
            return .{ .ready = s };
        }
        if (w.failed) |s| {
            w.failed = null;
            w.handed = s;
            return .{ .failed = s };
        }
        return null;
    }

    /// 读线程：跟着日志往下读（没有新内容时睡 30 ms），一行一行认；常驻进程没了就重起一个
    fn tailLoop(w: *BuildWatch) void {
        var buf: [16 * 1024]u8 = undefined;
        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(w.gpa);
        var idle: u32 = 0;
        while (!w.stopping.load(.acquire)) {
            const n = w.readMore(&buf);
            if (n == 0) {
                idle += 1;
                // 每秒看一次常驻进程还在不在（被结束了、崩了）：重起，接着从新日志的开头读
                if (idle % 32 == 0 and !platform.processRunning(w.pid, "zig.exe")) {
                    pending.clearRetainingCapacity();
                    w.spawn() catch |err| {
                        w.report(@errorName(err));
                        return;
                    };
                }
                w.io.sleep(.fromMilliseconds(30), .awake) catch {};
                continue;
            }
            idle = 0;
            pending.appendSlice(w.gpa, buf[0..n]) catch return;
            while (std.mem.findScalar(u8, pending.items, '\n')) |nl| {
                w.onLine(std.mem.trimEnd(u8, pending.items[0..nl], "\r"));
                pending.replaceRangeAssumeCapacity(0, nl + 1, "");
            }
        }
    }

    /// 从 offset 读一块；日志被新起的常驻进程清空了（比 offset 短）就从头读
    fn readMore(w: *BuildWatch, buf: []u8) usize {
        const file = std.Io.Dir.cwd().openFile(w.io, w.log_path, .{}) catch return 0;
        defer file.close(w.io);
        const len = file.length(w.io) catch return 0;
        if (len < w.offset) w.offset = 0;
        if (len == w.offset) return 0;
        const n = file.readPositional(w.io, &.{buf}, w.offset) catch return 0;
        w.offset += n;
        return n;
    }

    fn report(w: *BuildWatch, msg: []const u8) void {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        const copy = w.gpa.dupe(u8, msg) catch return;
        if (w.failed) |old| w.gpa.free(old);
        w.failed = copy;
        platform.wake();
    }

    fn onLine(w: *BuildWatch, line: []const u8) void {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        if (std.mem.startsWith(u8, line, ready_marker)) {
            const path = w.gpa.dupe(u8, line[ready_marker.len..]) catch return;
            if (w.ready) |old| w.gpa.free(old);
            w.ready = path;
            w.errors.clearRetainingCapacity();
            platform.wake();
        } else if (std.mem.startsWith(u8, line, "Build Summary:") and std.mem.find(u8, line, "failed") != null) {
            const msg = w.gpa.dupe(u8, if (w.errors.items.len > 0) w.errors.items else line) catch return;
            if (w.failed) |old| w.gpa.free(old);
            w.failed = msg;
            w.errors.clearRetainingCapacity();
            platform.wake();
        } else if (std.mem.find(u8, line, "error:") != null and !std.mem.startsWith(u8, line, "error: the following") and w.errors.items.len < max_error_bytes) {
            if (w.errors.items.len > 0) w.errors.append(w.gpa, '\n') catch return;
            w.errors.appendSlice(w.gpa, line) catch return;
        }
    }
};
