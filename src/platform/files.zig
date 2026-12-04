//! 外部文件选择的元数据。目录枚举在工作线程进行，按选择顺序交还每一批；文件的内容由调用方读取。
const std = @import("std");
const types = switch (platform.os) {
    .windows => @import("windows/file_types.zig"),
};
const platform = @import("root.zig");

pub const Entry = struct {
    path: []const u8,
    /// 目录模式从被选目录的名字起算，分隔符统一为 /。
    relative_path: []const u8 = "",
    mime: []const u8 = "",
    problem: ?enum { directory, unreadable, unsupported } = null,

    pub fn name(e: Entry) []const u8 {
        return std.Io.Dir.path.basename(e.path);
    }

    /// 界面用的 UTF-8。真实 WTF-8 路径另存，遇到未配对的 UTF-16 代理项时只替换显示文字。
    pub fn displayName(e: Entry, arena: std.mem.Allocator) []const u8 {
        const label = if (e.relative_path.len != 0) e.relative_path else e.name();
        if (std.unicode.utf8ValidateSlice(label)) return label;
        return std.unicode.wtf8ToUtf8LossyAlloc(arena, label) catch "�";
    }

    pub fn matches(e: Entry, accept: []const u8) bool {
        if (e.problem != null) return false;
        var has_rule = false;
        var it = std.mem.splitScalar(u8, accept, ',');
        while (it.next()) |raw| {
            const rule = std.mem.trim(u8, raw, " \t\r\n");
            if (rule.len == 0) continue;
            has_rule = true;
            if (rule[0] == '.') {
                if (types.matchesExtension(e.name(), rule)) return true;
            } else if (types.matchesMime(rule, e.mime)) return true;
        }
        return !has_rule;
    }
};
pub const Batch = struct { target: u64, entries: []const Entry = &.{}, status: enum { selected, cancelled, failed } = .selected };

pub const Job = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    paths: []const u8,
    directory: bool,
    result: Batch,
    done: std.atomic.Value(bool) = .init(false),
    stop: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    pub fn destroy(j: *Job) void {
        j.stop.store(true, .release);
        if (j.thread) |t| t.join();
        const gpa = j.arena.child_allocator;
        j.arena.deinit();
        gpa.destroy(j);
    }

    fn run(j: *Job) void {
        j.collect() catch |err| {
            j.result.status = if (err == error.Cancelled) .cancelled else .failed;
        };
        j.done.store(true, .release);
        platform.wake();
    }

    fn collect(j: *Job) !void {
        const a = j.arena.allocator();
        var files: std.ArrayList(Entry) = .empty;
        var mimes: std.StringHashMapUnmanaged([]const u8) = .empty;
        const Directory = struct { path: []const u8, relative: []const u8, follow: bool = false };
        var dirs: std.ArrayList(Directory) = .empty;
        var roots = std.mem.tokenizeScalar(u8, j.paths, '\n');
        while (roots.next()) |path| {
            if (j.stop.load(.acquire)) return error.Cancelled;
            const name = std.Io.Dir.path.basename(path);
            const relative = if (j.directory) name else "";
            const stat = std.Io.Dir.cwd().statFile(j.io, path, .{ .follow_symlinks = false }) catch {
                try files.append(a, .{ .path = path, .relative_path = relative, .problem = .unreadable });
                continue;
            };
            const kind = try types.entryKind(a, path, stat.kind);
            if ((kind != .directory and kind != .sym_link) or !j.directory) {
                try files.append(a, .{ .path = path, .relative_path = relative, .problem = switch (kind) {
                    .file => null,
                    .directory, .sym_link => .directory,
                    else => .unsupported,
                } });
                continue;
            }
            const start = files.items.len;
            try dirs.append(a, .{ .path = path, .relative = name, .follow = kind == .sym_link });
            while (dirs.pop()) |sub| {
                if (j.stop.load(.acquire)) return error.Cancelled;
                var dir = std.Io.Dir.cwd().openDir(j.io, sub.path, .{ .iterate = true, .follow_symlinks = sub.follow }) catch {
                    try files.append(a, .{ .path = sub.path, .relative_path = sub.relative, .problem = .unreadable });
                    continue;
                };
                defer dir.close(j.io);
                var it = dir.iterate();
                while (it.next(j.io) catch {
                    try files.append(a, .{ .path = sub.path, .relative_path = sub.relative, .problem = .unreadable });
                    break;
                }) |child| {
                    if (j.stop.load(.acquire)) return error.Cancelled;
                    const full = try std.Io.Dir.path.join(a, &.{ sub.path, child.name });
                    const rel = if (sub.relative.len == 0) try a.dupe(u8, child.name) else try a.print("{s}/{s}", .{ sub.relative, child.name });
                    const child_kind = try types.entryKind(a, full, child.kind);
                    if (child_kind == .directory) {
                        try dirs.append(a, .{ .path = full, .relative = rel });
                    } else try files.append(a, .{ .path = full, .relative_path = rel, .problem = if (child_kind == .file) null else .unsupported });
                }
            }
            std.mem.sort(Entry, files.items[start..], {}, struct {
                fn less(_: void, x: Entry, y: Entry) bool {
                    return std.mem.order(u8, x.relative_path, y.relative_path) == .lt;
                }
            }.less);
        }
        for (files.items) |*entry| {
            if (j.stop.load(.acquire)) return error.Cancelled;
            if (entry.problem != null) continue;
            const ext = std.Io.Dir.path.extension(entry.path);
            const cached = try mimes.getOrPut(a, ext);
            if (!cached.found_existing) cached.value_ptr.* = try types.mimeOf(a, ext);
            entry.mime = cached.value_ptr.*;
        }
        j.result.entries = files.items;
    }
};

