//! Windows 文件关联与选择器筛选器。常见类型采用标准映射，其他类型向系统查询。
const std = @import("std");
const win = @import("win32.zig");
const Allocator = std.mem.Allocator;
const classes: win.HKEY = @ptrFromInt(0xffffffff80000000);
const known = [_]struct { mime: []const u8, extensions: []const u8 }{
    .{ .mime = "image/jpeg", .extensions = ".jpg .jpeg .jfif" }, .{ .mime = "image/png", .extensions = ".png" },
    .{ .mime = "image/gif", .extensions = ".gif" },              .{ .mime = "image/webp", .extensions = ".webp" },
    .{ .mime = "image/svg+xml", .extensions = ".svg" },          .{ .mime = "image/avif", .extensions = ".avif" },
    .{ .mime = "image/bmp", .extensions = ".bmp" },              .{ .mime = "image/tiff", .extensions = ".tif .tiff" },
    .{ .mime = "text/csv", .extensions = ".csv" },               .{ .mime = "text/plain", .extensions = ".txt .log" },
    .{ .mime = "text/html", .extensions = ".html .htm" },        .{ .mime = "text/css", .extensions = ".css" },
    .{ .mime = "application/json", .extensions = ".json" },      .{ .mime = "application/pdf", .extensions = ".pdf" },
    .{ .mime = "application/zip", .extensions = ".zip" },        .{ .mime = "application/xml", .extensions = ".xml" },
    .{ .mime = "audio/mpeg", .extensions = ".mp3" },             .{ .mime = "audio/wav", .extensions = ".wav" },
    .{ .mime = "video/mp4", .extensions = ".mp4" },              .{ .mime = "video/webm", .extensions = ".webm" },
};

fn registryString(arena: Allocator, key: []const u8, comptime field: []const u8) !?[]const u8 {
    const wide = std.unicode.wtf8ToWtf16LeAllocZ(arena, key) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    var buf: [256]u16 = undefined;
    var bytes: u32 = @sizeOf(@TypeOf(buf));
    if (win.RegGetValueW(classes, wide.ptr, std.unicode.utf8ToUtf16LeStringLiteral(field), 2, null, &buf, &bytes) != 0 or bytes < 2 or bytes > @sizeOf(@TypeOf(buf))) return null;
    return try std.unicode.wtf16LeToWtf8Alloc(arena, std.mem.sliceTo(buf[0 .. bytes / 2], 0));
}

pub fn mimeOf(arena: Allocator, extension: []const u8) ![]const u8 {
    if (extension.len == 0) return "";
    for (known) |k| {
        var exts = std.mem.tokenizeScalar(u8, k.extensions, ' ');
        while (exts.next()) |ext| if (std.ascii.eqlIgnoreCase(ext, extension)) return k.mime;
    }
    return (try registryString(arena, extension, "Content Type")) orelse "";
}

extern "kernel32" fn CompareStringOrdinal([*]const u16, i32, [*]const u16, i32, win.BOOL) callconv(.winapi) i32;

/// 常见后缀直接比较字节，含非 ASCII 字母的后缀按 Windows 文件名的大小写规则匹配。
pub fn matchesExtension(name: []const u8, rule: []const u8) bool {
    if (std.ascii.endsWithIgnoreCase(name, rule)) return true;
    const start = std.mem.findScalar(u8, name, '.') orelse return false;
    const suffix = name[start..];
    for (suffix) |b| {
        if (b >= 128) break;
    } else return false;
    var name_w: [256]u16 = undefined;
    var rule_w: [256]u16 = undefined;
    const n = std.unicode.calcWtf16LeLen(suffix) catch return false;
    const r = std.unicode.calcWtf16LeLen(rule) catch return false;
    if (r > n or n > name_w.len) return false;
    _ = std.unicode.wtf8ToWtf16Le(&name_w, suffix) catch return false;
    _ = std.unicode.wtf8ToWtf16Le(&rule_w, rule) catch return false;
    return CompareStringOrdinal(name_w[n - r ..].ptr, @intCast(r), &rule_w, @intCast(r), 1) == 2;
}

/// Zig 的 Windows 枚举把重解析点统一报为链接。普通文件链接及云文件保留原路径，目录链接由遍历方区分显式选择与嵌套入口。
pub fn entryKind(a: Allocator, path: []const u8, kind: std.Io.File.Kind) !std.Io.File.Kind {
    if (kind != .sym_link and kind != .unknown) return kind;
    const w = std.unicode.wtf8ToWtf16LeAllocZ(a, path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .unknown,
    };
    defer a.free(w);
    const attr = win.GetFileAttributesW(w.ptr);
    if (attr == win.INVALID_FILE_ATTRIBUTES or attr & 0x400 == 0) return .unknown;
    return if (attr & win.FILE_ATTRIBUTE_DIRECTORY != 0) .sym_link else .file;
}

pub fn matchesMime(rule: []const u8, mime: []const u8) bool {
    if (mime.len == 0) return false;
    return if (std.mem.endsWith(u8, rule, "/*")) std.ascii.startsWithIgnoreCase(mime, rule[0 .. rule.len - 1]) else std.ascii.eqlIgnoreCase(mime, rule);
}

fn addPattern(out: *std.ArrayList(u8), a: Allocator, ext: []const u8) !void {
    if (ext.len < 2 or ext[0] != '.' or std.mem.findAny(u8, ext, "*?/\\;:\x00") != null) return;
    var it = std.mem.splitScalar(u8, out.items, ';');
    while (it.next()) |p| if (p.len > 1 and std.ascii.eqlIgnoreCase(p[1..], ext)) return;
    if (out.items.len != 0) try out.append(a, ';');
    try out.append(a, '*');
    try out.appendSlice(a, ext);
}

/// 生成 Common Item Dialog 的分号通配符。用户仍可选“所有文件”，结果照常校验。
pub fn pickerPattern(arena: Allocator, accept: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var rules = std.mem.tokenizeScalar(u8, accept, ',');
    while (rules.next()) |raw| {
        const rule = std.mem.trim(u8, raw, " \r\n\t");
        if (rule.len == 0) continue;
        if (rule[0] == '.') {
            try addPattern(&out, arena, rule);
            continue;
        }
        var found = false;
        for (known) |k| if (matchesMime(rule, k.mime)) {
            found = true;
            var exts = std.mem.tokenizeScalar(u8, k.extensions, ' ');
            while (exts.next()) |ext| try addPattern(&out, arena, ext);
        };
        if (!found and std.mem.findScalar(u8, rule, '/') != null and std.mem.findAny(u8, rule, "\\*\x00") == null) {
            const key = try arena.print("MIME\\Database\\Content Type\\{s}", .{rule});
            if (try registryString(arena, key, "Extension")) |ext| try addPattern(&out, arena, ext);
        }
    }
    return out.items;
}

test "文件类型：选择器合并扩展名及 MIME 的通配符，去重且支持多段后缀" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("*.csv;*.tar.gz;*.png", try pickerPattern(arena.allocator(), ".csv, TEXT/CSV, .tar.gz, image/png"));
    try std.testing.expect(matchesMime("IMAGE/*", try mimeOf(arena.allocator(), ".PNG")));
}
