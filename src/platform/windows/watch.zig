//! 文件监视：盯住几个目录（可以连子目录），文件增、删、改、改名时出事件，引擎线程 `poll` 取。
//! 用途：热重载（源码、着色器、资源）、主题 jsonc 改了重新读。world_engine 没有这个，参考 Zig 0.17.1 构建系统的
//! `lib/compiler/Maker/Watch.zig`（它用 NtNotifyChangeDirectoryFileEx + APC，单线程轮询；我们要跟窗口事件一起睡，
//! 所以改用后台线程 + 完成端口）。
//!
//! 设计（自己定的）：
//! - 一个监视线程、一个完成端口。加目录、开始监听、去掉目录、退出都是投给完成端口的包，目录的状态只有监视线程碰，
//!   不用跨线程同步 I/O；
//! - 事件两个缓冲轮换（和窗口事件一样）：路径相对被监视的目录、分隔符统一 `/`，切片活到下一次 `poll`；
//!   紧挨着的同一个文件的"改了"合并成一条（编辑器保存一次常常连发两三条）；有新事件就 `wake` 叫醒引擎线程；
//! - 缓冲区溢出（短时间改了太多文件）发 `overflow`，上层重新扫描；目录本身被删、权限没了发 `failed`，这个监视停了。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");
const wake = @import("wake.zig").wake;
const Allocator = std.mem.Allocator;

/// 完成包里没有 OVERLAPPED 时，传输字节数一栏放命令
const Command = enum(u32) { start = 1, remove = 2, quit = 3 };

const notify_filter = win.FILE_NOTIFY_CHANGE_FILE_NAME | win.FILE_NOTIFY_CHANGE_DIR_NAME | win.FILE_NOTIFY_CHANGE_SIZE | win.FILE_NOTIFY_CHANGE_LAST_WRITE | win.FILE_NOTIFY_CHANGE_CREATION;

/// 一个被监视的目录（监视线程拥有）
const Dir = struct {
    id: root.WatchId,
    handle: win.HANDLE,
    recursive: bool,
    state: enum { idle, listening, failed } = .idle,
    removing: bool = false,
    ov: win.OVERLAPPED = .{},
    /// 64 KB 是网络路径上的上限（ReadDirectoryChangesW 的文档）
    buffer: [64 * 1024]u8 align(@alignOf(win.FILE_NOTIFY_INFORMATION)) = undefined,

    fn listen(d: *Dir) bool {
        d.ov = .{};
        if (win.ReadDirectoryChangesW(d.handle, &d.buffer, d.buffer.len, @intFromBool(d.recursive), notify_filter, null, &d.ov, null) == 0) {
            d.state = .failed;
            return false;
        }
        d.state = .listening;
        return true;
    }
};

/// 事件在缓冲里先记文字的位置，取的时候再拼切片
const Raw = struct { watch: root.WatchId, kind: root.FileEventKind, start: u32, len: u32 };

