//! 系统字体列表：注册表 HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts（值是 %WINDIR%\Fonts 下的文件名）
//! 和 HKCU 同名键（用户自己装的，值是完整路径）。名字是注册表里的原样（"Microsoft YaHei & Microsoft YaHei UI (TrueType)"），
//! 文字层按文件名找回退链里的字体，按名字给字体选择器用。
//! 注册表里没有的（应用包随带的共享字体，如 Windows Terminal 的 Cascadia Code：Chrome 经 DirectWrite 能用，vue-tsx-pro 的
//! 等宽字体栈排在第一）按家族名向 DirectWrite 现查（`lookupFamily`）。不一次列出 DirectWrite 的全部字体：每个都要建字体面，
//! 量过 226 个字体要 709 ms（ReleaseFast），按需查一个家族只要几毫秒。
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
        fonts_dir = try a.print("{s}\\Fonts", .{windir});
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
        const path = if (std.mem.findAny(u8, value, "\\/:") == null) try a.print("{s}\\{s}", .{ fonts_dir, value }) else value;
        try items.append(a, .{ .name = std.unicode.wtf16LeToWtf8Alloc(a, name[0..name_len]) catch return error.OutOfMemory, .path = path });
    }
}

// ───────────── DirectWrite（只取文件路径：系统字体集合 → 家族 → 字体 → 字体面 → 文件 → 本地文件加载器给路径） ─────────────

extern "dwrite" fn DWriteCreateFactory(factory_type: u32, iid: *const win.GUID, factory: *?*anyopaque) callconv(.winapi) win.HRESULT;

const IID_IDWriteFactory: win.GUID = .{ .Data1 = 0xb859ee5a, .Data2 = 0xd838, .Data3 = 0x4b5b, .Data4 = .{ 0xa2, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48 } };
const IID_IDWriteLocalFontFileLoader: win.GUID = .{ .Data1 = 0xb2d9f3ec, .Data2 = 0xc9fe, .Data3 = 0x4a11, .Data4 = .{ 0xa2, 0xec, 0xd8, 0x62, 0x08, 0xf7, 0xc0, 0xa2 } };

/// 取 COM 对象虚表里第 i 个函数（下标按 dwrite.h 里声明的顺序，含 IUnknown 的 3 个）
fn method(comptime F: type, obj: *anyopaque, i: usize) F {
    const vtbl: *const [*]const *const anyopaque = @ptrCast(@alignCast(obj));
    return @ptrCast(vtbl.*[i]);
}

fn release(obj: *anyopaque) void {
    _ = method(*const fn (*anyopaque) callconv(.winapi) u32, obj, 2)(obj);
}

const Fn = struct {
    const getSystemFontCollection = *const fn (*anyopaque, *?*anyopaque, i32) callconv(.winapi) win.HRESULT; // IDWriteFactory 3
    const getCount = *const fn (*anyopaque) callconv(.winapi) u32; // IDWriteFontCollection 3、IDWriteFontList 4
    const getItem = *const fn (*anyopaque, u32, *?*anyopaque) callconv(.winapi) win.HRESULT; // GetFontFamily 4、GetFont 5
    const createFontFace = *const fn (*anyopaque, *?*anyopaque) callconv(.winapi) win.HRESULT; // IDWriteFont 13
    const getFiles = *const fn (*anyopaque, *u32, ?[*]?*anyopaque) callconv(.winapi) win.HRESULT; // IDWriteFontFace 4
    const getReferenceKey = *const fn (*anyopaque, *?*const anyopaque, *u32) callconv(.winapi) win.HRESULT; // IDWriteFontFile 3
    const getLoader = *const fn (*anyopaque, *?*anyopaque) callconv(.winapi) win.HRESULT; // IDWriteFontFile 4
    const queryInterface = *const fn (*anyopaque, *const win.GUID, *?*anyopaque) callconv(.winapi) win.HRESULT; // IUnknown 0
    const getFilePathLength = *const fn (*anyopaque, ?*const anyopaque, u32, *u32) callconv(.winapi) win.HRESULT; // IDWriteLocalFontFileLoader 4
    const getFilePath = *const fn (*anyopaque, ?*const anyopaque, u32, [*]u16, u32) callconv(.winapi) win.HRESULT; // IDWriteLocalFontFileLoader 5
    const findFamilyName = *const fn (*anyopaque, [*:0]const u16, *u32, *i32) callconv(.winapi) win.HRESULT; // IDWriteFontCollection 5
};

