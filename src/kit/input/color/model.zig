//! 颜色模型：解析 CSS 颜色、HSV 换算、按写法格式化、WCAG 对比度。取色器、颜色输入和文档站的对比度提示用。
//! 对照 vue-tsx-pro utils/data/color（culori 4.0.2）：换算公式、格式化的写法（两位小数、逗号分隔）、颜色名表都同 culori。
//!
//!   const c = model.parse("rgb(62 99 221 / 50%)").?;     // → 0x3E63DD80
//!   const text = model.format(&buf, c, .hsl);              // → "hsla(226.04, 70.04%, 55.49%, 0.5)"
//!   const ok = model.contrastRatio(0xFFFFFFFF, 0x3E63DDFF) >= model.contrast_aa.text;   // 5.21
//!
//! 颜色值是 sRGB 的 0xRRGGBBAA（同界面内核的 raw.background_rgba）；对面是 #rrggbb 字符串。
//! 和 culori 的不同：只认 #hex、rgb() / rgba()、hsl() / hsla()、颜色名和 transparent（对面还认 lab()、color() 等），
//! 颜色存成 8 位整数（不留小数）。
const std = @import("std");

/// sRGB 的 0xRRGGBBAA
pub const Rgba = u32;

/// 取色器用的颜色：色相 0～360、饱和度与明度 0～1、不透明度 0～1
pub const Hsva = struct {
    h: f32 = 0,
    s: f32 = 0,
    v: f32 = 0,
    a: f32 = 1,
};

/// WCAG 2.2 AA 的对比度要求
pub const contrast_aa = struct {
    /// 正文文字
    pub const text: f64 = 4.5;
    /// 大字、图形与界面部件
    pub const ui: f64 = 3;
};

/// 颜色的几种写法
pub const Format = enum {
    /// #rrggbb / #rrggbbaa
    hex,
    /// rgb() / rgba()
    rgb,
    /// hsl() / hsla()
    hsl,
};

/// 四个通道（0～1）
pub fn channels(c: Rgba) [4]f32 {
    return .{ byte(c, 24), byte(c, 16), byte(c, 8), byte(c, 0) };
}

fn byte(c: Rgba, comptime shift: u5) f32 {
    return @as(f32, @floatFromInt((c >> shift) & 0xFF)) / 255;
}

/// 四个通道（0～1，超出的夹住）→ 颜色（同 culori 的 fixup：四舍五入到 8 位）
pub fn pack(r: f32, g: f32, b: f32, a: f32) Rgba {
    return (@as(u32, to8(r)) << 24) | (@as(u32, to8(g)) << 16) | (@as(u32, to8(b)) << 8) | to8(a);
}

fn to8(x: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(if (std.math.isNan(x)) 0 else x, 0, 1) * 255));
}

/// 去掉透明度
pub fn opaqueOf(c: Rgba) Rgba {
    return c | 0xFF;
}

/// 换成给定的不透明度（0～1）
pub fn withAlpha(c: Rgba, a: f32) Rgba {
    return (c & 0xFFFF_FF00) | to8(a);
}

/// 色相（度）：灰色没有色相，按 0（同 culori 的 h ?? 0）
fn hueOf(r: f32, g: f32, b: f32, max: f32, min: f32) f32 {
    const d = max - min;
    if (d == 0) return 0;
    const h = if (max == r) (g - b) / d + (if (g < b) @as(f32, 6) else 0) else if (max == g) (b - r) / d + 2 else (r - g) / d + 4;
    return h * 60;
}

pub fn toHsva(c: Rgba) Hsva {
    const ch = channels(c);
    const max = @max(ch[0], ch[1], ch[2]);
    const min = @min(ch[0], ch[1], ch[2]);
    return .{ .h = hueOf(ch[0], ch[1], ch[2], max, min), .s = if (max == 0) 0 else 1 - min / max, .v = max, .a = ch[3] };
}

