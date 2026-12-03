//! 交换链：窗口表面、图像、尺寸变化时重建。格式用 B8G8R8A8_SRGB（着色器输出线性颜色，硬件转 sRGB）。
//! 移植自 world_engine `crates/gpu/src/swapchain.rs`。图像、视图、信号量放在定长数组里（交换链最多 8 张图），建和重建不分配。
const std = @import("std");
const vk = @import("vk.zig");
const platform = @import("platform");
const Device = @import("device.zig").Device;
const Error = @import("device.zig").Error;
const check = @import("device.zig").check;

const log = std.log.scoped(.gpu);

pub const PresentMode = enum {
    /// 垂直同步；有 FIFO_LATEST_READY 时用它（总显示最新完成的一帧，延迟更低），否则 FIFO
    vsync,
    /// 不等垂直同步（量性能用，会撕裂）
    immediate,
};

pub const max_images = 8;

pub const Swapchain = struct {
    surface: vk.SurfaceKHR,
    handle: vk.SwapchainKHR = .null_handle,
    images: [max_images]vk.Image = @splat(.null_handle),
    views: [max_images]vk.ImageView = @splat(.null_handle),
    /// 每张图一个"渲染完成"信号量（按图像编号用：呈现还没用完时，同一张图不会被再次取到）
    render_done: [max_images]vk.Semaphore = @splat(.null_handle),
    image_count: u32 = 0,
    format: vk.Format = .b8g8r8a8_srgb,
    extent: vk.Extent2D = .{ .width = 0, .height = 0 },
    present: PresentMode,
    /// 实际用的呈现模式
    mode: vk.PresentModeKHR = .fifo,
    /// 尺寸变了或交换链过期：下一帧开始前重建
    stale: bool = false,
    /// 至少要几张图（不少于表面要求的）：3 张让 CPU 不等显示；2 张少一张图的显存（1800×1440 是 9.9 MiB），但呈现要排队时 CPU 会等
    min_images: u32 = 3,

    pub const Options = struct { present: PresentMode = .vsync, min_images: u32 = 3 };

    pub fn init(dev: *const Device, window: platform.RawWindow, initial_size: platform.PhysicalSize, present: PresentMode) Error!Swapchain {
        return initWith(dev, window, initial_size, .{ .present = present });
    }

    pub fn initWith(dev: *const Device, window: platform.RawWindow, initial_size: platform.PhysicalSize, o: Options) Error!Swapchain {
        const present = o.present;
        const w = window.windows;
        var surface: vk.SurfaceKHR = .null_handle;
        try check(dev.ivk.createWin32SurfaceKHR.?(dev.instance, &.{ .hinstance = w.hinstance, .hwnd = w.hwnd }, null, &surface), "vkCreateWin32SurfaceKHR");
        errdefer dev.ivk.destroySurfaceKHR.?(dev.instance, surface, null);
        var supported: vk.Bool32 = vk.FALSE;
        try check(dev.ivk.getPhysicalDeviceSurfaceSupportKHR.?(dev.physical, dev.queue_family, surface, &supported), "vkGetPhysicalDeviceSurfaceSupportKHR");
        if (supported == vk.FALSE) {
            log.err("queue family cannot present to this window", .{});
            return error.NoSuitableDevice;
        }
        var sc: Swapchain = .{ .surface = surface, .present = present, .min_images = o.min_images };
        try sc.rebuild(dev, initial_size);
        return sc;
    }

    pub fn deinit(self: *Swapchain, dev: *const Device) void {
        dev.waitIdle();
        self.destroyViews(dev);
        if (self.handle != .null_handle) dev.dvk.destroySwapchainKHR.?(dev.device, self.handle, null);
        dev.ivk.destroySurfaceKHR.?(dev.instance, self.surface, null);
    }

    pub fn size(self: *const Swapchain) platform.PhysicalSize {
        return .{ .width = self.extent.width, .height = self.extent.height };
    }

    pub fn markStale(self: *Swapchain) void {
        self.stale = true;
    }

    /// 按新尺寸重建（最小化成 0×0 时什么都不做）
    pub fn rebuild(self: *Swapchain, dev: *const Device, want: platform.PhysicalSize) Error!void {
        if (want.width == 0 or want.height == 0) {
            self.stale = true;
            return;
        }
        const ivk = dev.ivk;
        var caps: vk.SurfaceCapabilitiesKHR = undefined;
        try check(ivk.getPhysicalDeviceSurfaceCapabilitiesKHR.?(dev.physical, self.surface, &caps), "vkGetPhysicalDeviceSurfaceCapabilitiesKHR");
        // 收到最小化的窗口事件之前，Vulkan 表面就可能已是 0×0。保留旧交换链，等恢复再重建。
        const extent: vk.Extent2D = if (caps.current_extent.width != std.math.maxInt(u32)) caps.current_extent else .{
            .width = std.math.clamp(want.width, caps.min_image_extent.width, caps.max_image_extent.width),
            .height = std.math.clamp(want.height, caps.min_image_extent.height, caps.max_image_extent.height),
        };
        if (extent.width == 0 or extent.height == 0) {
            self.stale = true;
            return;
        }
        var formats: [64]vk.SurfaceFormatKHR = undefined;
        var fcount: u32 = formats.len;
        try check(ivk.getPhysicalDeviceSurfaceFormatsKHR.?(dev.physical, self.surface, &fcount, &formats), "vkGetPhysicalDeviceSurfaceFormatsKHR");
        if (fcount == 0) return error.NoSuitableDevice;
        const fmt = for (formats[0..fcount]) |f| {
            if (f.format == .b8g8r8a8_srgb and f.color_space == .srgb_nonlinear) break f;
        } else formats[0];
        var modes: [16]vk.PresentModeKHR = undefined;
        var mcount: u32 = modes.len;
        try check(ivk.getPhysicalDeviceSurfacePresentModesKHR.?(dev.physical, self.surface, &mcount, &modes), "vkGetPhysicalDeviceSurfacePresentModesKHR");
        const has = struct {
            fn f(list: []const vk.PresentModeKHR, m: vk.PresentModeKHR) bool {
                return std.mem.findScalar(vk.PresentModeKHR, list, m) != null;
            }
        }.f;
        const mode: vk.PresentModeKHR = switch (self.present) {
            .vsync => if (dev.caps.present_fifo_latest_ready and has(modes[0..mcount], .fifo_latest_ready)) .fifo_latest_ready else .fifo,
            .immediate => if (has(modes[0..mcount], .immediate)) .immediate else .fifo,
        };
        dev.waitIdle();
        var count = @max(caps.min_image_count, self.min_images);
        if (caps.max_image_count > 0) count = @min(count, caps.max_image_count);
        count = @min(count, max_images);
        const old = self.handle;
        try check(dev.dvk.createSwapchainKHR.?(dev.device, &.{
            .surface = self.surface,
            .min_image_count = count,
            .image_format = fmt.format,
            .image_color_space = fmt.color_space,
            .image_extent = extent,
            .image_array_layers = 1,
            // TRANSFER_SRC：截图要从交换链图像拷出来
            .image_usage = .{ .color_attachment = true, .transfer_src = true },
            .image_sharing_mode = .exclusive,
            .pre_transform = caps.current_transform,
            .composite_alpha = .{ .@"opaque" = true },
            .present_mode = mode,
            // 截图和重用已呈现的画面都需要完整像素，包括暂时被其他窗口遮住的区域。
            .clipped = vk.FALSE,
            .old_swapchain = old,
        }, null, &self.handle), "vkCreateSwapchainKHR");
        self.destroyViews(dev);
        if (old != .null_handle) dev.dvk.destroySwapchainKHR.?(dev.device, old, null);
        var n: u32 = max_images;
        try check(dev.dvk.getSwapchainImagesKHR.?(dev.device, self.handle, &n, &self.images), "vkGetSwapchainImagesKHR");
        self.image_count = n;
        self.format = fmt.format;
        self.extent = extent;
        self.mode = mode;
        for (self.images[0..n], 0..) |image, i| {
            try check(dev.dvk.createImageView(dev.device, &.{
                .image = image,
                .view_type = .@"2d",
                .format = fmt.format,
                .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
                .subresource_range = color_range,
            }, null, &self.views[i]), "vkCreateImageView");
            try check(dev.dvk.createSemaphore(dev.device, &.{}, null, &self.render_done[i]), "vkCreateSemaphore");
        }
        log.info("swapchain {d}x{d}, {d} images, {t}, {t}", .{ extent.width, extent.height, n, fmt.format, mode });
        self.stale = false;
    }

    fn destroyViews(self: *Swapchain, dev: *const Device) void {
        for (self.views[0..self.image_count], self.render_done[0..self.image_count]) |*v, *s| {
            if (v.* != .null_handle) dev.dvk.destroyImageView(dev.device, v.*, null);
            if (s.* != .null_handle) dev.dvk.destroySemaphore(dev.device, s.*, null);
            v.* = .null_handle;
            s.* = .null_handle;
        }
        self.image_count = 0;
    }
};

