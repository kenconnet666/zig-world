//! 二维画布的 Vulkan 渲染器：把一帧的绘制列表一次实例化绘制画出来（每个图元 6 个顶点，着色器 canvas.slang）。
//! 图元每帧写进帧循环的上传环；路径数据（曲线表、条带记录）放在常驻的上传缓冲里（本机是 CPU 直接写的显存），
//! 只追加：每帧只写新加的那段，放不下时换一块两倍大的，旧的交给延迟销毁。
//! 移植自 world_engine `crates/render2d/src/lib.rs`；位图改用 bindless 贴图（见 canvas.slang 开头）。
const std = @import("std");
const gpu = @import("gpu").vulkan;
const canvas = @import("canvas.zig");
const OutlineStore = @import("outline.zig").OutlineStore;

const log = std.log.scoped(.gfx2d);

/// 推送常量，和 canvas.slang 的 `Push` 一一对应
const Push = extern struct {
    prims: u64,
    curves: u64,
    words: u64,
    viewport: [2]f32,
    sampler: u32,
    /// 背景模糊采样的那张拷贝在 bindless 表里的下标
    backdrop: u32 = 0,
};

/// 只追加的常驻缓冲
const GrowBuffer = struct {
    buffer: gpu.Buffer,
    /// 已经写进 GPU 的元素个数
    synced: usize = 0,
    name: [*:0]const u8,

    fn init(dev: *gpu.Device, size: u64, name: [*:0]const u8) gpu.Error!GrowBuffer {
        return .{ .buffer = try .init(dev, .{ .size = size, .memory = .upload, .name = name }), .name = name };
    }

    /// 路径库清空重来了：换一块同样大的新缓冲从头写（在飞的帧还在读旧的，不能原地覆盖）
    fn restart(g: *GrowBuffer, dev: *gpu.Device, frames: *gpu.FrameLoop) gpu.Error!void {
        const fresh: gpu.Buffer = try .init(dev, .{ .size = g.buffer.size, .memory = .upload, .name = g.name });
        frames.retire(dev, .{ .buffer = g.buffer });
        g.buffer = fresh;
        g.synced = 0;
    }

    /// 把 data 里还没同步的尾部写进去；放不下就换大的（旧的等用到它的帧做完再销毁）
    fn sync(g: *GrowBuffer, dev: *gpu.Device, frames: *gpu.FrameLoop, comptime T: type, data: []const T) gpu.Error!void {
        if (data.len <= g.synced) return;
        const bytes: u64 = data.len * @sizeOf(T);
        if (bytes > g.buffer.size) {
            var size = @max(g.buffer.size, 1 << 16);
            while (size < bytes) size *= 2;
            const grown: gpu.Buffer = try .init(dev, .{ .size = size, .memory = .upload, .name = g.name });
            frames.retire(dev, .{ .buffer = g.buffer });
            g.buffer = grown;
            g.synced = 0;
            log.debug("{s} grown to {d} KiB", .{ g.name, size >> 10 });
        }
        g.buffer.write(g.synced * @sizeOf(T), data[g.synced..]);
        g.synced = data.len;
    }
};