pub fn fromHsva(x: Hsva) Rgba {
    const h = normalizeHue(x.h);
    const s = x.s;
    const v = x.v;
    const f = @abs(@mod(h / 60, 2) - 1);
    const rgb: [3]f32 = switch (@as(u32, @intFromFloat(@floor(h / 60)))) {
        0 => .{ v, v * (1 - s * f), v * (1 - s) },
        1 => .{ v * (1 - s * f), v, v * (1 - s) },
        2 => .{ v * (1 - s), v, v * (1 - s * f) },
        3 => .{ v * (1 - s), v * (1 - s * f), v },
        4 => .{ v * (1 - s * f), v * (1 - s), v },
        5 => .{ v, v * (1 - s), v * (1 - s * f) },
        else => @splat(v * (1 - s)),
    };
    return pack(rgb[0], rgb[1], rgb[2], x.a);
}

fn normalizeHue(h: f32) f32 {
    const n = @mod(h, 360);
    return if (n < 0) n + 360 else n;
}

/// HSL（色相度、饱和度和亮度 0～1）→ 颜色
fn fromHsl(hue: f32, s: f32, l: f32, a: f32) Rgba {
    const h = normalizeHue(hue);
    const m1 = l + s * (if (l < 0.5) l else 1 - l);
    const m2 = m1 - (m1 - l) * 2 * @abs(@mod(h / 60, 2) - 1);
    const lo = 2 * l - m1;
    const rgb: [3]f32 = switch (@as(u32, @intFromFloat(@floor(h / 60)))) {
        0 => .{ m1, m2, lo },
        1 => .{ m2, m1, lo },
        2 => .{ lo, m1, m2 },
        3 => .{ lo, m2, m1 },
        4 => .{ m2, lo, m1 },
        5 => .{ m1, lo, m2 },
        else => @splat(lo),
    };
    return pack(rgb[0], rgb[1], rgb[2], a);
}

// ───────────── 解析 ─────────────

/// 解析 CSS 颜色（#rgb / #rgba / #rrggbb / #rrggbbaa、rgb() / rgba()、hsl() / hsla()、颜色名、transparent，忽略大小写和两端空白）；
/// 解析不了时返回 null
pub fn parse(text: []const u8) ?Rgba {
    const s = std.mem.trim(u8, text, " \t\r\n");
    if (s.len == 0) return null;
    if (s[0] == '#') return parseHex(s[1..]);
    if (std.ascii.eqlIgnoreCase(s, "transparent")) return 0;
    if (named.get(s)) |rgb| return (rgb << 8) | 0xFF;
    const open = std.mem.findScalar(u8, s, '(') orelse return null;
    if (s[s.len - 1] != ')') return null;
    const name = std.mem.trim(u8, s[0..open], " ");
    var args: Args = .{};
    if (!args.split(s[open + 1 .. s.len - 1])) return null;
    if (std.ascii.eqlIgnoreCase(name, "rgb") or std.ascii.eqlIgnoreCase(name, "rgba")) {
        if (args.n != 3) return null;
        var rgb: [3]f32 = undefined;
        for (&rgb, args.items[0..3]) |*out, arg| out.* = (number(arg, 255) orelse return null) / 255;
        return pack(rgb[0], rgb[1], rgb[2], args.alpha() orelse return null);
    }
    if (std.ascii.eqlIgnoreCase(name, "hsl") or std.ascii.eqlIgnoreCase(name, "hsla")) {
        if (args.n != 3) return null;
        const h = angle(args.items[0]) orelse return null;
        const sat = (number(args.items[1], 100) orelse return null) / 100;
        const l = (number(args.items[2], 100) orelse return null) / 100;
        return fromHsl(h, std.math.clamp(sat, 0, 1), std.math.clamp(l, 0, 1), args.alpha() orelse return null);
    }
    return null;
}

fn parseHex(h: []const u8) ?Rgba {
    for (h) |c| if (!std.ascii.isHex(c)) return null;
    return switch (h.len) {
        3, 4 => blk: {
            var out: u32 = 0;
            for (0..4) |i| {
                const d: u32 = if (i < h.len) std.fmt.charToDigit(h[i], 16) catch unreachable else 0xF;
                out = (out << 8) | (d * 0x11);
            }
            break :blk out;
        },
        6 => ((std.fmt.parseInt(u32, h, 16) catch return null) << 8) | 0xFF,
        8 => std.fmt.parseInt(u32, h, 16) catch null,
        else => null,
    };
}

