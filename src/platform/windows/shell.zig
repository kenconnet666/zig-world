//! 外壳：用系统浏览器 / 邮件程序打开链接，系统的"另存为"对话框。都在窗口线程里调（窗口线程开着 OLE 的单线程套间、一直在泵消息）。
//! 移植自 world_engine `platform/windows/external.rs`、`save.rs`。
//!
//! 和 Rust 版不同（自己定的）：
//! - 打开链接不另开线程：ShellExecuteEx 不带 SEE_MASK_NOASYNC，在泵消息的窗口线程里调用很快返回；
//! - 保存对话框只选路径、用事件交回，写文件是引擎的事（它有 io），平台层不收回调。
const std = @import("std");
const win = @import("win32.zig");

/// 只把明确的网页和邮件地址交给外壳；本地路径、`file:`、`javascript:` 之类一律拒绝（不能借链接执行程序）
pub fn validUrl(url: []const u8) bool {
    for (url) |c| if (c < 0x20 or c == 0x7F or c == ' ' or c == '"' or c == '\\') return false;
    const colon = std.mem.indexOfScalar(u8, url, ':') orelse return false;
    const scheme = url[0..colon];
    const rest = url[colon + 1 ..];
    if (std.ascii.eqlIgnoreCase(scheme, "http") or std.ascii.eqlIgnoreCase(scheme, "https")) {
        if (!std.mem.startsWith(u8, rest, "//")) return false;
        const host_end = std.mem.indexOfAny(u8, rest[2..], "/?#") orelse (rest.len - 2);
        return host_end > 0;
    }
    return std.ascii.eqlIgnoreCase(scheme, "mailto") and rest.len > 0 and rest[0] != '/';
}

/// 用默认程序打开（调用方先用 validUrl 查过）；失败返回 false（系统不显示错误框，界面自己提示）
pub fn openUrl(gpa: std.mem.Allocator, hwnd: win.HWND, url: []const u8) bool {
    const file = std.unicode.utf8ToUtf16LeAllocZ(gpa, url) catch return false;
    defer gpa.free(file);
    var info: win.SHELLEXECUTEINFOW = .{ .fMask = win.SEE_MASK_FLAG_NO_UI, .hwnd = hwnd, .lpVerb = std.unicode.utf8ToUtf16LeStringLiteral("open"), .lpFile = file.ptr, .nShow = win.SW_SHOWNORMAL };
    return win.ShellExecuteExW(&info) != 0;
}

/// 建议的文件名：去掉目录分隔符和非法字符、避开设备名（CON、NUL、COM1……），只占文件名一栏
pub fn suggestedName(buf: []u8, stem: []const u8, extension: []const u8) error{ InvalidExtension, NoSpaceLeft }![]const u8 {
    if (extension.len == 0 or extension.len > 16) return error.InvalidExtension;
    for (extension) |c| if (!std.ascii.isAlphanumeric(c)) return error.InvalidExtension;
    // 最多取 96 个字符，控制字符和 <>:"/\|?* 换成 _
    var clean: [96 * 4]u8 = undefined;
    var n: usize = 0;
    var it = (std.unicode.Utf8View.init(stem) catch std.unicode.Utf8View.initUnchecked("")).iterator();
    var count: usize = 0;
    while (it.nextCodepointSlice()) |s| : (count += 1) {
        if (count == 96) break;
        const bad = s.len == 1 and (s[0] < 0x20 or std.mem.indexOfScalar(u8, "<>:\"/\\|?*", s[0]) != null);
        if (bad) {
            clean[n] = '_';
            n += 1;
        } else {
            @memcpy(clean[n..][0..s.len], s);
            n += s.len;
        }
    }
    var leaf = std.mem.trim(u8, clean[0..n], " .");
    if (leaf.len == 0) leaf = "export";
    // 设备名看第一个点之前的部分（"NUL.chart" 也不行）
    const first = std.mem.trimEnd(u8, leaf[0 .. std.mem.indexOfScalar(u8, leaf, '.') orelse leaf.len], " ");
    const reserved = for ([_][]const u8{ "CON", "NUL", "PRN", "AUX", "CONIN$", "CONOUT$" }) |r| {
        if (std.ascii.eqlIgnoreCase(first, r)) break true;
    } else for ([_][]const u8{ "COM", "LPT" }) |prefix| {
        if (first.len > 3 and std.ascii.eqlIgnoreCase(first[0..3], prefix)) {
            const tail = first[3..];
            if ((tail.len == 1 and tail[0] >= '1' and tail[0] <= '9') or std.mem.eql(u8, tail, "¹") or std.mem.eql(u8, tail, "²") or std.mem.eql(u8, tail, "³")) break true;
        }
    } else false;
    return std.fmt.bufPrint(buf, "{s}{s}.{s}", .{ if (reserved) "_" else "", leaf, extension });
}

