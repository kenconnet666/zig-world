const kit = @import("kit");
pub const source = @embedFile("with_icon.zig");

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        _ = g.button("新建", .{ .icon = &L.plus });
        _ = g.button("下载", .{ .variant = .soft, .icon = &L.download });
        _ = g.button("更多", .{ .variant = .outline, .tone = .neutral, .icon_end = &L.chevron_down });
        _ = g.button("下一步", .{ .variant = .ghost, .icon_end = &L.arrow_right });
        _ = g.button("查看文档", .{ .variant = .link, .icon_end = &L.external_link });
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        _ = g.button("搜索", .{ .variant = .surface, .tone = .neutral, .icon = &L.search });
        _ = g.button("未读消息", .{ .variant = .soft, .tone = .neutral });
        _ = g.iconButton("编辑", &L.pencil, .{});
        _ = g.iconButton("分享", &L.share_2, .{});
        _ = g.iconButton("删除", &L.trash_2, .{ .tone = .danger });
    }
}