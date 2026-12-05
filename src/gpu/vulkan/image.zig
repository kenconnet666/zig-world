//! 图像（贴图、渲染目标）和采样器。图像带一个覆盖整张图的视图；贴图数据经中转缓冲上传。
//! 只有二维、单层；mip 链、数组、立方体图等用到时再加。
const std = @import("std");
const vk = @import("vk.zig");
const dev_mod = @import("device.zig");
const Device = dev_mod.Device;
const Error = dev_mod.Error;
const check = dev_mod.check;
const memory = @import("memory.zig");
const Buffer = @import("buffer.zig").Buffer;

pub const Desc = struct {
    width: u32,
    height: u32,
    format: vk.Format = .r8g8b8a8_srgb,
    /// 贴图一般是 sampled + transfer_dst；渲染目标加 color_attachment；计算写的加 storage
    usage: vk.ImageUsageFlags = .{ .sampled = true, .transfer_dst = true },
    mip_levels: u32 = 1,
    name: [*:0]const u8 = "image",
};

pub const Image = struct {
    handle: vk.Image,
    view: vk.ImageView,
    allocation: memory.Allocation,
    format: vk.Format,
    extent: vk.Extent2D,
    mip_levels: u32,

    pub fn init(dev: *Device, desc: Desc) Error!Image {
        var handle: vk.Image = .null_handle;
        try check(dev.dvk.createImage(dev.device, &.{
            .image_type = .@"2d",
            .format = desc.format,
            .extent = .{ .width = desc.width, .height = desc.height, .depth = 1 },
            .mip_levels = desc.mip_levels,
            .array_layers = 1,
            .samples = .{ .@"1" = true },
            .tiling = .optimal,
            .usage = desc.usage,
            .sharing_mode = .exclusive,
            .initial_layout = .undefined,
        }, null, &handle), "vkCreateImage");
        errdefer dev.dvk.destroyImage(dev.device, handle, null);
        var req: vk.MemoryRequirements = undefined;
        dev.dvk.getImageMemoryRequirements(dev.device, handle, &req);
        const allocation = try dev.memory.alloc(req, .device_local, .image);
        errdefer dev.memory.free(allocation);
        try check(dev.dvk.bindImageMemory(dev.device, handle, allocation.memory, allocation.offset), "vkBindImageMemory");
        var view: vk.ImageView = .null_handle;
        try check(dev.dvk.createImageView(dev.device, &.{
            .image = handle,
            .view_type = .@"2d",
            .format = desc.format,
            .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
            .subresource_range = .{ .aspect_mask = aspectOf(desc.format), .base_mip_level = 0, .level_count = desc.mip_levels, .base_array_layer = 0, .layer_count = 1 },
        }, null, &view), "vkCreateImageView");
        dev.setName(.image, @intFromEnum(handle), desc.name);
        return .{ .handle = handle, .view = view, .allocation = allocation, .format = desc.format, .extent = .{ .width = desc.width, .height = desc.height }, .mip_levels = desc.mip_levels };
    }

    /// 立刻销毁（调用方保证 GPU 已不再用它）
    pub fn deinit(img: *Image, dev: *Device) void {
        dev.dvk.destroyImageView(dev.device, img.view, null);
        dev.dvk.destroyImage(dev.device, img.handle, null);
        dev.memory.free(img.allocation);
        img.* = undefined;
    }

    /// 把整张图（mip 0）的像素传上去，传完转成 SHADER_READ_ONLY_OPTIMAL。会等 GPU 做完（加载时用，不在每帧的路径上）
    pub fn upload(img: *const Image, dev: *Device, pixels: []const u8) Error!void {
        var staging = try Buffer.init(dev, .{ .size = pixels.len, .usage = .{ .transfer_src = true }, .memory = .upload, .name = "image upload staging" });
        defer staging.deinit(dev);
        staging.write(0, pixels);
        try dev.submitAndWait(struct {
            img: *const Image,
            src: vk.Buffer,
            pub fn record(r: @This(), d: *Device, cmd: vk.CommandBuffer) void {
                const range: vk.ImageSubresourceRange = .{ .aspect_mask = .{ .color = true }, .base_mip_level = 0, .level_count = r.img.mip_levels, .base_array_layer = 0, .layer_count = 1 };
                barrier(d, cmd, r.img.handle, range, .undefined, .transfer_dst_optimal, .{}, .{}, .{ .copy = true }, .{ .transfer_write = true });
                const region: vk.BufferImageCopy = .{
                    .buffer_offset = 0,
                    .buffer_row_length = 0,
                    .buffer_image_height = 0,
                    .image_subresource = .{ .aspect_mask = .{ .color = true }, .mip_level = 0, .base_array_layer = 0, .layer_count = 1 },
                    .image_offset = .{ .x = 0, .y = 0, .z = 0 },
                    .image_extent = .{ .width = r.img.extent.width, .height = r.img.extent.height, .depth = 1 },
                };
                d.dvk.cmdCopyBufferToImage(cmd, r.src, r.img.handle, .transfer_dst_optimal, 1, @ptrCast(&region));
                barrier(d, cmd, r.img.handle, range, .transfer_dst_optimal, .shader_read_only_optimal, .{ .copy = true }, .{ .transfer_write = true }, .{ .all_commands = true }, .{ .shader_sampled_read = true });
            }
        }{ .img = img, .src = staging.handle });
    }
};

