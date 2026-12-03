//! cmap：码点 → 字形号。按平台 / 编码挑子表（同 HarfBuzz 的 find_best_subtable）：符号字体 (3,0) 最优先，
//! 再是全平面 (3,10) → (0,6) → (0,4)、BMP (3,1) → (0,3) → (0,2) → (0,1) → (0,0)，最后是苹果的 (1,0) MacRoman 和其他 (1,x)。
//! 查不到时按子表种类再查一次（同 HarfBuzz）：符号字体把 U+0000..00FF 映射到 U+F000 起的私用区，
//! OS/2 字体页是简化 / 传统阿拉伯文时按 cmap_pua.zig 的对照表映射；MacRoman 子表只用 ASCII 和能换成 MacRoman 的字符，
//! 其他苹果子表只用 ASCII。
//! 子表格式支持 0、4、6、10、12、13；另有格式 14 的变体选择子表（表情 U+FE0F、汉字异体 IVS）。
//! 格式按 OpenType 规范 cmap 一章，对照 read-fonts tables/cmap.rs。
const std = @import("std");
const sfnt = @import("sfnt.zig");
const read = sfnt.read;
const Error = sfnt.Error;
const pua = @import("cmap_pua.zig");

pub const Cmap = struct {
    /// 主子表
    main: []const u8,
    format: u16,
    /// 主子表查不到时怎么再查
    fallback: Fallback = .none,
    /// 格式 14（可能没有）
    variations: ?[]const u8 = null,

    pub fn init(f: *const sfnt.Font) Error!Cmap {
        const t = try f.requireTable(sfnt.tag("cmap"));
        const n = try read(u16, t, 2);
        var best: ?[]const u8 = null;
        var best_rank: u8 = 0;
        var best_format: u16 = 0;
        var variations: ?[]const u8 = null;
        for (0..n) |i| {
            const rec = 4 + i * 8;
            const platform = try read(u16, t, rec);
            const encoding = try read(u16, t, rec + 2);
            const offset = try read(u32, t, rec + 4);
            if (offset >= t.len) return error.Malformed;
            const sub = t[offset..];
            const format = try read(u16, sub, 0);
            if (format == 14) {
                if (platform == 0 and encoding == 5) variations = sub;
                continue;
            }
            switch (format) {
                0, 4, 6, 10, 12, 13 => {},
                else => continue,
            }
            // 越大越好
            const rank: u8 = switch (platform) {
                3 => switch (encoding) {
                    0 => 12,
                    10 => 11,
                    1 => 8,
                    else => 0,
                },
                0 => switch (encoding) {
                    6 => 10,
                    4 => 9,
                    3 => 7,
                    2 => 6,
                    1 => 5,
                    0 => 4,
                    else => 0,
                },
                1 => if (encoding == 0) 3 else 2,
                else => 0,
            };
            if (rank > best_rank) {
                best_rank = rank;
                best = sub;
                best_format = format;
            }
        }
        const fallback: Fallback = switch (best_rank) {
            12 => fontPage(f),
            3 => .macroman,
            2 => .ascii_only,
            else => .none,
        };
        return .{ .main = best orelse return error.Unsupported, .format = best_format, .fallback = fallback, .variations = variations };
    }

    /// 符号字体按 OS/2 的字体页（只有 0 版 OS/2 有，在 fsSelection 的高字节）选再查的办法
    fn fontPage(f: *const sfnt.Font) Fallback {
        const os2 = (f.table(sfnt.tag("OS/2")) catch null) orelse return .symbol;
        if (os2.len < 64 or std.mem.readInt(u16, os2[0..2], .big) != 0) return .symbol;
        return switch (std.mem.readInt(u16, os2[62..64], .big) & 0xFF00) {
            0 => .symbol,
            0xB200 => .simplified_arabic,
            0xB300 => .traditional_arabic,
            else => .none,
        };
    }

    /// 码点的字形号；没有返回 0（.notdef）
    pub fn glyph(c: *const Cmap, cp: u21) u16 {
        switch (c.fallback) {
            .none => return c.lookup(cp),
            .symbol, .simplified_arabic, .traditional_arabic => {
                const g = c.lookup(cp);
                if (g != 0) return g;
                const mapped: u21 = switch (c.fallback) {
                    .symbol => if (cp <= 0xFF) 0xF000 + cp else 0,
                    .simplified_arabic => findPair(&pua.simplified, cp),
                    else => findPair(&pua.traditional, cp),
                };
                return if (mapped != 0) c.lookup(mapped) else 0;
            },
            .ascii_only, .macroman => {
                if (cp < 0x80) return c.lookup(cp);
                if (c.fallback == .ascii_only) return 0;
                const m = findPair(&macroman, cp);
                return if (m != 0) c.lookup(m) else 0;
            },
        }
    }

    fn lookup(c: *const Cmap, cp: u21) u16 {
        return switch (c.format) {
            0 => format0(c.main, cp) catch 0,
            4 => format4(c.main, cp) catch 0,
            6 => format6(c.main, cp) catch 0,
            10 => format10(c.main, cp) catch 0,
            12 => groups(c.main, cp, false) catch 0,
            13 => groups(c.main, cp, true) catch 0,
            else => 0,
        };
    }

    /// 带变体选择符的字形号（格式 14）：null 表示没有专门的映射，用 `glyph(cp)`
    pub fn variant(c: *const Cmap, cp: u21, selector: u21) ?u16 {
        const t = c.variations orelse return null;
        return format14(c, t, cp, selector) catch null;
    }
};