/// 括号里的参数：逗号、空白分隔，斜杠后面是不透明度（rgb(62 99 221 / 50%)、rgba(62, 99, 221, 0.5)）
const Args = struct {
    items: [3][]const u8 = undefined,
    n: usize = 0,
    alpha_text: ?[]const u8 = null,

    fn split(a: *Args, body: []const u8) bool {
        var slash = false;
        var it = std.mem.tokenizeAny(u8, body, " ,\t");
        while (it.next()) |raw| {
            var tok = raw;
            // 斜杠可能贴着前后的数（62 99 221/0.5）
            while (std.mem.findScalar(u8, tok, '/')) |k| {
                if (k > 0 and !a.push(tok[0..k], slash)) return false;
                if (slash) return false;
                slash = true;
                tok = tok[k + 1 ..];
            }
            if (tok.len > 0 and !a.push(tok, slash)) return false;
        }
        return a.n == 3;
    }

    fn push(a: *Args, tok: []const u8, after_slash: bool) bool {
        if (after_slash or a.n == 3) {
            if (a.alpha_text != null) return false;
            a.alpha_text = tok;
            return true;
        }
        a.items[a.n] = tok;
        a.n += 1;
        return true;
    }

    /// 不透明度（0～1）：没写是 1，写坏了是 null
    fn alpha(a: Args) ?f32 {
        const t = a.alpha_text orelse return 1;
        return std.math.clamp(number(t, 1) orelse return null, 0, 1);
    }
};

/// 数或百分数（百分数按 full 换算：rgb 的 100% 是 255）
fn number(tok: []const u8, full: f32) ?f32 {
    if (tok.len > 1 and tok[tok.len - 1] == '%') {
        const v = std.fmt.parseFloat(f32, tok[0 .. tok.len - 1]) catch return null;
        return v / 100 * full;
    }
    return std.fmt.parseFloat(f32, tok) catch null;
}

/// 色相：度（可以不写单位）、turn、rad、grad
fn angle(tok: []const u8) ?f32 {
    const units = [_]struct { []const u8, f32 }{ .{ "deg", 1 }, .{ "grad", 0.9 }, .{ "rad", 180.0 / std.math.pi }, .{ "turn", 360 } };
    for (units) |u| if (std.ascii.endsWithIgnoreCase(tok, u[0])) {
        const v = std.fmt.parseFloat(f32, tok[0 .. tok.len - u[0].len]) catch return null;
        return v * u[1];
    };
    return std.fmt.parseFloat(f32, tok) catch null;
}

