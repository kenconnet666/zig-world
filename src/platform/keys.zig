//! 按键：按物理位置命名（和键盘布局无关），文字输入走 `Event.text`。移植自 world_engine `platform-api/keys.rs`。
pub const Key = enum(u8) {
    // zig fmt: off
    a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z,
    digit0, digit1, digit2, digit3, digit4, digit5, digit6, digit7, digit8, digit9,
    f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12, f13, f14, f15, f16, f17, f18, f19, f20, f21, f22, f23, f24,
    escape, tab, caps_lock, space, enter, backspace, delete, insert, home, end, page_up, page_down,
    arrow_left, arrow_right, arrow_up, arrow_down,
    shift_left, shift_right, control_left, control_right, alt_left, alt_right, meta_left, meta_right,
    /// 右键菜单键
    context_menu,
    print_screen, scroll_lock, pause, num_lock,
    /// `` ` ``
    backquote,
    minus, equal, bracket_left, bracket_right, backslash, semicolon, quote, comma, period, slash,
    /// 102 键键盘上 Shift 旁边多出来的键
    intl_backslash,
    numpad0, numpad1, numpad2, numpad3, numpad4, numpad5, numpad6, numpad7, numpad8, numpad9,
    numpad_add, numpad_subtract, numpad_multiply, numpad_divide, numpad_decimal, numpad_enter,
    /// 认不出的键（事件里带着系统的虚拟键码和扫描码）
    unknown,
    // zig fmt: on

    /// Shift、Ctrl、Alt、Win
    pub fn isModifier(key: Key) bool {
        return switch (key) {
            .shift_left, .shift_right, .control_left, .control_right, .alt_left, .alt_right, .meta_left, .meta_right => true,
            else => false,
        };
    }
};