/// 同时只枚举一批，工作完成后唤醒等待事件的窗口。take 返回的结果由宿主用完后 destroy。
pub const Queue = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    pending: std.ArrayList(*Job) = .empty,

    pub fn deinit(q: *Queue) void {
        for (q.pending.items) |j| j.destroy();
        q.pending.deinit(q.gpa);
    }

    pub fn submit(q: *Queue, target: u64, paths: []const u8, directory: bool) !void {
        try q.enqueue(.{ .target = target }, paths, directory);
    }

    pub fn finish(q: *Queue, target: u64, status: @FieldType(Batch, "status")) !void {
        std.debug.assert(status != .selected);
        try q.enqueue(.{ .target = target, .status = status }, "", false);
    }

    fn enqueue(q: *Queue, batch: Batch, paths: []const u8, directory: bool) !void {
        const j = try q.gpa.create(Job);
        j.* = .{ .arena = .init(q.gpa), .io = q.io, .paths = "", .directory = directory, .result = batch };
        errdefer j.destroy();
        j.paths = try j.arena.allocator().dupe(u8, paths);
        try q.pending.append(q.gpa, j);
        if (q.pending.items.len == 1) q.start();
    }

    fn start(q: *Queue) void {
        const j = q.pending.items[0];
        if (j.stop.load(.acquire)) j.result.status = .cancelled;
        if (j.result.status != .selected) {
            j.done.store(true, .release);
            platform.wake();
            return;
        }
        j.thread = std.Thread.spawn(.{}, Job.run, .{j}) catch {
            j.result.status = .failed;
            j.done.store(true, .release);
            platform.wake();
            return;
        };
    }

    pub fn ready(q: *const Queue) bool {
        return q.pending.items.len != 0 and q.pending.items[0].done.load(.acquire);
    }

    pub fn take(q: *Queue) ?*Job {
        if (!q.ready()) return null;
        const j = q.pending.orderedRemove(0);
        if (j.thread) |t| t.join();
        j.thread = null;
        if (q.pending.items.len > 0) q.start();
        return j;
    }
};

/// 等“另存为”结果的文件：宿主 `add` 一份内容、拿到标号去调 `Window.requestSavePath`，`save_path` 事件回来时 `finish`：
/// 选了路径就写进去，取消或失败就丢掉。内容用 gpa 复制一份（对话框是异步的，要活过好几帧）
pub const Saves = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    pending: std.ArrayList(Pending) = .empty,
    next_tag: u32 = 1,

    const Pending = struct { tag: u32, bytes: []u8 };

    pub fn deinit(s: *Saves) void {
        for (s.pending.items) |p| s.gpa.free(p.bytes);
        s.pending.deinit(s.gpa);
    }

    /// 记下要存的内容（复制一份），返回给 requestSavePath 的标号
    pub fn add(s: *Saves, bytes: []const u8) error{OutOfMemory}!u32 {
        const copy = try s.gpa.dupe(u8, bytes);
        errdefer s.gpa.free(copy);
        const tag = s.next_tag;
        s.next_tag +%= 1;
        if (s.next_tag == 0) s.next_tag = 1;
        try s.pending.append(s.gpa, .{ .tag = tag, .bytes = copy });
        return tag;
    }

    /// 对话框的结果：选了路径就写文件（覆盖），取消、失败就丢掉；不是自己的标号返回 false
    pub fn finish(s: *Saves, tag: u32, result: platform.SaveDialogResult) error{WriteFailed}!bool {
        const k = for (s.pending.items, 0..) |p, k| {
            if (p.tag == tag) break k;
        } else return false;
        const p = s.pending.orderedRemove(k);
        defer s.gpa.free(p.bytes);
        switch (result) {
            .chosen => |path| std.Io.Dir.cwd().writeFile(s.io, .{ .sub_path = path, .data = p.bytes }) catch return error.WriteFailed,
            .cancelled, .failed => {},
        }
        return true;
    }
};

