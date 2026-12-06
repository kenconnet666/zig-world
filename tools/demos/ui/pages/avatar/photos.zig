// 示例用的“照片”：渐变底 + 白色人像（同 vue-tsx-pro 文档站 Avatar/demo/photos.ts 的 SVG），第一次用时在 CPU 上画成位图，
// 不依赖图片文件。画法和浏览器画 SVG 一样在 sRGB 里混色；每个像素 4×4 采样抗锯齿
const std = @import("std");
const ui = @import("ui");

pub const Member = struct { name: []const u8, colors: ?[2]u32 };

/// 示例里的团队成员（没有颜色的没有照片）
pub const members = [_]Member{
    .{ .name = "林小满", .colors = .{ 0xf97316, 0xdb2777 } },
    .{ .name = "周一航", .colors = .{ 0x0ea5e9, 0x6366f1 } },
    .{ .name = "Chen Mo", .colors = .{ 0x10b981, 0x0d9488 } },
    .{ .name = "吴悠", .colors = null },
    .{ .name = "Zhao Qing", .colors = .{ 0xa855f7, 0xec4899 } },
    .{ .name = "孙浩然", .colors = null },
    .{ .name = "Li Wei", .colors = .{ 0xeab308, 0xf97316 } },
};

const side = 128;
var pixels: [members.len][side * side * 4]u8 = undefined;
var bitmaps: [members.len]?ui.Bitmap = @splat(null);

/// 第 i 个成员的照片（没有照片是 null）
pub fn photo(i: usize) ?*const ui.Bitmap {
    const colors = members[i].colors orelse return null;
    if (bitmaps[i] == null) {
        paint(&pixels[i], colors);
        bitmaps[i] = .{ .key = (0xA7A7_0000_0000 | (@as(u64, colors[0]) << 4)) ^ colors[1], .width = side, .height = side, .pixels = &pixels[i] };
    }
    return &bitmaps[i].?;
}

/// 人像的身体：SVG 路径 M12 60 c2-13 11-19 20-19 s18 6 20 19 z（64 格画布），两段三次曲线各拆 16 段
const body = blk: {
    var pts: [33][2]f32 = undefined;
    const curves = [2][4][2]f32{ .{ .{ 12, 60 }, .{ 14, 47 }, .{ 23, 41 }, .{ 32, 41 } }, .{ .{ 32, 41 }, .{ 41, 41 }, .{ 50, 47 }, .{ 52, 60 } } };
    for (curves, 0..) |c, k| for (0..16) |j| {
        const t: f32 = @as(f32, @floatFromInt(j)) / 16;
        const u = 1 - t;
        for (0..2) |a| pts[k * 16 + j][a] = u * u * u * c[0][a] + 3 * u * u * t * c[1][a] + 3 * u * t * t * c[2][a] + t * t * t * c[3][a];
    };
    pts[32] = .{ 52, 60 };
    break :blk pts;
};

fn insideBody(x: f32, y: f32) bool {
    var inside = false;
    var j: usize = body.len - 1;
    for (body, 0..) |p, i| {
        const q = body[j];
        if ((p[1] > y) != (q[1] > y) and x < (q[0] - p[0]) * (y - p[1]) / (q[1] - p[1]) + p[0]) inside = !inside;
        j = i;
    }
    return inside;
}

fn paint(out: *[side * side * 4]u8, colors: [2]u32) void {
    const n = 4;
    for (0..side) |py| for (0..side) |px| {
        var acc: [3]f32 = @splat(0);
        for (0..n) |sy| for (0..n) |sx| {
            // 64 格画布里的坐标
            const x = (@as(f32, @floatFromInt(px)) + (@as(f32, @floatFromInt(sx)) + 0.5) / n) * 64 / side;
            const y = (@as(f32, @floatFromInt(py)) + (@as(f32, @floatFromInt(sy)) + 0.5) / n) * 64 / side;
            // 对角线渐变（x1=0 y1=0 x2=1 y2=1）
            const t = std.math.clamp((x + y) / 128, 0, 1);
            var c: [3]f32 = undefined;
            for (0..3) |k| {
                const a: f32 = @floatFromInt((colors[0] >> @intCast(16 - 8 * k)) & 0xff);
                const b: f32 = @floatFromInt((colors[1] >> @intCast(16 - 8 * k)) & 0xff);
                c[k] = a + (b - a) * t;
            }
            const dx = x - 32;
            const dy = y - 26;
            if (dx * dx + dy * dy <= 11 * 11 or insideBody(x, y)) {
                for (&c) |*v| v.* = v.* * 0.15 + 255 * 0.85;
            }
            for (0..3) |k| acc[k] += c[k];
        };
        for (0..3) |k| out[(py * side + px) * 4 + k] = @intFromFloat(@round(acc[k] / (n * n)));
        out[(py * side + px) * 4 + 3] = 255;
    };
}
