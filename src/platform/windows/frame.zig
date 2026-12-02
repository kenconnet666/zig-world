//! 无边框窗口的非客户区（拖动区域、调整大小的边缘、最大化按钮）和显示器工作区。
//! 移植自 world_engine `platform/windows/frame.rs`、`mod.rs`（monitor_work_areas）。
//!
//! 和 Rust 版不同（自己定的）：命中测试是纯函数，窗口尺寸、边框厚度、能不能调整大小由调用方传进来，
//! 测试不用造假窗口句柄。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");

/// 缩放边框的厚度（物理像素）：无边框窗口的调整大小边缘、最大化时多出屏幕的那一圈
pub fn frameThickness(dpi: u32) i32 {
    return win.GetSystemMetricsForDpi(win.SM_CXSIZEFRAME, dpi) + win.GetSystemMetricsForDpi(win.SM_CXPADDEDBORDER, dpi);
}

/// 命中测试要的窗口状态
pub const HitFrame = struct {
    width: f32,
    height: f32,
    /// 调整大小边缘的厚度；0 表示没有边缘（不能调整大小、最大化、全屏）
    edge: f32,
};

/// `WM_NCHITTEST`（无边框窗口）：`(x, y)` 是客户区坐标（物理像素）。边缘优先，然后最大化按钮、拖动区域，其余是客户区
pub fn hitTest(f: HitFrame, chrome: root.Chrome, x: f32, y: f32) win.LRESULT {
    if (f.edge > 0) {
        const left = x < f.edge;
        const right = x >= f.width - f.edge;
        const top = y < f.edge;
        const bottom = y >= f.height - f.edge;
        if (top and left) return win.HTTOPLEFT;
        if (top and right) return win.HTTOPRIGHT;
        if (bottom and left) return win.HTBOTTOMLEFT;
        if (bottom and right) return win.HTBOTTOMRIGHT;
        if (left) return win.HTLEFT;
        if (right) return win.HTRIGHT;
        if (top) return win.HTTOP;
        if (bottom) return win.HTBOTTOM;
    }
    if (chrome.maximize_button) |r| if (contains(r, x, y)) return win.HTMAXBUTTON;
    for (chrome.drag) |r| if (contains(r, x, y)) return win.HTCAPTION;
    return win.HTCLIENT;
}

fn contains(r: root.PhysicalRect, x: f32, y: f32) bool {
    return x >= r.x and x < r.x + r.width and y >= r.y and y < r.y + r.height;
}

/// `WM_NCCALCSIZE`（无边框窗口，wParam 为真）：客户区就是整个窗口。最大化时系统把窗口放大了一圈边框的厚度、
/// 超出屏幕，要缩回来；全屏时窗口刚好是整个显示器，不用动
pub fn calcClientArea(hwnd: win.HWND, params: *win.NCCALCSIZE_PARAMS, dpi: u32, fullscreen: bool) void {
    if (fullscreen or win.IsZoomed(hwnd) == 0) return;
    const t = frameThickness(dpi);
    const r = &params.rgrc[0];
    r.left += t;
    r.top += t;
    r.right -= t;
    r.bottom -= t;
}

/// 底边留一个物理像素给 DWM 画窗口阴影和圆角。实测延伸顶边会使 Shell 忽略自绘最大化按钮的贴靠面板。
pub fn enableBorderless(hwnd: win.HWND) void {
    const m: win.MARGINS = .{ .cxLeftWidth = 0, .cxRightWidth = 0, .cyTopHeight = 0, .cyBottomHeight = 1 };
    _ = win.DwmExtendFrameIntoClientArea(hwnd, &m);
    _ = win.SetWindowPos(hwnd, null, 0, 0, 0, 0, win.SWP_NOMOVE | win.SWP_NOSIZE | win.SWP_NOZORDER | win.SWP_FRAMECHANGED);
}

/// 使用窗口自己的系统菜单和本地化命令；拖动区域由客户区绘制时，系统不会代为弹出右键菜单。
pub fn showSystemMenu(hwnd: win.HWND, resizable: bool, point: win.LPARAM) void {
    const menu = win.GetSystemMenu(hwnd, 0) orelse return;
    const maximized = win.IsZoomed(hwnd) != 0;
    for ([_]win.UINT{ win.SC_RESTORE, win.SC_MOVE, win.SC_SIZE, win.SC_MAXIMIZE }, [_]bool{ maximized, !maximized, resizable and !maximized, resizable and !maximized }) |item, enabled| {
        _ = win.EnableMenuItem(menu, item, if (enabled) 0 else win.MF_GRAYED);
    }
    const command = win.TrackPopupMenuEx(menu, win.TPM_RIGHTBUTTON | win.TPM_RETURNCMD, win.xFromLparam(point), win.yFromLparam(point), hwnd, null);
    if (command > 0) _ = win.PostMessageW(hwnd, win.WM_SYSCOMMAND, @intCast(command), point);
}