test "另存为：选了路径就写入内容，取消的丢掉，别人的标号不管" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(dir);
    const path = try std.Io.Dir.path.join(t.allocator, &.{ dir, "out.csv" });
    defer t.allocator.free(path);
    var s: Saves = .{ .gpa = t.allocator, .io = t.io };
    defer s.deinit();
    const a = try s.add("a,b\n1,2\n");
    const b = try s.add("不存");
    try t.expect(!try s.finish(999, .cancelled));
    try t.expect(try s.finish(b, .cancelled));
    try t.expect(try s.finish(a, .{ .chosen = path }));
    const back = try tmp.dir.readFileAlloc(t.io, "out.csv", t.allocator, .limited(64));
    defer t.allocator.free(back);
    try t.expectEqualStrings("a,b\n1,2\n", back);
    try t.expectEqual(@as(usize, 0), s.pending.items.len);
}

test "文件批次：后台任务按发起顺序交付，未开始的过期目录无需启动线程" {
    const t = std.testing;
    const io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", t.allocator);
    defer t.allocator.free(dir);
    const missing = try std.Io.Dir.path.join(t.allocator, &.{ dir, "absent.txt" });
    defer t.allocator.free(missing);
    var q: Queue = .{ .gpa = t.allocator, .io = io };
    defer q.deinit();
    try q.finish(1, .cancelled);
    try q.submit(2, missing, false);
    try q.finish(3, .failed);
    try q.submit(4, dir, true);
    q.pending.items[3].stop.store(true, .release);
    for (1..5) |target| {
        const start = std.Io.Clock.awake.now(io);
        while (!q.ready()) {
            if (start.untilNow(io, .awake).nanoseconds > 5 * std.time.ns_per_s) return error.FileSelectionTimeout;
            try std.Io.sleep(io, .fromMilliseconds(1), .awake);
        }
        const job = q.take().?;
        defer job.destroy();
        try t.expectEqual(@as(u64, target), job.result.target);
        switch (target) {
            1, 4 => try t.expect(job.result.status == .cancelled),
            2 => {
                try t.expect(job.result.status == .selected and job.result.entries.len == 1);
                try t.expect(job.result.entries[0].problem == .unreadable);
            },
            3 => try t.expect(job.result.status == .failed),
            else => unreachable,
        }
    }
    try t.expect(q.take() == null);
}

test "文件夹枚举：一百个以上条目、中文相对路径、缺失路径与普通模式" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "assets/sub");
    for (0..105) |i| {
        var buf: [64]u8 = undefined;
        const path = try std.mem.print(&buf, "assets/sub/图纸-{d}.png", .{i});
        try tmp.dir.writeFile(io, .{ .sub_path = path, .data = "" });
    }
    const base = try tmp.dir.realPathFileAlloc(io, "assets", a);
    defer a.free(base);
    const missing = try std.Io.Dir.path.join(a, &.{ base, "missing.txt" });
    defer a.free(missing);
    const paths = try a.print("{s}\n{s}", .{ base, missing });
    defer a.free(paths);
    var j: Job = .{ .arena = .init(a), .io = io, .paths = paths, .directory = true, .result = .{ .target = 9 } };
    defer j.arena.deinit();
    try j.collect();
    try std.testing.expectEqual(106, j.result.entries.len);
    const first = j.result.entries[0];
    try std.testing.expectEqualStrings("assets/sub/图纸-0.png", first.relative_path);
    try std.testing.expectEqualStrings("image/png", first.mime);
    try std.testing.expect(j.result.entries[105].problem == .unreadable);
    j.directory = false;
    try j.collect();
    try std.testing.expectEqual(2, j.result.entries.len);
    try std.testing.expect(j.result.entries[0].problem == .directory);
    j.stop.store(true, .release);
    try std.testing.expectError(error.Cancelled, j.collect());
}

test "文件筛选：大小写、扩展名、媒体通配符、无类型文件和纯空白规则" {
    const item: Entry = .{ .path = "C:\\图纸\\pack.TAR.GZ" };
    try std.testing.expect(item.matches(" .csv, .tar.gz "));
    try std.testing.expect((Entry{ .path = "图册.ÄBC" }).matches(".äbc"));
    const odd: Entry = .{ .path = "a\xed\xa0\x80.png" };
    var a: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer a.deinit();
    try std.testing.expectEqualStrings("a�.png", odd.displayName(a.allocator()));
    try std.testing.expectEqualStrings("a\xed\xa0\x80.png", odd.path);
    try std.testing.expect(!item.matches("application/json"));
    try std.testing.expect(item.matches(" ,  , "));
    const pic: Entry = .{ .path = "a", .mime = "IMAGE/JPEG" };
    try std.testing.expect(pic.matches("image/*"));
    try std.testing.expect(pic.matches(" .png, image/jpeg"));
    try std.testing.expect(!(Entry{ .path = "missing.txt", .problem = .unreadable }).matches(""));
}
