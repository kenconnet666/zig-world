//! 设备：加载 Vulkan、建实例（开发时开验证层 + 同步验证）、选显卡、查能力、建逻辑设备。
//! 以本机 Vulkan 1.4 为基准，缺必需的特性直接报错，不写降级路径。移植自 world_engine `crates/gpu/src/context.rs`。
//!
//! 和 Rust 版不同（自己定的）：
//! - 验证层默认在调试构建里开（boundaries.md："验证层常开"），并经 VK_EXT_layer_settings 打开同步验证（plan 的指标含同步验证 0 报错）；
//! - bindless、显存分配、管线缓存不在这里（各自一个文件，见 plan Z3 的清单）。
const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vk.zig");
const Library = @import("loader.zig").Library;
const memory = @import("memory.zig");
const bindless = @import("bindless.zig");
const pipeline_cache = @import("pipeline_cache.zig");

const log = std.log.scoped(.gpu);

pub const Error = error{
    VulkanNotFound,
    NoSuitableDevice,
    OutOfHostMemory,
    OutOfDeviceMemory,
    DeviceLost,
    SurfaceLost,
    InitializationFailed,
    ExtensionNotPresent,
    FeatureNotPresent,
    VulkanCallFailed,
    /// 着色器字节码不对（不是 SPIR-V、长度不是 4 的倍数）
    InvalidShader,
} || vk.LoadError;

/// 推送常量的大小上限（Vulkan 保证至少 128 字节）
pub const push_constant_bytes = 128;

/// Vulkan 调用的结果 → 错误（成功和"不完整""次优"之类的正结果都算过）；失败时日志写上调用名
pub fn check(r: vk.Result, call: []const u8) Error!void {
    if (@intFromEnum(r) >= 0) return;
    log.err("{s} failed: {t}", .{ call, r });
    return switch (r) {
        .error_out_of_host_memory => error.OutOfHostMemory,
        .error_out_of_device_memory => error.OutOfDeviceMemory,
        .error_device_lost => error.DeviceLost,
        .error_surface_lost_khr => error.SurfaceLost,
        .error_initialization_failed => error.InitializationFailed,
        .error_extension_not_present => error.ExtensionNotPresent,
        .error_feature_not_present => error.FeatureNotPresent,
        else => error.VulkanCallFailed,
    };
}

/// 设备能力（启动时查一次）
pub const Caps = struct {
    device_name_buf: [vk.max_physical_device_name_size]u8 = @splat(0),
    driver_info_buf: [vk.max_driver_info_size]u8 = @splat(0),
    api_version: u32 = 0,
    /// 显存总量（字节）
    device_local_bytes: u64 = 0,
    /// CPU 能直接写的显存（可调整大小的 BAR）
    host_visible_device_local_bytes: u64 = 0,
    /// 一个时间戳刻度是多少纳秒
    timestamp_period_ns: f32 = 1,
    subgroup_size: u32 = 0,
    mesh_shader: bool = false,
    ray_query: bool = false,
    descriptor_buffer: bool = false,
    descriptor_heap: bool = false,
    /// 有 FIFO_LATEST_READY 呈现模式（垂直同步，但总显示最新完成的一帧，延迟比 FIFO 低）
    present_fifo_latest_ready: bool = false,

    pub fn deviceName(c: *const Caps) []const u8 {
        return std.mem.sliceTo(&c.device_name_buf, 0);
    }
    pub fn driverInfo(c: *const Caps) []const u8 {
        return std.mem.sliceTo(&c.driver_info_buf, 0);
    }
};

pub const Options = struct {
    app_name: [*:0]const u8 = "zig-world",
    /// 验证层（装了才开）；同步验证跟着开
    validation: bool = builtin.mode == .debug,
    /// 管线缓存文件（驱动编好的着色器，下次启动直接用）；null 不存盘。内存归调用方，要活得比设备久。
    /// 一般放 `%LOCALAPPDATA%\zig-world\cache\vk-pipelines.bin`
    pipeline_cache: ?[]const u8 = null,
    /// bindless 表的容量（描述符堆按它开）；只画二维界面时可以开小
    bindless: bindless.Bindless.Capacity = .{},
};

/// 必需的设备扩展（核心 1.4 以外）
const required_extensions = [_][*:0]const u8{vk.khr_swapchain_extension_name};

