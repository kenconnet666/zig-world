//! 全局的 bindless 描述符表（用户 2026-11-24 定先用描述符索引，以后 descriptor_heap 出了 KHR 版只换这一层）。
//! 一个描述符集、三个大数组：binding 0 采样图像、binding 1 采样器、binding 2 存储图像；缓冲不进表，着色器按设备地址访问。
//! 所有管线共用设备的管线布局：集 0 是这张表，外加 128 字节推送常量。移植自 WorldEngine（C#）`BindlessTable.cs`。
//!
//! 着色器里对应的声明（Slang）：
//! ```
//! [[vk::binding(0, 0)]] Texture2D textures[];
//! [[vk::binding(1, 0)]] SamplerState samplers[];
//! [[vk::binding(2, 0)]] RWTexture2D<float4> storage_images[];
//! ```
//! 释放的槽位交给帧循环的延迟销毁（`Retired.bindless_slot`），用到它的帧都在 GPU 上做完才回到空闲表。线程安全（加载线程可以同时登记贴图）。
const std = @import("std");
const vk = @import("vk.zig");
const dev_mod = @import("device.zig");
const Error = dev_mod.Error;
const check = dev_mod.check;

pub const Binding = enum(u32) { sampled_image = 0, sampler = 1, storage_image = 2 };

/// 槽位分配：空闲表是个栈，没用过的从高水位往上取
const Slots = struct {
    capacity: u32,
    high_water: u32 = 0,
    free: std.ArrayList(u32) = .empty,

    fn take(s: *Slots) ?u32 {
        if (s.free.pop()) |i| return i;
        if (s.high_water == s.capacity) return null;
        s.high_water += 1;
        return s.high_water - 1;
    }
};

