//! 后台构建：`zig build <步骤> --watch -fincremental`（不走安装步骤）做成**常驻进程**，从它的输出里认出：
//! - 一轮构建结束（`--summary all` 时每轮最后打印一行 `Build Summary:`）：这一轮的全部输出、成没成（`round`）；
//!   mat 的 check 和测试按轮取结果（改一行之后不到一秒）；
//! - 产物编好了：构建脚本里的 `cmd /c echo zw-ready <产物路径>` 在每次编成功后打印一行（热重载拿 DLL 用 `poll`；
//!   mat check 拿测试程序用 `Round.artifact`）；
//! - 编译失败：`Build Summary: ... failed` 之前出现的 `error:` 行，攒起来给界面出横幅（旧代码继续跑，`poll`）。
//!
//! 为什么常驻：Zig 0.17 的增量编译结果只在常驻编译器进程的内存里（`.zcs` 只写不读），编译器一退出，
//! 下次源码没改也要从头编（IDE 的插件 100～150 秒）。所以后台构建不跟着调用方退出：调用方下次启动时它还活着、参数也一样，
//! 就接上它（读它的日志），不再起新的；只有开机后第一次、参数变了、它没了才重起。
//!
//! 状态目录（调用方给，每个后台构建一个，如 `.zig-cache/hot/hot-ide`、`.zig-cache/mat-watch/<步骤>`）里：
//! - `cache/`：这个后台构建自己的本地缓存（`--cache-dir`）。`--watch` 监视着配置步骤的输入，同一个缓存里别的
//!   `zig build`（IDE 启动时的 `zig build -l`、读构建图的 `--listen=-`、别的后台构建）一碰它，watch 就重新配置、
//!   丢掉增量编译器、从头再编（2026-12-05 实测），分开缓存后互不干扰；
//! - `watch.log`：常驻进程的标准输出和错误；`watch.pid`：第一行进程号，第二行完整命令（判断参数变了没有）。
const std = @import("std");
const platform = @import("platform");

pub const ready_marker = "zw-ready ";

/// `poll` 的结果：文字活到下一次 `poll`
pub const Event = union(enum) {
    ready: []const u8,
    failed: []const u8,
};

/// 一轮构建：序号（从 1 起）、成没成、这一轮的输出（含最后的 Build Summary 行）、结束时的墙上时间
pub const Round = struct {
    seq: u64,
    ok: bool,
    text: []u8,
    /// std.Io.Clock.real 的纳秒
    at: i96,
    /// 最近一次跑了测试的那一轮的摘要（这一轮测试是缓存的、摘要里没有测试数时，告诉调用方测试结果没变）
    tests: ?[]u8 = null,
    /// 最近一次 `zw-ready` 报的产物路径（编好的 DLL / 测试程序；这一轮没重编时是之前的）
    artifact: ?[]u8 = null,
    /// 这一轮是常驻进程没打印 Build Summary 就退出了（读线程接着会重起它）
    exited: bool = false,
};

pub const Options = struct {
    /// 有新结果时调（热重载给 platform.wake，叫醒界面线程）
    notify: ?*const fn () void = null,
    /// 接上已有的常驻进程时从日志开头重读（拿到它最近一轮的结果；mat 要），否则只读之后的（热重载：之前的输出是上一个程序的事）
    replay: bool = false,
};

