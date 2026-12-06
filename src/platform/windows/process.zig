//! 进程级的东西：动态库（热重载装插件）、常驻进程（热重载在后台跑的 `zig build --watch`，跨程序重启活着）。
//! Zig 0.17.1 的 `std.DynLib` 不支持 Windows，这里直接用 LoadLibraryW / GetProcAddress；`std.process.spawn` 没有脱离作业对象、
//! 只继承指定句柄的选项，常驻进程直接用 CreateProcessW。
const std = @import("std");
const win = @import("win32.zig");

extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?win.HINSTANCE;
extern "kernel32" fn GetProcAddress(module: win.HINSTANCE, name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FreeLibrary(module: win.HINSTANCE) callconv(.winapi) win.BOOL;
extern "kernel32" fn GetLongPathNameW(short: [*:0]const u16, long: [*]u16, len: win.DWORD) callconv(.winapi) win.DWORD;
extern "kernel32" fn CopyFileW(from: [*:0]const u16, to: [*:0]const u16, fail_if_exists: win.BOOL) callconv(.winapi) win.BOOL;
extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: win.DWORD, share: win.DWORD, sa: ?*const SecurityAttributes, disposition: win.DWORD, flags: win.DWORD, template: ?win.HANDLE) callconv(.winapi) win.HANDLE;
extern "kernel32" fn CreateProcessW(app: ?[*:0]const u16, cmd: [*:0]u16, pa: ?*anyopaque, ta: ?*anyopaque, inherit: win.BOOL, flags: win.DWORD, env: ?*anyopaque, cwd: ?[*:0]const u16, si: *const StartupInfoEx, pi: *ProcessInformation) callconv(.winapi) win.BOOL;
extern "kernel32" fn InitializeProcThreadAttributeList(list: ?*anyopaque, count: win.DWORD, flags: win.DWORD, size: *usize) callconv(.winapi) win.BOOL;
extern "kernel32" fn UpdateProcThreadAttribute(list: *anyopaque, flags: win.DWORD, attribute: usize, value: *const anyopaque, size: usize, prev: ?*anyopaque, ret: ?*usize) callconv(.winapi) win.BOOL;
extern "kernel32" fn DeleteProcThreadAttributeList(list: *anyopaque) callconv(.winapi) void;
extern "kernel32" fn OpenProcess(access: win.DWORD, inherit: win.BOOL, pid: win.DWORD) callconv(.winapi) ?win.HANDLE;
extern "kernel32" fn GetExitCodeProcess(process: win.HANDLE, code: *win.DWORD) callconv(.winapi) win.BOOL;
extern "kernel32" fn QueryFullProcessImageNameW(process: win.HANDLE, flags: win.DWORD, name: [*]u16, size: *win.DWORD) callconv(.winapi) win.BOOL;

/// 动态库。`close` 之前要确认没有东西还指着库里的代码和常量（热重载先把状态抄成副本、清掉宿主里指向插件的缓存，
/// 见 docs/design/hot.md）
pub const DynLib = struct {
    module: win.HINSTANCE,

    /// 装载一个 DLL（路径 UTF-8）。相信这个文件：它的代码会在本进程里运行
    pub fn open(gpa: std.mem.Allocator, path: []const u8) error{ OutOfMemory, InvalidUtf8, LoadFailed }!DynLib {
        const w = std.unicode.wtf8ToWtf16LeAllocZ(gpa, path) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidWtf8 => error.InvalidUtf8,
        };
        defer gpa.free(w);
        return .{ .module = LoadLibraryW(w) orelse return error.LoadFailed };
    }

    /// 导出符号的地址，转成 T（函数指针类型）；没有返回 null
    pub fn lookup(lib: DynLib, comptime T: type, name: [:0]const u8) ?T {
        return @ptrCast(@alignCast(GetProcAddress(lib.module, name) orelse return null));
    }

    /// 库在内存里的地址范围（按 PE 头里的 SizeOfImage）：判断指针是不是指到库里的常量
    pub fn image(lib: DynLib) struct { lo: usize, hi: usize } {
        const base: [*]const u8 = @ptrCast(lib.module);
        const pe = std.mem.readInt(u32, base[0x3c..][0..4], .little);
        // COFF 文件头 24 字节之后是可选头，SizeOfImage 在可选头的第 56 字节
        const size = std.mem.readInt(u32, base[pe + 24 + 56 ..][0..4], .little);
        return .{ .lo = @intFromPtr(base), .hi = @intFromPtr(base) + size };
    }

    /// 卸掉（调用方保证没有东西还指着库里）
    pub fn close(lib: DynLib) void {
        _ = FreeLibrary(lib.module);
    }
};