/// CSS 的 148 个颜色名（取自 culori src/colors/named.js，MIT）
const named = std.StaticStringMapWithEql(u32, std.static_string_map.eqlAsciiIgnoreCase).initComptime(.{
    .{ "aliceblue", 0xf0f8ff },           .{ "antiquewhite", 0xfaebd7 },  .{ "aqua", 0x00ffff },                 .{ "aquamarine", 0x7fffd4 },
    .{ "azure", 0xf0ffff },               .{ "beige", 0xf5f5dc },         .{ "bisque", 0xffe4c4 },               .{ "black", 0x000000 },
    .{ "blanchedalmond", 0xffebcd },      .{ "blue", 0x0000ff },          .{ "blueviolet", 0x8a2be2 },           .{ "brown", 0xa52a2a },
    .{ "burlywood", 0xdeb887 },           .{ "cadetblue", 0x5f9ea0 },     .{ "chartreuse", 0x7fff00 },           .{ "chocolate", 0xd2691e },
    .{ "coral", 0xff7f50 },               .{ "cornflowerblue", 0x6495ed }, .{ "cornsilk", 0xfff8dc },            .{ "crimson", 0xdc143c },
    .{ "cyan", 0x00ffff },                .{ "darkblue", 0x00008b },      .{ "darkcyan", 0x008b8b },             .{ "darkgoldenrod", 0xb8860b },
    .{ "darkgray", 0xa9a9a9 },            .{ "darkgreen", 0x006400 },     .{ "darkgrey", 0xa9a9a9 },             .{ "darkkhaki", 0xbdb76b },
    .{ "darkmagenta", 0x8b008b },         .{ "darkolivegreen", 0x556b2f }, .{ "darkorange", 0xff8c00 },          .{ "darkorchid", 0x9932cc },
    .{ "darkred", 0x8b0000 },             .{ "darksalmon", 0xe9967a },    .{ "darkseagreen", 0x8fbc8f },         .{ "darkslateblue", 0x483d8b },
    .{ "darkslategray", 0x2f4f4f },       .{ "darkslategrey", 0x2f4f4f }, .{ "darkturquoise", 0x00ced1 },        .{ "darkviolet", 0x9400d3 },
    .{ "deeppink", 0xff1493 },            .{ "deepskyblue", 0x00bfff },   .{ "dimgray", 0x696969 },              .{ "dimgrey", 0x696969 },
    .{ "dodgerblue", 0x1e90ff },          .{ "firebrick", 0xb22222 },     .{ "floralwhite", 0xfffaf0 },          .{ "forestgreen", 0x228b22 },
    .{ "fuchsia", 0xff00ff },             .{ "gainsboro", 0xdcdcdc },     .{ "ghostwhite", 0xf8f8ff },           .{ "gold", 0xffd700 },
    .{ "goldenrod", 0xdaa520 },           .{ "gray", 0x808080 },          .{ "green", 0x008000 },                .{ "greenyellow", 0xadff2f },
    .{ "grey", 0x808080 },                .{ "honeydew", 0xf0fff0 },      .{ "hotpink", 0xff69b4 },              .{ "indianred", 0xcd5c5c },
    .{ "indigo", 0x4b0082 },              .{ "ivory", 0xfffff0 },         .{ "khaki", 0xf0e68c },                .{ "lavender", 0xe6e6fa },
    .{ "lavenderblush", 0xfff0f5 },       .{ "lawngreen", 0x7cfc00 },     .{ "lemonchiffon", 0xfffacd },         .{ "lightblue", 0xadd8e6 },
    .{ "lightcoral", 0xf08080 },          .{ "lightcyan", 0xe0ffff },     .{ "lightgoldenrodyellow", 0xfafad2 }, .{ "lightgray", 0xd3d3d3 },
    .{ "lightgreen", 0x90ee90 },          .{ "lightgrey", 0xd3d3d3 },     .{ "lightpink", 0xffb6c1 },            .{ "lightsalmon", 0xffa07a },
    .{ "lightseagreen", 0x20b2aa },       .{ "lightskyblue", 0x87cefa },  .{ "lightslategray", 0x778899 },       .{ "lightslategrey", 0x778899 },
    .{ "lightsteelblue", 0xb0c4de },      .{ "lightyellow", 0xffffe0 },   .{ "lime", 0x00ff00 },                 .{ "limegreen", 0x32cd32 },
    .{ "linen", 0xfaf0e6 },               .{ "magenta", 0xff00ff },       .{ "maroon", 0x800000 },               .{ "mediumaquamarine", 0x66cdaa },
    .{ "mediumblue", 0x0000cd },          .{ "mediumorchid", 0xba55d3 },  .{ "mediumpurple", 0x9370db },         .{ "mediumseagreen", 0x3cb371 },
    .{ "mediumslateblue", 0x7b68ee },     .{ "mediumspringgreen", 0x00fa9a }, .{ "mediumturquoise", 0x48d1cc },  .{ "mediumvioletred", 0xc71585 },
    .{ "midnightblue", 0x191970 },        .{ "mintcream", 0xf5fffa },     .{ "mistyrose", 0xffe4e1 },            .{ "moccasin", 0xffe4b5 },
    .{ "navajowhite", 0xffdead },         .{ "navy", 0x000080 },          .{ "oldlace", 0xfdf5e6 },              .{ "olive", 0x808000 },
    .{ "olivedrab", 0x6b8e23 },           .{ "orange", 0xffa500 },        .{ "orangered", 0xff4500 },            .{ "orchid", 0xda70d6 },
    .{ "palegoldenrod", 0xeee8aa },       .{ "palegreen", 0x98fb98 },     .{ "paleturquoise", 0xafeeee },        .{ "palevioletred", 0xdb7093 },
    .{ "papayawhip", 0xffefd5 },          .{ "peachpuff", 0xffdab9 },     .{ "peru", 0xcd853f },                 .{ "pink", 0xffc0cb },
    .{ "plum", 0xdda0dd },                .{ "powderblue", 0xb0e0e6 },    .{ "purple", 0x800080 },               .{ "rebeccapurple", 0x663399 },
    .{ "red", 0xff0000 },                 .{ "rosybrown", 0xbc8f8f },     .{ "royalblue", 0x4169e1 },            .{ "saddlebrown", 0x8b4513 },
    .{ "salmon", 0xfa8072 },              .{ "sandybrown", 0xf4a460 },    .{ "seagreen", 0x2e8b57 },             .{ "seashell", 0xfff5ee },
    .{ "sienna", 0xa0522d },              .{ "silver", 0xc0c0c0 },        .{ "skyblue", 0x87ceeb },              .{ "slateblue", 0x6a5acd },
    .{ "slategray", 0x708090 },           .{ "slategrey", 0x708090 },     .{ "snow", 0xfffafa },                 .{ "springgreen", 0x00ff7f },
    .{ "steelblue", 0x4682b4 },           .{ "tan", 0xd2b48c },           .{ "teal", 0x008080 },                 .{ "thistle", 0xd8bfd8 },
    .{ "tomato", 0xff6347 },              .{ "turquoise", 0x40e0d0 },     .{ "violet", 0xee82ee },               .{ "wheat", 0xf5deb3 },
    .{ "white", 0xffffff },               .{ "whitesmoke", 0xf5f5f5 },    .{ "yellow", 0xffff00 },               .{ "yellowgreen", 0x9acd32 },
});

