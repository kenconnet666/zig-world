//! 系统字体列表：注册表 HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts（值是 %WINDIR%\Fonts 下的文件名）
//! 和 HKCU 同名键（用户自己装的，值是完整路径）。名字是注册表里的原样（"Microsoft YaHei & Microsoft YaHei UI (TrueType)"），
//! 文字层按文件名找回退链里的字体，按名字给字体选择器用。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");

const key_path = std.unicode.utf8ToUtf16LeStringLiteral("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Fonts");

pub fn systemFonts(gpa: std.mem.Allocator) error{OutOfMemory}!root.FontList {
    var list: root.FontList = .{ .arena = .init(gpa) };
    errdefer list.deinit();
    const a = list.arena.allocator();
    var items: std.ArrayList(root.SystemFont) = .empty;
    // %WINDIR%\Fonts
    var windir_w: [260]u16 = undefined;
    const n = win.GetWindowsDirectoryW(&windir_w, windir_w.len);
    var fonts_dir: []const u8 = "C:\\Windows\\Fonts";
    if (n > 0 and n < windir_w.len) {
        const windir = std.unicode.utf16LeToUtf8Alloc(a, windir_w[0..n]) catch return error.OutOfMemory;
        fonts_dir = try std.fmt.allocPrint(a, "{s}\\Fonts", .{windir});
    }
    try collect(a, &items, win.HKEY_LOCAL_MACHINE, fonts_dir);
    try collect(a, &items, win.HKEY_CURRENT_USER, fonts_dir);
    list.items = items.items;
    return list;
}

fn collect(a: std.mem.Allocator, items: *std.ArrayList(root.SystemFont), hive: win.HKEY, fonts_dir: []const u8) error{OutOfMemory}!void {
    var key: ?win.HKEY = null;
    if (win.RegOpenKeyExW(hive, key_path, 0, win.KEY_READ, &key) != 0) return;
    defer _ = win.RegCloseKey(key.?);
    var i: u32 = 0;
    while (true) : (i += 1) {
        var name: [512]u16 = undefined;
        var name_len: u32 = name.len;
        var data: [1024]u16 = undefined;
        var data_bytes: u32 = @sizeOf(@TypeOf(data));
        var kind: u32 = 0;
        const r = win.RegEnumValueW(key.?, i, &name, &name_len, null, &kind, @ptrCast(&data), &data_bytes);
        if (r == win.ERROR_NO_MORE_ITEMS) break;
        if (r != 0 or (kind != win.REG_SZ and kind != win.REG_EXPAND_SZ)) continue;
        var units = data[0 .. data_bytes / 2];
        while (units.len > 0 and units[units.len - 1] == 0) units = units[0 .. units.len - 1];
        if (units.len == 0) continue;
        const value = std.unicode.wtf16LeToWtf8Alloc(a, units) catch return error.OutOfMemory;
        // 只有文件名的在系统字体目录下
        const path = if (std.mem.indexOfAny(u8, value, "\\/:") == null) try std.fmt.allocPrint(a, "{s}\\{s}", .{ fonts_dir, value }) else value;
        try items.append(a, .{ .name = std.unicode.wtf16LeToWtf8Alloc(a, name[0..name_len]) catch return error.OutOfMemory, .path = path });
    }
}

test "系统字体：列表里有微软雅黑和 Segoe UI，路径是完整的" {
    var list = try systemFonts(std.testing.allocator);
    defer list.deinit();
    try std.testing.expect(list.items.len > 50);
    const yahei = list.find("msyh.ttc") orelse return error.TestExpectedYaHei;
    try std.testing.expect(std.mem.indexOf(u8, yahei.name, "Microsoft YaHei") != null);
    try std.testing.expect(std.mem.endsWith(u8, yahei.path, "\\Fonts\\msyh.ttc"));
    try std.testing.expect(list.find("SEGOEUI.TTF") != null); // 文件名不分大小写
    try std.testing.expectEqual(null, list.find("no-such-font.ttf"));
}
