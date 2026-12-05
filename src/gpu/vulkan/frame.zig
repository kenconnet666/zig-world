//! 帧循环：两帧并行（CPU 录第 N+1 帧时 GPU 画第 N 帧），一个时间线信号量等旧帧完成；每帧记 GPU 时间；
//! 每帧一块上传区（CPU 直接写显存），本帧的数据写进去拿设备地址；GPU 可能还在用的资源交给 `retire` 延迟销毁。
//! 移植自 world_engine `crates/gpu/src/frame.rs`（离屏目标后面单独加）。
//!
//! 和 Rust 版不同（自己定的）：延迟销毁按时间线的值记——交进来时记下"下一次提交的值"，时间线走到它才销毁。
//! Rust 版塞进"上一个槽"，录制中的这一帧也用到的资源会早销毁一帧。
//!
//! 一帧的用法：
//! ```
//! if (try frames.begin(&dev, &swapchain, window.size())) |begun| {
//!     var f = begun;
//!     const addr = f.upload(instances);         // 本帧的数据写进显存，拿到设备地址
//!     f.beginRendering(.{ 0.1, 0.1, 0.1, 1 });
//!     ...
//!     try frames.end(&dev, &swapchain, &f);
//! }
//! ```
const std = @import("std");
const vk = @import("vk.zig");
const platform = @import("platform");
const dev_mod = @import("device.zig");
const Device = dev_mod.Device;
const Error = dev_mod.Error;
const check = dev_mod.check;
const Swapchain = @import("swapchain.zig").Swapchain;
const color_range = @import("swapchain.zig").color_range;
const Pipeline = @import("pipeline.zig").Pipeline;
const Buffer = @import("buffer.zig").Buffer;
const Image = @import("image.zig").Image;
const bindless = @import("bindless.zig");

const log = std.log.scoped(.gpu);

pub const frames_in_flight = 2;
/// 每帧上传区的初始大小；某帧用超了，下一轮这个槽换成能装下峰值的
const upload_initial: u64 = 256 << 10;
/// 上传数据的对齐（够 std430 / scalar 布局里最大的 vec4）
const upload_align = 16;

pub const FrameStats = struct {
    /// 已经完成的最近一帧的 GPU 时间
    gpu_ms: f32 = 0,
    /// 开始新一帧前等旧帧完成花了多久（大说明 GPU 跟不上，或者被呈现节拍挡住）
    cpu_wait_ms: f32 = 0,
    /// 上一帧用掉的上传区字节数
    upload_bytes: u64 = 0,
    /// 已经开始过的帧数
    frame_index: u64 = 0,
};

/// 等 GPU 用完再销毁的资源
pub const Retired = union(enum) {
    buffer: Buffer,
    image: Image,
    pipeline: Pipeline,
    sampler: vk.Sampler,
    /// bindless 表里的槽位：到期后回到空闲表
    bindless_slot: struct { binding: bindless.Binding, index: u32 },

    fn destroy(r: *Retired, dev: *Device) void {
        switch (r.*) {
            .buffer => |*b| b.deinit(dev),
            .image => |*i| i.deinit(dev),
            .pipeline => |*p| p.deinit(dev),
            .sampler => |s| dev.dvk.destroySampler(dev.device, s, null),
            .bindless_slot => |s| dev.bindless.release(s.binding, s.index),
        }
    }
};

const Slot = struct {
    pool: vk.CommandPool = .null_handle,
    cmd: vk.CommandBuffer = .null_handle,
    /// 取交换链图像完成
    acquire: vk.Semaphore = .null_handle,
    /// 帧首、帧尾两个时间戳
    queries: vk.QueryPool = .null_handle,
    /// 这个槽上一次提交时给时间线信号量的值（0 是还没提交过）
    submitted: u64 = 0,
    upload: ?Buffer = null,
    /// 这个槽上一轮用到的上传字节数（含溢出的）
    upload_peak: u64 = 0,
};

