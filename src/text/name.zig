//! name 表：字体的名字（族名、样式名、全名、PostScript 名）。只读 Windows 平台（3, 1）/（3, 10）的 UTF-16BE 记录，
//! 优先美国英语（0x0409），没有就取第一条；给字体回退链按名字找字体、在界面里显示字体名用。
const std = @import("std");
const sfnt = @import("sfnt.zig");
const read = sfnt.read;
const Error = sfnt.Error;

pub const NameId = enum(u16) {
    family = 1,
    subfamily = 2,
    full_name = 4,
    postscript_name = 6,
    /// 排版用的族名（Segoe UI Semibold 这类按字重拆族的字体，16 是真正的族名）
    typographic_family = 16,
    typographic_subfamily = 17,
    _,
};

/// 把名字转成 UTF-8 写进 buf，返回写了的部分；没有这个名字返回 null
pub fn get(f: *const sfnt.Font, id: NameId, buf: []u8) Error!?[]const u8 {
    const t = (try f.table(sfnt.tag("name"))) orelse return null;
    const count = try read(u16, t, 2);
    const storage = try read(u16, t, 4);
    var pick: ?usize = null;
    for (0..count) |i| {
        const rec = 6 + i * 12;
        if (try read(u16, t, rec) != 3) continue;
        const enc = try read(u16, t, rec + 2);
        if (enc != 1 and enc != 10) continue;
        if (try read(u16, t, rec + 6) != @intFromEnum(id)) continue;
        if (pick == null or try read(u16, t, rec + 4) == 0x0409) pick = rec;
        if (try read(u16, t, rec + 4) == 0x0409) break;
    }
    const rec = pick orelse return null;
    const len = try read(u16, t, rec + 8);
    const off = try read(u16, t, rec + 10);
    const raw = try sfnt.slice(t, @as(usize, storage) + off, len);
    var out: usize = 0;
    var i: usize = 0;
    while (i + 1 < raw.len) : (i += 2) {
        var cp: u21 = std.mem.readInt(u16, raw[i..][0..2], .big);
        if (cp >= 0xD800 and cp < 0xDC00 and i + 3 < raw.len) {
            const lo = std.mem.readInt(u16, raw[i + 2 ..][0..2], .big);
            if (lo >= 0xDC00 and lo < 0xE000) {
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                i += 2;
            }
        } else if (cp >= 0xD800 and cp < 0xE000) cp = 0xFFFD;
        var tmp: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &tmp) catch continue;
        if (out + n > buf.len) break;
        @memcpy(buf[out..][0..n], tmp[0..n]);
        out += n;
    }
    return buf[0..out];
}

test "name：族名、样式名" {
    const t = std.testing;
    const segoe = try sfnt.loadSystemFontForTest("segoeui.ttf");
    defer t.allocator.free(segoe);
    const f = try sfnt.Font.init(segoe, 0);
    var buf: [256]u8 = undefined;
    try t.expectEqualStrings("Segoe UI", (try get(&f, .family, &buf)).?);
    try t.expectEqualStrings("Regular", (try get(&f, .subfamily, &buf)).?);
    const yahei = try sfnt.loadSystemFontForTest("msyh.ttc");
    defer t.allocator.free(yahei);
    const y0 = try sfnt.Font.init(yahei, 0);
    try t.expectEqualStrings("Microsoft YaHei", (try get(&y0, .family, &buf)).?);
    const y1 = try sfnt.Font.init(yahei, 1);
    try t.expectEqualStrings("Microsoft YaHei UI", (try get(&y1, .family, &buf)).?);
}