pub const Device = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    lib: Library,
    base: vk.BaseDispatch,
    instance: vk.Instance,
    ivk: vk.InstanceDispatch,
    messenger: vk.DebugUtilsMessengerEXT = .null_handle,
    physical: vk.PhysicalDevice,
    device: vk.Device,
    dvk: vk.DeviceDispatch,
    /// 一个能画、能算、能呈现的队列（本机一个队列族全有）
    queue: vk.Queue,
    queue_family: u32,
    /// 队列提交要外部同步：帧循环和一次性提交（submitAndWait）可能在不同线程
    queue_lock: std.Io.Mutex = .init,
    memory: memory.MemoryAllocator = undefined,
    bindless: bindless.Bindless = undefined,
    pipeline_cache: pipeline_cache.PipelineCache = .{},
    /// 所有管线共用的布局：集 0 是 bindless 表，外加 128 字节推送常量
    pipeline_layout: vk.PipelineLayout = .null_handle,
    caps: Caps,
    validation: bool,
    /// 验证层报的错误条数（回调在驱动线程里加）
    validation_errors: std.atomic.Value(u32) = .init(0),

    /// 建设备。`self` 的地址要稳定（验证层回调、显存分配器拿着它），建好后别搬。
    /// gpa 给分配器的表、延迟销毁队列；io 给锁和计时
    pub fn init(self: *Device, gpa: std.mem.Allocator, io: std.Io, options: Options) Error!void {
        const lib = try Library.open();
        errdefer lib.close();
        const base = try vk.loadBase(lib.getInstanceProcAddr);
        const validation = options.validation and hasLayer(base, "VK_LAYER_KHRONOS_validation");
        if (options.validation and !validation) log.warn("validation requested but VK_LAYER_KHRONOS_validation is not installed", .{});

        const app: vk.ApplicationInfo = .{ .p_application_name = options.app_name, .application_version = 1, .p_engine_name = "zig-world", .engine_version = 1, .api_version = vk.api_version_1_4 };
        var extensions: [4][*:0]const u8 = undefined;
        var ext_count: u32 = 0;
        for ([_][*:0]const u8{ vk.khr_surface_extension_name, vk.khr_win32_surface_extension_name, vk.khr_get_surface_capabilities_2_extension_name }) |e| {
            extensions[ext_count] = e;
            ext_count += 1;
        }
        const layers = [_][*:0]const u8{"VK_LAYER_KHRONOS_validation"};
        if (validation) {
            extensions[ext_count] = vk.ext_debug_utils_extension_name;
            ext_count += 1;
        }
        // 同步验证（读写冲突、缺屏障）经层设置打开
        const on: vk.Bool32 = vk.TRUE;
        const settings = [_]vk.LayerSettingEXT{
            .{ .p_layer_name = "VK_LAYER_KHRONOS_validation", .p_setting_name = "validate_sync", .type = .bool32, .value_count = 1, .p_values = &on },
        };
        const layer_settings: vk.LayerSettingsCreateInfoEXT = .{ .setting_count = settings.len, .p_settings = &settings };
        var instance: vk.Instance = .null_handle;
        try check(base.createInstance(&.{
            .p_next = if (validation) &layer_settings else null,
            .p_application_info = &app,
            .enabled_layer_count = if (validation) layers.len else 0,
            .pp_enabled_layer_names = &layers,
            .enabled_extension_count = ext_count,
            .pp_enabled_extension_names = &extensions,
        }, null, &instance), "vkCreateInstance");
        const ivk = vk.loadInstance(instance, lib.getInstanceProcAddr) catch |e| {
            if (vk.loadInstance(instance, lib.getInstanceProcAddr)) |i| i.destroyInstance(instance, null) else |_| {}
            return e;
        };
        errdefer ivk.destroyInstance(instance, null);

        self.* = .{
            .gpa = gpa,
            .io = io,
            .lib = lib,
            .base = base,
            .instance = instance,
            .ivk = ivk,
            .physical = .null_handle,
            .device = .null_handle,
            .dvk = undefined,
            .queue = .null_handle,
            .queue_family = 0,
            .caps = .{},
            .validation = validation,
        };
        if (validation) {
            try check(ivk.createDebugUtilsMessengerEXT.?(instance, &.{
                .message_severity = .{ .warning = true, .@"error" = true },
                .message_type = .{ .general = true, .validation = true, .performance = true },
                .pfn_user_callback = debugCallback,
                .p_user_data = self,
            }, null, &self.messenger), "vkCreateDebugUtilsMessengerEXT");
        }
        errdefer if (self.messenger != .null_handle) ivk.destroyDebugUtilsMessengerEXT.?(instance, self.messenger, null);

        const pick = try pickPhysicalDevice(ivk, instance);
        self.physical = pick.physical;
        self.queue_family = pick.family;
        self.caps = queryCaps(ivk, pick.physical);
        self.device = try createDevice(ivk, pick.physical, pick.family, &self.caps);
        self.dvk = vk.loadDevice(self.device, ivk.getDeviceProcAddr) catch |e| {
            // 取不到设备函数时没法调 vkDestroyDevice，只能漏掉设备
            return e;
        };
        errdefer self.dvk.destroyDevice(self.device, null);
        self.dvk.getDeviceQueue(self.device, pick.family, 0, &self.queue);
        self.bindless = try .init(gpa, io, self.device, &self.dvk, options.bindless);
        errdefer self.bindless.deinit();
        const range: vk.PushConstantRange = .{ .stage_flags = vk.ShaderStageFlags.all, .offset = 0, .size = push_constant_bytes };
        try check(self.dvk.createPipelineLayout(self.device, &.{ .set_layout_count = 1, .p_set_layouts = @ptrCast(&self.bindless.set_layout), .push_constant_range_count = 1, .p_push_constant_ranges = @ptrCast(&range) }, null, &self.pipeline_layout), "vkCreatePipelineLayout");
        var mem_props: vk.PhysicalDeviceMemoryProperties = .{};
        ivk.getPhysicalDeviceMemoryProperties(pick.physical, &mem_props);
        var props: vk.PhysicalDeviceProperties = undefined;
        ivk.getPhysicalDeviceProperties(pick.physical, &props);
        self.memory = .init(gpa, io, self.device, &self.dvk, mem_props, props.limits.non_coherent_atom_size, memory.MemoryAllocator.default_block_size);
        self.pipeline_cache = try .init(gpa, io, self.device, &self.dvk, &props, options.pipeline_cache);
        const c = &self.caps;
        log.info("{s} ({s}), Vulkan {d}.{d}.{d}, VRAM {d:.1} GiB, CPU-visible VRAM {d:.1} GiB, validation {}", .{
            c.deviceName(),                                                    c.driverInfo(),
            c.api_version >> 22,                                               (c.api_version >> 12) & 0x3FF,
            c.api_version & 0xFFF,                                             @as(f64, @floatFromInt(c.device_local_bytes)) / (1 << 30),
            @as(f64, @floatFromInt(c.host_visible_device_local_bytes)) / (1 << 30), validation,
        });
    }

    pub fn deinit(self: *Device) void {
        _ = self.dvk.deviceWaitIdle(self.device);
        self.pipeline_cache.save(self.gpa, self.io, self.device, &self.dvk);
        self.pipeline_cache.deinit(self.device, &self.dvk);
        self.memory.deinit();
        if (self.pipeline_layout != .null_handle) self.dvk.destroyPipelineLayout(self.device, self.pipeline_layout, null);
        self.bindless.deinit();
        self.dvk.destroyDevice(self.device, null);
        if (self.messenger != .null_handle) self.ivk.destroyDebugUtilsMessengerEXT.?(self.instance, self.messenger, null);
        self.ivk.destroyInstance(self.instance, null);
        self.lib.close();
    }

    /// 等 GPU 把手上的活干完（退出、重建交换链前用）
    pub fn waitIdle(self: *const Device) void {
        _ = self.dvk.deviceWaitIdle(self.device);
    }

    /// 提交到队列（持队列锁）
    pub fn submit(self: *Device, submits: []const vk.SubmitInfo2, fence: vk.Fence) Error!void {
        self.queue_lock.lockUncancelable(self.io);
        defer self.queue_lock.unlock(self.io);
        try check(self.dvk.queueSubmit2(self.queue, @intCast(submits.len), submits.ptr, fence), "vkQueueSubmit2");
    }

    /// 一次性录一批命令、提交、等完（初始化、上传、测试用；会卡住调用线程）。
    /// recorder 是带 `fn record(self, dev: *Device, cmd: vk.CommandBuffer) void` 的值
    pub fn submitAndWait(self: *Device, recorder: anytype) Error!void {
        const d = self.dvk;
        var pool: vk.CommandPool = .null_handle;
        try check(d.createCommandPool(self.device, &.{ .flags = .{ .transient = true }, .queue_family_index = self.queue_family }, null, &pool), "vkCreateCommandPool");
        defer d.destroyCommandPool(self.device, pool, null);
        var cmd: vk.CommandBuffer = .null_handle;
        try check(d.allocateCommandBuffers(self.device, &.{ .command_pool = pool, .level = .primary, .command_buffer_count = 1 }, @ptrCast(&cmd)), "vkAllocateCommandBuffers");
        try check(d.beginCommandBuffer(cmd, &.{ .flags = .{ .one_time_submit = true } }), "vkBeginCommandBuffer");
        recorder.record(self, cmd);
        try check(d.endCommandBuffer(cmd), "vkEndCommandBuffer");
        var fence: vk.Fence = .null_handle;
        try check(d.createFence(self.device, &.{}, null, &fence), "vkCreateFence");
        defer d.destroyFence(self.device, fence, null);
        const cmd_info: vk.CommandBufferSubmitInfo = .{ .command_buffer = cmd, .device_mask = 0 };
        try self.submit(&.{.{ .command_buffer_info_count = 1, .p_command_buffer_infos = @ptrCast(&cmd_info) }}, fence);
        try check(d.waitForFences(self.device, 1, @ptrCast(&fence), vk.TRUE, std.math.maxInt(u64)), "vkWaitForFences");
    }

    /// 把管线缓存写盘（有新编译的管线时才写）。退出时 deinit 也会写；建完一批管线后可以提前调
    pub fn savePipelineCache(self: *Device) void {
        self.pipeline_cache.save(self.gpa, self.io, self.device, &self.dvk);
    }

    /// 验证层到目前为止报了多少条错误（没开验证层时一直是 0）
    pub fn validationErrors(self: *const Device) u32 {
        return self.validation_errors.load(.monotonic);
    }

    /// 给 Vulkan 对象起名字：验证层报错和抓帧工具里显示（没开验证层时什么都不做）
    pub fn setName(self: *const Device, object_type: vk.ObjectType, handle: u64, name: [*:0]const u8) void {
        if (!self.validation) return;
        const f = self.dvk.setDebugUtilsObjectNameEXT orelse return;
        _ = f(self.device, &.{ .object_type = object_type, .object_handle = handle, .p_object_name = name });
    }
};