pub const Renderer = struct {
    pipeline: gpu.Pipeline,
    curves: GrowBuffer,
    words: GrowBuffer,
    /// 位图用的线性、夹边采样器和它在 bindless 表里的下标
    sampler: gpu.vk.Sampler,
    sampler_index: u32,
    /// 同步到哪一代路径库（代数变了就换新缓冲从头同步）
    outline_generation: u32 = 0,
    color_format: gpu.vk.Format,
    /// 背景模糊用的目标拷贝（和目标一样大，第一次用到时建、尺寸变了重建）
    backdrop: ?struct { image: gpu.Image, index: u32 } = null,

    pub const Options = struct {
        /// 颜色附件格式（交换链是 B8G8R8A8_SRGB：着色器输出线性颜色）
        color_format: gpu.vk.Format = .b8g8r8a8_srgb,
        /// SPIR-V（默认是构建时编好的 canvas.slang；热重载时换新的）
        spirv: ?[]align(4) const u8 = null,
    };

    pub fn init(dev: *gpu.Device, options: Options) gpu.Error!Renderer {
        var pipeline = try createPipeline(dev, options.spirv orelse &canvas_spv, options.color_format);
        errdefer pipeline.deinit(dev);
        // 多页共用的曲线比条带索引大。启动时与两份帧上传区放进同一块，常用页面切换无需搬迁。
        var curves: GrowBuffer = try .init(dev, 1 << 20, "canvas curves");
        errdefer curves.buffer.deinit(dev);
        var words: GrowBuffer = try .init(dev, 256 << 10, "canvas outline words");
        errdefer words.buffer.deinit(dev);
        const sampler = try gpu.createSampler(dev, .{});
        errdefer dev.dvk.destroySampler(dev.device, sampler, null);
        const sampler_index = try dev.bindless.addSampler(sampler);
        return .{ .pipeline = pipeline, .curves = curves, .words = words, .sampler = sampler, .sampler_index = sampler_index, .color_format = options.color_format };
    }

    /// 销毁（调用方保证 GPU 已空闲）
    pub fn deinit(r: *Renderer, dev: *gpu.Device) void {
        r.pipeline.deinit(dev);
        r.curves.buffer.deinit(dev);
        r.words.buffer.deinit(dev);
        if (r.backdrop) |*b| {
            dev.bindless.release(.sampled_image, b.index);
            b.image.deinit(dev);
        }
        dev.bindless.release(.sampler, r.sampler_index);
        dev.dvk.destroySampler(dev.device, r.sampler, null);
        r.* = undefined;
    }

    /// 换上新编的着色器（热重载）：新管线建成才换，旧的交给延迟销毁；建失败保留旧的
    pub fn reloadShader(r: *Renderer, dev: *gpu.Device, frames: *gpu.FrameLoop, spirv: []align(4) const u8, color_format: gpu.vk.Format) gpu.Error!void {
        const fresh = try createPipeline(dev, spirv, color_format);
        frames.retire(dev, .{ .pipeline = r.pipeline });
        r.pipeline = fresh;
    }

    /// 画一份绘制列表（调用前先 `frame.beginRendering`）。路径数据从 outlines 同步新增的部分
    pub fn draw(r: *Renderer, dev: *gpu.Device, frames: *gpu.FrameLoop, frame: *gpu.Frame, outlines: *const OutlineStore, list: canvas.DrawList) gpu.Error!void {
        if (outlines.generation != r.outline_generation) {
            try r.curves.restart(dev, frames);
            try r.words.restart(dev, frames);
            r.outline_generation = outlines.generation;
        }
        try r.curves.sync(dev, frames, f32, outlines.curves.items);
        try r.words.sync(dev, frames, u32, outlines.words.items);
        if (list.prims.len == 0) return;
        frame.bindPipeline(r.pipeline);
        // 背景模糊：画到它之前先把已经画好的拷下来，它从拷贝采样；在它前后分段画
        var start: usize = 0;
        for (list.prims, 0..) |p, k| if (p.info[0] == canvas.kind_blur) {
            try r.drawRange(frame, list.prims[start..k], list.size);
            try r.snapshot(dev, frames, frame);
            start = k;
        };
        try r.drawRange(frame, list.prims[start..], list.size);
    }

    fn drawRange(r: *Renderer, frame: *gpu.Frame, prims: []const canvas.Prim, size: [2]f32) gpu.Error!void {
        if (prims.len == 0) return;
        const address = frame.upload(prims);
        if (address == 0) return error.OutOfDeviceMemory;
        frame.pushConstants(Push{ .prims = address, .curves = r.curves.buffer.address, .words = r.words.buffer.address, .viewport = size, .sampler = r.sampler_index, .backdrop = if (r.backdrop) |b| b.index else 0 });
        frame.draw(6, @intCast(prims.len));
    }

    /// 把目标到目前为止的内容拷进 backdrop（尺寸变了先换一张，旧的交给延迟销毁），再接着画
    fn snapshot(r: *Renderer, dev: *gpu.Device, frames: *gpu.FrameLoop, frame: *gpu.Frame) gpu.Error!void {
        const w = frame.extent.width;
        const h = frame.extent.height;
        if (r.backdrop) |b| if (b.image.extent.width != w or b.image.extent.height != h) {
            frames.retire(dev, .{ .image = b.image });
            frames.retire(dev, .{ .bindless_slot = .{ .binding = .sampled_image, .index = b.index } });
            r.backdrop = null;
        };
        if (r.backdrop == null) {
            var img = try gpu.Image.init(dev, .{ .width = w, .height = h, .format = r.color_format, .usage = .{ .transfer_dst = true, .sampled = true }, .name = "canvas backdrop" });
            errdefer img.deinit(dev);
            r.backdrop = .{ .image = img, .index = try dev.bindless.addSampledImage(img.view) };
        }
        frame.endRendering();
        frame.copyTarget(r.backdrop.?.image.handle);
        frame.resumeRendering();
        frame.bindPipeline(r.pipeline);
    }

    /// 画整个画布（它自己的轮廓库 + 这一帧的图元）
    pub fn drawCanvas(r: *Renderer, dev: *gpu.Device, frames: *gpu.FrameLoop, frame: *gpu.Frame, c: *const canvas.Canvas) gpu.Error!void {
        if (c.out_of_memory) log.warn("canvas ran out of memory while recording; some primitives were dropped", .{});
        return r.draw(dev, frames, frame, &c.outlines, c.drawList());
    }

    /// 把画布画到一张和它一样大的离屏图像上再读回（导出成图片、无窗口截图）：先铺 clear（sRGB），返回 RGBA（gpa 分配，调用方释放）。
    /// format 要和建管线时的颜色格式一致。带窗口的宿主用自己的主画布（轮廓库是画布自己的，换一个画布会把同步进度对乱）
    pub fn capture(r: *Renderer, gpa: std.mem.Allocator, dev: *gpu.Device, frames: *gpu.FrameLoop, c: *const canvas.Canvas, format: gpu.vk.Format, clear: Color) (gpu.Error || error{OutOfMemory})![]u8 {
        const w: u32 = @intFromFloat(c.size[0]);
        const h: u32 = @intFromFloat(c.size[1]);
        var target = try gpu.Image.init(dev, .{ .width = w, .height = h, .format = format, .usage = .{ .color_attachment = true, .transfer_src = true }, .name = "canvas capture" });
        defer target.deinit(dev);
        var frame = try frames.beginOffscreen(dev, &target);
        frame.beginRendering(clear.premultiplied());
        try r.drawCanvas(dev, frames, &frame, c);
        var cap = try frames.endOffscreen(dev, &frame);
        defer cap.deinit(dev.gpa);
        const out = try gpa.alloc(u8, @as(usize, w) * h * 4);
        for (0..h) |y| for (0..w) |x| {
            out[(y * w + x) * 4 ..][0..4].* = cap.rgba(@intCast(x), @intCast(y));
        };
        return out;
    }
};