test "交换链：在（隐藏的）窗口上建、按新尺寸重建、销毁，验证层不报错" {
    const w = try platform.Window.create(std.testing.allocator, .{ .visible = false, .logical_width = 320, .logical_height = 200 });
    defer w.destroy();
    var dev: Device = undefined;
    try dev.init(std.testing.allocator, std.testing.io, .{});
    defer dev.deinit();
    var sc = try Swapchain.init(&dev, w.raw(), w.size(), .vsync);
    defer sc.deinit(&dev);
    try std.testing.expect(sc.image_count >= 2);
    try std.testing.expectEqual(vk.Format.b8g8r8a8_srgb, sc.format);
    const previous = sc.handle;
    try sc.rebuild(&dev, .{ .width = 0, .height = 0 });
    try std.testing.expect(sc.stale);
    try std.testing.expectEqual(previous, sc.handle);
    try sc.rebuild(&dev, .{ .width = 400, .height = 300 });
    try std.testing.expect(!sc.stale);
    try std.testing.expect(sc.image_count >= 2);
    try std.testing.expectEqual(0, dev.validationErrors());
}

pub const color_range: vk.ImageSubresourceRange = .{ .aspect_mask = .{ .color = true }, .base_mip_level = 0, .level_count = 1, .base_array_layer = 0, .layer_count = 1 };