/// 格式对应的 aspect：深度格式是 depth，其余是 color
pub fn aspectOf(format: vk.Format) vk.ImageAspectFlags {
    return switch (format) {
        .d16_unorm, .d32_sfloat, .x8_d24_unorm_pack32 => .{ .depth = true },
        .d16_unorm_s8_uint, .d24_unorm_s8_uint, .d32_sfloat_s8_uint => .{ .depth = true, .stencil = true },
        else => .{ .color = true },
    };
}

/// 整张图（所有 mip）的子资源范围
pub fn fullRange(img: *const Image) vk.ImageSubresourceRange {
    return .{ .aspect_mask = aspectOf(img.format), .base_mip_level = 0, .level_count = img.mip_levels, .base_array_layer = 0, .layer_count = 1 };
}

/// 图像布局转换 + 同步（任意子资源范围）
pub fn barrier(dev: *const Device, cmd: vk.CommandBuffer, image: vk.Image, range: vk.ImageSubresourceRange, old: vk.ImageLayout, new: vk.ImageLayout, src_stage: vk.PipelineStageFlags2, src_access: vk.AccessFlags2, dst_stage: vk.PipelineStageFlags2, dst_access: vk.AccessFlags2) void {
    const b: vk.ImageMemoryBarrier2 = .{
        .src_stage_mask = src_stage,
        .src_access_mask = src_access,
        .dst_stage_mask = dst_stage,
        .dst_access_mask = dst_access,
        .old_layout = old,
        .new_layout = new,
        .src_queue_family_index = vk.queue_family_ignored,
        .dst_queue_family_index = vk.queue_family_ignored,
        .image = image,
        .subresource_range = range,
    };
    dev.dvk.cmdPipelineBarrier2(cmd, &.{ .image_memory_barrier_count = 1, .p_image_memory_barriers = @ptrCast(&b) });
}

pub const SamplerDesc = struct {
    /// 线性（贴图、界面缩放）还是最近点（像素风、调试看格子）
    filter: vk.Filter = .linear,
    address: vk.SamplerAddressMode = .clamp_to_edge,
    /// 各向异性的倍数（0 不开）
    anisotropy: f32 = 0,
};

pub fn createSampler(dev: *Device, desc: SamplerDesc) Error!vk.Sampler {
    var s: vk.Sampler = .null_handle;
    try check(dev.dvk.createSampler(dev.device, &.{
        .mag_filter = desc.filter,
        .min_filter = desc.filter,
        .mipmap_mode = if (desc.filter == .linear) .linear else .nearest,
        .address_mode_u = desc.address,
        .address_mode_v = desc.address,
        .address_mode_w = desc.address,
        .mip_lod_bias = 0,
        .anisotropy_enable = if (desc.anisotropy > 0) vk.TRUE else vk.FALSE,
        .max_anisotropy = desc.anisotropy,
        .compare_op = .never,
        .min_lod = 0,
        .max_lod = vk.lod_clamp_none,
        .border_color = .float_transparent_black,
    }, null, &s), "vkCreateSampler");
    return s;
}

test "图像：建、传像素、登记进 bindless、销毁，验证层不报错" {
    var dev: Device = undefined;
    try dev.init(std.testing.allocator, std.testing.io, .{});
    defer dev.deinit();
    var img = try Image.init(&dev, .{ .width = 64, .height = 32, .name = "test image" });
    defer img.deinit(&dev);
    var pixels: [64 * 32 * 4]u8 = undefined;
    for (&pixels, 0..) |*p, i| p.* = @truncate(i);
    try img.upload(&dev, &pixels);
    const tex = try dev.bindless.addSampledImage(img.view);
    const sampler = try createSampler(&dev, .{});
    defer dev.dvk.destroySampler(dev.device, sampler, null);
    const s = try dev.bindless.addSampler(sampler);
    try std.testing.expectEqual(0, tex);
    try std.testing.expectEqual(0, s);
    dev.bindless.release(.sampled_image, tex);
    try std.testing.expectEqual(tex, try dev.bindless.addSampledImage(img.view));
    try std.testing.expectEqual(0, dev.validationErrors());
}