pub const BuildWatch = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    options: Options,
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
    /// 读线程已经退了（重起常驻进程失败、内存不够）：不会再有新的一轮，调用方要丢掉它重新起
    reader_gone: std.atomic.Value(bool) = .init(false),
    mutex: std.Io.Mutex = .init,
    /// 下面几个在锁里：这一轮构建攒下的错误行、等着交出去的结果、这一轮的输出和上一轮
    errors: std.ArrayList(u8) = .empty,
    ready: ?[]u8 = null,
    failed: ?[]u8 = null,
    round_text: std.ArrayList(u8) = .empty,
    last: ?Round = null,
    last_tests: ?[]u8 = null,
    /// 最近一次 zw-ready 报的产物路径（round 带出去；ready 是给 poll 取走的）
    last_artifact: ?[]u8 = null,
    /// 上一次 poll 交出去的文字（下一次 poll 时释放）
    handed: ?[]u8 = null,
    /// 这次是接上了已有的常驻进程（没有新起）
    attached: bool = false,

    const max_error_bytes = 4096;
    /// 一轮的输出最多留这么多（测试打印很多时只留开头：编译错误在前面）
    const max_round_bytes = 512 * 1024;

    /// 起或接上后台构建。argv 是 `zig build <步骤> --watch ...`（不含 `--cache-dir`，这里按状态目录加）
    pub fn start(gpa: std.mem.Allocator, io: std.Io, argv: []const []const u8, dir: []const u8, options: Options) !*BuildWatch {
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
        w.* = .{ .gpa = gpa, .io = io, .options = options, .argv = full, .command = command, .log_path = log_path, .pid_path = pid_path };
        if (w.existing()) |pid| {
            w.pid = pid;
            w.attached = true;
            if (!options.replay) {
                const file = try std.Io.Dir.cwd().openFile(io, log_path, .{});
                defer file.close(io);
                w.offset = file.length(io) catch 0;
            }
            std.log.info("build watch: attached to the running build (pid {d})", .{pid});
        } else try w.spawn();
        w.reader = try std.Thread.spawn(.{}, tailLoop, .{w});
        return w;
    }

    /// 停：只停读日志，常驻进程留着给下次（要停它：`kill`，或结束 watch.pid 里的进程树）
    pub fn stop(w: *BuildWatch) void {
        w.stopping.store(true, .release);
        if (w.reader) |t| t.join();
        w.freeState();
        w.gpa.free(w.argv[w.argv.len - 1]);
        w.gpa.free(w.argv);
        w.gpa.free(w.command);
        w.gpa.free(w.log_path);
        w.gpa.free(w.pid_path);
        w.gpa.destroy(w);
    }

    /// 读日志攒下的状态（锁里那几个）
    fn freeState(w: *BuildWatch) void {
        w.errors.deinit(w.gpa);
        w.round_text.deinit(w.gpa);
        if (w.last) |r| w.gpa.free(r.text);
        for ([_]?[]u8{ w.last_tests, w.last_artifact, w.ready, w.failed, w.handed }) |x| if (x) |s| w.gpa.free(s);
    }

    /// 连同常驻进程一起结束（腾内存）
    pub fn kill(w: *BuildWatch) void {
        platform.killProcessTree(w.gpa, w.io, w.pid);
        std.Io.Dir.cwd().deleteFile(w.io, w.pid_path) catch {};
        w.stop();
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
        std.log.info("build watch: started (pid {d}): {s}", .{ w.pid, w.command });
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

    /// 最近结束的一轮（文字复制到 a）；还没有完整的一轮是 null
    pub fn round(w: *BuildWatch, a: std.mem.Allocator) !?Round {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        const r = w.last orelse return null;
        return .{
            .seq = r.seq,
            .ok = r.ok,
            .text = try a.dupe(u8, r.text),
            .at = r.at,
            .tests = if (w.last_tests) |s| try a.dupe(u8, s) else null,
            .artifact = if (w.last_artifact) |s| try a.dupe(u8, s) else null,
            .exited = r.exited,
        };
    }

    /// 还会不会有新的一轮：读线程退了就不会（调用方丢掉它重新起）
    pub fn usable(w: *const BuildWatch) bool {
        return !w.reader_gone.load(.acquire);
    }

    /// 常驻进程还在不在
    pub fn alive(w: *const BuildWatch) bool {
        return platform.processRunning(w.pid, "zig.exe");
    }

    /// 常驻进程树用过的 CPU 时间（100 ns）：涨着就是在编；进程没了是 null
    pub fn cpu(w: *const BuildWatch) ?u64 {
        return platform.processTreeCpu(w.pid);
    }

    /// 读线程：跟着日志往下读（没有新内容时睡 30 ms），一行一行认；常驻进程没了就重起一个
    fn tailLoop(w: *BuildWatch) void {
        defer w.reader_gone.store(true, .release);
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
                    if (pending.items.len > 0) w.onLine(std.mem.trimEnd(u8, pending.items, "\r\n"));
                    pending.clearRetainingCapacity();
                    w.exitRound();
                    w.spawn() catch |err| {
                        // 重起失败：算失败的一轮（带上系统错误码）交出去。原来只 report（热重载看的），
                        // mat check 等的是一轮结果，干等到「卡住」的上限（15 分钟）（实际碰到）
                        var mb: [160]u8 = undefined;
                        const msg = std.fmt.bufPrint(&mb, "error: restarting the resident build failed: {t} (system error {d})", .{ err, platform.lastSpawnError() }) catch "error: restarting the resident build failed";
                        w.onLine(msg);
                        w.onLine("Build Summary: build exited (failed)");
                        w.report(msg);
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

    fn notify(w: *BuildWatch) void {
        if (w.options.notify) |f| f();
    }

    fn report(w: *BuildWatch, msg: []const u8) void {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        const copy = w.gpa.dupe(u8, msg) catch return;
        if (w.failed) |old| w.gpa.free(old);
        w.failed = copy;
        w.notify();
    }

    /// 常驻进程没打印 Build Summary 就退出了（没有这个步骤、构建脚本编不过）：它的输出算失败的一轮。
    /// 原来没有这一轮，调用方等不到结果、读线程一秒一次地重起，mat check 卡到冷编的上限（15 分钟）才放弃（实际碰到）
    fn exitRound(w: *BuildWatch) void {
        w.mutex.lockUncancelable(w.io);
        const empty = w.round_text.items.len == 0;
        w.mutex.unlock(w.io);
        if (empty) return;
        w.onLine("error: the build exited without a summary");
        w.onLine("Build Summary: build exited (failed)");
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        if (w.last) |*r| r.exited = true;
    }

    fn onLine(w: *BuildWatch, line: []const u8) void {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        const summary = std.mem.startsWith(u8, line, "Build Summary:");
        if (w.round_text.items.len + line.len < max_round_bytes or summary) {
            w.round_text.appendSlice(w.gpa, line) catch {};
            w.round_text.append(w.gpa, '\n') catch {};
        }
        if (summary) {
            // 一轮结束（成功的也有：调用方要加 --summary all）
            const failed = std.mem.find(u8, line, "failed") != null;
            if (std.mem.find(u8, line, " tests ") != null) if (w.gpa.dupe(u8, line)) |copy| {
                if (w.last_tests) |old| w.gpa.free(old);
                w.last_tests = copy;
            } else |_| {};
            if (w.round_text.toOwnedSlice(w.gpa)) |text| {
                const seq = if (w.last) |r| r.seq + 1 else 1;
                if (w.last) |r| w.gpa.free(r.text);
                w.last = .{ .seq = seq, .ok = !failed, .text = text, .at = std.Io.Clock.real.now(w.io).nanoseconds };
            } else |_| w.round_text.clearRetainingCapacity();
            w.notify();
        }
        if (std.mem.startsWith(u8, line, ready_marker)) {
            const path = w.gpa.dupe(u8, line[ready_marker.len..]) catch return;
            if (w.ready) |old| w.gpa.free(old);
            w.ready = path;
            if (w.gpa.dupe(u8, path)) |copy| {
                if (w.last_artifact) |old| w.gpa.free(old);
                w.last_artifact = copy;
            } else |_| {}
            w.errors.clearRetainingCapacity();
            w.notify();
        } else if (summary and std.mem.find(u8, line, "failed") != null) {
            const msg = w.gpa.dupe(u8, if (w.errors.items.len > 0) w.errors.items else line) catch return;
            if (w.failed) |old| w.gpa.free(old);
            w.failed = msg;
            w.errors.clearRetainingCapacity();
            w.notify();
        } else if (summary) {
            w.errors.clearRetainingCapacity();
        } else if (std.mem.find(u8, line, "error:") != null and !std.mem.startsWith(u8, line, "error: the following") and w.errors.items.len < max_error_bytes) {
            if (w.errors.items.len > 0) w.errors.append(w.gpa, '\n') catch return;
            w.errors.appendSlice(w.gpa, line) catch return;
        }
    }
};

test "后台构建：常驻进程没打印 Build Summary 就退出了，输出算失败的一轮；没有输出就不算" {
    const t = std.testing;
    var w: BuildWatch = .{ .gpa = t.allocator, .io = t.io, .options = .{}, .argv = &.{}, .command = &.{}, .log_path = &.{}, .pid_path = &.{} };
    defer w.freeState();
    w.exitRound();
    try t.expect((try w.round(t.allocator)) == null);
    w.onLine("error: no step named '导入'");
    w.exitRound();
    const r = (try w.round(t.allocator)).?;
    defer t.allocator.free(r.text);
    try t.expect(!r.ok and r.exited);
    try t.expect(std.mem.find(u8, r.text, "no step named") != null);
}

test "后台构建：按 Build Summary 分轮（成败、输出），编好的标记和失败的错误行照旧" {
    const t = std.testing;
    var w: BuildWatch = .{ .gpa = t.allocator, .io = t.io, .options = .{}, .argv = &.{}, .command = &.{}, .log_path = &.{}, .pid_path = &.{} };
    defer w.freeState();
    w.onLine("src/a.zig:3:5: error: expected ';'");
    w.onLine("Build Summary: 2/3 steps succeeded (1 failed)");
    var r = (try w.round(t.allocator)).?;
    try t.expect(!r.ok and r.seq == 1);
    try t.expect(std.mem.find(u8, r.text, "expected ';'") != null);
    t.allocator.free(r.text);
    try t.expectEqualStrings("src/a.zig:3:5: error: expected ';'", w.poll().?.failed);
    w.onLine("zw-ready x.dll");
    w.onLine("Build Summary: 3/3 steps succeeded; 5/5 tests passed");
    r = (try w.round(t.allocator)).?;
    try t.expect(r.ok and r.seq == 2);
    try t.expect(std.mem.find(u8, r.text, "5/5 tests passed") != null);
    try t.expect(std.mem.find(u8, r.text, "expected") == null);
    t.allocator.free(r.text);
    t.allocator.free(r.tests.?);
    try t.expectEqualStrings("x.dll", r.artifact.?);
    t.allocator.free(r.artifact.?);
    try t.expectEqualStrings("x.dll", w.poll().?.ready);
    // 测试缓存的一轮：摘要里没有测试数，带着上次的
    w.onLine("Build Summary: 3/3 steps succeeded");
    r = (try w.round(t.allocator)).?;
    t.allocator.free(r.text);
    try t.expectEqualStrings("Build Summary: 3/3 steps succeeded; 5/5 tests passed", r.tests.?);
    t.allocator.free(r.tests.?);
    // 这一轮没重编：产物还是上次的
    try t.expectEqualStrings("x.dll", r.artifact.?);
    t.allocator.free(r.artifact.?);
}