fn hasLayer(base: vk.BaseDispatch, name: []const u8) bool {
    var count: u32 = 0;
    _ = base.enumerateInstanceLayerProperties(&count, null);
    var props: [64]vk.LayerProperties = undefined;
    count = @min(count, props.len);
    _ = base.enumerateInstanceLayerProperties(&count, &props);
    for (props[0..count]) |p| if (std.mem.eql(u8, std.mem.sliceTo(&p.layer_name, 0), name)) return true;
    return false;
}

fn debugCallback(severity: vk.DebugUtilsMessageSeverityFlagsEXT, _: vk.DebugUtilsMessageTypeFlagsEXT, data: *const vk.DebugUtilsMessengerCallbackDataEXT, user: *anyopaque) callconv(.c) vk.Bool32 {
    // 安全：p_user_data 是建 messenger 时传的 *Device，设备活着时 messenger 才活着
    const self: *Device = @ptrCast(@alignCast(user));
    const msg = if (data.p_message) |m| std.mem.span(m) else "";
    if (severity.@"error") {
        _ = self.validation_errors.fetchAdd(1, .monotonic);
        log.err("vulkan: {s}", .{msg});
    } else log.warn("vulkan: {s}", .{msg});
    return vk.FALSE;
}

/// 选设备：要 Vulkan 1.4，优先独立显卡；队列族要同时能画和算（呈现能力在建交换链时查）
fn pickPhysicalDevice(ivk: vk.InstanceDispatch, instance: vk.Instance) Error!struct { physical: vk.PhysicalDevice, family: u32 } {
    var count: u32 = 0;
    try check(ivk.enumeratePhysicalDevices(instance, &count, null), "vkEnumeratePhysicalDevices");
    var devices: [16]vk.PhysicalDevice = undefined;
    count = @min(count, devices.len);
    try check(ivk.enumeratePhysicalDevices(instance, &count, &devices), "vkEnumeratePhysicalDevices");
    var best: ?struct { score: u8, physical: vk.PhysicalDevice, family: u32 } = null;
    for (devices[0..count]) |pd| {
        var props: vk.PhysicalDeviceProperties = undefined;
        ivk.getPhysicalDeviceProperties(pd, &props);
        const name = std.mem.sliceTo(&props.device_name, 0);
        if (props.api_version < vk.api_version_1_4) {
            log.info("skip {s}: Vulkan < 1.4", .{name});
            continue;
        }
        var fam_count: u32 = 0;
        ivk.getPhysicalDeviceQueueFamilyProperties(pd, &fam_count, null);
        var families: [16]vk.QueueFamilyProperties = undefined;
        fam_count = @min(fam_count, families.len);
        ivk.getPhysicalDeviceQueueFamilyProperties(pd, &fam_count, &families);
        const family = for (families[0..fam_count], 0..) |f, i| {
            if (f.queue_flags.graphics and f.queue_flags.compute) break @as(u32, @intCast(i));
        } else {
            log.info("skip {s}: no graphics+compute queue", .{name});
            continue;
        };
        const score: u8 = if (props.device_type == .discrete_gpu) 2 else 1;
        if (best == null or score > best.?.score) best = .{ .score = score, .physical = pd, .family = family };
    }
    const b = best orelse return error.NoSuitableDevice;
    return .{ .physical = b.physical, .family = b.family };
}