pub const SaveResult = union(enum) {
    chosen: []u8,
    cancelled,
    failed,
};

/// 弹"另存为"（模态，阻塞到用户选完）；chosen 的路径（UTF-8）调用方用 gpa 释放
pub fn chooseSavePath(gpa: std.mem.Allocator, owner: win.HWND, stem: []const u8, extension: []const u8) SaveResult {
    var name_buf: [512]u8 = undefined;
    const name = suggestedName(&name_buf, stem, extension) catch return .failed;
    // 文件名缓冲 32768 个宽字符（长路径的上限）
    const file = gpa.alloc(u16, 32768) catch return .failed;
    defer gpa.free(file);
    @memset(file, 0);
    _ = std.unicode.utf8ToUtf16Le(file, name) catch return .failed;
    const ext_w = std.unicode.utf8ToUtf16LeAllocZ(gpa, extension) catch return .failed;
    defer gpa.free(ext_w);
    // 过滤器："CSV 文件 (*.csv)\0*.csv\0\0"
    var upper_buf: [16]u8 = undefined;
    const filter_utf8 = std.fmt.allocPrint(gpa, "{s} 文件 (*.{s})\x00*.{s}\x00", .{ std.ascii.upperString(&upper_buf, extension), extension, extension }) catch return .failed;
    defer gpa.free(filter_utf8);
    const filter = std.unicode.utf8ToUtf16LeAllocZ(gpa, filter_utf8) catch return .failed;
    defer gpa.free(filter);
    var dialog: win.OPENFILENAMEW = .{
        .hwndOwner = owner,
        .lpstrFilter = filter.ptr,
        .nFilterIndex = 1,
        .lpstrFile = file.ptr,
        .nMaxFile = @intCast(file.len),
        .lpstrTitle = std.unicode.utf8ToUtf16LeStringLiteral("导出文件"),
        .lpstrDefExt = ext_w.ptr,
        // Explorer 风格、检查父目录、覆盖前询问、不改进程的工作目录
        .Flags = win.OFN_EXPLORER | win.OFN_PATHMUSTEXIST | win.OFN_OVERWRITEPROMPT | win.OFN_NOCHANGEDIR,
    };
    if (win.GetSaveFileNameW(&dialog) == 0) return if (win.CommDlgExtendedError() == 0) .cancelled else .failed;
    const end = std.mem.indexOfScalar(u16, file, 0) orelse return .failed;
    return .{ .chosen = std.unicode.wtf16LeToWtf8Alloc(gpa, file[0..end]) catch return .failed };
}

test "链接：只放行 http、https、mailto" {
    for ([_][]const u8{ "https://example.org/文档?x=1", "HTTP://127.0.0.1:1234", "mailto:help@example.org?subject=World%20UI" }) |u| try std.testing.expect(validUrl(u));
    for ([_][]const u8{ "", "https:///a", "https://?q", "javascript:alert(1)", "file:///C:/x", "C:\\windows\\file.exe", "foo\x00bar", "https://test/\n", "mailto:" }) |u| try std.testing.expect(!validUrl(u));
}

test "建议的文件名不带目录、不撞设备名" {
    var buf: [512]u8 = undefined;
    try std.testing.expectEqualStrings("预算_部门.csv", try suggestedName(&buf, "预算/部门", "csv"));
    try std.testing.expectEqualStrings("_NUL.chart.png", try suggestedName(&buf, "NUL.chart", "png"));
    try std.testing.expectEqualStrings("_com3.txt", try suggestedName(&buf, "com3", "txt"));
    try std.testing.expectEqualStrings("COM10.txt", try suggestedName(&buf, "COM10", "txt"));
    try std.testing.expectEqualStrings("export.png", try suggestedName(&buf, " .. ", "png"));
    try std.testing.expectError(error.InvalidExtension, suggestedName(&buf, "数据", "csv\\x"));
}
