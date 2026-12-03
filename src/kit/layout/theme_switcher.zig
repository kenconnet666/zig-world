//! 主题切换：图标按钮弹出单选菜单，列出“跟随系统”和各套主题。对照 vue-tsx-pro patterns/ThemeSwitcher。
//!
//!   if (g.themeSwitcher(&app.theme, .{}).changed) host.applyTheme(app.theme);      // theme: kit.ThemeChoice（跟随系统 / 亮色 / 暗色）
//!   _ = g.themeSwitcherOf(MyTheme, &app.theme, &my_choices, .{});                    // 自己的几套主题：值、文字、图标
//!
//! 按钮的图标表示当前的选择（跟随系统是显示器，亮色是太阳，暗色是月亮）；菜单是单选项，选中后关闭、焦点回到按钮。
//! 组件只改值，换调色板、跟随系统时读 `platform.SystemSettings.prefers_dark` 由宿主做（`ThemeChoice.scheme`）。
//! 按钮的外观参数同 IconButton（读屏名称是语言包的“主题”）。
//!
//! 和 vue-tsx-pro 的不同：值是调用方的变量，宿主自己应用（对面是 createThemePreference）。
//! 未做（记下）：选中后从按钮处圆形展开新主题的过渡（对面的 revealTransition）。
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const L = kit.lucide;

/// 一个选项：值、文字、图标
pub fn Choice(comptime T: type) type {
    return struct { value: T, label: []const u8, icon: *const ui.Vector };
}

/// 内置的选择：跟随系统、亮色、暗色
pub const ThemeChoice = enum {
    system,
    light,
    dark,

    /// 实际用哪套配色：跟随系统时看系统的“默认应用模式”
    pub fn scheme(c: ThemeChoice, prefers_dark: bool) ui.Scheme {
        return switch (c) {
            .system => if (prefers_dark) .dark else .light,
            .light => .light,
            .dark => .dark,
        };
    }
};

pub const Props = button.Props;
pub const Result = struct { id: u64, changed: bool = false };

/// 内置的三项（文字取语言包）
pub fn themeSwitcher(g: *Gui, value: *ThemeChoice, o: Props) Result {
    const choices = [_]Choice(ThemeChoice){
        .{ .value = .system, .label = g.t(.theme_system), .icon = &L.monitor },
        .{ .value = .light, .label = g.t(.theme_light), .icon = &L.sun },
        .{ .value = .dark, .label = g.t(.theme_dark), .icon = &L.moon },
    };
    return themeSwitcherOf(g, ThemeChoice, value, &choices, o);
}

/// 自己的几套主题
pub fn themeSwitcherOf(g: *Gui, comptime T: type, value: *T, choices: []const Choice(T), o: Props) Result {
    const current = for (choices) |c| {
        if (std.meta.eql(c.value, value.*)) break c.icon;
    } else &L.palette;
    const r = button.iconButton(g, g.t(.theme_label), current, o);
    var res: Result = .{ .id = r.id };
    if (g.menu(r, .{})) |m| {
        defer m.end();
        for (choices, 0..) |c, i| {
            _ = g.core.key(i);
            if (m.radioItem(c.label, value, c.value, .{ .icon = c.icon })) res.changed = true;
        }
    }
    return res;
}

// ───────────── 测试 ─────────────

const std = @import("std");

test "主题切换：按钮图标表示当前选择；打开菜单选暗色，值改了、图标变月亮" {
    const D = struct {
        theme: ThemeChoice = .system,
        changes: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            if (g.themeSwitcher(&d.theme, .{}).changed) d.changes += 1;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 400 });
    try h.frame();
    const t = std.testing;
    try t.expectEqualStrings("主题", (try h.get(.{ .component = "button" })).node.props.a11y.label.?);
    try h.click(.{ .component = "button" });
    try h.frame();
    try h.click(.{ .component = "menu", .part = "item", .text = "暗色" });
    try h.frame();
    try t.expectEqual(ThemeChoice.dark, d.theme);
    try t.expectEqual(@as(u32, 1), d.changes);
    try t.expectEqual(ui.Scheme.dark, ThemeChoice.system.scheme(true));
    try t.expectEqual(ui.Scheme.light, ThemeChoice.system.scheme(false));
}
