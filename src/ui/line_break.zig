//! 换行机会（简单版，等整形和 UAX #14 一起换成完整的）：中日韩字符前后都能断、空格后面能断；
//! 禁则同浏览器的 line-break: normal：句号、逗号、右括号这类不放行首，左括号、左引号不放行尾。
//! 行内排版用（独立的文字节点已由整形后端按 UAX #14 换行）。行内盒子（行内的 Kbd、Badge）按 U+FFFC 算：前后都能断（同中日韩字符）。

/// 单行截断时把显式换行显示为间隔。节点本身保留原文，普通无换行的标签直接借用切片。
pub fn singleLine(a: @import("std").mem.Allocator, text: []const u8) ![]const u8 {
    const std = @import("std");
    const first = std.mem.findAny(u8, text, "\r\n") orelse return text;
    const out = try a.alloc(u8, text.len - std.mem.count(u8, text[first..], "\r\n"));
    @memcpy(out[0..first], text[0..first]);
    var written = first;
    var i = first;
    while (i < text.len) : (i += 1) {
        out[written] = switch (text[i]) {
            '\r', '\n' => ' ',
            else => text[i],
        };
        written += 1;
        if (text[i] == '\r' and i + 1 < text.len and text[i + 1] == '\n') i += 1;
    }
    return out[0..written];
}

/// 行内盒子在折行时当成的码点
pub const object: u21 = 0xFFFC;

/// prev 和 cp 之间能不能换行
pub fn canBreak(prev: u21, cp: u21) bool {
    if (noLineEnd(prev) or noLineStart(cp)) return false;
    return prev == ' ' or breaksAround(prev) or breaksAround(cp);
}

/// 前后都能断的：中日韩字符、行内盒子
fn breaksAround(cp: u21) bool {
    return cp == object or isCjk(cp);
}

pub fn noLineStart(cp: u21) bool {
    return switch (cp) {
        0x3001, 0x3002, 0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B, 0xFF01, 0xFF1F, 0xFF09, 0x300D, 0x300F, 0x3011, 0x300B, 0x3009, 0x3015, 0x3017, 0xFF3D, 0xFF5D, 0x201D, 0x2019, 0x2026, 0x2014, 0x30FC, 0x3005, 0xFF05 => true,
        else => false,
    };
}

pub fn noLineEnd(cp: u21) bool {
    return switch (cp) {
        0xFF08, 0x300C, 0x300E, 0x3010, 0x300A, 0x3008, 0x3014, 0x3016, 0xFF3B, 0xFF5B, 0x201C, 0x2018 => true,
        else => false,
    };
}

pub fn isCjk(cp: u21) bool {
    return (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xAC00 and cp <= 0xD7AF) or (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFF00 and cp <= 0xFFEF) or (cp >= 0x20000 and cp <= 0x3FFFF);
}

test "换行机会：中文之间、空格后能断；句号不放行首、左引号不放行尾；行内盒子前后能断" {
    const std = @import("std");
    try std.testing.expect(canBreak('中', '文'));
    try std.testing.expect(canBreak(' ', 'a'));
    try std.testing.expect(!canBreak('a', 'b'));
    try std.testing.expect(!canBreak('字', 0x3002));
    try std.testing.expect(!canBreak(0x201C, '字'));
    try std.testing.expect(canBreak('a', object));
    try std.testing.expect(canBreak(object, 'a'));
    try std.testing.expect(!canBreak(object, 0xFF0C));
}