/// 路径里的 8.3 短名展开成长名（LIONHE~1 → lionheart），写进 buf；文件不存在、放不下时 null。
/// std 的 realPath 在 Windows 上取对象名，短名原样留着（测过）
pub fn longPath(buf: []u8, path: []const u8) ?[]const u8 {
    var w_in: [1024]u16 = undefined;
    const n_in = std.unicode.wtf8ToWtf16Le(w_in[0 .. w_in.len - 1], path) catch return null;
    w_in[n_in] = 0;
    var w_out: [1024]u16 = undefined;
    const n = GetLongPathNameW(w_in[0..n_in :0], &w_out, w_out.len);
    if (n == 0 or n >= w_out.len) return null;
    if (std.unicode.calcWtf8Len(w_out[0..n]) > buf.len) return null;
    return buf[0..std.unicode.wtf16LeToWtf8(buf, w_out[0..n])];
}

/// 复制文件（目标已存在就覆盖）。热重载装插件前复制 DLL 用：`std.Io.Dir.copyFile` 在 Windows 上复制 38 MB 要 2 秒，
/// 系统的 CopyFileW 几十毫秒
pub fn copyFile(gpa: std.mem.Allocator, from: []const u8, to: []const u8) error{ OutOfMemory, InvalidUtf8, CopyFailed }!void {
    const w_from = std.unicode.wtf8ToWtf16LeAllocZ(gpa, from) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidWtf8 => error.InvalidUtf8,
    };
    defer gpa.free(w_from);
    const w_to = std.unicode.wtf8ToWtf16LeAllocZ(gpa, to) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidWtf8 => error.InvalidUtf8,
    };
    defer gpa.free(w_to);
    if (CopyFileW(w_from, w_to, 0) == 0) return error.CopyFailed;
}

const SecurityAttributes = extern struct { length: win.DWORD = @sizeOf(SecurityAttributes), descriptor: ?*anyopaque = null, inherit: win.BOOL = 1 };
const StartupInfoEx = extern struct {
    cb: win.DWORD = @sizeOf(StartupInfoEx),
    reserved: ?[*:0]u16 = null,
    desktop: ?[*:0]u16 = null,
    title: ?[*:0]u16 = null,
    x: win.DWORD = 0,
    y: win.DWORD = 0,
    x_size: win.DWORD = 0,
    y_size: win.DWORD = 0,
    x_chars: win.DWORD = 0,
    y_chars: win.DWORD = 0,
    fill_attribute: win.DWORD = 0,
    flags: win.DWORD = 0,
    show_window: u16 = 0,
    reserved2_len: u16 = 0,
    reserved2: ?*u8 = null,
    stdin: ?win.HANDLE = null,
    stdout: ?win.HANDLE = null,
    stderr: ?win.HANDLE = null,
    attributes: ?*anyopaque = null,
};
const ProcessInformation = extern struct { process: win.HANDLE, thread: win.HANDLE, pid: win.DWORD, tid: win.DWORD };

/// spawnDaemon 最近一次失败时 CreateProcessW 的 Win32 错误码（报错时带上，查为什么起不来）
threadlocal var last_spawn_error: u32 = 0;