pub const FrameLoop = struct {
    slots: [frames_in_flight]Slot = @splat(.{}),
    timeline: vk.Semaphore = .null_handle,
    next_value: u64 = 1,
    current: usize = 0,
    stats: FrameStats = .{},
    /// 延迟销毁：时间线到了 value 才销毁
    retired: std.ArrayList(struct { value: u64, item: Retired }) = .empty,
    capture_requested: bool = false,
    last_capture: ?Capture = null,

    pub fn init(dev: *Device) Error!FrameLoop {
        var self: FrameLoop = .{};
        errdefer self.deinit(dev);
        const d = dev.dvk;
        const type_info: vk.SemaphoreTypeCreateInfo = .{ .semaphore_type = .timeline, .initial_value = 0 };
        try check(d.createSemaphore(dev.device, &.{ .p_next = &type_info }, null, &self.timeline), "vkCreateSemaphore(timeline)");
        for (&self.slots) |*s| {
            try check(d.createCommandPool(dev.device, &.{ .flags = .{ .transient = true }, .queue_family_index = dev.queue_family }, null, &s.pool), "vkCreateCommandPool");
            try check(d.allocateCommandBuffers(dev.device, &.{ .command_pool = s.pool, .level = .primary, .command_buffer_count = 1 }, @ptrCast(&s.cmd)), "vkAllocateCommandBuffers");
            try check(d.createSemaphore(dev.device, &.{}, null, &s.acquire), "vkCreateSemaphore");
            try check(d.createQueryPool(dev.device, &.{ .query_type = .timestamp, .query_count = 2 }, null, &s.queries), "vkCreateQueryPool");
            s.upload = try Buffer.init(dev, .{ .size = upload_initial, .memory = .upload, .name = "frame upload ring" });
        }
        return self;
    }

    /// 先等 GPU 空闲再销毁（连同还没到期的延迟销毁）
    pub fn deinit(self: *FrameLoop, dev: *Device) void {
        dev.waitIdle();
        const d = dev.dvk;
        for (self.retired.items) |*r| r.item.destroy(dev);
        self.retired.deinit(dev.gpa);
        for (&self.slots) |*s| {
            if (s.pool != .null_handle) d.destroyCommandPool(dev.device, s.pool, null);
            if (s.acquire != .null_handle) d.destroySemaphore(dev.device, s.acquire, null);
            if (s.queries != .null_handle) d.destroyQueryPool(dev.device, s.queries, null);
            if (s.upload) |*b| b.deinit(dev);
            s.* = .{};
        }
        if (self.timeline != .null_handle) d.destroySemaphore(dev.device, self.timeline, null);
        self.timeline = .null_handle;
        if (self.last_capture) |*c| c.deinit(dev.gpa);
        self.last_capture = null;
    }

    /// 截下一帧：那一帧结束时会等 GPU 画完（调试、截图测试用，会卡一下），结果从 `takeCapture` 取
    pub fn requestCapture(self: *FrameLoop) void {
        self.capture_requested = true;
    }

    /// 取走最近一次截图（像素用 dev.gpa 分配，调用方 deinit）
    pub fn takeCapture(self: *FrameLoop) ?Capture {
        defer self.last_capture = null;
        return self.last_capture;
    }

    /// GPU 可能还在用的资源：等已经提交和正在录制的帧都跑完再销毁
    pub fn retire(self: *FrameLoop, dev: *Device, item: Retired) void {
        self.retired.append(dev.gpa, .{ .value = self.next_value, .item = item }) catch {
            // 记不下就只能等空闲后立刻销毁
            dev.waitIdle();
            var it = item;
            it.destroy(dev);
        };
    }

    /// 等这个槽上一轮的帧画完（读 GPU 时间），销毁到期的延迟销毁项，上一轮上传区用超了就换大的
    fn waitSlot(self: *FrameLoop, dev: *Device) Error!*Slot {
        const d = dev.dvk;
        const slot = &self.slots[self.current];
        const t0 = std.Io.Clock.awake.now(dev.io);
        if (slot.submitted > 0) {
            try check(d.waitSemaphores(dev.device, &.{ .semaphore_count = 1, .p_semaphores = @ptrCast(&self.timeline), .p_values = @ptrCast(&slot.submitted) }, std.math.maxInt(u64)), "vkWaitSemaphores");
            var ts: [2]u64 = .{ 0, 0 };
            if (d.getQueryPoolResults(dev.device, slot.queries, 0, 2, @sizeOf([2]u64), &ts, @sizeOf(u64), .{ .@"64" = true }) == .success) {
                self.stats.gpu_ms = @as(f32, @floatFromInt(ts[1] -| ts[0])) * dev.caps.timestamp_period_ns / 1e6;
            }
        }
        self.stats.cpu_wait_ms = @as(f32, @floatFromInt(t0.untilNow(dev.io, .awake).nanoseconds)) / 1e6;
        try self.collect(dev);
        // 上一轮用超了：换一块够用的（翻倍到能装下峰值）
        if (slot.upload_peak > slot.upload.?.size) {
            var cap = slot.upload.?.size;
            while (cap < slot.upload_peak) cap *= 2;
            const grown = try Buffer.init(dev, .{ .size = cap, .memory = .upload, .name = "frame upload ring" });
            slot.upload.?.deinit(dev);
            slot.upload = grown;
            log.info("frame upload ring {d} grown to {d} MiB", .{ self.current, cap >> 20 });
        }
        return slot;
    }

    /// 开始录制：重置命令池、写帧首时间戳，给出画到 (image, view, extent) 上的 Frame
    fn record(self: *FrameLoop, dev: *Device, slot: *Slot, image_index: u32, image: vk.Image, view: vk.ImageView, extent: vk.Extent2D) Error!Frame {
        const d = dev.dvk;
        try check(d.resetCommandPool(dev.device, slot.pool, .{}), "vkResetCommandPool");
        try check(d.beginCommandBuffer(slot.cmd, &.{ .flags = .{ .one_time_submit = true } }), "vkBeginCommandBuffer");
        d.cmdResetQueryPool(slot.cmd, slot.queries, 0, 2);
        d.cmdWriteTimestamp2(slot.cmd, .{ .top_of_pipe = true }, slot.queries, 0);
        self.stats.frame_index += 1;
        const up = slot.upload.?;
        return .{
            .dev = dev,
            .frames = self,
            .cmd = slot.cmd,
            .image_index = image_index,
            .image = image,
            .view = view,
            .extent = extent,
            .upload_ptr = up.mapped().?,
            .upload_address = up.address,
            .upload_capacity = up.size,
        };
    }

    /// 开始一帧。窗口最小化（尺寸为 0）或交换链过期时返回 null，这一帧跳过
    pub fn begin(self: *FrameLoop, dev: *Device, sc: *Swapchain, window_size: platform.PhysicalSize) Error!?Frame {
        if (window_size.width == 0 or window_size.height == 0) return null;
        if (sc.stale or sc.extent.width != window_size.width or sc.extent.height != window_size.height) {
            try sc.rebuild(dev, window_size);
            if (sc.stale) return null;
        }
        const d = dev.dvk;
        const slot = try self.waitSlot(dev);
        var image_index: u32 = 0;
        switch (d.acquireNextImageKHR.?(dev.device, sc.handle, std.math.maxInt(u64), slot.acquire, .null_handle, &image_index)) {
            .success => {},
            .suboptimal_khr => sc.markStale(),
            .error_out_of_date_khr => {
                sc.markStale();
                return null;
            },
            else => |r| {
                try check(r, "vkAcquireNextImageKHR");
                return null;
            },
        }
        return try self.record(dev, slot, image_index, sc.images[image_index], sc.views[image_index], sc.extent);
    }

    /// 开始画到离屏图像（没有窗口的截图、测试）；target 要有 color_attachment + transfer_src，格式和管线的颜色格式一致。
    /// 配 `endOffscreen`：结束时等 GPU 画完、把像素读回来
    pub fn beginOffscreen(self: *FrameLoop, dev: *Device, target: *const Image) Error!Frame {
        const slot = try self.waitSlot(dev);
        return self.record(dev, slot, 0, target.handle, target.view, target.extent);
    }

    /// 结束离屏的一帧：拷进回读缓冲、提交、等画完，返回像素（用 dev.gpa 分配，调用方 deinit）。图像停在 TRANSFER_SRC 布局
    pub fn endOffscreen(self: *FrameLoop, dev: *Device, f: *Frame) Error!Capture {
        if (f.rendering) f.endRendering();
        const d = dev.dvk;
        const slot = &self.slots[self.current];
        slot.upload_peak = f.upload_used;
        self.stats.upload_bytes = f.upload_used;
        const value = self.next_value;
        self.next_value += 1;
        var capture = try recordCapture(dev, f);
        defer capture.deinit(dev);
        errdefer dev.waitIdle();
        d.cmdWriteTimestamp2(f.cmd, .{ .bottom_of_pipe = true }, slot.queries, 1);
        try check(d.endCommandBuffer(f.cmd), "vkEndCommandBuffer");
        const signal: vk.SemaphoreSubmitInfo = .{ .semaphore = self.timeline, .value = value, .stage_mask = .{ .all_commands = true }, .device_index = 0 };
        const cmd: vk.CommandBufferSubmitInfo = .{ .command_buffer = f.cmd, .device_mask = 0 };
        try dev.submit(&.{.{ .command_buffer_info_count = 1, .p_command_buffer_infos = @ptrCast(&cmd), .signal_semaphore_info_count = 1, .p_signal_semaphore_infos = @ptrCast(&signal) }}, .null_handle);
        slot.submitted = value;
        self.current = (self.current + 1) % frames_in_flight;
        try check(d.waitSemaphores(dev.device, &.{ .semaphore_count = 1, .p_semaphores = @ptrCast(&self.timeline), .p_values = @ptrCast(&value) }, std.math.maxInt(u64)), "vkWaitSemaphores(offscreen)");
        const bytes = try capture.readAfterWait(dev);
        return .{ .width = f.extent.width, .height = f.extent.height, .bgra = dev.gpa.dupe(u8, bytes) catch return error.OutOfHostMemory };
    }

    /// 结束一帧：转成呈现布局、提交、呈现
    pub fn end(self: *FrameLoop, dev: *Device, sc: *Swapchain, f: *Frame) Error!void {
        if (f.rendering) f.endRendering();
        const d = dev.dvk;
        const slot = &self.slots[self.current];
        slot.upload_peak = f.upload_used;
        self.stats.upload_bytes = f.upload_used;
        const value = self.next_value;
        self.next_value += 1;
        // 截图：画完的交换链图像拷进回读缓冲，图像停在 TRANSFER_SRC，再转呈现布局
        var capture: ?Buffer = null;
        defer if (capture) |*b| b.deinit(dev);
        // 提交之后出错返回时 GPU 可能还在写回读缓冲：先等空闲再销毁（errdefer 在 defer 之前跑）
        errdefer if (capture != null) dev.waitIdle();
        if (self.capture_requested) {
            self.capture_requested = false;
            capture = try recordCapture(dev, f);
        }
        if (capture != null) {
            imageBarrier(dev, f.cmd, f.image, .transfer_src_optimal, .present_src_khr, .{ .copy = true }, .{}, .{ .bottom_of_pipe = true }, .{});
        } else {
            imageBarrier(dev, f.cmd, f.image, .color_attachment_optimal, .present_src_khr, .{ .color_attachment_output = true }, .{ .color_attachment_write = true }, .{ .bottom_of_pipe = true }, .{});
        }
        d.cmdWriteTimestamp2(f.cmd, .{ .bottom_of_pipe = true }, slot.queries, 1);
        try check(d.endCommandBuffer(f.cmd), "vkEndCommandBuffer");
        const render_done = sc.render_done[f.image_index];
        const wait: vk.SemaphoreSubmitInfo = .{ .semaphore = slot.acquire, .value = 0, .stage_mask = .{ .color_attachment_output = true }, .device_index = 0 };
        const signals = [_]vk.SemaphoreSubmitInfo{
            .{ .semaphore = render_done, .value = 0, .stage_mask = .{ .all_commands = true }, .device_index = 0 },
            .{ .semaphore = self.timeline, .value = value, .stage_mask = .{ .all_commands = true }, .device_index = 0 },
        };
        const cmd: vk.CommandBufferSubmitInfo = .{ .command_buffer = f.cmd, .device_mask = 0 };
        try dev.submit(&.{.{
            .wait_semaphore_info_count = 1,
            .p_wait_semaphore_infos = @ptrCast(&wait),
            .command_buffer_info_count = 1,
            .p_command_buffer_infos = @ptrCast(&cmd),
            .signal_semaphore_info_count = signals.len,
            .p_signal_semaphore_infos = &signals,
        }}, .null_handle);
        slot.submitted = value;
        dev.queue_lock.lockUncancelable(dev.io);
        const present = d.queuePresentKHR.?(dev.queue, &.{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&render_done),
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&sc.handle),
            .p_image_indices = @ptrCast(&f.image_index),
        });
        dev.queue_lock.unlock(dev.io);
        switch (present) {
            .success => {},
            .suboptimal_khr, .error_out_of_date_khr => sc.markStale(),
            else => |r| try check(r, "vkQueuePresentKHR"),
        }
        self.current = (self.current + 1) % frames_in_flight;
        if (capture) |*b| {
            try check(d.waitSemaphores(dev.device, &.{ .semaphore_count = 1, .p_semaphores = @ptrCast(&self.timeline), .p_values = @ptrCast(&value) }, std.math.maxInt(u64)), "vkWaitSemaphores(capture)");
            const bytes = try b.readAfterWait(dev);
            if (self.last_capture) |*old| old.deinit(dev.gpa);
            self.last_capture = .{ .width = f.extent.width, .height = f.extent.height, .bgra = dev.gpa.dupe(u8, bytes) catch return error.OutOfHostMemory };
        }
    }

    /// 销毁时间线已经走过的延迟销毁项
    fn collect(self: *FrameLoop, dev: *Device) Error!void {
        if (self.retired.items.len == 0) return;
        var done: u64 = 0;
        try check(dev.dvk.getSemaphoreCounterValue(dev.device, self.timeline, &done), "vkGetSemaphoreCounterValue");
        var i: usize = 0;
        while (i < self.retired.items.len) {
            if (self.retired.items[i].value <= done) {
                var r = self.retired.swapRemove(i);
                r.item.destroy(dev);
            } else i += 1;
        }
    }
};

