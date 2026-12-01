//! 进程级的东西：动态库（热重载装插件）、进程组（热重载在后台跑的 `zig build --watch` 连同它的子进程一起结束）。
//! Zig 0.17.1 的 `std.DynLib` 不支持 Windows，这里直接用 LoadLibraryW / GetProcAddress。
const std = @import("std");
const win = @import("win32.zig");

extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?win.HINSTANCE;
extern "kernel32" fn GetProcAddress(module: win.HINSTANCE, name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FreeLibrary(module: win.HINSTANCE) callconv(.winapi) win.BOOL;
extern "kernel32" fn CopyFileW(from: [*:0]const u16, to: [*:0]const u16, fail_if_exists: win.BOOL) callconv(.winapi) win.BOOL;
extern "kernel32" fn CreateJobObjectW(attributes: ?*anyopaque, name: ?[*:0]const u16) callconv(.winapi) ?win.HANDLE;
extern "kernel32" fn SetInformationJobObject(job: win.HANDLE, class: c_int, info: *const anyopaque, len: win.DWORD) callconv(.winapi) win.BOOL;
extern "kernel32" fn AssignProcessToJobObject(job: win.HANDLE, process: win.HANDLE) callconv(.winapi) win.BOOL;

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

const JobObjectExtendedLimitInformation: c_int = 9;
const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: win.DWORD = 0x2000;

const JobBasicLimit = extern struct {
    per_process_user_time: i64 = 0,
    per_job_user_time: i64 = 0,
    limit_flags: win.DWORD = 0,
    min_working_set: usize = 0,
    max_working_set: usize = 0,
    active_process_limit: win.DWORD = 0,
    affinity: usize = 0,
    priority_class: win.DWORD = 0,
    scheduling_class: win.DWORD = 0,
};
const JobExtendedLimit = extern struct {
    basic: JobBasicLimit = .{},
    io: [6]u64 = @splat(0),
    process_memory_limit: usize = 0,
    job_memory_limit: usize = 0,
    peak_process_memory: usize = 0,
    peak_job_memory: usize = 0,
};

/// 进程组（作业对象）：加进来的进程和它以后起的子进程，在 `close` 时（或本进程退出时）一起结束
pub const ProcessGroup = struct {
    job: win.HANDLE,

    pub fn create() error{SystemResources}!ProcessGroup {
        const job = CreateJobObjectW(null, null) orelse return error.SystemResources;
        const info: JobExtendedLimit = .{ .basic = .{ .limit_flags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE } };
        if (SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info, @sizeOf(JobExtendedLimit)) == 0) {
            _ = win.CloseHandle(job);
            return error.SystemResources;
        }
        return .{ .job = job };
    }

    /// 加一个进程（`std.process.Child.id`，Windows 上是进程句柄）
    pub fn add(g: ProcessGroup, process: *anyopaque) error{SystemResources}!void {
        if (AssignProcessToJobObject(g.job, @ptrCast(process)) == 0) return error.SystemResources;
    }

    /// 结束组里所有进程
    pub fn close(g: ProcessGroup) void {
        _ = win.CloseHandle(g.job);
    }
};

test "进程组：作业对象的扩展限制结构是 144 字节（x64）" {
    try std.testing.expectEqual(144, @sizeOf(JobExtendedLimit));
}
