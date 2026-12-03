//! 读系统设置：显示动画、光标闪烁时间、文字缩放、键入时隐藏指针、高对比度和系统配色。
//! 移植自 world_engine `platform/windows/settings.rs`。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");

pub fn read() root.SystemSettings {
    return .{
        .reduce_motion = !animationsEnabled(),
        .caret_blink_ms = caretBlinkMs(),
        .text_scale = textScale(),
        .mouse_vanish = mouseVanish(),
        .high_contrast = highContrast(),
        .prefers_dark = prefersDark(),
    };
}

/// 没读到就当开着（读不到不该让界面变得没有动画）
fn animationsEnabled() bool {
    var on: win.BOOL = 1;
    return win.SystemParametersInfoW(win.SPI_GETCLIENTAREAANIMATION, 0, &on, 0) == 0 or on != 0;
}

/// 没读到就当关着
fn mouseVanish() bool {
    var on: win.BOOL = 0;
    return win.SystemParametersInfoW(win.SPI_GETMOUSEVANISH, 0, &on, 0) != 0 and on != 0;
}

fn caretBlinkMs() ?u32 {
    return switch (win.GetCaretBlinkTime()) {
        win.INFINITE => null,
        0 => root.SystemSettings.default_caret_blink_ms,
        else => |ms| ms,
    };
}

/// 注册表里存的是百分比（100～225）；没设过就没有这个值
fn textScale() f32 {
    const key = std.unicode.utf8ToUtf16LeStringLiteral("SOFTWARE\\Microsoft\\Accessibility");
    const name = std.unicode.utf8ToUtf16LeStringLiteral("TextScaleFactor");
    var percent: u32 = 0;
    var len: u32 = @sizeOf(u32);
    if (win.RegGetValueW(win.HKEY_CURRENT_USER, key, name, win.RRF_RT_REG_DWORD, null, &percent, &len) != 0) return 1;
    return std.math.clamp(@as(f32, @floatFromInt(percent)) / 100, 1, 2.25);
}

/// 「默认应用模式」是深色：AppsUseLightTheme = 0（没有这个值时当浅色，同系统的默认）
fn prefersDark() bool {
    const key = std.unicode.utf8ToUtf16LeStringLiteral("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize");
    const name = std.unicode.utf8ToUtf16LeStringLiteral("AppsUseLightTheme");
    var light: u32 = 1;
    var len: u32 = @sizeOf(u32);
    if (win.RegGetValueW(win.HKEY_CURRENT_USER, key, name, win.RRF_RT_REG_DWORD, null, &light, &len) != 0) return false;
    return light == 0;
}

fn highContrast() ?root.SystemColors {
    var hc: win.HIGHCONTRASTW = .{};
    if (win.SystemParametersInfoW(win.SPI_GETHIGHCONTRAST, hc.cbSize, &hc, 0) == 0 or hc.dwFlags & win.HCF_HIGHCONTRASTON == 0) return null;
    const color = struct {
        /// COLORREF 是 0x00BBGGRR
        fn f(index: i32) [3]u8 {
            const c = win.GetSysColor(index);
            return .{ @truncate(c), @truncate(c >> 8), @truncate(c >> 16) };
        }
    }.f;
    return .{
        .window = color(win.COLOR_WINDOW),
        .window_text = color(win.COLOR_WINDOWTEXT),
        .gray_text = color(win.COLOR_GRAYTEXT),
        .highlight = color(win.COLOR_HIGHLIGHT),
        .highlight_text = color(win.COLOR_HIGHLIGHTTEXT),
        .hot_light = color(win.COLOR_HOTLIGHT),
    };
}

const SYSTEMTIME = extern struct { year: u16, month: u16, day_of_week: u16, day: u16, hour: u16, minute: u16, second: u16, milliseconds: u16 };
extern "kernel32" fn GetLocalTime(*SYSTEMTIME) callconv(.winapi) void;

/// 系统时区的今天
pub fn localDate() root.LocalDate {
    var st: SYSTEMTIME = undefined;
    GetLocalTime(&st);
    return .{ .year = st.year, .month = @intCast(st.month), .day = @intCast(st.day) };
}

test "本地日期在合理范围内" {
    const d = localDate();
    try std.testing.expect(d.year >= 2026 and d.month >= 1 and d.month <= 12 and d.day >= 1 and d.day <= 31);
}

test "读到的系统设置在合理范围内" {
    const s = read();
    try std.testing.expect(s.text_scale >= 1 and s.text_scale <= 2.25);
    if (s.caret_blink_ms) |ms| try std.testing.expect(ms > 0);
}