pub const FileWatcher = struct {
    gpa: Allocator,
    port: win.HANDLE,
    thread: std.Thread,
    lock: win.Lock = .{},
    /// 下面几个在锁里
    pending: std.ArrayList(Raw) = .empty,
    pending_text: std.ArrayList(u8) = .empty,
    /// 还没去掉的目录（`remove` 按 id 找；退出时监视线程把剩下的都去掉）
    dirs: std.ArrayList(*Dir) = .empty,
    next_id: u32 = 1,
    /// 下面是 `poll` 交出去的那一批（引擎线程）
    consumed: std.ArrayList(Raw) = .empty,
    consumed_text: std.ArrayList(u8) = .empty,
    events: std.ArrayList(root.FileEvent) = .empty,

    pub fn create(gpa: Allocator) root.WatchError!*FileWatcher {
        const self = try gpa.create(FileWatcher);
        errdefer gpa.destroy(self);
        const port = win.CreateIoCompletionPort(win.INVALID_HANDLE_VALUE, null, 0, 1) orelse return error.SystemResources;
        errdefer _ = win.CloseHandle(port);
        self.* = .{ .gpa = gpa, .port = port, .thread = undefined };
        self.thread = std.Thread.spawn(.{}, run, .{self}) catch return error.SystemResources;
        return self;
    }

    /// 停掉所有监视、等监视线程退出、释放
    pub fn destroy(self: *FileWatcher) void {
        _ = win.PostQueuedCompletionStatus(self.port, @intFromEnum(Command.quit), 0, null);
        self.thread.join();
        _ = win.CloseHandle(self.port);
        const gpa = self.gpa;
        self.pending.deinit(gpa);
        self.pending_text.deinit(gpa);
        self.dirs.deinit(gpa);
        self.consumed.deinit(gpa);
        self.consumed_text.deinit(gpa);
        self.events.deinit(gpa);
        gpa.destroy(self);
    }

    /// 开始监视一个目录（绝对路径，UTF-8，`/` 和 `\` 都行）；recursive 连子目录一起
    pub fn add(self: *FileWatcher, path: []const u8, options: struct { recursive: bool = false }) root.WatchError!root.WatchId {
        const w = std.unicode.wtf8ToWtf16LeAllocZ(self.gpa, path) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidWtf8 => error.InvalidUtf8,
        };
        defer self.gpa.free(w);
        const attrs = win.GetFileAttributesW(w.ptr);
        if (attrs == win.INVALID_FILE_ATTRIBUTES) return switch (win.GetLastError()) {
            win.ERROR_ACCESS_DENIED => error.AccessDenied,
            else => error.FileNotFound,
        };
        if (attrs & win.FILE_ATTRIBUTE_DIRECTORY == 0) return error.NotDir;
        const handle = win.CreateFileW(w.ptr, win.FILE_LIST_DIRECTORY, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, null, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OVERLAPPED, null);
        if (handle == win.INVALID_HANDLE_VALUE) return switch (win.GetLastError()) {
            win.ERROR_ACCESS_DENIED => error.AccessDenied,
            else => error.FileNotFound,
        };
        errdefer _ = win.CloseHandle(handle);
        const d = try self.gpa.create(Dir);
        errdefer self.gpa.destroy(d);
        // 完成键就是目录的地址
        if (win.CreateIoCompletionPort(handle, self.port, @intFromPtr(d), 0) == null) return error.SystemResources;

        self.lock.lock();
        defer self.lock.unlock();
        try self.dirs.ensureUnusedCapacity(self.gpa, 1);
        const id: root.WatchId = @enumFromInt(self.next_id);
        self.next_id += 1;
        d.* = .{ .id = id, .handle = handle, .recursive = options.recursive };
        self.dirs.appendAssumeCapacity(d);
        _ = win.PostQueuedCompletionStatus(self.port, @intFromEnum(Command.start), @intFromPtr(d), null);
        return id;
    }

    /// 停掉一个监视；之后不会再有它的事件（已经在待取缓冲里的照样交出）
    pub fn remove(self: *FileWatcher, id: root.WatchId) void {
        self.lock.lock();
        defer self.lock.unlock();
        for (self.dirs.items, 0..) |d, i| if (d.id == id) {
            _ = self.dirs.swapRemove(i);
            _ = win.PostQueuedCompletionStatus(self.port, @intFromEnum(Command.remove), @intFromPtr(d), null);
            return;
        };
    }

    /// 取出到目前为止的事件，不阻塞。返回的切片（和事件里的路径）活到下一次 poll
    pub fn poll(self: *FileWatcher) []const root.FileEvent {
        self.consumed.clearRetainingCapacity();
        self.consumed_text.clearRetainingCapacity();
        self.events.clearRetainingCapacity();
        self.lock.lock();
        std.mem.swap(std.ArrayList(Raw), &self.pending, &self.consumed);
        std.mem.swap(std.ArrayList(u8), &self.pending_text, &self.consumed_text);
        self.lock.unlock();
        self.events.ensureTotalCapacity(self.gpa, self.consumed.items.len) catch return &.{};
        for (self.consumed.items) |r| self.events.appendAssumeCapacity(.{ .watch = r.watch, .kind = r.kind, .path = self.consumed_text.items[r.start..][0..r.len] });
        return self.events.items;
    }

    // ─── 监视线程 ───

    fn run(self: *FileWatcher) void {
        var live: usize = 0;
        var quitting = false;
        while (!quitting or live > 0) {
            var bytes: win.DWORD = 0;
            var key: usize = 0;
            var ov: ?*win.OVERLAPPED = null;
            const ok = win.GetQueuedCompletionStatus(self.port, &bytes, &key, &ov, win.INFINITE) != 0;
            if (ov) |o| {
                // 一次读目录变化完成了（成功、出错或被取消）
                const d: *Dir = @fieldParentPtr("ov", o);
                d.state = .idle;
                if (d.removing) {
                    self.freeDir(d);
                    live -= 1;
                } else if (!ok) {
                    // 1022 ERROR_NOTIFY_ENUM_DIR：变化太多、缓冲装不下
                    if (win.GetLastError() == win.ERROR_NOTIFY_ENUM_DIR) {
                        self.push(d.id, .overflow, "");
                        if (!d.listen()) self.push(d.id, .failed, "");
                    } else self.push(d.id, .failed, "");
                } else {
                    if (bytes == 0) self.push(d.id, .overflow, "") else self.parse(d, bytes);
                    if (!d.listen()) self.push(d.id, .failed, "");
                }
                continue;
            }
            if (!ok) continue;
            switch (@as(Command, @enumFromInt(bytes))) {
                .start => {
                    const d: *Dir = @ptrFromInt(key);
                    live += 1;
                    if (!d.listen()) self.push(d.id, .failed, "");
                },
                .remove => {
                    const d: *Dir = @ptrFromInt(key);
                    if (self.beginRemove(d)) live -= 1;
                },
                .quit => {
                    quitting = true;
                    self.lock.lock();
                    const left = self.dirs.toOwnedSlice(self.gpa) catch &.{};
                    self.lock.unlock();
                    defer self.gpa.free(left);
                    for (left) |d| if (self.beginRemove(d)) {
                        live -= 1;
                    };
                },
            }
        }
    }

    /// 去掉一个目录：没在读就立刻释放（返回 true）；在读就取消，等取消的完成包到了再释放
    fn beginRemove(self: *FileWatcher, d: *Dir) bool {
        d.removing = true;
        if (d.state == .listening) {
            _ = win.CancelIoEx(d.handle, &d.ov);
            return false;
        }
        self.freeDir(d);
        return true;
    }

    fn freeDir(self: *FileWatcher, d: *Dir) void {
        _ = win.CloseHandle(d.handle);
        self.gpa.destroy(d);
    }

    /// 把一批 FILE_NOTIFY_INFORMATION 变成事件
    fn parse(self: *FileWatcher, d: *Dir, bytes: u32) void {
        var offset: usize = 0;
        // 最后一条可能不补齐，只要头 12 字节在就行
        while (offset + @offsetOf(win.FILE_NOTIFY_INFORMATION, "FileName") <= bytes) {
            const info: *const win.FILE_NOTIFY_INFORMATION = @ptrCast(@alignCast(&d.buffer[offset]));
            const name_ptr: [*]const u16 = @ptrCast(@alignCast(&d.buffer[offset + @offsetOf(win.FILE_NOTIFY_INFORMATION, "FileName")]));
            const name = name_ptr[0 .. info.FileNameLength / 2];
            const kind: ?root.FileEventKind = switch (info.Action) {
                win.FILE_ACTION_ADDED => .added,
                win.FILE_ACTION_REMOVED => .removed,
                win.FILE_ACTION_MODIFIED => .modified,
                win.FILE_ACTION_RENAMED_OLD_NAME => .renamed_from,
                win.FILE_ACTION_RENAMED_NEW_NAME => .renamed_to,
                else => null,
            };
            if (kind) |k| {
                // 文件名可能不是合法的 UTF-16（落单的代理），按 WTF-8 转，和 std.Io 的路径一致
                var buf: [std.fs.max_path_bytes]u8 = undefined;
                if (name.len * 3 <= buf.len) {
                    const n = std.unicode.wtf16LeToWtf8(&buf, name);
                    for (buf[0..n]) |*c| if (c.* == '\\') {
                        c.* = '/';
                    };
                    self.push(d.id, k, buf[0..n]);
                }
            }
            if (info.NextEntryOffset == 0) break;
            offset += info.NextEntryOffset;
        }
    }

    fn push(self: *FileWatcher, id: root.WatchId, kind: root.FileEventKind, path: []const u8) void {
        self.lock.lock();
        defer self.lock.unlock();
        // 紧挨着的同一个文件的"改了"合并
        if (kind == .modified) if (self.pending.getLastOrNull()) |last| {
            if (last.watch == id and last.kind == .modified and std.mem.eql(u8, self.pending_text.items[last.start..][0..last.len], path)) return;
        };
        const start: u32 = @intCast(self.pending_text.items.len);
        self.pending_text.appendSlice(self.gpa, path) catch return;
        self.pending.append(self.gpa, .{ .watch = id, .kind = kind, .start = start, .len = @intCast(path.len) }) catch {
            self.pending_text.shrinkRetainingCapacity(start);
            return;
        };
        wake();
    }
};