/// 截下来的一帧：BGRA 8 位、sRGB 编码、一行紧挨一行
pub const Capture = struct {
    width: u32,
    height: u32,
    bgra: []u8,

    pub fn deinit(c: *Capture, gpa: std.mem.Allocator) void {
        gpa.free(c.bgra);
    }

    /// (x, y) 处的像素，换成 RGBA
    pub fn rgba(c: *const Capture, x: u32, y: u32) [4]u8 {
        const p = c.bgra[(y * c.width + x) * 4 ..][0..4];
        return .{ p[2], p[1], p[0], p[3] };
    }

    /// 存成 32 位 BMP（自上而下）：截图直接落盘，不要编码器
    pub fn writeBmp(c: *const Capture, io: std.Io, _: std.mem.Allocator, path: []const u8) !void {
        var data: [54]u8 = @splat(0);
        data[0] = 'B';
        data[1] = 'M';
        std.mem.writeInt(u32, data[2..6], @intCast(data.len + c.bgra.len), .little);
        std.mem.writeInt(u32, data[10..14], 54, .little);
        std.mem.writeInt(u32, data[14..18], 40, .little);
        std.mem.writeInt(i32, data[18..22], @intCast(c.width), .little);
        std.mem.writeInt(i32, data[22..26], -@as(i32, @intCast(c.height)), .little);
        std.mem.writeInt(u16, data[26..28], 1, .little);
        std.mem.writeInt(u16, data[28..30], 32, .little);
        const file = try std.Io.Dir.cwd().createFile(io, path, .{});
        defer file.close(io);
        try file.writeStreamingAll(io, &data);
        try file.writeStreamingAll(io, c.bgra);
    }
};

