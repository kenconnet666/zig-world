//! 缓冲：都能取设备地址（着色器里按地址读，不用描述符）。用完 `deinit`；GPU 可能还在用时交给 `FrameLoop.retire`。
//! 移植自 world_engine `crates/gpu/src/buffer.rs`。
const std = @import("std");
const vk = @import("vk.zig");
const dev_mod = @import("device.zig");
const Device = dev_mod.Device;
const Error = dev_mod.Error;
const check = dev_mod.check;
const memory = @import("memory.zig");

pub const Desc = struct {
    size: u64,
    /// 着色器按地址读写的缓冲一般只要 storage_buffer；设备地址的标志自动加
    usage: vk.BufferUsageFlags = .{ .storage_buffer = true },
    memory: memory.MemoryUsage = .device_local,
    /// 验证层和抓帧工具里显示的名字
    name: [*:0]const u8 = "buffer",
};

pub const Buffer = struct {
    handle: vk.Buffer,
    allocation: memory.Allocation,
    size: u64,
    /// 着色器里用的设备地址
    address: u64,

    pub fn init(dev: *Device, desc: Desc) Error!Buffer {
        var usage = desc.usage;
        usage.shader_device_address = true;
        var handle: vk.Buffer = .null_handle;
        try check(dev.dvk.createBuffer(dev.device, &.{ .size = @max(desc.size, 16), .usage = usage, .sharing_mode = .exclusive }, null, &handle), "vkCreateBuffer");
        errdefer dev.dvk.destroyBuffer(dev.device, handle, null);
        var req: vk.MemoryRequirements = undefined;
        dev.dvk.getBufferMemoryRequirements(dev.device, handle, &req);
        const allocation = try dev.memory.alloc(req, desc.memory, .buffer);
        errdefer dev.memory.free(allocation);
        try check(dev.dvk.bindBufferMemory(dev.device, handle, allocation.memory, allocation.offset), "vkBindBufferMemory");
        const address = dev.dvk.getBufferDeviceAddress(dev.device, &.{ .buffer = handle });
        dev.setName(.buffer, @backingInt(handle), desc.name);
        return .{ .handle = handle, .allocation = allocation, .size = desc.size, .address = address };
    }

    /// 立刻销毁（调用方保证 GPU 已不再用它）
    pub fn deinit(b: *Buffer, dev: *Device) void {
        dev.dvk.destroyBuffer(dev.device, b.handle, null);
        dev.memory.free(b.allocation);
        b.* = undefined;
    }

    /// CPU 可见时的映射地址
    pub fn mapped(b: *const Buffer) ?[*]u8 {
        return b.allocation.mapped;
    }

    /// 把一段值按原始字节写到 byte_offset 处（只用于 upload 缓冲；越界在调试构建里断言失败）
    pub fn write(b: *const Buffer, byte_offset: u64, data: anytype) void {
        const bytes = std.mem.sliceAsBytes(data);
        std.debug.assert(byte_offset + bytes.len <= b.size);
        const dst = b.mapped() orelse unreachable;
        @memcpy(dst[byte_offset..][0..bytes.len], bytes);
    }

    /// 等 GPU 写完后读回读缓冲（调用方已等到相关提交完成）；不一致的内存先让 CPU 缓存失效
    pub fn readAfterWait(b: *const Buffer, dev: *Device) Error![]const u8 {
        try dev.memory.invalidate(b.allocation, 0, null);
        const src = b.mapped() orelse unreachable;
        return src[0..b.size];
    }
};

test "缓冲：三种内存都建得出来，upload 能写、设备地址非零、小缓冲共用一块显存" {
    var dev: Device = undefined;
    try dev.init(std.testing.allocator, std.testing.io, .{});
    defer dev.deinit();
    var gpu_only = try Buffer.init(&dev, .{ .size = 1 << 20, .name = "test gpu-only" });
    defer gpu_only.deinit(&dev);
    try std.testing.expect(gpu_only.address != 0);
    try std.testing.expect(gpu_only.mapped() == null);
    var up = try Buffer.init(&dev, .{ .size = 4096, .memory = .upload, .name = "test upload" });
    defer up.deinit(&dev);
    up.write(16, &[_]u32{ 1, 2, 3 });
    try std.testing.expect(up.mapped() != null);
    var up2 = try Buffer.init(&dev, .{ .size = 4096, .memory = .upload });
    defer up2.deinit(&dev);
    // 同一种内存、同一块里切出来
    try std.testing.expectEqual(up.allocation.memory, up2.allocation.memory);
    try std.testing.expect(up2.address != up.address);
    var back = try Buffer.init(&dev, .{ .size = 4096, .usage = .{ .transfer_dst = true }, .memory = .readback });
    defer back.deinit(&dev);
    try std.testing.expect(back.mapped() != null);
    // 超过半块的单独分配
    var big = try Buffer.init(&dev, .{ .size = 200 << 20 });
    defer big.deinit(&dev);
    try std.testing.expectEqual(std.math.maxInt(u32), big.allocation.block);
    try std.testing.expect(dev.memory.reservedBytes() >= 200 << 20);
    try std.testing.expectEqual(0, dev.validationErrors());
}

