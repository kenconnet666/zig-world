//! 虚拟键码 → Key。左右修饰键、小键盘回车靠扫描码和"扩展键"标志区分。移植自 world_engine `platform/windows/keymap.rs`。
const std = @import("std");
const win = @import("win32.zig");
const Key = @import("../keys.zig").Key;

pub const Decoded = struct { key: Key, scan: u16, vk: u16 };

/// WM_KEYDOWN / WM_KEYUP 的参数 → 按键
pub fn fromMessage(wparam: win.WPARAM, lparam: win.LPARAM) Decoded {
    const l: usize = @bitCast(lparam);
    const scan: u16 = @truncate((l >> 16) & 0xFF);
    const extended = (l >> 24) & 1 == 1;
    const vk: u16 = @truncate(wparam);
    const key: Key = switch (vk) {
        win.VK_SHIFT => if (win.MapVirtualKeyW(scan, win.MAPVK_VSC_TO_VK_EX) == 0xA1) .shift_right else .shift_left,
        win.VK_CONTROL => if (extended) .control_right else .control_left,
        win.VK_MENU => if (extended) .alt_right else .alt_left,
        0x0D => if (extended) .numpad_enter else .enter,
        else => fromVk(vk),
    };
    return .{ .key = key, .scan = scan, .vk = vk };
}

fn fromVk(vk: u16) Key {
    return switch (vk) {
        0x41...0x5A => @enumFromInt(@intFromEnum(Key.a) + (vk - 0x41)),
        0x30...0x39 => @enumFromInt(@intFromEnum(Key.digit0) + (vk - 0x30)),
        0x60...0x69 => @enumFromInt(@intFromEnum(Key.numpad0) + (vk - 0x60)),
        0x70...0x87 => @enumFromInt(@intFromEnum(Key.f1) + (vk - 0x70)),
        0x08 => .backspace,
        0x09 => .tab,
        0x13 => .pause,
        0x14 => .caps_lock,
        0x1B => .escape,
        0x20 => .space,
        0x21 => .page_up,
        0x22 => .page_down,
        0x23 => .end,
        0x24 => .home,
        0x25 => .arrow_left,
        0x26 => .arrow_up,
        0x27 => .arrow_right,
        0x28 => .arrow_down,
        0x2C => .print_screen,
        0x2D => .insert,
        0x2E => .delete,
        0x5B => .meta_left,
        0x5C => .meta_right,
        0x5D => .context_menu,
        0x6A => .numpad_multiply,
        0x6B => .numpad_add,
        0x6D => .numpad_subtract,
        0x6E => .numpad_decimal,
        0x6F => .numpad_divide,
        0x90 => .num_lock,
        0x91 => .scroll_lock,
        0xBA => .semicolon,
        0xBB => .equal,
        0xBC => .comma,
        0xBD => .minus,
        0xBE => .period,
        0xBF => .slash,
        0xC0 => .backquote,
        0xDB => .bracket_left,
        0xDC => .backslash,
        0xDD => .bracket_right,
        0xDE => .quote,
        0xE2 => .intl_backslash,
        else => .unknown,
    };
}

test "键码：字母、数字、F 键、小键盘回车、右 Ctrl、认不出的" {
    try std.testing.expectEqual(Key.a, fromMessage(0x41, 0).key);
    try std.testing.expectEqual(Key.z, fromMessage(0x5A, 0).key);
    try std.testing.expectEqual(Key.digit9, fromMessage(0x39, 0).key);
    try std.testing.expectEqual(Key.f24, fromMessage(0x87, 0).key);
    try std.testing.expectEqual(Key.numpad7, fromMessage(0x67, 0).key);
    try std.testing.expectEqual(Key.enter, fromMessage(0x0D, 0).key);
    try std.testing.expectEqual(Key.numpad_enter, fromMessage(0x0D, 1 << 24).key);
    try std.testing.expectEqual(Key.control_right, fromMessage(win.VK_CONTROL, 1 << 24).key);
    const u = fromMessage(0xFF, 0x2A << 16);
    try std.testing.expectEqual(Key.unknown, u.key);
    try std.testing.expectEqual(0xFF, u.vk);
    try std.testing.expectEqual(0x2A, u.scan);
}
