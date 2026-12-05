//! Vulkan 1.4 实现（只做本机这一档：AMD RX 9070 GRE）。`vk.zig` 是生成的绑定。
pub const vk = @import("vk.zig");
pub const Library = @import("loader.zig").Library;
const device = @import("device.zig");
pub const Device = device.Device;
pub const Caps = device.Caps;
pub const Error = device.Error;
pub const check = device.check;
const swapchain = @import("swapchain.zig");
pub const Swapchain = swapchain.Swapchain;
pub const PresentMode = swapchain.PresentMode;
const frame = @import("frame.zig");
pub const FrameLoop = frame.FrameLoop;
pub const Frame = frame.Frame;
pub const FrameStats = frame.FrameStats;
pub const frames_in_flight = frame.frames_in_flight;
pub const imageBarrier = frame.imageBarrier;
const pipeline = @import("pipeline.zig");
pub const Pipeline = pipeline.Pipeline;
pub const BlendMode = pipeline.BlendMode;
pub const ShaderStage = pipeline.ShaderStage;
pub const push_constant_bytes = device.push_constant_bytes;
const memory = @import("memory.zig");
pub const MemoryUsage = memory.MemoryUsage;
pub const MemoryAllocator = memory.MemoryAllocator;
const buffer = @import("buffer.zig");
pub const Buffer = buffer.Buffer;
pub const BufferDesc = buffer.Desc;
pub const Retired = frame.Retired;
pub const Capture = frame.Capture;
const image = @import("image.zig");
pub const Image = image.Image;
pub const ImageDesc = image.Desc;
pub const SamplerDesc = image.SamplerDesc;
pub const createSampler = image.createSampler;
pub const aspectOf = image.aspectOf;
pub const fullRange = image.fullRange;
/// 任意子资源范围的布局转换（深度图、离屏目标）
pub const barrier = image.barrier;
pub const Topology = pipeline.Topology;
pub const DepthDesc = pipeline.DepthDesc;
pub const Attachment = frame.Attachment;
const bindless = @import("bindless.zig");
pub const Bindless = bindless.Bindless;
pub const BindlessBinding = bindless.Binding;

test {
    _ = device;
    _ = swapchain;
    _ = frame;
    _ = pipeline;
    _ = memory;
    _ = buffer;
    _ = image;
    _ = bindless;
    _ = @import("pipeline_cache.zig");
}

const std = @import("std");

test "真驱动：建实例（开验证层）、找到 Vulkan 1.4 的显卡、函数表都能填上" {
    const lib = try Library.open();
    defer lib.close();
    const base = try vk.loadBase(lib.getInstanceProcAddr);
    var version: u32 = 0;
    try std.testing.expectEqual(vk.Result.success, base.enumerateInstanceVersion(&version));
    try std.testing.expect(version >= vk.api_version_1_4);
    const layers = [_][*:0]const u8{"VK_LAYER_KHRONOS_validation"};
    const app: vk.ApplicationInfo = .{ .p_application_name = "zig-world test", .application_version = 1, .p_engine_name = "zig-world", .engine_version = 1, .api_version = vk.api_version_1_4 };
    var instance: vk.Instance = .null_handle;
    try std.testing.expectEqual(vk.Result.success, base.createInstance(&.{ .p_application_info = &app, .enabled_layer_count = layers.len, .pp_enabled_layer_names = &layers }, null, &instance));
    const inst = try vk.loadInstance(instance, lib.getInstanceProcAddr);
    defer inst.destroyInstance(instance, null);
    var count: u32 = 0;
    _ = inst.enumeratePhysicalDevices(instance, &count, null);
    try std.testing.expect(count > 0);
    var devices: [8]vk.PhysicalDevice = undefined;
    count = @min(count, devices.len);
    _ = inst.enumeratePhysicalDevices(instance, &count, &devices);
    var found = false;
    for (devices[0..count]) |d| {
        var props: vk.PhysicalDeviceProperties = undefined;
        inst.getPhysicalDeviceProperties(d, &props);
        if (props.device_type == .discrete_gpu and props.api_version >= vk.api_version_1_4) found = true;
    }
    try std.testing.expect(found);
}

test "生成的绑定：每个类型都能编译，几个结构体的大小和 C 头文件一致（x64）" {
    @setEvalBranchQuota(1_000_000);
    inline for (@typeInfo(vk).@"struct".decl_names) |name| {
        const v = @field(vk, name);
        if (@TypeOf(v) == type) switch (@typeInfo(v)) {
            .@"opaque" => {},
            else => _ = @sizeOf(v),
        };
    }
    const t = std.testing;
    try t.expectEqual(824, @sizeOf(vk.PhysicalDeviceProperties));
    try t.expectEqual(504, @sizeOf(vk.PhysicalDeviceLimits));
    try t.expectEqual(220, @sizeOf(vk.PhysicalDeviceFeatures));
    try t.expectEqual(64, @sizeOf(vk.AccelerationStructureInstanceKHR));
    try t.expectEqual(64, @sizeOf(vk.InstanceCreateInfo));
    try t.expectEqual(16, @sizeOf(vk.ClearValue));
    try t.expectEqual(88, @sizeOf(vk.ImageCreateInfo));
    try t.expectEqual(104, @sizeOf(vk.SwapchainCreateInfoKHR));
    try t.expectEqual(24, @sizeOf(vk.MemoryRequirements));
    try t.expectEqual(260, @sizeOf(vk.ExtensionProperties));
    try t.expectEqual(4, @sizeOf(vk.PipelineStageFlags));
    try t.expectEqual(8, @sizeOf(vk.PipelineStageFlags2));
    // 位域：instanceCustomIndex:24 + mask:8 在同一个 u32 里
    try t.expectEqual(48, @offsetOf(vk.AccelerationStructureInstanceKHR, "instance_custom_index_and_mask"));
    // 扩展的枚举值：1000000000 + (扩展号 - 1) * 1000 + 偏移
    try t.expectEqual(1000001000, @intFromEnum(vk.StructureType.swapchain_create_info_khr));
    try t.expectEqual(-1000001004, @intFromEnum(vk.Result.error_out_of_date_khr));
    try t.expectEqual(vk.PresentModeKHR.fifo, @as(vk.PresentModeKHR, @enumFromInt(2)));
}
