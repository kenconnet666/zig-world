// 右键菜单：文件是一组单选卡片，右键先选中再弹菜单；键盘聚焦文件后按 Shift+F10 或菜单键
const kit = @import("kit");
pub const source = @embedFile("files.zig");

const L = kit.lucide;
const files = [_][]const u8{ "报价单.xlsx", "合同.pdf", "首页.png", "会议纪要.docx", "logo.svg", "预算.xlsx" };
const State = struct { selected: usize = 0, action: []const u8 = "", acted_file: usize = 0 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const area = g.flex(.{ .layout = .{ .direction = .column } });
        defer area.end();
        {
            var grp = g.radioGroup(usize, "文件", &s.selected, .{ .card = true, .orientation = .horizontal, .raw = .{ .min_item_em = 11.0 * 16.0 / 14.0 } });
            defer grp.end();
            for (files, 0..) |name, i| {
                _ = g.key(i);
                const r = grp.radio(name, i, .{});
                // 右键先选中这个文件
                if (g.core.contextMenuIn(r.id) != null) s.selected = i;
            }
        }
        if (g.contextMenu(area.el.id(), .{})) |m| {
            defer m.end();
            if (m.item("下载", .{ .icon = &L.download })) {
                s.action = "下载";
                s.acted_file = s.selected;
            }
            if (m.item("重命名", .{ .icon = &L.pencil, .shortcut = "F2" })) {
                s.action = "重命名";
                s.acted_file = s.selected;
            }
            if (m.item("复制", .{ .icon = &L.copy })) {
                s.action = "复制";
                s.acted_file = s.selected;
            }
            m.separator();
            if (m.item("删除", .{ .icon = &L.trash_2, .tone = .danger })) {
                s.action = "删除";
                s.acted_file = s.selected;
            }
        }
    }
    _ = g.small(if (s.action.len > 0) g.fmt("{s}“{s}”", .{ s.action, files[s.acted_file] }) else "在文件上点右键；键盘聚焦文件后按 Shift+F10 或菜单键", .{ .tone = .muted });
}
