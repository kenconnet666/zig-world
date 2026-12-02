//! zw gpu：显卡能力、Windows 文档窗口的进程资源采样（不开窗口）。
const std = @import("std");
const gpu = @import("gpu").vulkan;
const Ctx = @import("main.zig").Ctx;

pub const name = "gpu";
pub const summary = "显卡和 Vulkan 设备：型号、驱动、显存、可选功能、验证层";
pub const commands = .{ Info, Usage };

const Info = struct {
    pub const name = "info";
    pub const summary = "建一个设备，打印它的能力（和程序启动时查到的一样）";
    pub const Args = struct { validation: bool = false };
    pub const docs = .{ .validation = "开验证层（看建设备有没有报错）" };
    pub fn run(c: *Ctx, a: Args) !void {
        var dev: gpu.Device = undefined;
        try dev.init(c.gpa, c.io, .{ .app_name = "zw", .validation = a.validation });
        defer dev.deinit();
        const caps = &dev.caps;
        const v = caps.api_version;
        try c.out.print("设备      {s}\n驱动      {s}\nVulkan    {d}.{d}.{d}\n", .{ caps.deviceName(), caps.driverInfo(), v >> 22, (v >> 12) & 0x3FF, v & 0xFFF });
        try c.out.print("显存      {d:.1} GiB（CPU 可直接写的 {d:.1} GiB）\n", .{ gib(caps.device_local_bytes), gib(caps.host_visible_device_local_bytes) });
        try c.out.print("时间戳    {d} ns / 刻度\n子组      {d}\n", .{ caps.timestamp_period_ns, caps.subgroup_size });
        inline for (.{ "mesh_shader", "ray_query", "descriptor_buffer", "descriptor_heap", "present_fifo_latest_ready" }) |f| {
            try c.out.print("{s:<26}{s}\n", .{ f, if (@field(caps, f)) "有" else "没有" });
        }
        try c.out.print("验证层    {s}（报错 {d} 条）\n", .{ if (dev.validation) "开" else "关", dev.validationErrors() });
    }

    fn gib(b: u64) f64 {
        return @as(f64, @floatFromInt(b)) / (1 << 30);
    }
};