pub fn lastSpawnError() u32 {
    return last_spawn_error;
}

/// 常驻进程：起在自己的进程组里、脱离调用方的作业对象（作业不让脱离时不脱离，只是会跟着调用方结束），
/// 没有窗口，标准输入是 NUL、标准输出和错误写进一个日志文件（新建，原来的清空）。只继承这两个句柄
/// （PROC_THREAD_ATTRIBUTE_HANDLE_LIST）：调用方别的可继承句柄（子进程的管道）不会被它持有、让对面读不到结尾。
/// 返回进程号。
pub fn spawnDaemon(gpa: std.mem.Allocator, argv: []const []const u8, log_path: []const u8) error{ OutOfMemory, InvalidUtf8, SpawnFailed }!u32 {
    const cmd = try commandLine(gpa, argv);
    defer gpa.free(cmd);
    const w_log = std.unicode.wtf8ToWtf16LeAllocZ(gpa, log_path) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidWtf8 => error.InvalidUtf8,
    };
    defer gpa.free(w_log);
    const sa: SecurityAttributes = .{};
    const generic_read: win.DWORD = 0x80000000;
    const generic_write: win.DWORD = 0x40000000;
    const share_all: win.DWORD = 0x7; // 读、写、删：宿主要边写边读
    const log = CreateFileW(w_log, generic_write, share_all, &sa, 2, 0x80, null); // CREATE_ALWAYS、FILE_ATTRIBUTE_NORMAL
    if (log == win.INVALID_HANDLE_VALUE) return error.SpawnFailed;
    defer _ = win.CloseHandle(log);
    const nul = CreateFileW(std.unicode.utf8ToUtf16LeStringLiteral("NUL"), generic_read, share_all, &sa, 3, 0, null); // OPEN_EXISTING
    if (nul == win.INVALID_HANDLE_VALUE) return error.SpawnFailed;
    defer _ = win.CloseHandle(nul);

    const handles = [_]win.HANDLE{ nul, log };
    var list_size: usize = 0;
    _ = InitializeProcThreadAttributeList(null, 1, 0, &list_size);
    const list_mem = try gpa.alignedAlloc(u8, .of(usize), list_size);
    defer gpa.free(list_mem);
    const list: *anyopaque = list_mem.ptr;
    if (InitializeProcThreadAttributeList(list, 1, 0, &list_size) == 0) return error.SpawnFailed;
    defer DeleteProcThreadAttributeList(list);
    const handle_list_attribute: usize = 0x20002;
    if (UpdateProcThreadAttribute(list, 0, handle_list_attribute, &handles, @sizeOf(@TypeOf(handles)), null, null) == 0) return error.SpawnFailed;

    const si: StartupInfoEx = .{ .flags = 0x100, .stdin = nul, .stdout = log, .stderr = log, .attributes = list }; // STARTF_USESTDHANDLES
    var pi: ProcessInformation = undefined;
    // CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP | EXTENDED_STARTUPINFO_PRESENT，先试 CREATE_BREAKAWAY_FROM_JOB
    const base: win.DWORD = 0x08000000 | 0x200 | 0x00080000;
    if (CreateProcessW(null, cmd, null, null, 1, base | 0x01000000, null, null, &si, &pi) == 0 and
        CreateProcessW(null, cmd, null, null, 1, base, null, null, &si, &pi) == 0)
    {
        last_spawn_error = win.GetLastError();
        return error.SpawnFailed;
    }
    _ = win.CloseHandle(pi.thread);
    _ = win.CloseHandle(pi.process);
    return pi.pid;
}