/// 主子表查不到时的再查办法（同 HarfBuzz cmap 加速器里按子表种类选的取字形函数）
pub const Fallback = enum { none, symbol, simplified_arabic, traditional_arabic, macroman, ascii_only };

/// 按第一列排好的 [键, 值] 表里二分查找，没有返回 0
fn findPair(table: []const [2]u16, key: u21) u16 {
    if (key > 0xFFFF) return 0;
    var lo: usize = 0;
    var hi: usize = table.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const k = table[mid][0];
        if (key < k) hi = mid else if (key > k) lo = mid + 1 else return table[mid][1];
    }
    return 0;
}

/// Unicode → MacRoman（0x80 以上的 128 个，按 Unicode 排好；数据同 HarfBuzz hb-ot-cmap-table.hh 的 unicode_to_macroman）
const macroman = [_][2]u16{
    .{ 0x00A0, 0xCA }, .{ 0x00A1, 0xC1 }, .{ 0x00A2, 0xA2 }, .{ 0x00A3, 0xA3 }, .{ 0x00A5, 0xB4 }, .{ 0x00A7, 0xA4 }, .{ 0x00A8, 0xAC }, .{ 0x00A9, 0xA9 },
    .{ 0x00AA, 0xBB }, .{ 0x00AB, 0xC7 }, .{ 0x00AC, 0xC2 }, .{ 0x00AE, 0xA8 }, .{ 0x00AF, 0xF8 }, .{ 0x00B0, 0xA1 }, .{ 0x00B1, 0xB1 }, .{ 0x00B4, 0xAB },
    .{ 0x00B5, 0xB5 }, .{ 0x00B6, 0xA6 }, .{ 0x00B7, 0xE1 }, .{ 0x00B8, 0xFC }, .{ 0x00BA, 0xBC }, .{ 0x00BB, 0xC8 }, .{ 0x00BF, 0xC0 }, .{ 0x00C0, 0xCB },
    .{ 0x00C1, 0xE7 }, .{ 0x00C2, 0xE5 }, .{ 0x00C3, 0xCC }, .{ 0x00C4, 0x80 }, .{ 0x00C5, 0x81 }, .{ 0x00C6, 0xAE }, .{ 0x00C7, 0x82 }, .{ 0x00C8, 0xE9 },
    .{ 0x00C9, 0x83 }, .{ 0x00CA, 0xE6 }, .{ 0x00CB, 0xE8 }, .{ 0x00CC, 0xED }, .{ 0x00CD, 0xEA }, .{ 0x00CE, 0xEB }, .{ 0x00CF, 0xEC }, .{ 0x00D1, 0x84 },
    .{ 0x00D2, 0xF1 }, .{ 0x00D3, 0xEE }, .{ 0x00D4, 0xEF }, .{ 0x00D5, 0xCD }, .{ 0x00D6, 0x85 }, .{ 0x00D8, 0xAF }, .{ 0x00D9, 0xF4 }, .{ 0x00DA, 0xF2 },
    .{ 0x00DB, 0xF3 }, .{ 0x00DC, 0x86 }, .{ 0x00DF, 0xA7 }, .{ 0x00E0, 0x88 }, .{ 0x00E1, 0x87 }, .{ 0x00E2, 0x89 }, .{ 0x00E3, 0x8B }, .{ 0x00E4, 0x8A },
    .{ 0x00E5, 0x8C }, .{ 0x00E6, 0xBE }, .{ 0x00E7, 0x8D }, .{ 0x00E8, 0x8F }, .{ 0x00E9, 0x8E }, .{ 0x00EA, 0x90 }, .{ 0x00EB, 0x91 }, .{ 0x00EC, 0x93 },
    .{ 0x00ED, 0x92 }, .{ 0x00EE, 0x94 }, .{ 0x00EF, 0x95 }, .{ 0x00F1, 0x96 }, .{ 0x00F2, 0x98 }, .{ 0x00F3, 0x97 }, .{ 0x00F4, 0x99 }, .{ 0x00F5, 0x9B },
    .{ 0x00F6, 0x9A }, .{ 0x00F7, 0xD6 }, .{ 0x00F8, 0xBF }, .{ 0x00F9, 0x9D }, .{ 0x00FA, 0x9C }, .{ 0x00FB, 0x9E }, .{ 0x00FC, 0x9F }, .{ 0x00FF, 0xD8 },
    .{ 0x0131, 0xF5 }, .{ 0x0152, 0xCE }, .{ 0x0153, 0xCF }, .{ 0x0178, 0xD9 }, .{ 0x0192, 0xC4 }, .{ 0x02C6, 0xF6 }, .{ 0x02C7, 0xFF }, .{ 0x02D8, 0xF9 },
    .{ 0x02D9, 0xFA }, .{ 0x02DA, 0xFB }, .{ 0x02DB, 0xFE }, .{ 0x02DC, 0xF7 }, .{ 0x02DD, 0xFD }, .{ 0x03A9, 0xBD }, .{ 0x03C0, 0xB9 }, .{ 0x2013, 0xD0 },
    .{ 0x2014, 0xD1 }, .{ 0x2018, 0xD4 }, .{ 0x2019, 0xD5 }, .{ 0x201A, 0xE2 }, .{ 0x201C, 0xD2 }, .{ 0x201D, 0xD3 }, .{ 0x201E, 0xE3 }, .{ 0x2020, 0xA0 },
    .{ 0x2021, 0xE0 }, .{ 0x2022, 0xA5 }, .{ 0x2026, 0xC9 }, .{ 0x2030, 0xE4 }, .{ 0x2039, 0xDC }, .{ 0x203A, 0xDD }, .{ 0x2044, 0xDA }, .{ 0x20AC, 0xDB },
    .{ 0x2122, 0xAA }, .{ 0x2202, 0xB6 }, .{ 0x2206, 0xC6 }, .{ 0x220F, 0xB8 }, .{ 0x2211, 0xB7 }, .{ 0x221A, 0xC3 }, .{ 0x221E, 0xB0 }, .{ 0x222B, 0xBA },
    .{ 0x2248, 0xC5 }, .{ 0x2260, 0xAD }, .{ 0x2264, 0xB2 }, .{ 0x2265, 0xB3 }, .{ 0x25CA, 0xD7 }, .{ 0xF8FF, 0xF0 }, .{ 0xFB01, 0xDE }, .{ 0xFB02, 0xDF },
};

