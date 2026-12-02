//! 预设的图标按钮（对照 vue-tsx-pro base/CloseButton）：外观参数同按钮，图标和读屏名称是定的。
//! - closeButton：关掉对话框、提示条、标签；lucide 的 x，读屏名称取语言包的“关闭”
//! - clearButton：清空输入框；lucide 的 circle-x，读屏名称取语言包的“清空”（TextField 的清除部件是它的外观）
//!
//!   if (g.closeButton(.{}).clicked) dismissed = true;
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const button = @import("button.zig");
const lucide = @import("lucide.zig");

pub const Props = button.Props;

pub fn closeButton(g: *Gui, o: Props) ui.Response {
    return closeButtonNamed(g, g.t(.close), o);
}

pub fn closeButtonNamed(g: *Gui, label: []const u8, o: Props) ui.Response {
    return button.iconButton(g, label, &lucide.x, o);
}

pub fn clearButton(g: *Gui, o: Props) ui.Response {
    return clearButtonNamed(g, g.t(.clear), o);
}

pub fn clearButtonNamed(g: *Gui, label: []const u8, o: Props) ui.Response {
    return button.iconButton(g, label, &lucide.circle_x, o);
}