/// 屏幕坐标（非客户区消息的 lParam）→ 客户区坐标
pub fn toClient(hwnd: win.HWND, lparam: win.LPARAM) [2]f32 {
    var p: win.POINT = .{ .x = win.xFromLparam(lparam), .y = win.yFromLparam(lparam) };
    _ = win.ScreenToClient(hwnd, &p);
    return .{ @floatFromInt(p.x), @floatFromInt(p.y) };
}

/// 所有显示器的工作区（屏幕物理像素，去掉任务栏），调用方释放
pub fn monitorWorkAreas(gpa: std.mem.Allocator) error{OutOfMemory}![]root.PhysicalRect {
    const Collect = struct {
        list: std.ArrayList(root.PhysicalRect) = .empty,
        gpa: std.mem.Allocator,
        failed: bool = false,

        fn callback(monitor: win.HMONITOR, _: ?win.HDC, _: ?*win.RECT, data: win.LPARAM) callconv(.winapi) win.BOOL {
            const c: *@This() = @ptrFromInt(@as(usize, @bitCast(data)));
            var info: win.MONITORINFO = .{};
            if (win.GetMonitorInfoW(monitor, &info) != 0) {
                const w = info.rcWork;
                c.list.append(c.gpa, .{ .x = @floatFromInt(w.left), .y = @floatFromInt(w.top), .width = @floatFromInt(w.right - w.left), .height = @floatFromInt(w.bottom - w.top) }) catch {
                    c.failed = true;
                    return 0;
                };
            }
            return 1;
        }
    };
    var c: Collect = .{ .gpa = gpa };
    errdefer c.list.deinit(gpa);
    _ = win.EnumDisplayMonitors(null, null, Collect.callback, @bitCast(@intFromPtr(&c)));
    if (c.failed) return error.OutOfMemory;
    return c.list.toOwnedSlice(gpa);
}

test "命中测试：边缘、角、最大化按钮、拖动区域、客户区" {
    const chrome: root.Chrome = .{
        .drag = &.{.{ .x = 0, .y = 0, .width = 700, .height = 40 }},
        .maximize_button = .{ .x = 700, .y = 0, .width = 50, .height = 40 },
    };
    const f: HitFrame = .{ .width = 800, .height = 600, .edge = @floatFromInt(frameThickness(96)) };
    const t = std.testing;
    try t.expectEqual(win.HTCLIENT, hitTest(f, chrome, 400, 300));
    try t.expectEqual(win.HTCAPTION, hitTest(f, chrome, 300, 20));
    try t.expectEqual(win.HTMAXBUTTON, hitTest(f, chrome, 720, 20));
    // 最大化按钮右边、拖动区域外
    try t.expectEqual(win.HTCLIENT, hitTest(f, chrome, 760, 20));
    try t.expectEqual(win.HTLEFT, hitTest(f, chrome, 0, 300));
    try t.expectEqual(win.HTRIGHT, hitTest(f, chrome, 799, 300));
    try t.expectEqual(win.HTBOTTOM, hitTest(f, chrome, 400, 599));
    // 边缘压过拖动区域
    try t.expectEqual(win.HTTOP, hitTest(f, chrome, 300, 0));
    try t.expectEqual(win.HTTOPLEFT, hitTest(f, chrome, 0, 0));
    try t.expectEqual(win.HTTOPRIGHT, hitTest(f, chrome, 799, 0));
    try t.expectEqual(win.HTBOTTOMLEFT, hitTest(f, chrome, 0, 599));
    try t.expectEqual(win.HTBOTTOMRIGHT, hitTest(f, chrome, 799, 599));
    // 没有边缘（不能调整大小、最大化、全屏）
    const fixed: HitFrame = .{ .width = 800, .height = 600, .edge = 0 };
    try t.expectEqual(win.HTCLIENT, hitTest(fixed, chrome, 0, 300));
    try t.expectEqual(win.HTCAPTION, hitTest(fixed, chrome, 300, 0));
}

test "显示器工作区：至少一个，尺寸为正" {
    const areas = try monitorWorkAreas(std.testing.allocator);
    defer std.testing.allocator.free(areas);
    try std.testing.expect(areas.len >= 1);
    for (areas) |a| try std.testing.expect(a.width > 0 and a.height > 0);
}
