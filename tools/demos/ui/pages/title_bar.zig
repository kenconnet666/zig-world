//! 桌面标题栏示例。页内只展示按钮请求；带 --borderless 启动时，窗口顶栏直接控制宿主。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    const State = struct { maximized: bool = false, last: ?kit.title_bar.Action = null, pinned: bool = false };
    const state = g.state(State, g.core.scopeId(0), .{});
    {
        const section = site.section(g, "资源编辑器窗口", "拖动真窗口的标题或空白处移动窗口，双击切换最大化。在预览里可以操作固定按钮和三个窗口按钮。");
        defer section.end();
        const bar = g.titleBar("资源编辑器", .{ .icon = &kit.lucide.box, .maximized = state.maximized });
        if (g.key("pin").iconButton(if (state.pinned) "取消固定" else "固定工作区", &kit.lucide.pin, .{ .size = .sm }).clicked) state.pinned = !state.pinned;
        if (bar.end()) |action| {
            state.last = action;
            if (action == .toggle_maximize) state.maximized = !state.maximized;
        }
        _ = g.text(if (state.last) |act| switch (act) {
            .minimize => "窗口请求：最小化",
            .toggle_maximize => if (state.maximized) "窗口请求：最大化" else "窗口请求：还原",
            .close => "窗口请求：关闭",
        } else "窗口状态：普通", .{ .tone = .muted });
    }
    {
        const section = site.section(g, "固定尺寸窗口", "固定尺寸的工具窗口保留最小化和关闭，最大化按钮显示为不可用。");
        defer section.end();
        const bar = g.titleBar("导出设置", .{ .icon = &kit.lucide.settings, .resizable = false });
        if (bar.end()) |action| state.last = action;
    }
    site.apiHeading(g);
    site.propsTable(g, kit.title_bar, "TitleBar");
}
