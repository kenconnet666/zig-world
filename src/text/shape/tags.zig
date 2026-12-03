//! 四字节标签（OpenType 的脚本、语言、特性、可变轴都是它）：大端拼成 u32，比较、查表都按这个整数。
const std = @import("std");

pub const Tag = u32;

pub fn tag(comptime s: *const [4]u8) Tag {
    return std.mem.readInt(u32, s, .big);
}

/// 从字符串读标签：不足 4 个字符的用空格补（同 HarfBuzz 的 hb_tag_from_string），多出来的忽略；空串返回 null
pub fn parse(s: []const u8) ?Tag {
    if (s.len == 0) return null;
    var b: [4]u8 = @splat(' ');
    for (s[0..@min(s.len, 4)], 0..) |c, i| b[i] = c;
    return std.mem.readInt(u32, &b, .big);
}

/// 脚本名（ISO 15924，大小写不计）→ 脚本标签：首字母大写、其余小写，几个变体代码归到主脚本（同 hb_script_from_string）；不是四个字母返回 null
pub fn script(s: []const u8) ?Tag {
    if (s.len < 4) return null;
    var b: [4]u8 = undefined;
    for (s[0..4], &b, 0..) |c, *o, i| {
        if (!std.ascii.isAlphabetic(c)) return null;
        o.* = if (i == 0) std.ascii.toUpper(c) else std.ascii.toLower(c);
    }
    const t = std.mem.readInt(u32, &b, .big);
    return switch (t) {
        tag("Qaai") => tag("Zinh"),
        tag("Qaac") => tag("Copt"),
        tag("Cyrs") => tag("Cyrl"),
        tag("Latf"), tag("Latg") => tag("Latn"),
        tag("Syre"), tag("Syrj"), tag("Syrn") => tag("Syrc"),
        else => t,
    };
}

/// 运行时的四个字节 → 标签（tag 要求编译期已知）
pub fn fromBytes(s: *const [4]u8) Tag {
    return std.mem.readInt(u32, s, .big);
}

pub fn bytes(t: Tag) [4]u8 {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, t, .big);
    return b;
}

test "标签：拼成大端整数、短的补空格" {
    try std.testing.expectEqual(tag("liga"), parse("liga").?);
    try std.testing.expectEqual(tag("cv1 "), parse("cv1").?);
    try std.testing.expectEqual(null, parse(""));
    try std.testing.expectEqualStrings("kern", &bytes(tag("kern")));
    try std.testing.expectEqual(tag("Arab"), script("arab").?);
    try std.testing.expectEqual(tag("Latn"), script("LATF").?);
    try std.testing.expectEqual(null, script("ab"));
}
