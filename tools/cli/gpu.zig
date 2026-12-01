//! zw gpu：显卡和 Vulkan 设备的情况（不开窗口）
const std = @import("std");
const gpu = @import("gpu").vulkan;
const Ctx = @import("main.zig").Ctx;

pub const name = "gpu";
pub const summary = "显卡和 Vulkan 设备：型号、驱动、显存、可选功能、验证层";
pub const commands = .{Info};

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
