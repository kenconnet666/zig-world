//! 帧循环：两帧并行（CPU 录第 N+1 帧时 GPU 画第 N 帧），一个时间线信号量等旧帧完成；每帧记 GPU 时间。
//! 移植自 world_engine `crates/gpu/src/frame.rs`（上传环、截图、离屏目标后面单独加）。
//!
//! 一帧的用法：
//! ```
//! if (try frames.begin(&dev, &swapchain, window.size())) |begun| {
//!     var f = begun;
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

pub const frames_in_flight = 2;

pub const FrameStats = struct {
    /// 已经完成的最近一帧的 GPU 时间
    gpu_ms: f32 = 0,
    /// 开始新一帧前等旧帧完成花了多久（大说明 GPU 跟不上，或者被呈现节拍挡住）
    cpu_wait_ms: f32 = 0,
    /// 已经开始过的帧数
    frame_index: u64 = 0,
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
};

pub const FrameLoop = struct {
    io: std.Io,
    slots: [frames_in_flight]Slot = @splat(.{}),
    timeline: vk.Semaphore = .null_handle,
    next_value: u64 = 1,
    current: usize = 0,
    stats: FrameStats = .{},

    pub fn init(dev: *const Device, io: std.Io) Error!FrameLoop {
        var self: FrameLoop = .{ .io = io };
        errdefer self.deinit(dev);
        const d = dev.dvk;
        const type_info: vk.SemaphoreTypeCreateInfo = .{ .semaphore_type = .timeline, .initial_value = 0 };
        try check(d.createSemaphore(dev.device, &.{ .p_next = &type_info }, null, &self.timeline), "vkCreateSemaphore(timeline)");
        for (&self.slots) |*s| {
            try check(d.createCommandPool(dev.device, &.{ .flags = .{ .transient = true }, .queue_family_index = dev.queue_family }, null, &s.pool), "vkCreateCommandPool");
            try check(d.allocateCommandBuffers(dev.device, &.{ .command_pool = s.pool, .level = .primary, .command_buffer_count = 1 }, @ptrCast(&s.cmd)), "vkAllocateCommandBuffers");
            try check(d.createSemaphore(dev.device, &.{}, null, &s.acquire), "vkCreateSemaphore");
            try check(d.createQueryPool(dev.device, &.{ .query_type = .timestamp, .query_count = 2 }, null, &s.queries), "vkCreateQueryPool");
        }
        return self;
    }

    /// 先等 GPU 空闲再销毁
    pub fn deinit(self: *FrameLoop, dev: *const Device) void {
        dev.waitIdle();
        const d = dev.dvk;
        for (&self.slots) |*s| {
            if (s.pool != .null_handle) d.destroyCommandPool(dev.device, s.pool, null);
            if (s.acquire != .null_handle) d.destroySemaphore(dev.device, s.acquire, null);
            if (s.queries != .null_handle) d.destroyQueryPool(dev.device, s.queries, null);
            s.* = .{};
        }
        if (self.timeline != .null_handle) d.destroySemaphore(dev.device, self.timeline, null);
        self.timeline = .null_handle;
    }

    /// 开始一帧。窗口最小化（尺寸为 0）或交换链过期时返回 null，这一帧跳过
    pub fn begin(self: *FrameLoop, dev: *const Device, sc: *Swapchain, window_size: platform.PhysicalSize) Error!?Frame {
        if (window_size.width == 0 or window_size.height == 0) return null;
        if (sc.stale or sc.extent.width != window_size.width or sc.extent.height != window_size.height) try sc.rebuild(dev, window_size);
        const d = dev.dvk;
        const slot = &self.slots[self.current];
        const t0 = std.Io.Clock.awake.now(self.io);
        if (slot.submitted > 0) {
            try check(d.waitSemaphores(dev.device, &.{ .semaphore_count = 1, .p_semaphores = @ptrCast(&self.timeline), .p_values = @ptrCast(&slot.submitted) }, std.math.maxInt(u64)), "vkWaitSemaphores");
            var ts: [2]u64 = .{ 0, 0 };
            if (d.getQueryPoolResults(dev.device, slot.queries, 0, 2, @sizeOf([2]u64), &ts, @sizeOf(u64), .{ .@"64" = true }) == .success) {
                self.stats.gpu_ms = @as(f32, @floatFromInt(ts[1] -| ts[0])) * dev.caps.timestamp_period_ns / 1e6;
            }
        }
        self.stats.cpu_wait_ms = @as(f32, @floatFromInt(t0.untilNow(self.io, .awake).nanoseconds)) / 1e6;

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
        try check(d.resetCommandPool(dev.device, slot.pool, .{}), "vkResetCommandPool");
        try check(d.beginCommandBuffer(slot.cmd, &.{ .flags = .{ .one_time_submit = true } }), "vkBeginCommandBuffer");
        d.cmdResetQueryPool(slot.cmd, slot.queries, 0, 2);
        d.cmdWriteTimestamp2(slot.cmd, .{ .top_of_pipe = true }, slot.queries, 0);
        self.stats.frame_index += 1;
        return .{
            .dev = dev,
            .cmd = slot.cmd,
            .image_index = image_index,
            .image = sc.images[image_index],
            .view = sc.views[image_index],
            .extent = sc.extent,
        };
    }

    /// 结束一帧：转成呈现布局、提交、呈现
    pub fn end(self: *FrameLoop, dev: *const Device, sc: *Swapchain, f: *Frame) Error!void {
        if (f.rendering) f.endRendering();
        const d = dev.dvk;
        const slot = &self.slots[self.current];
        const value = self.next_value;
        self.next_value += 1;
        imageBarrier(dev, f.cmd, f.image, .color_attachment_optimal, .present_src_khr, .{ .color_attachment_output = true }, .{ .color_attachment_write = true }, .{ .bottom_of_pipe = true }, .{});
        d.cmdWriteTimestamp2(f.cmd, .{ .bottom_of_pipe = true }, slot.queries, 1);
        try check(d.endCommandBuffer(f.cmd), "vkEndCommandBuffer");
        const render_done = sc.render_done[f.image_index];
        const wait: vk.SemaphoreSubmitInfo = .{ .semaphore = slot.acquire, .value = 0, .stage_mask = .{ .color_attachment_output = true }, .device_index = 0 };
        const signals = [_]vk.SemaphoreSubmitInfo{
            .{ .semaphore = render_done, .value = 0, .stage_mask = .{ .all_commands = true }, .device_index = 0 },
            .{ .semaphore = self.timeline, .value = value, .stage_mask = .{ .all_commands = true }, .device_index = 0 },
        };
        const cmd: vk.CommandBufferSubmitInfo = .{ .command_buffer = f.cmd, .device_mask = 0 };
        const submit: vk.SubmitInfo2 = .{
            .wait_semaphore_info_count = 1,
            .p_wait_semaphore_infos = @ptrCast(&wait),
            .command_buffer_info_count = 1,
            .p_command_buffer_infos = @ptrCast(&cmd),
            .signal_semaphore_info_count = signals.len,
            .p_signal_semaphore_infos = &signals,
        };
        try check(d.queueSubmit2(dev.queue, 1, @ptrCast(&submit), .null_handle), "vkQueueSubmit2");
        slot.submitted = value;
        switch (d.queuePresentKHR.?(dev.queue, &.{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&render_done),
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&sc.handle),
            .p_image_indices = @ptrCast(&f.image_index),
        })) {
            .success => {},
            .suboptimal_khr, .error_out_of_date_khr => sc.markStale(),
            else => |r| try check(r, "vkQueuePresentKHR"),
        }
        self.current = (self.current + 1) % frames_in_flight;
    }
};

/// 正在录制的一帧
pub const Frame = struct {
    dev: *const Device,
    cmd: vk.CommandBuffer,
    image_index: u32,
    image: vk.Image,
    view: vk.ImageView,
    extent: vk.Extent2D,
    rendering: bool = false,

    pub fn size(f: *const Frame) platform.PhysicalSize {
        return .{ .width = f.extent.width, .height = f.extent.height };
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
        f.rendering = true;
    }

    pub fn endRendering(f: *Frame) void {
        f.dev.dvk.cmdEndRendering(f.cmd);
        f.rendering = false;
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