/// 这个进程号的进程还在跑、且程序文件名是 image_name（不分大小写；防进程号被重用）
pub fn processRunning(pid: u32, image_name: []const u8) bool {
    const h = OpenProcess(0x1000, 0, pid) orelse return false; // PROCESS_QUERY_LIMITED_INFORMATION
    defer _ = win.CloseHandle(h);
    var code: win.DWORD = 0;
    if (GetExitCodeProcess(h, &code) == 0 or code != 259) return false; // STILL_ACTIVE
    var buf: [1024]u16 = undefined;
    var len: win.DWORD = buf.len;
    if (QueryFullProcessImageNameW(h, 0, &buf, &len) == 0) return false;
    var name_buf: [2048]u8 = undefined;
    const full = name_buf[0..std.unicode.wtf16LeToWtf8(&name_buf, buf[0..len])];
    return std.ascii.eqlIgnoreCase(std.Io.Dir.path.basename(full), image_name);
}

extern "kernel32" fn CreateToolhelp32Snapshot(flags: win.DWORD, pid: win.DWORD) callconv(.winapi) win.HANDLE;
extern "kernel32" fn Process32FirstW(snapshot: win.HANDLE, entry: *ProcessEntry) callconv(.winapi) win.BOOL;
extern "kernel32" fn Process32NextW(snapshot: win.HANDLE, entry: *ProcessEntry) callconv(.winapi) win.BOOL;
extern "kernel32" fn GetProcessTimes(process: win.HANDLE, creation: *u64, exit: *u64, kernel: *u64, user: *u64) callconv(.winapi) win.BOOL;

const ProcessEntry = extern struct {
    size: win.DWORD = @sizeOf(ProcessEntry),
    usage: win.DWORD = 0,
    pid: win.DWORD = 0,
    heap: usize = 0,
    module: win.DWORD = 0,
    threads: win.DWORD = 0,
    parent: win.DWORD = 0,
    priority: i32 = 0,
    flags: win.DWORD = 0,
    exe: [260]u16 = undefined,
};

/// 进程和它全部子孙进程用过的 CPU 时间（内核 + 用户态，100 ns 为单位）；进程没了是 null。
/// 看常驻的 zig build 在不在编（它在管道里不打印进度，编译器是构建器的子进程）
pub fn processTreeCpu(pid: u32) ?u64 {
    const snap = CreateToolhelp32Snapshot(0x2, 0); // TH32CS_SNAPPROCESS
    if (snap == win.INVALID_HANDLE_VALUE) return null;
    defer _ = win.CloseHandle(snap);
    // 先记下全部（进程号、父进程号），再从 pid 往下找子孙（进程不多，定长数组够用）
    var pids: [4096]u32 = undefined;
    var parents: [4096]u32 = undefined;
    var n: usize = 0;
    var e: ProcessEntry = .{};
    var ok = Process32FirstW(snap, &e) != 0;
    while (ok and n < pids.len) : (ok = Process32NextW(snap, &e) != 0) {
        pids[n] = e.pid;
        parents[n] = e.parent;
        n += 1;
    }
    var tree: [256]u32 = undefined;
    tree[0] = pid;
    var count: usize = 1;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        for (pids[0..n], parents[0..n]) |p, parent| if (parent == tree[i] and p != pid and count < tree.len) {
            tree[count] = p;
            count += 1;
        };
    }
    var total: u64 = 0;
    var root_alive = false;
    for (tree[0..count], 0..) |p, k| {
        const h = OpenProcess(0x1000, 0, p) orelse continue; // PROCESS_QUERY_LIMITED_INFORMATION
        defer _ = win.CloseHandle(h);
        var c: u64 = 0;
        var x: u64 = 0;
        var kt: u64 = 0;
        var ut: u64 = 0;
        if (GetProcessTimes(h, &c, &x, &kt, &ut) == 0) continue;
        if (k == 0) root_alive = true;
        total += kt + ut;
    }
    return if (root_alive) total else null;
}