const testing = std.testing;

/// 等到收到满足条件的事件（最多 3 秒），把收到的事件拷进 out（路径拷进 text）
fn collectUntil(w: *FileWatcher, out: *std.ArrayList(root.FileEvent), text: *std.ArrayList(u8), done: *const fn ([]const root.FileEvent) bool) !void {
    var tries: usize = 0;
    while (!done(out.items) and tries < 300) : (tries += 1) {
        @import("wake.zig").waitEvents(10 * std.time.ns_per_ms);
        for (w.poll()) |e| {
            // 路径放进长期的缓冲；out 里的切片最后统一修
            try text.appendSlice(testing.allocator, e.path);
            try out.append(testing.allocator, .{ .watch = e.watch, .kind = e.kind, .path = e.path });
        }
        // 每轮修一次切片：text 可能搬家
        var at: usize = 0;
        for (out.items) |*e| {
            e.path = text.items[at..][0..e.path.len];
            at += e.path.len;
        }
    }
}

fn has(events: []const root.FileEvent, kind: root.FileEventKind, path: []const u8) bool {
    for (events) |e| if (e.kind == kind and std.mem.eql(u8, e.path, path)) return true;
    return false;
}

test "文件监视：增、改、改名、删、子目录，去掉后不再有事件" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "sub", .default_dir);
    const abs = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(abs);

    const w = try FileWatcher.create(gpa);
    defer w.destroy();
    const id = try w.add(abs, .{ .recursive = true });
    // 让监视线程先开始听
    std.Io.sleep(io, .fromMilliseconds(50), .awake) catch {};

    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "1" });
    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "22" });
    try tmp.dir.rename("a.txt", tmp.dir, "b.txt", io);
    try tmp.dir.writeFile(io, .{ .sub_path = "sub/c.txt", .data = "3" });
    try tmp.dir.deleteFile(io, "b.txt");

    var events: std.ArrayList(root.FileEvent) = .empty;
    defer events.deinit(gpa);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try collectUntil(w, &events, &text, struct {
        fn f(es: []const root.FileEvent) bool {
            return has(es, .removed, "b.txt") and has(es, .added, "sub/c.txt");
        }
    }.f);
    try testing.expect(has(events.items, .added, "a.txt"));
    try testing.expect(has(events.items, .modified, "a.txt"));
    try testing.expect(has(events.items, .renamed_from, "a.txt"));
    try testing.expect(has(events.items, .renamed_to, "b.txt"));
    try testing.expect(has(events.items, .added, "sub/c.txt"));
    try testing.expect(has(events.items, .removed, "b.txt"));
    for (events.items) |e| try testing.expectEqual(id, e.watch);

    // 去掉之后再改：没有事件
    w.remove(id);
    std.Io.sleep(io, .fromMilliseconds(50), .awake) catch {};
    _ = w.poll();
    try tmp.dir.writeFile(io, .{ .sub_path = "d.txt", .data = "4" });
    std.Io.sleep(io, .fromMilliseconds(100), .awake) catch {};
    try testing.expectEqual(0, w.poll().len);
}