fn format4(t: []const u8, cp: u21) Error!u16 {
    if (cp > 0xFFFF) return 0;
    const c: u16 = @intCast(cp);
    const seg_x2 = try read(u16, t, 6);
    const seg_count = seg_x2 / 2;
    const ends = 14;
    const starts = ends + seg_x2 + 2;
    const deltas = starts + seg_x2;
    const ranges = deltas + seg_x2;
    // 二分查第一个 endCode >= c 的段
    var lo: usize = 0;
    var hi: usize = seg_count;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (try read(u16, t, ends + mid * 2) < c) lo = mid + 1 else hi = mid;
    }
    if (lo == seg_count) return 0;
    const start = try read(u16, t, starts + lo * 2);
    if (c < start) return 0;
    const delta = try read(u16, t, deltas + lo * 2);
    const range_offset = try read(u16, t, ranges + lo * 2);
    if (range_offset == 0) return c +% delta;
    // idRangeOffset 是从它自己所在位置算起的字节偏移
    const at = ranges + lo * 2 + range_offset + (@as(usize, c) - start) * 2;
    const g = try read(u16, t, at);
    return if (g == 0) 0 else g +% delta;
}

/// 格式 0：单字节编码，256 个字形号
fn format0(t: []const u8, cp: u21) Error!u16 {
    if (cp > 0xFF) return 0;
    return (try sfnt.slice(t, 6 + @as(usize, cp), 1))[0];
}

