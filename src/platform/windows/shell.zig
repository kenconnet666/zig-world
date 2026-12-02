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
    const colon = std.mem.findScalar(u8, url, ':') orelse return false;
    const scheme = url[0..colon];
    const rest = url[colon + 1 ..];
    if (std.ascii.eqlIgnoreCase(scheme, "http") or std.ascii.eqlIgnoreCase(scheme, "https")) {
        if (!std.mem.startsWith(u8, rest, "//")) return false;
        const host_end = std.mem.findAny(u8, rest[2..], "/?#") orelse (rest.len - 2);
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
        const bad = s.len == 1 and (s[0] < 0x20 or std.mem.findScalar(u8, "<>:\"/\\|?*", s[0]) != null);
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
    const first = std.mem.trimEnd(u8, leaf[0 .. std.mem.findScalar(u8, leaf, '.') orelse leaf.len], " ");
    const reserved = for ([_][]const u8{ "CON", "NUL", "PRN", "AUX", "CONIN$", "CONOUT$" }) |r| {
        if (std.ascii.eqlIgnoreCase(first, r)) break true;
    } else for ([_][]const u8{ "COM", "LPT" }) |prefix| {
        if (first.len > 3 and std.ascii.eqlIgnoreCase(first[0..3], prefix)) {
            const tail = first[3..];
            if ((tail.len == 1 and tail[0] >= '1' and tail[0] <= '9') or std.mem.eql(u8, tail, "¹") or std.mem.eql(u8, tail, "²") or std.mem.eql(u8, tail, "³")) break true;
        }
    } else false;
    return std.mem.print(buf, "{s}{s}.{s}", .{ if (reserved) "_" else "", leaf, extension });
}

pub const SaveResult = DialogResult;
pub const DialogResult = union(enum) {
    chosen: []u8,
    cancelled,
    failed,
};

/// 弹"另存为"（模态，阻塞到用户选完）；chosen 的路径（UTF-8）调用方用 gpa 释放
pub fn chooseSavePath(gpa: std.mem.Allocator, owner: win.HWND, stem: []const u8, extension: []const u8) DialogResult {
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
    const filter_utf8 = gpa.print("{s} 文件 (*.{s})\x00*.{s}\x00", .{ std.ascii.upperString(&upper_buf, extension), extension, extension }) catch return .failed;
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
    const end = std.mem.findScalar(u16, file, 0) orelse return .failed;
    return .{ .chosen = std.unicode.wtf16LeToWtf8Alloc(gpa, file[0..end]) catch return .failed };
}

// Common Item Dialog 的接口槽位按本机 Windows SDK 的 ShObjIdl_core.h，窗口线程已经初始化 STA。
const OpenDialog = win.IUnknownHeader(OpenVtbl);
const ShellArray = win.IUnknownHeader(ArrayVtbl);
const ShellItem = win.IUnknownHeader(ItemVtbl);
const Slot = *const anyopaque;
const Filter = extern struct { name: [*:0]const u16, spec: [*:0]const u16 };
const OpenVtbl = extern struct {
    unknown: [2]Slot,
    release: *const fn (*OpenDialog) callconv(.winapi) u32,
    show: *const fn (*OpenDialog, win.HWND) callconv(.winapi) win.HRESULT,
    set_file_types: *const fn (*OpenDialog, u32, [*]const Filter) callconv(.winapi) win.HRESULT,
    index_and_advise: [4]Slot,
    set_options: *const fn (*OpenDialog, u32) callconv(.winapi) win.HRESULT,
    get_options: *const fn (*OpenDialog, *u32) callconv(.winapi) win.HRESULT,
    folder_and_name: [6]Slot,
    set_title: *const fn (*OpenDialog, [*:0]const u16) callconv(.winapi) win.HRESULT,
    other_dialog_methods: [9]Slot,
    get_results: *const fn (*OpenDialog, **ShellArray) callconv(.winapi) win.HRESULT,
};
const ArrayVtbl = extern struct {
    unknown: [2]Slot,
    release: *const fn (*ShellArray) callconv(.winapi) u32,
    properties: [4]Slot,
    count: *const fn (*ShellArray, *u32) callconv(.winapi) win.HRESULT,
    at: *const fn (*ShellArray, u32, **ShellItem) callconv(.winapi) win.HRESULT,
};
const ItemVtbl = extern struct {
    unknown: [2]Slot,
    release: *const fn (*ShellItem) callconv(.winapi) u32,
    bind_and_parent: [2]Slot,
    display_name: *const fn (*ShellItem, u32, *[*:0]u16) callconv(.winapi) win.HRESULT,
};
extern "ole32" fn CoCreateInstance(*const win.GUID, ?*anyopaque, u32, *const win.GUID, **OpenDialog) callconv(.winapi) win.HRESULT;
extern "ole32" fn CoTaskMemFree(?*anyopaque) callconv(.winapi) void;
const clsid_open: win.GUID = .{ .Data1 = 0xdc1c5a9c, .Data2 = 0xe88a, .Data3 = 0x4dde, .Data4 = .{ 0xa5, 0xa1, 0x60, 0xf8, 0x2a, 0x20, 0xae, 0xf7 } };
const iid_open: win.GUID = .{ .Data1 = 0xd57c7288, .Data2 = 0xd4ad, .Data3 = 0x4768, .Data4 = .{ 0xbe, 0x02, 0x9d, 0x96, 0x95, 0x32, 0xd9, 0x60 } };