/// 截图：把交换链图像拷进回读缓冲（之后图像停在 TRANSFER_SRC 布局）
fn recordCapture(dev: *Device, f: *Frame) Error!Buffer {
    const size = @as(u64, f.extent.width) * f.extent.height * 4;
    const buf = try Buffer.init(dev, .{ .size = size, .usage = .{ .transfer_dst = true }, .memory = .readback, .name = "capture" });
    imageBarrier(dev, f.cmd, f.image, .color_attachment_optimal, .transfer_src_optimal, .{ .color_attachment_output = true }, .{ .color_attachment_write = true }, .{ .copy = true }, .{ .transfer_read = true });
    const region: vk.BufferImageCopy = .{
        .buffer_offset = 0,
        .buffer_row_length = 0,
        .buffer_image_height = 0,
        .image_subresource = .{ .aspect_mask = .{ .color = true }, .mip_level = 0, .base_array_layer = 0, .layer_count = 1 },
        .image_offset = .{ .x = 0, .y = 0, .z = 0 },
        .image_extent = .{ .width = f.extent.width, .height = f.extent.height, .depth = 1 },
    };
    dev.dvk.cmdCopyImageToBuffer(f.cmd, f.image, .transfer_src_optimal, buf.handle, 1, @ptrCast(&region));
    const host: vk.MemoryBarrier2 = .{ .src_stage_mask = .{ .copy = true }, .src_access_mask = .{ .transfer_write = true }, .dst_stage_mask = .{ .host = true }, .dst_access_mask = .{ .host_read = true } };
    dev.dvk.cmdPipelineBarrier2(f.cmd, &.{ .memory_barrier_count = 1, .p_memory_barriers = @ptrCast(&host) });
    return buf;
}