/// 构建时编好的 canvas.slang（SPIR-V 要 4 字节对齐）
const canvas_spv: [@embedFile("canvas.spv").len]u8 align(4) = @embedFile("canvas.spv").*;

fn createPipeline(dev: *gpu.Device, spirv: []align(4) const u8, color_format: gpu.vk.Format) gpu.Error!gpu.Pipeline {
    return gpu.Pipeline.initGraphics(dev, .{
        .name = "canvas",
        .vertex = .{ .spirv = spirv, .entry = "vsMain" },
        .fragment = .{ .spirv = spirv, .entry = "fsMain" },
        .blend = .premultiplied_alpha,
        .color_format = color_format,
    });
}

/// 把非预乘的 sRGB RGBA8 像素就地换成“线性空间预乘后再编码成 sRGB”（`Texture` 要求的格式）。
/// 采样时硬件解 sRGB 正好得到线性预乘色，双线性插值不会把透明像素的颜色带进边缘
pub fn premultiplySrgb(pixels: []u8) void {
    const to_linear = &@import("geometry.zig").srgb_to_linear;
    var i: usize = 0;
    while (i + 4 <= pixels.len) : (i += 4) {
        const a = pixels[i + 3];
        if (a == 255) continue;
        const af = @as(f32, @floatFromInt(a)) / 255;
        for (pixels[i..][0..3]) |*c| c.* = nearestCode(to_linear, to_linear[c.*] * af);
    }
}