test "文件监视：不递归时看不到子目录里的变化；路径不存在、不是目录时报错" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "sub", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "file.txt", .data = "x" });
    const abs = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(abs);

    const w = try FileWatcher.create(gpa);
    defer w.destroy();
    _ = try w.add(abs, .{});
    std.Io.sleep(io, .fromMilliseconds(50), .awake) catch {};
    try tmp.dir.writeFile(io, .{ .sub_path = "sub/inner.txt", .data = "1" });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.txt", .data = "1" });

    var events: std.ArrayList(root.FileEvent) = .empty;
    defer events.deinit(gpa);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try collectUntil(w, &events, &text, struct {
        fn f(es: []const root.FileEvent) bool {
            return has(es, .added, "top.txt");
        }
    }.f);
    try testing.expect(has(events.items, .added, "top.txt"));
    for (events.items) |e| try testing.expect(!std.mem.startsWith(u8, e.path, "sub/"));

    const missing = try std.fmt.allocPrint(gpa, "{s}/nope", .{abs});
    defer gpa.free(missing);
    try testing.expectError(error.FileNotFound, w.add(missing, .{}));
    const file = try std.fmt.allocPrint(gpa, "{s}/file.txt", .{abs});
    defer gpa.free(file);
    try testing.expectError(error.NotDir, w.add(file, .{}));
}