fn hasExtension(exts: []const vk.ExtensionProperties, name: [*:0]const u8) bool {
    const want = std.mem.span(name);
    for (exts) |e| if (std.mem.eql(u8, std.mem.sliceTo(&e.extension_name, 0), want)) return true;
    return false;
}

/// 设备扩展列表（放在调用方的缓冲里）
fn deviceExtensions(ivk: vk.InstanceDispatch, pd: vk.PhysicalDevice, buf: []vk.ExtensionProperties) []vk.ExtensionProperties {
    var count: u32 = @intCast(buf.len);
    _ = ivk.enumerateDeviceExtensionProperties(pd, null, &count, buf.ptr);
    return buf[0..count];
}

fn queryCaps(ivk: vk.InstanceDispatch, pd: vk.PhysicalDevice) Caps {
    var driver: vk.PhysicalDeviceDriverProperties = .{};
    var subgroup: vk.PhysicalDeviceSubgroupProperties = .{ .p_next = &driver };
    var props2: vk.PhysicalDeviceProperties2 = .{ .p_next = &subgroup, .properties = std.mem.zeroes(vk.PhysicalDeviceProperties) };
    ivk.getPhysicalDeviceProperties2(pd, &props2);
    const props = props2.properties;
    var mem: vk.PhysicalDeviceMemoryProperties = .{};
    ivk.getPhysicalDeviceMemoryProperties(pd, &mem);
    var c: Caps = .{ .api_version = props.api_version, .timestamp_period_ns = props.limits.timestamp_period, .subgroup_size = subgroup.subgroup_size };
    @memcpy(&c.device_name_buf, &props.device_name);
    @memcpy(&c.driver_info_buf, &driver.driver_info);
    for (mem.memory_heaps[0..mem.memory_heap_count], 0..) |heap, i| {
        if (!heap.flags.device_local) continue;
        c.device_local_bytes += heap.size;
        for (mem.memory_types[0..mem.memory_type_count]) |t| {
            if (t.heap_index == i and t.property_flags.device_local and t.property_flags.host_visible) c.host_visible_device_local_bytes = @max(c.host_visible_device_local_bytes, heap.size);
        }
    }
    var buf: [512]vk.ExtensionProperties = undefined;
    const exts = deviceExtensions(ivk, pd, &buf);
    c.mesh_shader = hasExtension(exts, vk.ext_mesh_shader_extension_name);
    c.ray_query = hasExtension(exts, vk.khr_ray_query_extension_name);
    c.descriptor_buffer = hasExtension(exts, vk.ext_descriptor_buffer_extension_name);
    c.descriptor_heap = hasExtension(exts, vk.ext_descriptor_heap_extension_name);
    c.present_fifo_latest_ready = hasExtension(exts, vk.khr_present_mode_fifo_latest_ready_extension_name);
    return c;
}