// ───────────── 格式化 ─────────────

/// 最长的写法（"hsla(359.99, 100%, 100%, 0.99)" 之类）放得下
pub const max_len = 40;

/// 按写法写进 buf（至少 max_len 字节）。写法同 culori：#hex 小写，有透明度时 #rrggbbaa；
/// rgb(62, 99, 221) / rgba(62, 99, 221, 0.5)；hsl(225.88, 70.16%, 55.49%) / hsla(…, 0.5)，小数最多两位
pub fn format(buf: []u8, c: Rgba, f: Format) []const u8 {
    const a = c & 0xFF;
    const translucent = a < 0xFF;
    const alpha = twoDecimals(@as(f64, @floatFromInt(a)) / 255);
    return switch (f) {
        .hex => if (translucent)
            std.fmt.bufPrint(buf, "#{x:0>8}", .{c}) catch unreachable
        else
            std.fmt.bufPrint(buf, "#{x:0>6}", .{c >> 8}) catch unreachable,
        .rgb => blk: {
            const r = c >> 24;
            const g = (c >> 16) & 0xFF;
            const b = (c >> 8) & 0xFF;
            break :blk if (translucent)
                std.fmt.bufPrint(buf, "rgba({d}, {d}, {d}, {d})", .{ r, g, b, alpha }) catch unreachable
            else
                std.fmt.bufPrint(buf, "rgb({d}, {d}, {d})", .{ r, g, b }) catch unreachable;
        },
        .hsl => blk: {
            const ch = channels(c);
            const max = @max(ch[0], ch[1], ch[2]);
            const min = @min(ch[0], ch[1], ch[2]);
            const l = (max + min) / 2;
            const s = if (max == min) 0 else (max - min) / (1 - @abs(max + min - 1));
            const h = twoDecimals(hueOf(ch[0], ch[1], ch[2], max, min));
            const sp = twoDecimals(std.math.clamp(s, 0, 1) * 100);
            const lp = twoDecimals(std.math.clamp(l, 0, 1) * 100);
            break :blk if (translucent)
                std.fmt.bufPrint(buf, "hsla({d}, {d}%, {d}%, {d})", .{ h, sp, lp, alpha }) catch unreachable
            else
                std.fmt.bufPrint(buf, "hsl({d}, {d}%, {d}%)", .{ h, sp, lp }) catch unreachable;
        },
    };
}

fn twoDecimals(x: anytype) f64 {
    return @round(@as(f64, x) * 100) / 100;
}

// ───────────── 对比度 ─────────────

/// 相对亮度（WCAG：线性 RGB 按 0.2126 / 0.7152 / 0.0722 加权）
pub fn luminance(c: Rgba) f64 {
    const ch = channels(c);
    return 0.2126 * linear(ch[0]) + 0.7152 * linear(ch[1]) + 0.0722 * linear(ch[2]);
}

fn linear(x: f32) f64 {
    const v: f64 = x;
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}

/// 半透明的前景叠到不透明的背景上（sRGB 里按不透明度混合）
fn over(fg: Rgba, bg: Rgba) Rgba {
    const f = channels(fg);
    const b = channels(bg);
    const a = f[3];
    return pack(f[0] * a + b[0] * (1 - a), f[1] * a + b[1] * (1 - a), f[2] * a + b[2] * (1 - a), 1);
}

