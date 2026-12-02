//! 界面里的位图：CPU 侧的像素（`Bitmap`，带一个稳定的 key）和宿主侧的上传缓存（`BitmapCache`：第一次画到时传上 GPU、登记进 bindless）。
//!
//! 界面内核和组件库只拿 `*const Bitmap`（头像、图片的节点记下它），不碰 GPU；宿主把自己的 `BitmapCache` 交给
//! `ui.paint`，画的时候按 key 取贴图。没有缓存时（无头测试）不画位图。
//! 自己定的：上传是同步的（等 GPU 传完，一张头像大小的图不到一毫秒），不淘汰；大图、很多图（资源浏览器的缩略图）
//! 再加异步上传和按最近使用淘汰。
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
    entries: std.AutoHashMapUnmanaged(u64, Entry) = .empty,

    /// 传失败的也记下（texture 是 null），不每帧重试
    const Entry = struct { image: ?gpu.Image, texture: ?canvas.Texture };

    pub fn init(gpa: std.mem.Allocator, dev: *gpu.Device) BitmapCache {
        return .{ .gpa = gpa, .dev = dev };
    }

    /// 销毁全部贴图（调用方保证 GPU 已空闲）
    pub fn deinit(c: *BitmapCache) void {
        var it = c.entries.valueIterator();
        while (it.next()) |e| {
            if (e.texture) |t| c.dev.bindless.release(.sampled_image, t.index);
            if (e.image) |*img| img.deinit(c.dev);
        }
        c.entries.deinit(c.gpa);
        c.* = undefined;
    }

    /// 这张位图的贴图；第一次要时传上去。传不上（尺寸不对、显存不够）时是 null，只报一次警告
    pub fn texture(c: *BitmapCache, b: *const Bitmap) ?canvas.Texture {
        const got = c.entries.getOrPut(c.gpa, b.key) catch return null;
        if (got.found_existing) return got.value_ptr.texture;
        got.value_ptr.* = c.upload(b) catch |err| blk: {
            log.warn("bitmap {x} ({d}x{d}) upload failed: {t}", .{ b.key, b.width, b.height, err });
            break :blk .{ .image = null, .texture = null };
        };
        return got.value_ptr.texture;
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
    try std.testing.expectEqual(@as(u32, 2), cache.entries.count());
    try std.testing.expectEqual(0, dev.validationErrors());
}