/// 在 DirectWrite 的系统字体集合里按家族名（英文，如 "Cascadia Code"）找字体文件：优先文件名是 file_name 的（不分大小写），
/// 没有就取家族的第一个字体。找不到、DirectWrite 不可用时返回 null。名字和路径分配在 a 上
pub fn lookupFamily(a: std.mem.Allocator, family: []const u8, file_name: []const u8) error{OutOfMemory}!?root.SystemFont {
    var factory: ?*anyopaque = null;
    if (DWriteCreateFactory(0, &IID_IDWriteFactory, &factory) < 0 or factory == null) return null;
    defer release(factory.?);
    var collection: ?*anyopaque = null;
    if (method(Fn.getSystemFontCollection, factory.?, 3)(factory.?, &collection, 0) < 0 or collection == null) return null;
    defer release(collection.?);
    const wide = std.unicode.utf8ToUtf16LeAllocZ(a, family) catch return null;
    var index: u32 = 0;
    var exists: i32 = 0;
    if (method(Fn.findFamilyName, collection.?, 5)(collection.?, wide, &index, &exists) < 0 or exists == 0) return null;
    var fam: ?*anyopaque = null;
    if (method(Fn.getItem, collection.?, 4)(collection.?, index, &fam) < 0 or fam == null) return null;
    defer release(fam.?);
    var first: ?[]const u8 = null;
    const fonts = method(Fn.getCount, fam.?, 4)(fam.?);
    for (0..fonts) |k| {
        var font: ?*anyopaque = null;
        if (method(Fn.getItem, fam.?, 5)(fam.?, @intCast(k), &font) < 0 or font == null) continue;
        defer release(font.?);
        const path = (try fontPath(a, font.?)) orelse continue;
        if (std.ascii.eqlIgnoreCase(std.Io.Dir.path.basename(path), file_name)) return .{ .name = try a.dupe(u8, family), .path = path };
        if (first == null) first = path;
    }
    return if (first) |p| .{ .name = try a.dupe(u8, family), .path = p } else null;
}
/// 字体的第一个文件的完整路径（不是本地文件的返回 null）
fn fontPath(a: std.mem.Allocator, font: *anyopaque) error{OutOfMemory}!?[]const u8 {
    var face: ?*anyopaque = null;
    if (method(Fn.createFontFace, font, 13)(font, &face) < 0 or face == null) return null;
    defer release(face.?);
    var n: u32 = 1;
    var files: [1]?*anyopaque = .{null};
    if (method(Fn.getFiles, face.?, 4)(face.?, &n, &files) < 0 or files[0] == null) return null;
    const file = files[0].?;
    defer release(file);
    var key: ?*const anyopaque = null;
    var key_size: u32 = 0;
    if (method(Fn.getReferenceKey, file, 3)(file, &key, &key_size) < 0) return null;
    var loader: ?*anyopaque = null;
    if (method(Fn.getLoader, file, 4)(file, &loader) < 0 or loader == null) return null;
    defer release(loader.?);
    var local: ?*anyopaque = null;
    if (method(Fn.queryInterface, loader.?, 0)(loader.?, &IID_IDWriteLocalFontFileLoader, &local) < 0 or local == null) return null;
    defer release(local.?);
    var len: u32 = 0;
    if (method(Fn.getFilePathLength, local.?, 4)(local.?, key, key_size, &len) < 0) return null;
    const buf = try a.alloc(u16, len + 1);
    if (method(Fn.getFilePath, local.?, 5)(local.?, key, key_size, buf.ptr, len + 1) < 0) return null;
    return std.unicode.wtf16LeToWtf8Alloc(a, buf[0..len]) catch return error.OutOfMemory;
}

test "系统字体：列表里有微软雅黑和 Segoe UI，路径是完整的" {
    var list = try systemFonts(std.testing.allocator);
    defer list.deinit();
    try std.testing.expect(list.items.len > 50);
    const yahei = list.find("msyh.ttc") orelse return error.TestExpectedYaHei;
    try std.testing.expect(std.mem.find(u8, yahei.name, "Microsoft YaHei") != null);
    try std.testing.expect(std.mem.endsWith(u8, yahei.path, "\\Fonts\\msyh.ttc"));
    try std.testing.expect(list.find("SEGOEUI.TTF") != null); // 文件名不分大小写
    // 应用包随带的共享字体（这台机器装了 Windows Terminal）：注册表里没有，按家族名向 DirectWrite 查得到
    try std.testing.expect(list.find("CascadiaCode.ttf") == null);
    const cascadia = (try list.findFamily("Cascadia Code", "CascadiaCode.ttf")).?;
    try std.testing.expect(std.ascii.endsWithIgnoreCase(cascadia.path, "CascadiaCode.ttf"));
    try std.testing.expect(try list.findFamily("No Such Family", "x.ttf") == null);
    try std.testing.expectEqual(null, list.find("no-such-font.ttf"));
}