pub const Bindless = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    device: vk.Device,
    dvk: *const vk.DeviceDispatch,
    set_layout: vk.DescriptorSetLayout = .null_handle,
    pool: vk.DescriptorPool = .null_handle,
    set: vk.DescriptorSet = .null_handle,
    slots: [3]Slots,
    /// 槽位分配和描述符写入在同一把锁里：同一个描述符集的更新要外部同步
    lock: std.Io.Mutex = .init,

    pub const Capacity = struct { sampled_images: u32 = 1 << 16, samplers: u32 = 1024, storage_images: u32 = 1 << 14 };

    pub fn init(gpa: std.mem.Allocator, io: std.Io, device: vk.Device, dvk: *const vk.DeviceDispatch, cap: Capacity) Error!Bindless {
        var self: Bindless = .{ .gpa = gpa, .io = io, .device = device, .dvk = dvk, .slots = .{ .{ .capacity = cap.sampled_images }, .{ .capacity = cap.samplers }, .{ .capacity = cap.storage_images } } };
        errdefer self.deinit();
        const flags: vk.DescriptorBindingFlags = .{ .partially_bound = true, .update_after_bind = true, .update_unused_while_pending = true };
        const all_flags = [_]vk.DescriptorBindingFlags{ flags, flags, flags };
        const bindings = [_]vk.DescriptorSetLayoutBinding{
            .{ .binding = 0, .descriptor_type = .sampled_image, .descriptor_count = cap.sampled_images, .stage_flags = vk.ShaderStageFlags.all },
            .{ .binding = 1, .descriptor_type = .sampler, .descriptor_count = cap.samplers, .stage_flags = vk.ShaderStageFlags.all },
            .{ .binding = 2, .descriptor_type = .storage_image, .descriptor_count = cap.storage_images, .stage_flags = vk.ShaderStageFlags.all },
        };
        const flags_info: vk.DescriptorSetLayoutBindingFlagsCreateInfo = .{ .binding_count = all_flags.len, .p_binding_flags = &all_flags };
        try check(dvk.createDescriptorSetLayout(device, &.{ .p_next = &flags_info, .flags = .{ .update_after_bind_pool = true }, .binding_count = bindings.len, .p_bindings = &bindings }, null, &self.set_layout), "vkCreateDescriptorSetLayout");
        const sizes = [_]vk.DescriptorPoolSize{
            .{ .type = .sampled_image, .descriptor_count = cap.sampled_images },
            .{ .type = .sampler, .descriptor_count = cap.samplers },
            .{ .type = .storage_image, .descriptor_count = cap.storage_images },
        };
        try check(dvk.createDescriptorPool(device, &.{ .flags = .{ .update_after_bind = true }, .max_sets = 1, .pool_size_count = sizes.len, .p_pool_sizes = &sizes }, null, &self.pool), "vkCreateDescriptorPool");
        try check(dvk.allocateDescriptorSets(device, &.{ .descriptor_pool = self.pool, .descriptor_set_count = 1, .p_set_layouts = @ptrCast(&self.set_layout) }, @ptrCast(&self.set)), "vkAllocateDescriptorSets");
        return self;
    }

    pub fn deinit(self: *Bindless) void {
        if (self.pool != .null_handle) self.dvk.destroyDescriptorPool(self.device, self.pool, null);
        if (self.set_layout != .null_handle) self.dvk.destroyDescriptorSetLayout(self.device, self.set_layout, null);
        for (&self.slots) |*s| s.free.deinit(self.gpa);
        self.pool = .null_handle;
        self.set_layout = .null_handle;
    }

    /// 登记一张采样图像（布局 SHADER_READ_ONLY_OPTIMAL），返回着色器里的下标
    pub fn addSampledImage(self: *Bindless, view: vk.ImageView) Error!u32 {
        return self.add(.sampled_image, .{ .sampler = .null_handle, .image_view = view, .image_layout = .shader_read_only_optimal });
    }

    pub fn addSampler(self: *Bindless, sampler: vk.Sampler) Error!u32 {
        return self.add(.sampler, .{ .sampler = sampler, .image_view = .null_handle, .image_layout = .undefined });
    }

    /// 登记一张存储图像（布局 GENERAL）
    pub fn addStorageImage(self: *Bindless, view: vk.ImageView) Error!u32 {
        return self.add(.storage_image, .{ .sampler = .null_handle, .image_view = view, .image_layout = .general });
    }

    /// 槽位立刻回到空闲表。GPU 可能还在读它时用 `FrameLoop.retire(.{ .bindless_slot = ... })`
    pub fn release(self: *Bindless, binding: Binding, index: u32) void {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        self.slots[@intFromEnum(binding)].free.append(self.gpa, index) catch {}; // 记不下就少一个槽，不出错
    }

    fn add(self: *Bindless, binding: Binding, image: vk.DescriptorImageInfo) Error!u32 {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        const index = self.slots[@intFromEnum(binding)].take() orelse {
            std.log.scoped(.gpu).err("bindless binding {t} is full ({d} slots)", .{ binding, self.slots[@intFromEnum(binding)].capacity });
            return error.OutOfDeviceMemory;
        };
        const ty: vk.DescriptorType = switch (binding) {
            .sampled_image => .sampled_image,
            .sampler => .sampler,
            .storage_image => .storage_image,
        };
        const write: vk.WriteDescriptorSet = .{ .dst_set = self.set, .dst_binding = @intFromEnum(binding), .dst_array_element = index, .descriptor_count = 1, .descriptor_type = ty, .p_image_info = @ptrCast(&image) };
        self.dvk.updateDescriptorSets(self.device, 1, @ptrCast(&write), 0, null);
        return index;
    }
};

test "槽位：先用高水位，释放的先复用，满了返回 null" {
    var s: Slots = .{ .capacity = 3 };
    defer s.free.deinit(std.testing.allocator);
    try std.testing.expectEqual(0, s.take());
    try std.testing.expectEqual(1, s.take());
    try s.free.append(std.testing.allocator, 0);
    try std.testing.expectEqual(0, s.take());
    try std.testing.expectEqual(2, s.take());
    try std.testing.expectEqual(null, s.take());
}