/// 格式 6：一段连续码点的字形号数组
fn format6(t: []const u8, cp: u21) Error!u16 {
    const first = try read(u16, t, 6);
    const count = try read(u16, t, 8);
    if (cp < first or cp - first >= count) return 0;
    return read(u16, t, 10 + (@as(usize, cp) - first) * 2);
}

/// 格式 10：同格式 6，码点是 32 位
fn format10(t: []const u8, cp: u21) Error!u16 {
    const first = try read(u32, t, 12);
    const count = try read(u32, t, 16);
    if (cp < first or cp - first >= count) return 0;
    return read(u16, t, 20 + (@as(usize, cp) - first) * 2);
}

/// 格式 12（区间内字形号递增）和 13（区间内是同一个字形，如兜底字体）
fn groups(t: []const u8, cp: u21, constant: bool) Error!u16 {
    const n = try read(u32, t, 12);
    var lo: usize = 0;
    var hi: usize = n;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const g = 16 + mid * 12;
        const start = try read(u32, t, g);
        const end = try read(u32, t, g + 4);
        if (cp < start) hi = mid else if (cp > end) lo = mid + 1 else {
            const base = try read(u32, t, g + 8);
            return @truncate(if (constant) base else base + (cp - start));
        }
    }
    return 0;
}

fn read24(t: []const u8, offset: usize) Error!u32 {
    const b = try sfnt.slice(t, offset, 3);
    return (@as(u32, b[0]) << 16) | (@as(u32, b[1]) << 8) | b[2];
}

fn format14(c: *const Cmap, t: []const u8, cp: u21, selector: u21) Error!?u16 {
    const n = try read(u32, t, 6);
    for (0..n) |i| {
        const rec = 10 + i * 11;
        if (try read24(t, rec) != selector) continue;
        const default_off = try read(u32, t, rec + 3);
        const non_default_off = try read(u32, t, rec + 7);
        if (non_default_off != 0) {
            const m = try read(u32, t, non_default_off);
            for (0..m) |k| {
                const e = non_default_off + 4 + k * 5;
                if (try read24(t, e) == cp) return try read(u16, t, e + 3);
            }
        }
        if (default_off != 0) {
            // 默认映射的区间：用普通 cmap 的结果
            const m = try read(u32, t, default_off);
            for (0..m) |k| {
                const e = default_off + 4 + k * 4;
                const start = try read24(t, e);
                const extra = (try sfnt.slice(t, e + 3, 1))[0];
                if (cp >= start and cp <= start + extra) return c.glyph(cp);
            }
        }
        return null;
    }
    return null;
}

test "cmap：拉丁、汉字、表情（补充平面）、没有的字给 0" {
    const t = std.testing;
    const segoe = try sfnt.loadSystemFontForTest("segoeui.ttf");
    defer t.allocator.free(segoe);
    const f = try sfnt.Font.init(segoe, 0);
    const c = try Cmap.init(&f);
    const a = c.glyph('A');
    try t.expect(a != 0);
    try t.expect(c.glyph('B') != a);
    try t.expectEqual(0, c.glyph(0x4E2D)); // Segoe UI 没有汉字

    const yahei = try sfnt.loadSystemFontForTest("msyh.ttc");
    defer t.allocator.free(yahei);
    const yf = try sfnt.Font.init(yahei, 0);
    const yc = try Cmap.init(&yf);
    try t.expect(yc.glyph(0x4E2D) != 0); // 中
    try t.expect(yc.glyph(0x6587) != 0); // 文

    const emoji = try sfnt.loadSystemFontForTest("seguiemj.ttf");
    defer t.allocator.free(emoji);
    const ef = try sfnt.Font.init(emoji, 0);
    const ec = try Cmap.init(&ef);
    try t.expectEqual(12, ec.format);
    try t.expect(ec.glyph(0x1F600) != 0); // 😀 在补充平面，要格式 12
}
