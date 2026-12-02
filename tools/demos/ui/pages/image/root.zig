//! 编辑器静态预览。缩略图由 vue-tsx-pro 文档站 display/Image/demo/drawings.ts 的原始 SVG 导出（360×240）。
const std = @import("std");
const kit = @import("kit");
const ui = @import("ui");
const png = @import("core").png;
const site = @import("../../panel.zig");

/// 解码后的像素和位图一起保留到页面退出，内容散列用作上传缓存的键。
pub const Drawing = struct {
    bitmap: ?ui.Bitmap = null,
    failed: bool = false,

    pub fn deinit(d: *Drawing, gpa: std.mem.Allocator) void {
        if (d.bitmap) |b| gpa.free(b.pixels);
    }

    pub fn load(d: *Drawing, gpa: std.mem.Allocator, bytes: []const u8) void {
        d.deinit(gpa);
        d.* = .{};
        const img = png.decode(gpa, bytes) catch {
            d.failed = true;
            return;
        };
        d.bitmap = .{ .key = std.hash.Wyhash.hash(0, bytes), .width = img.width, .height = img.height, .pixels = img.rgba };
    }

    pub fn source(d: *const Drawing) kit.image.Source {
        if (d.bitmap) |*b| return .{ .ready = b };
        return if (d.failed) .failed else .loading;
    }
};
pub const bracket = @embedFile("bracket-thumb.png");
pub const plate = @embedFile("plate-thumb.png");

pub fn render(g: *kit.Gui) void {
    site.example(g, "裁切方式", "同一张零件图放入 140×140 的框。cover 裁掉边缘，contain 保留整张，fill 拉伸。none 用原始尺寸，scale_down 只在放不下时缩小。", @import("fits.zig"));
    site.example(g, "加载与失败", "三幅预览共用 180×135 的尺寸。失败项可以用键盘重试，示例随后用完整图纸替换损坏的数据。", @import("retry.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.image, "Image");
}
