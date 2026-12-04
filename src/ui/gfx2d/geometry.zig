//! 画布用的矩形和颜色。坐标是物理像素（左上角原点、y 向下）；颜色是线性空间、非预乘，交给 GPU 前预乘。
const std = @import("std");
const math = @import("core").math;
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
    /// browserCoverage）：不知道底色，深色当它叠在白底上、浅色当它叠在黑底上，在 sRGB 里混合再反解，按亮度插值
    ///（白底、黑底时和浏览器一致，包括 #202020 这样的深灰）
    pub fn browserBlended(c: Color) Color {
        if (c.a <= 0 or c.a >= 1) return c;
        return c.withAlpha(browserAlpha(c.a, std.math.clamp(0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b, 0, 1)));
    }

    /// 半透明色叠在已知的不透明底色 bg 上：在线性空间混合要给的预乘色，结果和浏览器在 sRGB 空间混合一致（每个通道都对；
    /// browserBlended 只按亮度猜底色，中等亮度的颜色叠在白底上会偏淡）。做法：每个通道的目标 r = lin(a·enc(c) + (1−a)·enc(bg))，
    /// 取最小的不透明度 A 使预乘色 P = r − (1−A)·bg 落在 [0, A] 里。实际底色和 bg 不同时是近似（图形多半画在表面色上）
    pub fn premultipliedOver(c: Color, bg: Color) [4]f32 {
        if (c.a >= 1) return c.premultiplied();
        if (c.a <= 0) return @splat(0);
        const fg = [3]f32{ c.r, c.g, c.b };
        const back = [3]f32{ bg.r, bg.g, bg.b };
        var r: [3]f32 = undefined;
        var alpha: f32 = 0;
        for (fg, back, &r) |f, b, *t| {
            t.* = linear(c.a * encode(f) + (1 - c.a) * encode(b));
            if (b > 1e-6) alpha = @max(alpha, 1 - t.* / b);
            if (b < 1 - 1e-6) alpha = @max(alpha, (t.* - b) / (1 - b));
        }
        alpha = std.math.clamp(alpha, 0, 1);
        var out: [4]f32 = .{ 0, 0, 0, alpha };
        for (r, back, 0..) |t, b, k| out[k] = std.math.clamp(t - (1 - alpha) * b, 0, alpha);
        return out;
    }

    /// 亮度 lum（线性）的颜色、不透明度 a：在 sRGB 空间混合的等效线性不透明度（公式见 canvas.slang 的 browserCoverage）
    pub fn browserAlpha(a: f32, lum: f32) f32 {
        const s = encode(lum);
        const dark = (1 - linear(a * s + 1 - a)) / @max(1 - lum, 1.0 / 4096.0);
        const light = linear(a * s) / @max(lum, 1.0 / 4096.0);
        // 深色（sRGB < 0.25）只用白底的、浅色（> 0.75）只用黑底的，中间平滑过渡
        const k = std.math.clamp((s - 0.25) / 0.5, 0, 1);
        const w = k * k * (3 - 2 * k);
        return std.math.clamp(dark + (light - dark) * w, 0, 1);
    }

    fn linear(x: f32) f32 {
        return if (x <= 0.04045) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
    }
};

test "颜色：半透明色叠在已知底色上，线性混合的结果每个通道都和浏览器（sRGB 空间混合）一致" {
    const t = std.testing;
    const cases = [_]struct { fg: [3]u8, bg: [3]u8, a: f32 }{
        .{ .fg = .{ 0, 135, 81 }, .bg = .{ 249, 249, 251 }, .a = 0.12 }, // 成功色 12% 的区间带
        .{ .fg = .{ 32, 32, 32 }, .bg = .{ 255, 255, 255 }, .a = 0.5 },
        .{ .fg = .{ 238, 238, 238 }, .bg = .{ 17, 17, 19 }, .a = 0.3 },
        .{ .fg = .{ 62, 99, 221 }, .bg = .{ 255, 255, 255 }, .a = 0.06 },
    };
    for (cases) |cs| {
        const fg = Color.srgb(cs.fg[0], cs.fg[1], cs.fg[2], cs.a);
        const bg = Color.srgb(cs.bg[0], cs.bg[1], cs.bg[2], 1);
        const p = fg.premultipliedOver(bg);
        const back = [3]f32{ bg.r, bg.g, bg.b };
        for (0..3) |k| {
            const got = Color.encode(p[k] + (1 - p[3]) * back[k]) * 255;
            const want = cs.a * @as(f32, @floatFromInt(cs.fg[k])) + (1 - cs.a) * @as(f32, @floatFromInt(cs.bg[k]));
            try t.expectApproxEqAbs(want, got, 0.6);
        }
    }
}

test "颜色：半透明的等效不透明度在白底 / 黑底上和浏览器（sRGB 空间混合）一致，包括深灰的正文色" {
    const t = std.testing;
    // 按等效不透明度在线性空间混合后编码回 sRGB（0～255）
    const mixed = struct {
        fn f(fg: f32, bg: f32, a: f32) f32 {
            const lf = Color.linear(fg / 255);
            const lb = Color.linear(bg / 255);
            const alpha = Color.browserAlpha(a, lf);
            return Color.encode(alpha * lf + (1 - alpha) * lb) * 255;
        }
    }.f;
    // 50% 的 #202020 叠在白底上：浏览器 143.5（只按纯黑换算时是 131，不换算是 189）
    try t.expectApproxEqAbs(@as(f32, 0.5 * 32 + 0.5 * 255), mixed(32, 255, 0.5), 0.6);
    // 50% 的 #EEEEEE 叠在黑底上：浏览器 119
    try t.expectApproxEqAbs(@as(f32, 0.5 * 238), mixed(238, 0, 0.5), 0.6);
    // 9% 的正文色叠在白底上（骨架底色）
    try t.expectApproxEqAbs(@as(f32, 0.09 * 32 + 0.91 * 255), mixed(32, 255, 0.09), 0.6);
    // 不透明、全透明不变
    try t.expectApproxEqAbs(@as(f32, 1), Color.browserAlpha(1, 0.2), 1e-5);
    try t.expectApproxEqAbs(@as(f32, 0), Color.browserAlpha(0, 0.2), 1e-5);
}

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
