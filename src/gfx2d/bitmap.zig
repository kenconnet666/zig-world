//! 界面里的位图：CPU 侧的像素（`Bitmap`，带一个稳定的 key）和宿主侧的上传缓存（`BitmapCache`：第一次画到时传上 GPU、登记进 bindless）。
//!
//! 界面内核和组件库只拿 `*const Bitmap`（头像、图片的节点记下它），不碰 GPU；宿主把自己的 `BitmapCache` 交给
//! `ui.paint`，画的时候按 key 取贴图。没有缓存时（无头测试）不画位图。
//! 自己定的：上传是同步的（等 GPU 传完，一张头像大小的图不到一毫秒）；宿主每帧调 `sweep`，超过 `idle_frames`
//! 帧没画到的贴图交给帧循环延迟销毁（同 performance.md“按多少帧没用到淘汰”）。大图、很多图（资源浏览器的缩略图）再加异步上传。
const std = @import("std");
const gpu = @import("gpu").vulkan;
const canvas = @import("canvas.zig");
const premultiplySrgb = @import("render.zig").premultiplySrgb;

const log = std.log.scoped(.gfx2d);

/// 一张位图：非预乘的 sRGB RGBA8，一行接一行。key 标识内容：同一个 key 只传一次，内容变了要换 key
///（比如文件路径和修改时间的哈希）。像素要活到第一次画完
pub const Bitmap = struct {
    key: u64,
    width: u32,
    height: u32,
    pixels: []const u8,
};

/// 宿主侧：按 key 缓存已经传上 GPU 的位图
pub const BitmapCache = struct {
    gpa: std.mem.Allocator,
    dev: *gpu.Device,
    entries: std.array_hash_map.Auto(u64, Entry) = .empty,
    /// `sweep` 调过几次（帧数）
    frame: u64 = 0,
    /// 贴图多少帧没画到就释放（默认 600：120 Hz 下 5 秒）
    idle_frames: u64 = 600,

    /// 传失败的也记下（texture 是 null），不每帧重试；used 是最近一次画到时的 frame
    const Entry = struct { image: ?gpu.Image, texture: ?canvas.Texture, used: u64 = 0 };

    pub fn init(gpa: std.mem.Allocator, dev: *gpu.Device) BitmapCache {
        return .{ .gpa = gpa, .dev = dev };
    }

    /// 销毁全部贴图（调用方保证 GPU 已空闲）
    pub fn deinit(c: *BitmapCache) void {
        for (c.entries.values()) |*e| {
            if (e.texture) |t| c.dev.bindless.release(.sampled_image, t.index);
            if (e.image) |*img| img.deinit(c.dev);
        }
        c.entries.deinit(c.gpa);
        c.* = undefined;
    }

    /// 这张位图的贴图；第一次要时传上去。传不上（尺寸不对、显存不够）时是 null，只报一次警告
    pub fn texture(c: *BitmapCache, b: *const Bitmap) ?canvas.Texture {
        const got = c.entries.getOrPut(c.gpa, b.key) catch return null;
        if (!got.found_existing) got.value_ptr.* = c.upload(b) catch |err| blk: {
            log.warn("bitmap {x} ({d}x{d}) upload failed: {t}", .{ b.key, b.width, b.height, err });
            break :blk .{ .image = null, .texture = null };
        };
        got.value_ptr.used = c.frame;
        return got.value_ptr.texture;
    }

    /// 每帧画完调一次：超过 idle_frames 帧没画到的贴图交给帧循环（GPU 用完再销毁、bindless 槽位再归还）
    pub fn sweep(c: *BitmapCache, frames: *gpu.FrameLoop) void {
        c.frame += 1;
        // 从末尾扫描，交换删除移过来的项已检查。页面静止前一次就能交还全部过期贴图。
        var i = c.entries.count();
        while (i > 0) {
            i -= 1;
            const e = c.entries.values()[i];
            if (c.frame - e.used <= c.idle_frames) continue;
            if (e.texture) |t| frames.retire(c.dev, .{ .bindless_slot = .{ .binding = .sampled_image, .index = t.index } });
            if (e.image) |img| frames.retire(c.dev, .{ .image = img });
            c.entries.swapRemoveAt(i);
        }
    }

    fn upload(c: *BitmapCache, b: *const Bitmap) !Entry {
        if (b.width == 0 or b.height == 0 or b.pixels.len != @as(usize, b.width) * b.height * 4) return error.BadBitmap;
        const px = try c.gpa.dupe(u8, b.pixels);
        defer c.gpa.free(px);
        premultiplySrgb(px);
        var img = try gpu.Image.init(c.dev, .{ .width = b.width, .height = b.height, .name = "ui bitmap" });
        errdefer img.deinit(c.dev);
        try img.upload(c.dev, px);
        return .{ .image = img, .texture = .{ .index = try c.dev.bindless.addSampledImage(img.view), .width = b.width, .height = b.height } };
    }
};

test "位图缓存：同一个 key 只传一次；尺寸不对的是 null、不重试；验证层不报错" {
    var dev: gpu.Device = undefined;
    try dev.init(std.testing.allocator, std.testing.io, .{});
    defer dev.deinit();
    var cache: BitmapCache = .init(std.testing.allocator, &dev);
    defer cache.deinit();
    const px = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 128 };
    const b: Bitmap = .{ .key = 1, .width = 2, .height = 1, .pixels = &px };
    const t1 = cache.texture(&b).?;
    try std.testing.expectEqual(t1, cache.texture(&b).?);
    try std.testing.expectEqual(@as(u32, 2), t1.width);
    const bad: Bitmap = .{ .key = 2, .width = 3, .height = 1, .pixels = &px };
    try std.testing.expectEqual(null, cache.texture(&bad));
    try std.testing.expectEqual(null, cache.texture(&bad));
    _ = cache.texture(&.{ .key = 3, .width = 2, .height = 1, .pixels = &px });
    try std.testing.expectEqual(@as(usize, 3), cache.entries.count());
    // 超过 idle_frames 帧没画到的交给帧循环释放；一直在画的留着
    var frames = try gpu.FrameLoop.init(&dev);
    defer frames.deinit(&dev);
    cache.idle_frames = 3;
    for (0..3) |_| {
        _ = cache.texture(&b);
        cache.sweep(&frames);
    }
    try std.testing.expectEqual(@as(usize, 3), cache.entries.count());
    _ = cache.texture(&b);
    cache.sweep(&frames);
    try std.testing.expectEqual(@as(usize, 1), cache.entries.count());
    try std.testing.expect(cache.entries.contains(1));
    try std.testing.expectEqual(0, dev.validationErrors());
}
