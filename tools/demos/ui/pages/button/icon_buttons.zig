// 只有图标的按钮：编辑器工具栏（默认 ghost、中性色，一组之间用分隔线隔开），以及各种样式和色调
const kit = @import("kit");
pub const source = @embedFile("icon_buttons.zig");

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var card = g.card(.{ .padding = .xs });
        defer card.end();
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs, .wrap = .on } });
        defer row.end();
        _ = g.iconButton("加粗", &L.bold, .{});
        _ = g.iconButton("斜体", &L.italic, .{});
        _ = g.iconButton("下划线", &L.underline, .{});
        _ = g.iconButton("插入链接", &L.link_2, .{});
        _ = g.separator(.{ .orientation = .vertical });
        _ = g.iconButton("左对齐", &L.align_left, .{});
        _ = g.iconButton("居中", &L.align_center, .{});
        _ = g.iconButton("右对齐", &L.align_right, .{});
    }
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm, .wrap = .on } });
        defer row.end();
        _ = g.iconButton("编辑", &L.pencil, .{ .variant = .solid, .tone = .accent });
        _ = g.iconButton("分享", &L.share_2, .{ .variant = .soft });
        _ = g.iconButton("设置", &L.settings, .{ .variant = .surface });
        _ = g.iconButton("更多", &L.ellipsis, .{ .variant = .outline });
        _ = g.iconButton("收藏", &L.heart, .{ .variant = .soft, .tone = .danger, .radius = .full });
        _ = g.iconButton("删除", &L.trash_2, .{ .tone = .danger });
    }
}