/// `beginRenderingTo` 的一个附件：clear 是 null 时保留原有内容
pub const Attachment = struct {
    view: vk.ImageView,
    clear: ?vk.ClearValue = null,

    fn info(a: Attachment, layout: vk.ImageLayout) vk.RenderingAttachmentInfo {
        return .{
            .image_view = a.view,
            .image_layout = layout,
            .resolve_mode = .{},
            .resolve_image_layout = .undefined,
            .load_op = if (a.clear != null) .clear else .load,
            .store_op = .store,
            .clear_value = a.clear orelse .{ .color = .{ .float32 = .{ 0, 0, 0, 0 } } },
        };
    }
};

/// 正在录制的一帧
pub const Frame = struct {
    dev: *Device,
    frames: *FrameLoop,
    cmd: vk.CommandBuffer,
    image_index: u32,
    image: vk.Image,
    view: vk.ImageView,
    extent: vk.Extent2D,
    rendering: bool = false,
    upload_ptr: [*]u8,
    upload_address: u64,
    upload_capacity: u64,
    upload_used: u64 = 0,

    pub fn size(f: *const Frame) platform.PhysicalSize {
        return .{ .width = f.extent.width, .height = f.extent.height };
    }

    /// 把本帧要用的数据写进上传区（16 字节对齐），返回设备地址；数据只在这一帧有效。
    /// 上传区不够时这次临时开一块（交给延迟销毁），下一轮这个槽换成更大的；开不出来返回 0 并记日志
    pub fn upload(f: *Frame, data: anytype) u64 {
        const bytes = std.mem.sliceAsBytes(data);
        const offset = std.mem.alignForward(u64, f.upload_used, upload_align);
        f.upload_used = offset + bytes.len;
        if (offset + bytes.len <= f.upload_capacity) {
            @memcpy(f.upload_ptr[offset..][0..bytes.len], bytes);
            return f.upload_address + offset;
        }
        var b = Buffer.init(f.dev, .{ .size = @max(bytes.len, 16), .memory = .upload, .name = "frame upload overflow" }) catch |e| {
            log.err("frame upload overflow allocation failed: {t}", .{e});
            return 0;
        };
        b.write(0, bytes);
        const address = b.address;
        f.frames.retire(f.dev, .{ .buffer = b });
        return address;
    }

    /// 开始往交换链图像上画；`clear` 给了就先清成这个颜色（线性空间、预乘过的 RGBA）
    pub fn beginRendering(f: *Frame, clear: ?[4]f32) void {
        const d = f.dev.dvk;
        imageBarrier(f.dev, f.cmd, f.image, .undefined, .color_attachment_optimal, .{ .color_attachment_output = true }, .{}, .{ .color_attachment_output = true }, .{ .color_attachment_write = true, .color_attachment_read = true });
        const color: vk.RenderingAttachmentInfo = .{
            .image_view = f.view,
            .image_layout = .color_attachment_optimal,
            .resolve_mode = .{},
            .resolve_image_layout = .undefined,
            .load_op = if (clear != null) .clear else .dont_care,
            .store_op = .store,
            .clear_value = .{ .color = .{ .float32 = clear orelse .{ 0, 0, 0, 0 } } },
        };
        const area: vk.Rect2D = .{ .offset = .{ .x = 0, .y = 0 }, .extent = f.extent };
        d.cmdBeginRendering(f.cmd, &.{ .render_area = area, .layer_count = 1, .view_mask = 0, .color_attachment_count = 1, .p_color_attachments = @ptrCast(&color) });
        const viewport: vk.Viewport = .{ .x = 0, .y = 0, .width = @floatFromInt(f.extent.width), .height = @floatFromInt(f.extent.height), .min_depth = 0, .max_depth = 1 };
        d.cmdSetViewport(f.cmd, 0, 1, @ptrCast(&viewport));
        d.cmdSetScissor(f.cmd, 0, 1, @ptrCast(&area));
        // bindless 表在集 0，所有管线共用一个布局，绑一次整帧都有效
        d.cmdBindDescriptorSets(f.cmd, .graphics, f.dev.pipeline_layout, 0, 1, @ptrCast(&f.dev.bindless.set), 0, null);
        f.rendering = true;
    }

    /// 开始画到给定的附件上（离屏目标：三维视口的颜色 + ID + 深度）。布局由调用方先转好
    /// （颜色 COLOR_ATTACHMENT_OPTIMAL、深度 DEPTH_ATTACHMENT_OPTIMAL）；viewport / scissor 是整个 extent
    pub fn beginRenderingTo(f: *Frame, extent: vk.Extent2D, colors: []const Attachment, depth: ?Attachment) void {
        const d = f.dev.dvk;
        var infos: [4]vk.RenderingAttachmentInfo = undefined;
        std.debug.assert(colors.len <= infos.len);
        for (colors, infos[0..colors.len]) |c, *info| info.* = c.info(.color_attachment_optimal);
        const depth_info = if (depth) |dp| dp.info(.depth_attachment_optimal) else undefined;
        const area: vk.Rect2D = .{ .offset = .{ .x = 0, .y = 0 }, .extent = extent };
        d.cmdBeginRendering(f.cmd, &.{
            .render_area = area,
            .layer_count = 1,
            .view_mask = 0,
            .color_attachment_count = @intCast(colors.len),
            .p_color_attachments = &infos,
            .p_depth_attachment = if (depth != null) &depth_info else null,
        });
        const viewport: vk.Viewport = .{ .x = 0, .y = 0, .width = @floatFromInt(extent.width), .height = @floatFromInt(extent.height), .min_depth = 0, .max_depth = 1 };
        d.cmdSetViewport(f.cmd, 0, 1, @ptrCast(&viewport));
        d.cmdSetScissor(f.cmd, 0, 1, @ptrCast(&area));
        d.cmdBindDescriptorSets(f.cmd, .graphics, f.dev.pipeline_layout, 0, 1, @ptrCast(&f.dev.bindless.set), 0, null);
        f.rendering = true;
    }

    pub fn endRendering(f: *Frame) void {
        f.dev.dvk.cmdEndRendering(f.cmd);
        f.rendering = false;
    }

    /// 把到目前为止画好的内容拷进 dst（和目标一样大、一样的格式，要有 transfer_dst + sampled），拷完 dst 转成着色器可读；
    /// 调用前先 endRendering，之后用 resumeRendering 接着画（背景模糊：模糊的是下面已经画好的部分）
    pub fn copyTarget(f: *Frame, dst: vk.Image) void {
        const d = f.dev.dvk;
        imageBarrier(f.dev, f.cmd, f.image, .color_attachment_optimal, .transfer_src_optimal, .{ .color_attachment_output = true }, .{ .color_attachment_write = true }, .{ .copy = true }, .{ .transfer_read = true });
        imageBarrier(f.dev, f.cmd, dst, .undefined, .transfer_dst_optimal, .{ .fragment_shader = true }, .{}, .{ .copy = true }, .{ .transfer_write = true });
        const layers: vk.ImageSubresourceLayers = .{ .aspect_mask = .{ .color = true }, .mip_level = 0, .base_array_layer = 0, .layer_count = 1 };
        const region: vk.ImageCopy = .{ .src_subresource = layers, .src_offset = .{ .x = 0, .y = 0, .z = 0 }, .dst_subresource = layers, .dst_offset = .{ .x = 0, .y = 0, .z = 0 }, .extent = .{ .width = f.extent.width, .height = f.extent.height, .depth = 1 } };
        d.cmdCopyImage(f.cmd, f.image, .transfer_src_optimal, dst, .transfer_dst_optimal, 1, @ptrCast(&region));
        imageBarrier(f.dev, f.cmd, dst, .transfer_dst_optimal, .shader_read_only_optimal, .{ .copy = true }, .{ .transfer_write = true }, .{ .fragment_shader = true }, .{ .shader_sampled_read = true });
    }

    /// copyTarget 之后接着往目标上画（保留已画的内容）；要重新绑管线
    pub fn resumeRendering(f: *Frame) void {
        const d = f.dev.dvk;
        imageBarrier(f.dev, f.cmd, f.image, .transfer_src_optimal, .color_attachment_optimal, .{ .copy = true }, .{ .transfer_read = true }, .{ .color_attachment_output = true }, .{ .color_attachment_write = true, .color_attachment_read = true });
        const color: vk.RenderingAttachmentInfo = .{
            .image_view = f.view,
            .image_layout = .color_attachment_optimal,
            .resolve_mode = .{},
            .resolve_image_layout = .undefined,
            .load_op = .load,
            .store_op = .store,
            .clear_value = .{ .color = .{ .float32 = .{ 0, 0, 0, 0 } } },
        };
        const area: vk.Rect2D = .{ .offset = .{ .x = 0, .y = 0 }, .extent = f.extent };
        d.cmdBeginRendering(f.cmd, &.{ .render_area = area, .layer_count = 1, .view_mask = 0, .color_attachment_count = 1, .p_color_attachments = @ptrCast(&color) });
        const viewport: vk.Viewport = .{ .x = 0, .y = 0, .width = @floatFromInt(f.extent.width), .height = @floatFromInt(f.extent.height), .min_depth = 0, .max_depth = 1 };
        d.cmdSetViewport(f.cmd, 0, 1, @ptrCast(&viewport));
        d.cmdSetScissor(f.cmd, 0, 1, @ptrCast(&area));
        d.cmdBindDescriptorSets(f.cmd, .graphics, f.dev.pipeline_layout, 0, 1, @ptrCast(&f.dev.bindless.set), 0, null);
        f.rendering = true;
    }

    pub fn bindPipeline(f: *Frame, p: Pipeline) void {
        f.dev.dvk.cmdBindPipeline(f.cmd, .graphics, p.handle);
    }

    /// 推送常量（所有阶段可见，最多 128 字节）
    pub fn pushConstants(f: *Frame, data: anytype) void {
        const T = @TypeOf(data);
        comptime std.debug.assert(@sizeOf(T) <= dev_mod.push_constant_bytes);
        f.dev.dvk.cmdPushConstants(f.cmd, f.dev.pipeline_layout, vk.ShaderStageFlags.all, 0, @sizeOf(T), &data);
    }

    pub fn draw(f: *Frame, vertex_count: u32, instance_count: u32) void {
        f.dev.dvk.cmdDraw(f.cmd, vertex_count, instance_count, 0, 0);
    }
};

/// 图像布局转换 + 同步（synchronization2）
pub fn imageBarrier(dev: *const Device, cmd: vk.CommandBuffer, image: vk.Image, old: vk.ImageLayout, new: vk.ImageLayout, src_stage: vk.PipelineStageFlags2, src_access: vk.AccessFlags2, dst_stage: vk.PipelineStageFlags2, dst_access: vk.AccessFlags2) void {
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
        .subresource_range = color_range,
    };
    dev.dvk.cmdPipelineBarrier2(cmd, &.{ .image_memory_barrier_count = 1, .p_image_memory_barriers = @ptrCast(&b) });
}
