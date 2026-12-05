//! 在后台跑 `zig build <步骤> --watch -fincremental`（不走安装步骤），从它的输出里认出两件事：
//! - 插件编好了：构建脚本里的通知工具（tools/hot-notify）在每次编成功后打印 `zw-hot-ready <DLL 路径>`；
//! - 编译失败：`Build Summary: ... failed` 之前出现的 `error:` 行，攒起来给界面出横幅（旧代码继续跑）。
//! `zig build` 自己还会起构建器和编译器进程，放进一个进程组，停的时候连同子进程一起结束。
const std = @import("std");
const platform = @import("platform");

pub const ready_marker = "zw-hot-ready ";

/// 后台构建用自己的本地缓存目录（`--cache-dir`）。`--watch` 监视着配置步骤的输入，同一个缓存里别的
/// `zig build`（IDE 启动时列步骤的 `zig build -l`、读构建图的 `--listen=-`）一碰它，watch 就重新配置、丢掉常驻的
/// 增量编译器，从头再编一遍（IDE 的界面插件要 100 多秒；2026-12-05 实测）。分开缓存后互不干扰
pub const cache_dir = ".zig-cache/hot-watch";

/// `poll` 的结果：文字活到下一次 `poll`
pub const Event = union(enum) {
    ready: []const u8,
    failed: []const u8,
};

pub const BuildWatch = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    child: std.process.Child,
    group: platform.ProcessGroup,
    readers: [2]?std.Thread = .{ null, null },
    mutex: std.Io.Mutex = .init,
    /// 下面三个在锁里：这一轮构建攒下的错误行、等着交出去的结果
    errors: std.ArrayList(u8) = .empty,
    ready: ?[]u8 = null,
    failed: ?[]u8 = null,
    /// 上一次 poll 交出去的文字（下一次 poll 时释放）
    handed: ?[]u8 = null,

    const max_error_bytes = 4096;

    /// 起后台构建。argv 是完整命令（如 `zig build hot-ui-demo --watch -fincremental`）
    pub fn start(gpa: std.mem.Allocator, io: std.Io, argv: []const []const u8) !*BuildWatch {
        const w = try gpa.create(BuildWatch);
        errdefer gpa.destroy(w);
        const group = try platform.ProcessGroup.create();
        errdefer group.close();
        w.* = .{ .gpa = gpa, .io = io, .group = group, .child = try std.process.spawn(io, .{ .argv = argv, .stdout = .pipe, .stderr = .pipe, .stdin = .ignore, .create_no_window = true }) };
        errdefer w.child.kill(io);
        try group.add(w.child.id.?);
        w.readers[0] = try std.Thread.spawn(.{}, readLoop, .{ w, w.child.stdout.? });
        w.readers[1] = try std.Thread.spawn(.{}, readLoop, .{ w, w.child.stderr.? });
        return w;
    }

    /// 停：结束整组进程（管道断开，读线程读到结尾退出）
    pub fn stop(w: *BuildWatch) void {
        w.group.close();
        w.child.kill(w.io);
        for (w.readers) |t| if (t) |x| x.join();
        w.errors.deinit(w.gpa);
        if (w.ready) |s| w.gpa.free(s);
        if (w.failed) |s| w.gpa.free(s);
        if (w.handed) |s| w.gpa.free(s);
        w.gpa.destroy(w);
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

    fn readLoop(w: *BuildWatch, file: std.Io.File) void {
        var buf: [16 * 1024]u8 = undefined;
        var r = file.readerStreaming(w.io, &buf);
        while (true) {
            const next = r.interface.takeDelimiter('\n') catch |e| switch (e) {
                // 一行太长（如很长的命令行）：丢掉这一段接着读
                error.StreamTooLong => {
                    r.interface.toss(r.interface.bufferedLen());
                    continue;
                },
                error.ReadFailed => return,
            };
            const line = next orelse return;
            w.onLine(std.mem.trimEnd(u8, line, "\r"));
        }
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
