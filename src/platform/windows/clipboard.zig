//! 剪贴板：只处理文字（CF_UNICODETEXT）。换行对外统一是 `\n`，放进剪贴板时换成 `\r\n`。
//! 移植自 world_engine `platform/windows/clipboard.rs`。
//!
//! 所有者必须是一个窗口（可以是别的线程建的）：OpenClipboard(null) 时 EmptyClipboard 把所有者清空，之后 SetClipboardData 必失败。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");

/// 别的程序正占着剪贴板时 OpenClipboard 会失败，隔一会儿再试几次
fn open(owner: ?win.HWND) root.ClipboardError!void {
    var tries: u32 = 0;
    while (win.OpenClipboard(owner) == 0) : (tries += 1) {
        if (tries == 5) return error.ClipboardUnavailable;
        win.Sleep(2);
    }
}

/// 读剪贴板里的文字（UTF-8，换行统一成 `\n`），调用方释放
pub fn get(gpa: std.mem.Allocator, owner: ?win.HWND) root.ClipboardError![]u8 {
    try open(owner);
    defer _ = win.CloseClipboard();
    const data = win.GetClipboardData(win.CF_UNICODETEXT) orelse return error.ClipboardEmpty;
    const ptr: [*:0]const u16 = @ptrCast(@alignCast(win.GlobalLock(data) orelse return error.ClipboardUnavailable));
    defer _ = win.GlobalUnlock(data);
    return fromClipboardText(gpa, std.mem.span(ptr));
}

/// 剪贴板里的 UTF-16 → UTF-8，`\r\n` 换成 `\n`；内容可能不是合法的 UTF-16（落单的代理），换成 U+FFFD
pub fn fromClipboardText(gpa: std.mem.Allocator, units: []const u16) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, units.len);
    var i: usize = 0;
    while (i < units.len) {
        var cp: u21 = units[i];
        i += 1;
        if (std.unicode.utf16IsHighSurrogate(units[i - 1]) and i < units.len and std.unicode.utf16IsLowSurrogate(units[i])) {
            cp = 0x10000 + ((cp - 0xD800) << 10) + (units[i] - 0xDC00);
            i += 1;
        } else if (cp >= 0xD800 and cp < 0xE000) {
            cp = 0xFFFD;
        }
        if (cp == '\r' and i < units.len and units[i] == '\n') continue;
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &buf) catch unreachable; // 安全：落单的代理上面已经换成 U+FFFD
        try out.appendSlice(gpa, buf[0..n]);
    }
    return out.toOwnedSlice(gpa);
}

/// 把文字放进剪贴板（`\n` 换成 `\r\n`）
pub fn set(gpa: std.mem.Allocator, owner: ?win.HWND, text: []const u8) root.ClipboardError!void {
    const utf16 = try toClipboardText(gpa, text);
    defer gpa.free(utf16);
    try open(owner);
    defer _ = win.CloseClipboard();
    _ = win.EmptyClipboard();
    // 连结尾的 0 一起拷
    const units = utf16.ptr[0 .. utf16.len + 1];
    const mem = win.GlobalAlloc(win.GMEM_MOVEABLE, units.len * 2) orelse return error.OutOfMemory;
    const dst: [*]u16 = @ptrCast(@alignCast(win.GlobalLock(mem) orelse {
        _ = win.GlobalFree(mem);
        return error.ClipboardUnavailable;
    }));
    @memcpy(dst[0..units.len], units);
    _ = win.GlobalUnlock(mem);
    // 成功后内存归系统，失败时自己释放
    if (win.SetClipboardData(win.CF_UNICODETEXT, mem) == null) {
        _ = win.GlobalFree(mem);
        return error.ClipboardUnavailable;
    }
}

/// UTF-8 → 以 0 结尾的 UTF-16，`\n` 换成 `\r\n`（已经是 `\r\n` 的不重复加）
fn toClipboardText(gpa: std.mem.Allocator, text: []const u8) error{ OutOfMemory, InvalidUtf8 }![:0]u16 {
    var utf16: std.ArrayList(u16) = .empty;
    errdefer utf16.deinit(gpa);
    try utf16.ensureTotalCapacity(gpa, text.len + 1);
    var prev: u21 = 0;
    const view = std.unicode.Utf8View.init(text) catch return error.InvalidUtf8;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp == '\n' and prev != '\r') try utf16.append(gpa, '\r');
        prev = cp;
        if (cp < 0x10000) {
            try utf16.append(gpa, @intCast(cp));
        } else {
            const v = cp - 0x10000;
            try utf16.appendSlice(gpa, &.{ @intCast(0xD800 + (v >> 10)), @intCast(0xDC00 + (v & 0x3FF)) });
        }
    }
    return utf16.toOwnedSliceSentinel(gpa, 0);
}

// 不碰真的剪贴板（会冲掉用户复制的东西）；读写系统剪贴板在 window-log 演示里手动验收
test "剪贴板文字：换行来回转换、代理对、落单代理换成 U+FFFD" {
    const gpa = std.testing.allocator;
    const w = try toClipboardText(gpa, "a\n中\r\n😀");
    defer gpa.free(w);
    try std.testing.expectEqualSlices(u16, &.{ 'a', '\r', '\n', 0x4E2D, '\r', '\n', 0xD83D, 0xDE00 }, w);
    const back = try fromClipboardText(gpa, w);
    defer gpa.free(back);
    try std.testing.expectEqualStrings("a\n中\n😀", back);
    const broken = try fromClipboardText(gpa, &.{ 'x', 0xD83D, 'y', 0xDE00, '\r' });
    defer gpa.free(broken);
    try std.testing.expectEqualStrings("x\u{FFFD}y\u{FFFD}\r", broken);
    try std.testing.expectError(error.InvalidUtf8, toClipboardText(gpa, "\xff"));
}
