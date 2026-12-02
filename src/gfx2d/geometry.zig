//! 画布用的矩形和颜色。坐标是物理像素（左上角原点、y 向下）；颜色是线性空间、非预乘，交给 GPU 前预乘。
const std = @import("std");
const math = @import("math");
const Vec2 = math.Vec2;

pub const Rect = struct {
    min: Vec2 = .{ 0, 0 },
    max: Vec2 = .{ 0, 0 },

    pub fn xywh(x: f32, y: f32, w: f32, h: f32) Rect {
        return .{ .min = .{ x, y }, .max = .{ x + w, y + h } };
    }
    pub fn fromOriginSize(origin: Vec2, extent: Vec2) Rect {
        return .{ .min = origin, .max = origin + extent };
    }
    pub fn width(r: Rect) f32 {
        return r.max[0] - r.min[0];
    }
    pub fn height(r: Rect) f32 {
        return r.max[1] - r.min[1];
    }
    pub fn size(r: Rect) Vec2 {
        return r.max - r.min;
    }
    pub fn center(r: Rect) Vec2 {
        return (r.min + r.max) * @as(Vec2, @splat(0.5));
    }
    pub fn isEmpty(r: Rect) bool {
        return !(r.max[0] > r.min[0] and r.max[1] > r.min[1]);
    }
    pub fn intersect(a: Rect, b: Rect) Rect {
        return .{ .min = @max(a.min, b.min), .max = @min(a.max, b.max) };
    }
    pub fn translate(r: Rect, d: Vec2) Rect {
        return .{ .min = r.min + d, .max = r.max + d };
    }
    pub fn inflate(r: Rect, d: f32) Rect {
        const v: Vec2 = @splat(d);
        return .{ .min = r.min - v, .max = r.max + v };
    }
    pub fn contains(r: Rect, p: Vec2) bool {
        return p[0] >= r.min[0] and p[0] < r.max[0] and p[1] >= r.min[1] and p[1] < r.max[1];
    }
    pub fn toArray(r: Rect) [4]f32 {
        return .{ r.min[0], r.min[1], r.max[0], r.max[1] };
    }
};

/// 八位 sRGB 只有 256 个输入，界面配色和位图预乘共用这张解码表。
pub const srgb_to_linear: [256]f32 = blk: {
    @setEvalBranchQuota(1_000_000);
    var table: [256]f32 = undefined;
    for (&table, 0..) |*value, i| value.* = Color.linear(@as(f32, @floatFromInt(i)) / 255);
    break :blk table;
};

/// 线性空间的 RGBA（非预乘）
pub const Color = struct {
    r: f32,
    g: f32,
    b: f32,
    a: f32 = 1,

    pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    pub const black: Color = .{ .r = 0, .g = 0, .b = 0 };
    pub const white: Color = .{ .r = 1, .g = 1, .b = 1 };

    /// sRGB 的 0～255（界面配色、设计稿给的都是 sRGB）
    pub fn srgb(r: u8, g: u8, b: u8, a: f32) Color {
        return .{ .r = srgb_to_linear[r], .g = srgb_to_linear[g], .b = srgb_to_linear[b], .a = a };
    }

    /// "#RRGGBB" / "#RRGGBBAA"（编译期常量也能用）
    pub fn hex(comptime s: []const u8) Color {
        const v = comptime std.fmt.parseInt(u32, s[1..], 16) catch @compileError("bad color " ++ s);
        return if (s.len == 9)
            srgb(@truncate(v >> 24), @truncate(v >> 16), @truncate(v >> 8), @as(f32, @floatFromInt(v & 0xFF)) / 255)
        else
            srgb(@truncate(v >> 16), @truncate(v >> 8), @truncate(v), 1);
    }

    pub fn withAlpha(c: Color, a: f32) Color {
        return .{ .r = c.r, .g = c.g, .b = c.b, .a = a };
    }

    pub fn premultiplied(c: Color) [4]f32 {
        return .{ c.r * c.a, c.g * c.a, c.b * c.a, c.a };
    }

    /// 编码回 sRGB 再预乘（渐变在 sRGB 空间插值，见 canvas.slang 的 shadeRect）
    pub fn srgbPremultiplied(c: Color) [4]f32 {
        return .{ encode(c.r) * c.a, encode(c.g) * c.a, encode(c.b) * c.a, c.a };
    }

    fn encode(x: f32) f32 {
        const v = std.math.clamp(x, 0, 1);
        return if (v <= 0.0031308) v * 12.92 else 1.055 * std.math.pow(f32, v, 1.0 / 2.4) - 0.055;
    }

    /// 半透明色换成“在 sRGB 空间混合”的等效不透明度：浏览器在 sRGB 空间混合半透明的底色、边框、遮罩，
    /// 这边的帧缓冲在线性空间混合，同样的 9% 正文色叠在白底上会浅很多。和文字边缘同一个换算（canvas.slang 的
    /// browserCoverage）：深色叠在浅底上是 1 - lin(1 - a)、浅色叠在深底上是 lin(a)，中间按颜色的亮度插值（不知道底色；
    /// 黑底、白底时和浏览器完全一致）
    pub fn browserBlended(c: Color) Color {
        if (c.a <= 0 or c.a >= 1) return c;
        const lum = std.math.clamp(0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b, 0, 1);
        const dark = 1 - linear(1 - c.a);
        const light = linear(c.a);
        return c.withAlpha(dark + (light - dark) * lum);
    }

    fn linear(x: f32) f32 {
        return if (x <= 0.04045) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
    }
};

test "颜色：sRGB 换线性、十六进制、预乘" {
    const t = std.testing;
    const c = Color.hex("#FF8000");
    try t.expectEqual(1, c.r);
    try t.expect(c.g > 0.21 and c.g < 0.22); // sRGB 128 ≈ 线性 0.216
    try t.expectEqual(0, c.b);
    const half = Color.hex("#FFFFFF80");
    try t.expect(@abs(half.a - 128.0 / 255.0) < 1e-6);
    try t.expectEqual([4]f32{ 0.5, 0.5, 0.5, 0.5 }, Color.white.withAlpha(0.5).premultiplied());
    try t.expect(Rect.xywh(0, 0, 10, 10).intersect(Rect.xywh(20, 0, 5, 5)).isEmpty());
}
