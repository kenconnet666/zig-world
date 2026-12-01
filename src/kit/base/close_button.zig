//! 关闭按钮：关掉对话框、提示条、标签。图标按钮（ghost、中性色）配 lucide 的 x，读屏名称取语言包的“关闭”。
//! 对照 vue-tsx-pro base/CloseButton。外观参数同按钮。
//!
//!   if (g.closeButton(.{}).clicked) dismissed = true;
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const button = @import("button.zig");
const lucide = @import("lucide.zig");

pub const Props = button.Props;

pub fn closeButton(g: *Gui, o: Props) ui.Response {
    return button.iconButton(g, g.t(.close), &lucide.x, o);
}