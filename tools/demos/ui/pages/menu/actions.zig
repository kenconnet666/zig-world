// 操作菜单：快捷键、子菜单（指针斜着移过去不误关）、不可用的项、危险操作
const kit = @import("kit");
pub const source = @embedFile("actions.zig");

const L = kit.lucide;
const folders = [_][]const u8{ "设计稿", "会议纪要", "归档 / 2025" };
const State = struct { last: []const u8 = "" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var card = g.card(.{ .padding = .sm });
        defer card.end();
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md } });
        defer row.end();
        g.icon(&L.file_text, .{ .tone = .muted, .size = .xxl });
        {
            const info = g.flex(.{ .layout = .{ .direction = .column, .grow = .on } });
            defer info.end();
            _ = g.strong("第三季度经营报告.docx", .{});
            _ = g.small("周一航 · 昨天 18:20 修改 · 2.4 MB", .{ .tone = .muted });
        }
        const trigger = g.iconButton("更多操作", &L.more_horizontal, .{});
        if (g.menu(trigger, .{ .placement = .bottom_end })) |m| {
            defer m.end();
            if (m.item("重命名", .{ .icon = &L.pencil, .shortcut = "F2" })) s.last = "重命名";
            if (m.item("创建副本", .{ .icon = &L.copy, .shortcut = "Ctrl+D" })) s.last = "创建副本";
            if (m.sub("移动到", .{ .icon = &L.folder_input })) |sub| {
                defer sub.end();
                inline for (folders, 0..) |folder, i| {
                    _ = g.key(i);
                    if (sub.item(folder, .{ .icon = &L.folder })) s.last = "移动到“" ++ folder ++ "”";
                }
            }
            if (m.item("分享", .{ .icon = &L.share_2 })) s.last = "分享";
            _ = m.item("归档（没有权限）", .{ .icon = &L.archive, .disabled = true });
            m.separator();
            if (m.item("删除", .{ .icon = &L.trash_2, .tone = .danger })) s.last = "删除";
        }
    }
    _ = g.small(if (s.last.len > 0) g.fmt("执行了：{s}", .{s.last}) else "点右侧的 … 打开菜单", .{ .tone = .muted });
}