const Usage = struct {
    pub const name = "usage";
    pub const summary = "按 PID 量 CPU、驻留与提交内存，以及当前显示适配器上该进程的显存";
    pub const Args = struct { pid: u32 = 0, sample_ms: u32 = 1000 };
    pub const positional = .{"pid"};
    pub const required = .{"pid"};
    pub const docs = .{ .pid = "Windows 进程 ID", .sample_ms = "CPU 采样窗口（毫秒，默认 1000）" };

    pub fn run(c: *Ctx, a: Args) !void {
        if (a.pid == 0 or a.sample_ms == 0 or a.sample_ms == std.math.maxInt(u32)) return error.InvalidSample;
        const process = OpenProcess(0x00100000 | 0x0400, 0, a.pid) orelse return error.CannotOpenProcess;
        defer _ = CloseHandle(process);
        const start_cpu = try cpuTime(process);
        const start = std.Io.Clock.awake.now(c.io);
        // 直接等目标进程，提前退出时不把它最后的用量当作静置样本。
        switch (WaitForSingleObject(process, a.sample_ms)) {
            0 => return error.ProcessExited,
            258 => {},
            else => return error.ProcessWaitFailed,
        }
        const end_cpu = try cpuTime(process);
        const nanos: f64 = @floatFromInt(start.untilNow(c.io, .awake).nanoseconds);
        var m: ProcessMemory = .{};
        if (K32GetProcessMemoryInfo(process, &m, @sizeOf(ProcessMemory)) == 0) return error.ProcessMemoryUnavailable;
        const dc = GetDC(null) orelse return error.DisplayUnavailable;
        defer _ = ReleaseDC(null, dc);
        var adapter: Adapter = .{ .dc = dc };
        if (D3DKMTOpenAdapterFromHdc(&adapter) < 0) return error.DisplayUnavailable;
        defer _ = D3DKMTCloseAdapter(&adapter.handle);
        const local = try segmentUsage(process, adapter.handle, 0);
        const nonlocal = try segmentUsage(process, adapter.handle, 1);
        try c.out.print("PID {d}，采样 {d:.0} ms\n单核 CPU {d:.2}%\n独占驻留 {d:.2} MiB，工作集 {d:.2} MiB，私有提交 {d:.2} MiB\n本地显存 {d:.2} MiB，非本地显存 {d:.2} MiB\n", .{
            a.pid,                      nanos / 1e6,        @as(f64, @floatFromInt(end_cpu - start_cpu)) * 10000 / nanos,
            mib(m.private_working_set), mib(m.working_set), mib(m.private_commit),
            mib(local),                 mib(nonlocal),
        });
    }

    fn mib(n: u64) f64 {
        return @as(f64, @floatFromInt(n)) / (1 << 20);
    }

    /// FILETIME 的单位为 100 ns，用户态与内核态均计入进程 CPU 时间。
    fn cpuTime(process: *anyopaque) !u64 {
        var created: u64 = undefined;
        var exited: u64 = undefined;
        var kernel: u64 = undefined;
        var user: u64 = undefined;
        if (GetProcessTimes(process, &created, &exited, &kernel, &user) == 0) return error.ProcessTimeUnavailable;
        return kernel + user;
    }

    fn segmentUsage(process: *anyopaque, adapter: u32, group: u32) !u64 {
        var q: VideoMemory = .{ .process = process, .adapter = adapter, .group = group };
        if (D3DKMTQueryVideoMemoryInfo(&q) < 0) return error.VideoMemoryUnavailable;
        return q.usage;
    }

    // Win11 SDK 的 PROCESS_MEMORY_COUNTERS_EX2、D3DKMT_OPENADAPTERFROMHDC、D3DKMT_QUERYVIDEOMEMORYINFO。
    const ProcessMemory = extern struct {
        size: u32 = @sizeOf(ProcessMemory),
        faults: u32 = 0,
        peak_working_set: usize = 0,
        working_set: usize = 0,
        pool_quotas: [4]usize = @splat(0),
        pagefile: usize = 0,
        peak_pagefile: usize = 0,
        private_commit: usize = 0,
        private_working_set: usize = 0,
        shared_commit: u64 = 0,
    };
    const Adapter = extern struct { dc: *anyopaque, handle: u32 = 0, luid: [2]u32 = @splat(0), source: u32 = 0 };
    const VideoMemory = extern struct {
        process: *anyopaque,
        adapter: u32,
        group: u32,
        budget: u64 = 0,
        usage: u64 = 0,
        reservation: u64 = 0,
        available: u64 = 0,
        physical_index: u32 = 0,
    };
    extern "kernel32" fn OpenProcess(u32, i32, u32) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn CloseHandle(*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn WaitForSingleObject(*anyopaque, u32) callconv(.winapi) u32;
    extern "kernel32" fn GetProcessTimes(*anyopaque, *u64, *u64, *u64, *u64) callconv(.winapi) i32;
    extern "kernel32" fn K32GetProcessMemoryInfo(*anyopaque, *ProcessMemory, u32) callconv(.winapi) i32;
    extern "user32" fn GetDC(?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "user32" fn ReleaseDC(?*anyopaque, *anyopaque) callconv(.winapi) i32;
    extern "gdi32" fn D3DKMTOpenAdapterFromHdc(*Adapter) callconv(.winapi) i32;
    extern "gdi32" fn D3DKMTCloseAdapter(*const u32) callconv(.winapi) i32;
    extern "gdi32" fn D3DKMTQueryVideoMemoryInfo(*VideoMemory) callconv(.winapi) i32;
};
