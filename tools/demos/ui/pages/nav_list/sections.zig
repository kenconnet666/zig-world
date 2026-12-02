// 尾部内容随导航项一起布局，可显示状态或计数。
const kit = @import("kit");
pub const source = @embedFile("sections.zig");

pub fn demo(g: *kit.Gui) void {
    const groups = [_]struct { []const u8, []const []const u8 }{
        .{ "指南", &.{ "快速开始", "主题定制", "国际化" } },
        .{ "组件", &.{ "Button 按钮", "Dialog 对话框", "Tabs 标签页", "DataTable 数据表格" } },
        .{ "资源", &.{ "更新日志", "设计资源" } },
    };
    const current = g.state(usize, g.core.scopeId(0), 4);
    var card = g.card(.{ .padding = .sm, .raw = .{ .width_px = 240 } });
    defer card.end();
    const nav = g.navList("文档示例", .{});
    defer nav.end();
    var i: usize = 0;
    for (groups) |group| {
        const section = g.navSection(group[0], .{});
        defer section.end();
        for (group[1]) |label| {
            const pending = i == 8;
            const item = g.navItemScope(label, .{ .current = current.* == i, .disabled = pending });
            if (item.show_end and pending) _ = g.badge("即将上线", .{ .variant = .soft });
            if (item.end().clicked) current.* = i;
            i += 1;
        }
    }
}