/// 逻辑设备：打开界面和以后的渲染都要用的 1.1～1.4 核心特性
fn createDevice(ivk: vk.InstanceDispatch, pd: vk.PhysicalDevice, family: u32, caps: *const Caps) Error!vk.Device {
    var buf: [512]vk.ExtensionProperties = undefined;
    const exts = deviceExtensions(ivk, pd, &buf);
    var enabled: [8][*:0]const u8 = undefined;
    var n: u32 = 0;
    for (required_extensions) |e| {
        if (!hasExtension(exts, e)) {
            log.err("missing device extension {s}", .{e});
            return error.NoSuitableDevice;
        }
        enabled[n] = e;
        n += 1;
    }
    var fifo_latest: vk.PhysicalDevicePresentModeFifoLatestReadyFeaturesKHR = .{ .present_mode_fifo_latest_ready = vk.TRUE };
    if (caps.present_fifo_latest_ready) {
        enabled[n] = vk.khr_present_mode_fifo_latest_ready_extension_name;
        n += 1;
    }
    var f14: vk.PhysicalDeviceVulkan14Features = .{ .p_next = if (caps.present_fifo_latest_ready) &fifo_latest else null, .maintenance5 = vk.TRUE, .maintenance6 = vk.TRUE };
    // demote：Slang 把 discard 编成 OpDemoteToHelperInvocation（导数在被丢弃的像素旁边仍正确）
    var f13: vk.PhysicalDeviceVulkan13Features = .{ .p_next = &f14, .dynamic_rendering = vk.TRUE, .synchronization2 = vk.TRUE, .maintenance4 = vk.TRUE, .shader_demote_to_helper_invocation = vk.TRUE };
    var f12: vk.PhysicalDeviceVulkan12Features = .{
        .p_next = &f13,
        .buffer_device_address = vk.TRUE,
        .timeline_semaphore = vk.TRUE,
        .scalar_block_layout = vk.TRUE,
        .descriptor_indexing = vk.TRUE,
        .runtime_descriptor_array = vk.TRUE,
        .descriptor_binding_partially_bound = vk.TRUE,
        .descriptor_binding_variable_descriptor_count = vk.TRUE,
        .descriptor_binding_sampled_image_update_after_bind = vk.TRUE,
        .descriptor_binding_storage_image_update_after_bind = vk.TRUE,
        .descriptor_binding_update_unused_while_pending = vk.TRUE,
        .shader_storage_image_array_non_uniform_indexing = vk.TRUE,
        .shader_sampled_image_array_non_uniform_indexing = vk.TRUE,
        .host_query_reset = vk.TRUE,
    };
    var f11: vk.PhysicalDeviceVulkan11Features = .{ .p_next = &f12, .shader_draw_parameters = vk.TRUE };
    // independent_blend：三维视口的颜色图混合、拾取用的整数 ID 图不混合
    const core: vk.PhysicalDeviceFeatures = .{ .shader_int64 = vk.TRUE, .sampler_anisotropy = vk.TRUE, .independent_blend = vk.TRUE };
    const priority: f32 = 1;
    const queue: vk.DeviceQueueCreateInfo = .{ .queue_family_index = family, .queue_count = 1, .p_queue_priorities = @ptrCast(&priority) };
    var device: vk.Device = .null_handle;
    try check(ivk.createDevice(pd, &.{
        .p_next = &f11,
        .queue_create_info_count = 1,
        .p_queue_create_infos = @ptrCast(&queue),
        .enabled_extension_count = n,
        .pp_enabled_extension_names = &enabled,
        .p_enabled_features = &core,
    }, null, &device), "vkCreateDevice");
    return device;
}

test "设备：建得起来、能力像样、关验证层也行" {
    var d: Device = undefined;
    try d.init(std.testing.allocator, std.testing.io, .{ .app_name = "zig-world test" });
    defer d.deinit();
    try std.testing.expect(d.caps.api_version >= vk.api_version_1_4);
    try std.testing.expect(d.caps.device_local_bytes > 1 << 30);
    try std.testing.expect(d.caps.deviceName().len > 0);
    try std.testing.expect(d.caps.timestamp_period_ns > 0);
    try std.testing.expect(d.validation);
    try std.testing.expectEqual(0, d.validationErrors());

    var quiet: Device = undefined;
    try quiet.init(std.testing.allocator, std.testing.io, .{ .validation = false });
    quiet.deinit();
}