/// 线性值编回 sRGB：在单调的线性表里二分找最近的码（解码时误差最小）
fn nearestCode(to_linear: *const [256]f32, v: f32) u8 {
    var lo: usize = 0;
    var hi: usize = 255;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (to_linear[mid] < v) lo = mid + 1 else hi = mid;
    }
    // lo 是第一个 >= v 的，和前一个比谁更近
    if (lo > 0 and v - to_linear[lo - 1] < to_linear[lo] - v) lo -= 1;
    return @intCast(lo);
}

test "预乘：不透明不变，全透明变黑，半透明在线性空间减半" {
    var px = [_]u8{ 200, 100, 50, 255, 255, 255, 255, 0, 255, 255, 255, 128 };
    premultiplySrgb(&px);
    try std.testing.expectEqualSlices(u8, &.{ 200, 100, 50, 255 }, px[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, px[4..8]);
    // 线性 1.0 × 128/255 ≈ 0.502 → sRGB ≈ 188
    try std.testing.expect(px[8] >= 187 and px[8] <= 189);
}

// ─── 实机测试：移植自 world_engine `crates/render2d/tests/suite`（断言的像素值和 Rust 版一致；离屏快照那部分改成屏上另画一帧）───

const Rect = @import("geometry.zig").Rect;
const Color = @import("geometry.zig").Color;

/// 一个窗口 + 设备 + 渲染器：画一帧、截图
const Harness = struct {
    const platform = @import("platform");
    w: *platform.Window,
    dev: gpu.Device,
    sc: gpu.Swapchain,
    frames: gpu.FrameLoop,
    renderer: Renderer,

    fn init(h: *Harness, title: []const u8, width: u32, height: u32) !void {
        const gpa = std.testing.allocator;
        h.w = try platform.Window.create(gpa, .{ .title = title, .logical_width = width, .logical_height = height, .resizable = false });
        errdefer h.w.destroy();
        try h.dev.init(gpa, std.testing.io, .{ .app_name = "gfx2d test" });
        errdefer h.dev.deinit();
        h.sc = try .init(&h.dev, h.w.raw(), h.w.size(), .vsync);
        errdefer h.sc.deinit(&h.dev);
        h.frames = try .init(&h.dev);
        errdefer h.frames.deinit(&h.dev);
        h.renderer = try .init(&h.dev, .{ .color_format = h.sc.format });
    }

    fn deinit(h: *Harness) void {
        h.dev.waitIdle();
        h.renderer.deinit(&h.dev);
        h.frames.deinit(&h.dev);
        h.sc.deinit(&h.dev);
        const errors = h.dev.validationErrors();
        h.dev.deinit();
        h.w.destroy();
        std.testing.expectEqual(0, errors) catch @panic("validation errors");
    }

    fn begin(h: *Harness, c: *canvas.Canvas) void {
        const s = h.w.size();
        c.begin(s.width, s.height);
    }

    /// 把画布画在黑底上并截图（像素用 testing.allocator，调用方 deinit）
    fn render(h: *Harness, c: *const canvas.Canvas) !gpu.Capture {
        for (h.w.poll()) |_| {}
        h.frames.requestCapture();
        var f = (try h.frames.begin(&h.dev, &h.sc, h.w.size())) orelse return error.SkipZigTest;
        f.beginRendering(.{ 0, 0, 0, 1 });
        try h.renderer.drawCanvas(&h.dev, &h.frames, &f, c);
        try h.frames.end(&h.dev, &h.sc, &f);
        return h.frames.takeCapture() orelse error.TestUnexpectedResult;
    }

    /// 上传一张（非预乘 sRGB）小图，登记进 bindless
    fn texture(h: *Harness, width: u32, height: u32, rgba: []const u8) !struct { gpu.Image, canvas.Texture } {
        const px = try std.testing.allocator.dupe(u8, rgba);
        defer std.testing.allocator.free(px);
        premultiplySrgb(px);
        var img = try gpu.Image.init(&h.dev, .{ .width = width, .height = height, .name = "test bitmap" });
        errdefer img.deinit(&h.dev);
        try img.upload(&h.dev, px);
        return .{ img, .{ .index = try h.dev.bindless.addSampledImage(img.view), .width = width, .height = height } };
    }
};

fn blue(cap: *const gpu.Capture, x: u32, y: u32) u8 {
    return cap.rgba(x, y)[2];
}

test "实机：圆角虚线边框与单边虚线保持间隙，虚线之间显示底色" {
    var h: Harness = undefined;
    try h.init("Dashed border verification", 180, 100);
    defer h.deinit();
    var c: canvas.Canvas = .init(std.testing.allocator);
    defer c.deinit();
    h.begin(&c);
    c.rect(.xywh(10, 12, 140, 60), .{ .fill = .{ .solid = Color.srgb(255, 0, 0, 1) }, .radii = .all(8), .border = .{ .width = 3, .color = Color.white, .dashed = true } });
    c.dashedRule(.xywh(10, 80, 140, 3), true, Color.white);
    var cap = try h.render(&c);
    defer cap.deinit(std.testing.allocator);
    for ([_]u32{ 13, 81 }) |y| {
        var solid: usize = 0;
        var gaps: usize = 0;
        for (24..130) |x| {
            const rgba = cap.rgba(@intCast(x), y);
            if (rgba[2] > 220) solid += 1;
            if (rgba[2] < 32) gaps += 1;
            if (y == 13) try std.testing.expect(rgba[0] > 220);
        }
        try std.testing.expect(solid > 30 and gaps > 8);
    }
    try std.testing.expectEqual(@as(u8, 0), blue(&cap, 11, 12));
    try std.testing.expectEqual(@as(u8, 0), blue(&cap, 80, 40));
}

test "实机：波纹依半径扩散且不越过圆角" {
    var h: Harness = undefined;
    try h.init("Ripple verification", 240, 140);
    defer h.deinit();
    var c: canvas.Canvas = .init(std.testing.allocator);
    defer c.deinit();
    const bounds = Rect.xywh(20, 20, 140, 70);
    for ([_]struct { f32, bool }{ .{ 8, false }, .{ 45, false }, .{ 160, true } }) |case| {
        h.begin(&c);
        c.ripple(bounds, .all(24), .{ 28, 34 }, case[0], Color.white);
        var cap = try h.render(&c);
        defer cap.deinit(std.testing.allocator);
        try std.testing.expect(blue(&cap, 48, 54) > 200);
        try std.testing.expectEqual(case[1], blue(&cap, 140, 54) > 200);
        try std.testing.expect(blue(&cap, 20, 20) <= 200); // 圆角外不画
        try std.testing.expect(blue(&cap, 161, 54) <= 200); // 不画出宿主
    }
}

test "实机：曲线下标跨过八位、十六位边界时，每条路径仍画同一个矩形" {
    var h: Harness = undefined;
    try h.init("Outline index widths", 220, 100);
    defer h.deinit();
    var c: canvas.Canvas = .init(std.testing.allocator);
    defer c.deinit();
    h.begin(&c);
    const path = @import("path.zig");
    var builder: path.Builder = .init(std.testing.allocator, 0.01);
    defer builder.deinit();
    builder.rect(Rect.xywh(0, 0, 20, 30));
    const rect = try builder.finish();
    const curves = try std.testing.allocator.alloc(path.Curve, 65537);
    defer std.testing.allocator.free(curves);
    for ([_]usize{ 256, 257, 65536, 65537 }, 0..) |count, i| {
        // 前面的点没有面积，但把矩形的最后一条曲线推到每档的最大下标。
        @memset(curves[0 .. count - rect.len], @splat(.{ 0, 0 }));
        @memcpy(curves[count - rect.len .. count], rect);
        const id = (try c.outlines.add(curves[0..count])).?;
        c.path(id, .{ .translate = .{ @floatFromInt(10 + i * 40), 10 } }, .white);
    }
    var cap = try h.render(&c);
    defer cap.deinit(std.testing.allocator);
    for (0..4) |i| {
        const x: u32 = @intCast(10 + 40 * i);
        try std.testing.expectEqual(255, blue(&cap, x + 10, 25));
        try std.testing.expectEqual(0, blue(&cap, x + 24, 25));
    }
}

test "实机：线性渐变在 sRGB 空间插值、色相彩虹、棋盘格（取色器用）" {
    var h: Harness = undefined;
    try h.init("Gradient verification", 240, 100);
    defer h.deinit();
    var c: canvas.Canvas = .init(std.testing.allocator);
    defer c.deinit();
    h.begin(&c);
    c.rect(.xywh(0, 0, 200, 20), .{ .fill = .{ .linear = .{ .from = Color.white, .to = Color.black, .angle = 0 } } });
    c.rect(.xywh(0, 30, 180, 20), .{ .fill = .{ .hue = 0 } });
    c.rect(.xywh(0, 60, 40, 20), .{ .fill = .{ .checker = .{ .a = Color.white, .b = Color.black, .cell = 10 } } });
    var cap = try h.render(&c);
    defer cap.deinit(std.testing.allocator);
    const t = std.testing;
    // 白 → 黑的中点是 sRGB 的一半（线性空间插值会是 188 左右）
    const mid = cap.rgba(100, 10)[0];
    try t.expect(mid >= 124 and mid <= 132);
    // 色相：左端红、三分之一处绿、三分之二处蓝
    const red = cap.rgba(1, 40);
    const green = cap.rgba(60, 40);
    const blue_px = cap.rgba(120, 40);
    try t.expect(red[0] > 240 and red[1] < 20 and red[2] < 20);
    try t.expect(green[1] > 240 and green[0] < 20 and green[2] < 20);
    try t.expect(blue_px[2] > 240 and blue_px[0] < 20 and blue_px[1] < 20);
    // 棋盘格：左上角那格是 b，右边、下边相邻的是 a
    try t.expect(cap.rgba(5, 65)[0] < 10 and cap.rgba(15, 65)[0] > 245 and cap.rgba(5, 75)[0] > 245 and cap.rgba(15, 75)[0] < 10);
}

test "实机：图表线段、条带与圆弧按裁剪和边界绘制；相邻条带没有缝也不重叠" {
    var h: Harness = undefined;
    try h.init("Chart primitive verification", 1000, 120);
    defer h.deinit();
    var c: canvas.Canvas = .init(std.testing.allocator);
    defer c.deinit();
    const fill = Color.white.withAlpha(0.5);
    const quarter: canvas.Sector = .{ .inner = 7, .outer = 22, .start = 0, .sweep = std.math.pi * 0.5, .corner = 4 };
    {
        h.begin(&c);
        c.pushClip(.xywh(10, 5, 130, 100));
        c.line(.{ 2, 10 }, .{ 32, 10 }, 4, Color.white);
        c.band(.{ 10, 30 }, .{ 40, 20 }, 60, 60, fill);
        c.band(.{ 40, 20 }, .{ 70, 30 }, 60, 60, fill);
        c.arc(.{ 100, 60 }, 24, 6, std.math.pi, std.math.pi * 0.5, Color.white);
        c.sector(.{ 26.5, 82.5 }, .{ .inner = 0, .outer = 16, .start = 0, .sweep = std.math.tau }, Color.white, .{ .width = 2, .color = Color.black });
        c.sector(.{ 55.5, 72.5 }, quarter, Color.white, null);
        c.popClip();
        var cap = try h.render(&c);
        defer cap.deinit(std.testing.allocator);
        const t = std.testing;
        try t.expect(blue(&cap, 12, 10) > 235 and blue(&cap, 8, 10) < 10 and blue(&cap, 35, 10) < 10);
        try t.expect(blue(&cap, 30, 16) < 10 and blue(&cap, 30, 40) > 100);
        try t.expectEqual(blue(&cap, 39, 40), blue(&cap, 40, 40));
        try t.expectEqual(blue(&cap, 40, 40), blue(&cap, 41, 40));
        try t.expect(blue(&cap, 83, 43) > 235 and blue(&cap, 117, 43) < 10 and blue(&cap, 100, 60) < 10);
        try t.expect(blue(&cap, 26, 82) > 245 and blue(&cap, 39, 82) > 240 and blue(&cap, 41, 82) < 15);
        for ([_][2]u32{ .{ 55, 72 }, .{ 67, 81 }, .{ 77, 73 }, .{ 64, 71 }, .{ 72, 85 } }) |p| {
            const inside = quarter.contains(.{ @as(f32, @floatFromInt(p[0])) - 55, @as(f32, @floatFromInt(p[1])) - 72 });
            try t.expectEqual(inside, blue(&cap, p[0], p[1]) > 127);
        }
    }
    {
        // 一条横向截线和一条纵向截线分别穿过多个位于片元中心的半像素接缝（Rust 版在 2003 宽的离屏图上画；这里按窗口宽度画满）
        h.begin(&c);
        c.fillRect(.xywh(8, 7, 30, 20), Color.white, 0);
        const width: f32 = c.size[0];
        const n: usize = @intFromFloat(@min(300, (width - 110) / 5.5));
        for (0..n) |i| {
            const a = 100.5 + 5.5 * @as(f32, @floatFromInt(i));
            const slope: f32 = @floatFromInt((i % 2) * 3);
            c.band(.{ a, 28 + slope }, .{ a + 5.5, 31 - slope }, 48, 48, fill);
        }
        for (0..18) |i| {
            const a = 8.5 + 5.5 * @as(f32, @floatFromInt(i));
            const slope: f32 = @floatFromInt((i % 2) * 3);
            c.verticalBand(.{ 60 + slope, a }, .{ 63 - slope, a + 5.5 }, 85, 85, fill);
        }
        var cap = try h.render(&c);
        defer cap.deinit(std.testing.allocator);
        const t = std.testing;
        try t.expectEqual(255, blue(&cap, 20, 12));
        const interior = blue(&cap, 102, 40);
        try t.expect(interior >= 120 and interior < 220);
        const last: u32 = @intFromFloat(100.5 + 5.5 * @as(f32, @floatFromInt(n)) - 1);
        for (101..last) |x| try t.expectEqual(interior, blue(&cap, @intCast(x), 40));
        for (9..107) |y| try t.expectEqual(interior, blue(&cap, 72, @intCast(y)));
        try t.expectEqual(0, blue(&cap, 0, 0));
    }
}

test "实机：横向渐隐遮罩——两端按距离线性淡出，中间不变，弹出后的图元不受影响" {
    var h: Harness = undefined;
    try h.init("Fade verification", 160, 60);
    defer h.deinit();
    var c: canvas.Canvas = .init(std.testing.allocator);
    defer c.deinit();
    h.begin(&c);
    c.pushClipFadeX(.xywh(0, 0, 120, 20), 40, 40);
    c.fillRect(.xywh(0, 0, 160, 20), Color.white, 0);
    c.popClip();
    c.fillRect(.xywh(0, 30, 160, 20), Color.white, 0);
    var cap = try h.render(&c);
    defer cap.deinit(std.testing.allocator);
    const t = std.testing;
    const red = struct {
        fn f(k: *const gpu.Capture, x: u32, y: u32) u8 {
            return k.rgba(x, y)[0];
        }
    }.f;
    // 中间是实的、两端最外面几乎透明、往里越来越实；裁剪外没画；下面一条不受影响
    try t.expectEqual(255, red(&cap, 60, 10));
    try t.expect(red(&cap, 0, 10) < 40);
    try t.expect(red(&cap, 10, 10) < red(&cap, 30, 10));
    try t.expect(red(&cap, 119, 10) < 40);
    try t.expect(red(&cap, 110, 10) < red(&cap, 90, 10));
    try t.expectEqual(0, red(&cap, 140, 10));
    try t.expectEqual(255, red(&cap, 5, 40));
}

test "实机：径向渐变从中心到半径变透明；只画外边一圈；流光只在头部后面一段、沿周长走" {
    var h: Harness = undefined;
    try h.init("Light verification", 220, 80);
    defer h.deinit();
    var c: canvas.Canvas = .init(std.testing.allocator);
    defer c.deinit();
    h.begin(&c);
    // 径向：中心 (30, 30)，半径 20
    c.rect(.xywh(0, 0, 60, 60), .{ .fill = .{ .radial = .{ .from = Color.white, .to = .transparent, .center = .{ 30, 30 }, .radius = 20 } } });
    // 只画外边 4 像素的一圈
    c.rect(.xywh(70, 0, 60, 60), .{ .fill = .{ .solid = Color.white }, .ring = 4 });
    // 流光：头在顶边中点（head 0），往后（逆时针，顶边左半）60 像素
    c.rect(.xywh(140, 0, 80, 60), .{ .fill = .{ .beam = .{ .head_color = Color.white, .color = Color.white, .head = 0, .length = 60 } }, .ring = 4 });
    var cap = try h.render(&c);
    defer cap.deinit(std.testing.allocator);
    const t = std.testing;
    const red = struct {
        fn f(k: *const gpu.Capture, x: u32, y: u32) u8 {
            return k.rgba(x, y)[0];
        }
    }.f;
    try t.expect(red(&cap, 30, 30) > 240);
    try t.expect(red(&cap, 30, 40) > 40 and red(&cap, 30, 40) < red(&cap, 30, 32));
    try t.expectEqual(0, red(&cap, 30, 55));
    try t.expect(red(&cap, 72, 30) > 240 and red(&cap, 100, 2) > 240);
    try t.expectEqual(0, red(&cap, 100, 30));
    // 流光：顶边中点左边亮、右边和底边没有，里面没有
    try t.expect(red(&cap, 175, 2) > 200);
    try t.expectEqual(0, red(&cap, 185, 2));
    try t.expectEqual(0, red(&cap, 180, 58));
    try t.expectEqual(0, red(&cap, 180, 30));
}

test "实机：位图的裁切、留白、原尺寸、圆角、旋转和透明插值" {
    var h: Harness = undefined;
    try h.init("Bitmap verification", 180, 140);
    defer h.deinit();
    const wide_img, const wide = try h.texture(4, 1, &.{ 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 255 });
    const alpha_img, const alpha = try h.texture(2, 1, &.{ 255, 0, 0, 255, 0, 255, 0, 0 });
    defer {
        h.dev.waitIdle();
        var a = wide_img;
        var b = alpha_img;
        a.deinit(&h.dev);
        b.deinit(&h.dev);
    }
    var c: canvas.Canvas = .init(std.testing.allocator);
    defer c.deinit();
    h.begin(&c);
    for ([_]canvas.ImageFit{ .contain, .fill, .none, .scale_down }, 0..) |fit, i| {
        c.image(.xywh(@as(f32, @floatFromInt(i)) * 40, 0, 40, 40), wide, .{ .fit = fit }, 4, .{}, 1);
    }
    c.image(.xywh(0.5, 50, 40, 20), alpha, .{ .fit = .fill }, 1, .all(8), 1);
    c.pushClip(.xywh(50, 50, 10, 20));
    c.image(.xywh(45, 50, 25, 20), alpha, .{ .fit = .fill }, 1, .{}, 0.5);
    c.popClip();
    c.image(.xywh(80, 50, 20, 60), wide, .{ .fit = .contain, .quarter_turns = 1 }, 1, .{}, 1);
    var cap = try h.render(&c);
    defer cap.deinit(std.testing.allocator);
    const t = std.testing;
    const rgb = struct {
        fn f(k: *const gpu.Capture, x: u32, y: u32) [3]u8 {
            const p = k.rgba(x, y);
            return .{ p[0], p[1], p[2] };
        }
    }.f;
    try t.expectEqual([3]u8{ 0, 0, 0 }, rgb(&cap, 3, 4));
    try t.expectEqual([3]u8{ 255, 0, 0 }, rgb(&cap, 3, 20));
    try t.expectEqual([3]u8{ 255, 0, 0 }, rgb(&cap, 43, 4));
    try t.expectEqual([3]u8{ 0, 0, 0 }, rgb(&cap, 88, 20));
    try t.expectEqual([3]u8{ 255, 0, 0 }, rgb(&cap, 92, 20));
    try t.expectEqual(rgb(&cap, 92, 20), rgb(&cap, 132, 20));
    try t.expectEqual([3]u8{ 0, 0, 0 }, rgb(&cap, 128, 20));
    try t.expectEqual([3]u8{ 0, 0, 0 }, rgb(&cap, 0, 50));
    // 线性空间预乘后插值：红和全透明各一半
    const mid = rgb(&cap, 20, 60);
    try t.expect(mid[0] >= 185 and mid[0] <= 190 and mid[1] == 0 and mid[2] == 0);
    try t.expectEqual([3]u8{ 0, 0, 0 }, rgb(&cap, 48, 60));
    try t.expect(rgb(&cap, 50, 60)[0] >= 180 and rgb(&cap, 50, 60)[0] <= 190);
    try t.expectEqual([3]u8{ 255, 0, 0 }, rgb(&cap, 90, 53));
    try t.expectEqual([3]u8{ 255, 255, 0 }, rgb(&cap, 90, 107));
}