/// 结束进程和它的全部子进程（taskkill /T /F；常驻的 zig build 下面还有构建器和编译器进程）
pub fn killProcessTree(gpa: std.mem.Allocator, io: std.Io, pid: u32) void {
    var buf: [16]u8 = undefined;
    const s = std.mem.print(&buf, "{d}", .{pid}) catch return;
    const r = std.process.run(gpa, io, .{ .argv = &.{ "taskkill", "/PID", s, "/T", "/F" } }) catch return;
    gpa.free(r.stdout);
    gpa.free(r.stderr);
}

/// Windows 的命令行（按 CommandLineToArgvW / MSVC 的规则加引号和转义），UTF-16、带 0 结尾
fn commandLine(gpa: std.mem.Allocator, argv: []const []const u8) error{ OutOfMemory, InvalidUtf8 }![:0]u16 {
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(gpa);
    for (argv, 0..) |arg, i| {
        if (i > 0) try s.append(gpa, ' ');
        const quote = arg.len == 0 or std.mem.findAny(u8, arg, " \t\"") != null;
        if (!quote) {
            try s.appendSlice(gpa, arg);
            continue;
        }
        try s.append(gpa, '"');
        var backslashes: usize = 0;
        for (arg) |c| {
            if (c == '\\') {
                backslashes += 1;
                continue;
            }
            // 引号前的反斜杠加倍，引号本身转义
            try s.appendNTimes(gpa, '\\', if (c == '"') backslashes * 2 + 1 else backslashes);
            backslashes = 0;
            try s.append(gpa, c);
        }
        // 结尾的引号前的反斜杠也要加倍
        try s.appendNTimes(gpa, '\\', backslashes * 2);
        try s.append(gpa, '"');
    }
    return std.unicode.wtf8ToWtf16LeAllocZ(gpa, s.items) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidWtf8 => error.InvalidUtf8,
    };
}

test "进程树的 CPU 时间：自己的进程有、不存在的进程是 null" {
    const self: u32 = std.os.windows.GetCurrentProcessId();
    try std.testing.expect(processTreeCpu(self) != null);
    try std.testing.expect(processTreeCpu(0xFFFF_FFF0) == null);
}

test "常驻进程的命令行：空格和引号加引号、引号前的反斜杠加倍，普通的原样" {
    const t = std.testing;
    const w = try commandLine(t.allocator, &.{ "C:\\zig\\zig.exe", "build", "a b", "x\"y", "C:\\dir with space\\", "" });
    defer t.allocator.free(w);
    const back = try std.unicode.wtf16LeToWtf8Alloc(t.allocator, w);
    defer t.allocator.free(back);
    try t.expectEqualStrings("C:\\zig\\zig.exe build \"a b\" \"x\\\"y\" \"C:\\dir with space\\\\\" \"\"", back);
}

test "常驻进程：起一个 cmd 写日志、查得到它在跑、结束后查不到" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(dir);
    const log = try std.Io.Dir.path.join(t.allocator, &.{ dir, "d.log" });
    defer t.allocator.free(log);
    // ping 等几秒：够查到它在跑
    const pid = try spawnDaemon(t.allocator, &.{ "cmd.exe", "/c", "echo hello daemon & ping -n 30 127.0.0.1 >NUL" }, log);
    var tries: u32 = 0;
    while (tries < 100) : (tries += 1) {
        const text = std.Io.Dir.cwd().readFileAlloc(t.io, log, t.allocator, .limited(4096)) catch "";
        defer if (text.len > 0) t.allocator.free(text);
        if (std.mem.find(u8, text, "hello daemon") != null) break;
        try t.io.sleep(.fromMilliseconds(20), .awake);
    }
    try t.expect(tries < 100);
    try t.expect(processRunning(pid, "cmd.exe"));
    try t.expect(!processRunning(pid, "zig.exe"));
    killProcessTree(t.allocator, t.io, pid);
    tries = 0;
    while (processRunning(pid, "cmd.exe") and tries < 100) : (tries += 1) try t.io.sleep(.fromMilliseconds(20), .awake);
    try t.expect(!processRunning(pid, "cmd.exe"));
}