/// 系统选择器支持多选文件及选目录，选中项来自 Shell 的文件系统路径。和 OLE 一样用换行分隔 WTF-8 路径。
pub fn chooseOpenPaths(gpa: std.mem.Allocator, owner: win.HWND, opts: @import("../root.zig").OpenOptions) DialogResult {
    var dialog: *OpenDialog = undefined;
    if (CoCreateInstance(&clsid_open, null, 1, &iid_open, &dialog) < 0) return .failed;
    defer _ = dialog.vtbl.release(dialog);
    var flags: u32 = 0;
    if (dialog.vtbl.get_options(dialog, &flags) < 0) return .failed;
    flags |= 0x40 | 0x08 | 0x800; // 文件系统路径、保留进程工作目录、路径必须存在
    flags |= if (opts.directory) @as(u32, 0x20) else 0x1000;
    if (opts.multiple) flags |= 0x200;
    if (dialog.vtbl.set_options(dialog, flags) < 0) return .failed;
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    if (dialog.vtbl.set_title(dialog, if (opts.directory) w("选择文件夹") else w("选择文件")) < 0) return .failed;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (!opts.directory) {
        const pattern = @import("file_types.zig").pickerPattern(a, opts.accept) catch return .failed;
        if (pattern.len > 0) {
            const wide = std.unicode.wtf8ToWtf16LeAllocZ(a, pattern) catch return .failed;
            const filters = [_]Filter{ .{ .name = w("支持的文件"), .spec = wide.ptr }, .{ .name = w("所有文件"), .spec = w("*.*") } };
            if (dialog.vtbl.set_file_types(dialog, filters.len, &filters) < 0) return .failed;
        }
    }
    const hr = dialog.vtbl.show(dialog, owner);
    if (hr == @as(i32, @bitCast(@as(u32, 0x800704c7)))) return .cancelled;
    if (hr < 0) return .failed;
    var items: *ShellArray = undefined;
    if (dialog.vtbl.get_results(dialog, &items) < 0) return .failed;
    defer _ = items.vtbl.release(items);
    var count: u32 = 0;
    if (items.vtbl.count(items, &count) < 0) return .failed;
    var paths: std.ArrayList(u8) = .empty;
    defer paths.deinit(gpa);
    for (0..count) |i| {
        var item: *ShellItem = undefined;
        if (items.vtbl.at(items, @intCast(i), &item) < 0) return .failed;
        defer _ = item.vtbl.release(item);
        var name: [*:0]u16 = undefined;
        if (item.vtbl.display_name(item, 0x80058000, &name) < 0) return .failed; // SIGDN_FILESYSPATH
        defer CoTaskMemFree(name);
        if (i != 0) paths.append(gpa, '\n') catch return .failed;
        const str = std.unicode.wtf16LeToWtf8Alloc(gpa, std.mem.span(name)) catch return .failed;
        defer gpa.free(str);
        paths.appendSlice(gpa, str) catch return .failed;
    }
    return .{ .chosen = paths.toOwnedSlice(gpa) catch return .failed };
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
