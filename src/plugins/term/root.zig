//! 终端：伪终端（ConPTY）+ 屏幕模拟 + 按键。agent 的 term_* 工具用，以后 IDE 的终端工具窗口也用（不碰界面）。
//! - vt：喂程序输出、得到屏幕上的文字和光标（VT100 / xterm 的常用子集，不记颜色）；
//! - pty：在 ConPTY 里起程序、写输入、等（退出 / 屏幕上出现某段文字 / 输出停了）、快照、改大小；
//! - keys：按键名（Enter、Ctrl+C、Up……）→ 终端收到的字节。
pub const vt = @import("vt.zig");
pub const pty = @import("pty.zig");
pub const keys = @import("keys.zig");

pub const Pty = pty.Pty;

test {
    _ = vt;
    _ = pty;
    _ = keys;
}