/// 前景与背景的 WCAG 对比度（1～21）。半透明的按实际看到的算：背景先叠到白色页面上，前景再叠到背景上
pub fn contrastRatio(fg: Rgba, bg: Rgba) f64 {
    const solid_bg = over(bg, 0xFFFFFFFF);
    const solid_fg = over(fg, solid_bg);
    const x = luminance(solid_fg);
    const y = luminance(solid_bg);
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "颜色模型：解析 #hex、rgb()、hsl()、颜色名，写坏了是 null" {
    try testing.expectEqual(@as(?Rgba, 0x3E63DDFF), parse("#3e63dd"));
    try testing.expectEqual(@as(?Rgba, 0x11182799), parse(" #11182799 "));
    try testing.expectEqual(@as(?Rgba, 0xFFAA0088), parse("#fa08"));
    try testing.expectEqual(@as(?Rgba, 0x3E63DDFF), parse("rgb(62, 99, 221)"));
    try testing.expectEqual(@as(?Rgba, 0x3E63DD80), parse("rgb(62 99 221 / 50%)"));
    try testing.expectEqual(@as(?Rgba, 0x3E63DD80), parse("RGBA(62,99,221,0.5)"));
    try testing.expectEqual(@as(?Rgba, 0xFF0000FF), parse("hsl(0, 100%, 50%)"));
    try testing.expectEqual(@as(?Rgba, 0x00FF00FF), parse("hsl(0.3333turn 100% 50%)"));
    try testing.expectEqual(@as(?Rgba, 0x663399FF), parse("RebeccaPurple"));
    try testing.expectEqual(@as(?Rgba, 0), parse("transparent"));
    for ([_][]const u8{ "", "#12", "#ggg", "rgb(1, 2)", "rgb(1, 2, 3, 4, 5)", "hsl(a, b, c)", "notacolor", "rgb 1 2 3" }) |bad|
        try testing.expectEqual(@as(?Rgba, null), parse(bad));
}

test "颜色模型：HSV 往返、灰色色相是 0、写法同 culori" {
    const c: Rgba = 0x3E63DDFF;
    try testing.expectEqual(c, fromHsva(toHsva(c)));
    const gray = toHsva(0x808080FF);
    try testing.expectEqual(@as(f32, 0), gray.h);
    try testing.expectEqual(@as(f32, 0), gray.s);
    try testing.expectEqual(@as(Rgba, 0xFF0000FF), fromHsva(.{ .h = 360, .s = 1, .v = 1 }));
    var buf: [max_len]u8 = undefined;
    try testing.expectEqualStrings("#3e63dd", format(&buf, c, .hex));
    try testing.expectEqualStrings("#11182799", format(&buf, 0x11182799, .hex));
    try testing.expectEqualStrings("rgb(62, 99, 221)", format(&buf, c, .rgb));
    try testing.expectEqualStrings("rgba(62, 99, 221, 0.5)", format(&buf, 0x3E63DD80, .rgb));
    try testing.expectEqualStrings("hsl(226.04, 70.04%, 55.49%)", format(&buf, c, .hsl));
    try testing.expectEqualStrings("hsla(40, 100%, 50%, 0.53)", format(&buf, 0xFFAA0088, .hsl));
    try testing.expectEqualStrings("hsl(0, 0%, 100%)", format(&buf, 0xFFFFFFFF, .hsl));
}

test "颜色模型：对比度（白字配蓝底 5.21、黄底不到 4.5，同 culori；半透明先叠白底）" {
    try testing.expectApproxEqAbs(@as(f64, 21), contrastRatio(0x000000FF, 0xFFFFFFFF), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 5.2062), contrastRatio(0xFFFFFFFF, 0x3E63DDFF), 1e-3);
    try testing.expectApproxEqAbs(@as(f64, 1.5782), contrastRatio(0xFFFFFFFF, 0xFFC53DFF), 1e-3);
    try testing.expect(contrastRatio(0xFFFFFFFF, 0xFFC53DFF) < contrast_aa.text);
    try testing.expectApproxEqAbs(@as(f64, 1), contrastRatio(0xFFFFFFFF, 0x00000000), 1e-9);
}
