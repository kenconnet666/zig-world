//! 桌面宿主的显卡对象：设备、交换链、帧循环、二维画布的渲染器和位图缓存。窗口最小化后可整体归还，恢复时用保留的组件状态和画布重建。
const std = @import("std");
const platform = @import("platform");
const gpu = @import("gpu").vulkan;
const gfx2d = @import("ui").gfx2d;
const render = @import("render");

/// 窗口独占的 GPU 对象
pub const Graphics = struct {
    dev: gpu.Device = undefined,
    sc: gpu.Swapchain = undefined,
    frames: gpu.FrameLoop = undefined,
    renderer: gfx2d.Renderer = undefined,
    bitmaps: gfx2d.BitmapCache = undefined,
    /// 三维渲染服务（应用的 Ctx 有 render 字段时交给它）
    scene3d: render.HostService = undefined,
    /// 每次打开加一：插件看到变了就重新上传网格
    generation: u32 = 0,
    active: bool = false,
    repeat_present: bool = false,
    previous_errors: u32 = 0,

    pub fn open(self: *Graphics, gpa: std.mem.Allocator, io: std.Io, w: *platform.Window, app_name: [:0]const u8) !void {
        try self.dev.init(gpa, io, .{ .app_name = app_name });
        errdefer self.dev.deinit();
        self.sc = try gpu.Swapchain.init(&self.dev, w.raw(), w.size(), .vsync);
        errdefer self.sc.deinit(&self.dev);
        self.frames = try gpu.FrameLoop.init(&self.dev);
        errdefer self.frames.deinit(&self.dev);
        self.renderer = try gfx2d.Renderer.init(&self.dev, .{ .color_format = self.sc.format });
        errdefer self.renderer.deinit(&self.dev);
        self.generation += 1;
        self.scene3d = try render.HostService.init(&self.dev, &self.frames, self.generation);
        self.bitmaps = .init(gpa, &self.dev);
        // 静止页复用画布，切页后的过期贴图在下一次绘制按 GPU 时间线回收。
        self.bitmaps.idle_frames = 1;
        self.repeat_present = std.mem.eql(u8, self.dev.caps.deviceName(), "AMD Radeon RX 9070 GRE") and std.mem.eql(u8, self.dev.caps.driverInfo(), "26.11.2 (LLPC)");
        self.active = true;
    }

    pub fn close(self: *Graphics) void {
        if (!self.active) return;
        self.dev.waitIdle();
        self.bitmaps.deinit();
        self.scene3d.deinit();
        self.renderer.deinit(&self.dev);
        self.frames.deinit(&self.dev);
        self.sc.deinit(&self.dev);
        self.dev.deinit();
        self.previous_errors += self.dev.validationErrors();
        self.active = false;
    }
};
