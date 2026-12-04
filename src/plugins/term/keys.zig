//! 按键名 → 终端收到的字节（和真终端发的一样；同 Rust 版 mat 的 shell/term/keys.rs）。
//!
//! 写法：`Enter`、`Tab`、`Esc`、`Backspace`、`Space`、`Up`/`Down`/`Left`/`Right`、`Home`/`End`、`PageUp`/`PageDown`、
//! `Insert`/`Delete`、`F1`–`F12`，组合键 `Ctrl+C`、`Alt+X`、`Shift+Tab`；单个字符原样。大小写不敏感。
//! 程序开了“应用光标模式”（全屏程序常开）时方向键和 Home/End 发 `ESC O x` 而不是 `ESC [ x`。
const std = @import("std");
const Allocator = std.mem.Allocator;

const named = std.StaticStringMap([]const u8).initComptime(.{
    .{ "enter", "\r" },      .{ "return", "\r" },      .{ "tab", "\t" },         .{ "shift+tab", "\x1b[Z" },
    .{ "backtab", "\x1b[Z" }, .{ "esc", "\x1b" },       .{ "escape", "\x1b" },    .{ "backspace", "\x7f" },
    .{ "bs", "\x7f" },       .{ "space", " " },        .{ "pageup", "\x1b[5~" }, .{ "pgup", "\x1b[5~" },
    .{ "pagedown", "\x1b[6~" }, .{ "pgdn", "\x1b[6~" }, .{ "insert", "\x1b[2~" }, .{ "ins", "\x1b[2~" },
    .{ "delete", "\x1b[3~" }, .{ "del", "\x1b[3~" },    .{ "f1", "\x1bOP" },      .{ "f2", "\x1bOQ" },
    .{ "f3", "\x1bOR" },     .{ "f4", "\x1bOS" },      .{ "f5", "\x1b[15~" },    .{ "f6", "\x1b[17~" },
    .{ "f7", "\x1b[18~" },   .{ "f8", "\x1b[19~" },    .{ "f9", "\x1b[20~" },    .{ "f10", "\x1b[21~" },
    .{ "f11", "\x1b[23~" },  .{ "f12", "\x1b[24~" },
});

/// 方向键和 Home / End 的最后一个字母
const cursor_keys = std.StaticStringMap(u8).initComptime(.{
    .{ "up", 'A' }, .{ "down", 'B' }, .{ "right", 'C' }, .{ "left", 'D' }, .{ "home", 'H' }, .{ "end", 'F' },
});

pub const Error = error{UnknownKey} || Allocator.Error;

/// 一个按键的字节（在 a 里）
pub fn bytes(a: Allocator, key: []const u8, app_cursor: bool) Error![]const u8 {
    const k = std.mem.trim(u8, key, " ");
    const lower = try std.ascii.allocLowerString(a, k);
    if (std.mem.startsWith(u8, lower, "ctrl+")) return ctrl(lower[5..]) orelse error.UnknownKey;
    if (std.mem.startsWith(u8, lower, "alt+")) {
        // Alt+键：先发 ESC 再发这个键
        const rest = k[4..];
        const inner = if (rest.len == 1) rest else try bytes(a, rest, app_cursor);
        return std.mem.concat(a, u8, &.{ "\x1b", inner });
    }
    if (cursor_keys.get(lower)) |c| return a.dupe(u8, &.{ 0x1b, if (app_cursor) 'O' else '[', c });
    if (named.get(lower)) |s| return s;
    // 单个字符（可以是多字节的 UTF-8）：原样
    if ((std.unicode.utf8CountCodepoints(k) catch 0) == 1) return k;
    return error.UnknownKey;
}

/// Ctrl+字母 → 1–26；还有几个常用的符号
fn ctrl(rest: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, rest, "space")) return "\x00";
    if (rest.len != 1) return null;
    const table = "\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f";
    const c = rest[0];
    const code: u8 = switch (c) {
        'a'...'z' => c - 'a' + 1,
        '@' => 0,
        '[' => 0x1b,
        '\\' => 0x1c,
        ']' => 0x1d,
        '^' => 0x1e,
        '_' => 0x1f,
        else => return null,
    };
    return table[code .. code + 1];
}

/// 要输入的文字：换行写成回车（终端里按 Enter 发的是 \r）
pub fn text(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    const crlf = try std.mem.replaceOwned(u8, a, s, "\r\n", "\n");
    std.mem.replaceScalar(u8, crlf, '\n', '\r');
    return crlf;
}

test "按键：命名键、组合键、应用光标模式、单个字符、不认识的" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("\r", try bytes(a, "Enter", false));
    try t.expectEqualStrings("\x03", try bytes(a, "ctrl+c", false));
    try t.expectEqualStrings("\x1b[A", try bytes(a, "Up", false));
    try t.expectEqualStrings("\x1bOA", try bytes(a, "Up", true));
    try t.expectEqualStrings("\x1bx", try bytes(a, "Alt+x", false));
    try t.expectEqualStrings("\x1b\x1b[D", try bytes(a, "Alt+Left", false));
    try t.expectEqualStrings("y", try bytes(a, "y", false));
    try t.expectEqualStrings("是", try bytes(a, "是", false));
    try t.expectError(error.UnknownKey, bytes(a, "Hyper+Q", false));
    try t.expectEqualStrings("a\rb\r", try text(a, "a\nb\r\n"));
}
