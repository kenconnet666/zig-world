//! Z3 的手动验收和量帧：开窗口、每帧清屏（颜色随时间变）再画一个转的三角形（shaders/triangle.slang），
//! 每秒打印帧率、GPU 时间、等待时间。`zig build run-vk-triangle -- [--fullscreen] [--immediate] [--seconds N] [--instances N]`；
//! `--instances` 画 N 个三角形（每帧把实例数据写进上传环，着色器按设备地址读）。Esc 退出，F11 切全屏。
//! 退出时打印汇总和验证层错误条数（调试构建默认开验证层 + 同步验证）。
const std = @import("std");
const platform = @import("platform");
const gpu = @import("gpu").vulkan;

pub const std_options: std.Options = .{ .log_level = .info };

/// SPIR-V 要 4 字节对齐：拷成带对齐的数组
const triangle_spv: [@embedFile("triangle.spv").len]u8 align(4) = @embedFile("triangle.spv").*;

/// 和 triangle.slang 的 Instance 布局一致（32 字节）
const Instance = extern struct { offset: [2]f32, angle: f32, scale: f32, color: [4]f32 };
const Push = extern struct { instances: u64, aspect: f32, texture: u32, sampler: u32 };

/// 32 位 BMP（自上而下）：截图直接落盘，不要编码器
fn writeBmp(io: std.Io, gpa: std.mem.Allocator, path: []const u8, c: gpu.Capture) !void {
    const data = try gpa.alloc(u8, 54 + c.bgra.len);
    defer gpa.free(data);
    @memset(data[0..54], 0);
    data[0] = 'B';
    data[1] = 'M';
    std.mem.writeInt(u32, data[2..6], @intCast(data.len), .little);
    std.mem.writeInt(u32, data[10..14], 54, .little);
    std.mem.writeInt(u32, data[14..18], 40, .little);
    std.mem.writeInt(i32, data[18..22], @intCast(c.width), .little);
    std.mem.writeInt(i32, data[22..26], -@as(i32, @intCast(c.height)), .little);
    std.mem.writeInt(u16, data[26..28], 1, .little);
    std.mem.writeInt(u16, data[28..30], 32, .little);
    @memcpy(data[54..], c.bgra);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var fullscreen = false;
    var immediate = false;
    var seconds: ?f64 = null;
    var instance_count: u32 = 1;
    var capture_path: ?[]const u8 = null;
    var cache_path: ?[]const u8 = null;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args, 0..) |a, i| {
        if (std.mem.eql(u8, a, "--instances") and i + 1 < args.len) instance_count = try std.fmt.parseInt(u32, args[i + 1], 10);
        if (std.mem.eql(u8, a, "--capture") and i + 1 < args.len) capture_path = args[i + 1];
        if (std.mem.eql(u8, a, "--pipeline-cache") and i + 1 < args.len) cache_path = args[i + 1];
        if (std.mem.eql(u8, a, "--fullscreen")) fullscreen = true;
        if (std.mem.eql(u8, a, "--immediate")) immediate = true;
        if (std.mem.eql(u8, a, "--seconds") and i + 1 < args.len) seconds = try std.fmt.parseFloat(f64, args[i + 1]);
    }

    const w = try platform.Window.create(init.gpa, .{ .title = "zig-world vk-triangle", .logical_width = 1280, .logical_height = 720, .background = .{ 0, 0, 0 } });
    defer w.destroy();
    if (fullscreen) w.setFullscreen(true);

    var dev: gpu.Device = undefined;
    try dev.init(init.gpa, io, .{ .app_name = "vk-triangle", .pipeline_cache = cache_path });
    defer dev.deinit();
    var sc = try gpu.Swapchain.init(&dev, w.raw(), w.size(), if (immediate) .immediate else .vsync);
    defer sc.deinit(&dev);
    var frames = try gpu.FrameLoop.init(&dev);
    defer frames.deinit(&dev);
    var triangle = try gpu.Pipeline.initGraphics(&dev, .{
        .name = "triangle",
        .vertex = .{ .spirv = &triangle_spv, .entry = "vertexMain" },
        .fragment = .{ .spirv = &triangle_spv, .entry = "fragmentMain" },
        .color_format = sc.format,
    });
    // 贴图：棋盘格加渐变，经 bindless 表给着色器
    var texture = try gpu.Image.init(&dev, .{ .width = 256, .height = 256, .name = "checker" });
    {
        var pixels: [256 * 256 * 4]u8 = undefined;
        for (0..256) |y| for (0..256) |x| {
            const on = ((x / 32) + (y / 32)) % 2 == 0;
            const v: u8 = if (on) 255 else 90;
            const o = (y * 256 + x) * 4;
            pixels[o..][0..4].* = .{ v, @intCast(@min(255, 90 + y * 2 / 3)), v, 255 };
        };
        try texture.upload(&dev, &pixels);
    }
    const texture_index = try dev.bindless.addSampledImage(texture.view);
    const sampler = try gpu.createSampler(&dev, .{});
    const sampler_index = try dev.bindless.addSampler(sampler);
    // defer 倒着跑：这里比帧循环的 deinit 先执行，所以先等 GPU 用完（验证层会报 VUID-vkDestroyPipeline-pipeline-00765）
    defer {
        dev.waitIdle();
        triangle.deinit(&dev);
        texture.deinit(&dev);
        dev.dvk.destroySampler(dev.device, sampler, null);
    }

    const start = std.Io.Clock.awake.now(io);
    var last = start;
    var window_start = start;
    var window_frames: u32 = 0;
    var max_interval_ms: f64 = 0;
    var gpu_ms_sum: f64 = 0;
    var total_frames: u64 = 0;
    var intervals: std.ArrayList(f32) = .empty;
    defer intervals.deinit(init.gpa);
    const instances = try init.gpa.alloc(Instance, instance_count);
    defer init.gpa.free(instances);
    // 排成方阵；一个的时候居中、大小 1
    const side: u32 = @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(instance_count)))));
    const cell = 2.0 / @as(f32, @floatFromInt(side));
    var running = true;
    while (running) {
        for (w.poll()) |e| switch (e) {
            .close_requested => running = false,
            .key => |k| if (k.pressed and !k.repeat) switch (k.key) {
                .escape => running = false,
                .f11 => w.setFullscreen(!w.status().fullscreen),
                else => {},
            },
            else => {},
        };
        const now = std.Io.Clock.awake.now(io);
        const t = @as(f64, @floatFromInt(start.durationTo(now).nanoseconds)) / 1e9;
        if (seconds) |s| if (t >= s) {
            running = false;
        };
        if (try frames.begin(&dev, &sc, w.size())) |begun| {
            var f = begun;
            // 颜色慢慢转，看得出帧在走
            const c: [4]f32 = .{ 0.5 + 0.4 * @as(f32, @floatCast(@sin(t))), 0.3, 0.5 + 0.4 * @as(f32, @floatCast(@cos(t * 0.7))), 1 };
            f.beginRendering(c);
            f.bindPipeline(triangle);
            const size = f.size();
            const aspect = @as(f32, @floatFromInt(size.width)) / @as(f32, @floatFromInt(size.height));
            for (instances, 0..) |*it, k| {
                const col: f32 = @floatFromInt(k % side);
                const row: f32 = @floatFromInt(k / side);
                const phase: f32 = @floatFromInt(k % 97);
                it.* = .{
                    .offset = if (instance_count == 1) .{ 0, 0 } else .{ (-1 + (col + 0.5) * cell) * aspect, -1 + (row + 0.5) * cell },
                    .angle = @as(f32, @floatCast(t)) * (1 + phase * 0.02),
                    .scale = if (instance_count == 1) 1 else cell * 0.9,
                    .color = .{ 1, 1, 1, 1 },
                };
            }
            f.pushConstants(Push{ .instances = f.upload(instances), .aspect = aspect, .texture = texture_index, .sampler = sampler_index });
            f.draw(3, instance_count);
            if (capture_path != null and total_frames == 60) frames.requestCapture();
            try frames.end(&dev, &sc, &f);
            if (frames.takeCapture()) |shot| {
                var cap = shot;
                defer cap.deinit(init.gpa);
                try writeBmp(io, init.gpa, capture_path.?, cap);
                const mid = cap.rgba(cap.width / 2, cap.height / 2);
                std.debug.print("captured {d}x{d} to {s}, center pixel rgba {any}\n", .{ cap.width, cap.height, capture_path.?, mid });
            }
            const interval_ms = @as(f64, @floatFromInt(last.durationTo(now).nanoseconds)) / 1e6;
            last = now;
            if (total_frames > 10) {
                max_interval_ms = @max(max_interval_ms, interval_ms);
                try intervals.append(init.gpa, @floatCast(interval_ms));
            }
            total_frames += 1;
            window_frames += 1;
            gpu_ms_sum += frames.stats.gpu_ms;
        } else {
            // 最小化：别空转
            platform.waitEvents(16 * std.time.ns_per_ms);
        }
        const since = @as(f64, @floatFromInt(window_start.durationTo(now).nanoseconds)) / 1e9;
        if (since >= 1) {
            std.debug.print("{d}x{d} {t}: {d:.1} fps, gpu {d:.3} ms, wait {d:.2} ms, upload {d} KiB, validation errors {d}\n", .{ sc.extent.width, sc.extent.height, sc.mode, @as(f64, @floatFromInt(window_frames)) / since, frames.stats.gpu_ms, frames.stats.cpu_wait_ms, frames.stats.upload_bytes >> 10, dev.validationErrors() });
            window_start = now;
            window_frames = 0;
        }
    }
    // 汇总：帧间隔的中位数、p99、最大
    if (intervals.items.len > 0) {
        std.mem.sort(f32, intervals.items, {}, std.sort.asc(f32));
        const n = intervals.items.len;
        std.debug.print("summary: {d} frames, interval median {d:.3} ms, p99 {d:.3} ms, max {d:.3} ms, gpu avg {d:.3} ms, validation errors {d}\n", .{ total_frames, intervals.items[n / 2], intervals.items[@min(n - 1, n * 99 / 100)], max_interval_ms, gpu_ms_sum / @as(f64, @floatFromInt(total_frames)), dev.validationErrors() });
    }
}