test "显存池：小负载只开首块，扩容后两种释放顺序都只留下小块" {
    var dev: Device = undefined;
    try dev.init(std.testing.allocator, std.testing.io, .{});
    defer dev.deinit();
    for (0..2) |first| {
        var buffers: [2]Buffer = undefined;
        {
            buffers[0] = try Buffer.init(&dev, .{ .size = 256 << 10, .memory = .upload });
            errdefer buffers[0].deinit(&dev);
            try std.testing.expectEqual(@as(u64, 2 << 20), dev.memory.reservedBytes());
            buffers[1] = try Buffer.init(&dev, .{ .size = 40 << 20, .memory = .upload });
        }
        {
            defer buffers[1 - first].deinit(&dev);
            defer buffers[first].deinit(&dev);
            try std.testing.expectEqual(@as(u64, 66 << 20), dev.memory.reservedBytes());
        }
        try std.testing.expectEqual(@as(u64, 2 << 20), dev.memory.reservedBytes());
    }
    try std.testing.expectEqual(0, dev.validationErrors());
}

test "显存池：自然对齐的两个半块用足首块，未对齐的空闲段保留必要前缀" {
    var dev: Device = undefined;
    try dev.init(std.testing.allocator, std.testing.io, .{});
    defer dev.deinit();
    const allocator = &dev.memory;
    const req: vk.MemoryRequirements = .{ .memory_type_bits = ~@as(u32, 0), .size = 1 << 20, .alignment = 256 };
    const left = try allocator.alloc(req, .upload, .buffer);
    {
        defer allocator.free(left);
        const right = try allocator.alloc(req, .upload, .buffer);
        defer allocator.free(right);
        try std.testing.expectEqual(left.block, right.block);
        try std.testing.expectEqual(@as(u64, 1 << 20), right.offset);
        try std.testing.expectEqual(@as(u64, 2 << 20), allocator.reservedBytes());
    }
    var small = req;
    small.size = 13;
    small.alignment = 1;
    const prefix = try allocator.alloc(small, .upload, .buffer);
    defer allocator.free(prefix);
    const aligned = try allocator.alloc(req, .upload, .buffer);
    defer allocator.free(aligned);
    try std.testing.expectEqual(prefix.block, aligned.block);
    try std.testing.expectEqual(@as(u64, 256), aligned.offset);
    try std.testing.expect(aligned.offset + aligned.size <= aligned.memory_size);
}

test "缓冲：GPU 拷贝后回读得到写进去的数据" {
    var dev: Device = undefined;
    try dev.init(std.testing.allocator, std.testing.io, .{});
    defer dev.deinit();
    var src = try Buffer.init(&dev, .{ .size = 256, .usage = .{ .transfer_src = true }, .memory = .upload });
    defer src.deinit(&dev);
    var dst = try Buffer.init(&dev, .{ .size = 256, .usage = .{ .transfer_dst = true }, .memory = .readback });
    defer dst.deinit(&dev);
    var data: [64]u32 = undefined;
    for (&data, 0..) |*d, i| d.* = @intCast(i * 7 + 1);
    src.write(0, &data);
    try dev.submitAndWait(struct {
        s: vk.Buffer,
        d: vk.Buffer,
        pub fn record(self: @This(), dv: *Device, cmd: vk.CommandBuffer) void {
            const region: vk.BufferCopy = .{ .src_offset = 0, .dst_offset = 0, .size = 256 };
            dv.dvk.cmdCopyBuffer(cmd, self.s, self.d, 1, @ptrCast(&region));
        }
    }{ .s = src.handle, .d = dst.handle });
    const got = try dst.readAfterWait(&dev);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&data), got);
    try std.testing.expectEqual(0, dev.validationErrors());
}
