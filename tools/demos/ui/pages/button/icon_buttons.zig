const kit = @import("kit");
pub const source = @embedFile("icon_buttons.zig");

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const row = g.flex(.{ .layout = .{ .gap = .md, .wrap = .on, .align_items = .center } });
    defer row.end();
    // 只有图标：读屏名称必填
    _ = g.iconButton("编辑", &L.pencil_line, .{});
    _ = g.iconButton("复制", &L.copy, .{});
    _ = g.iconButton("设置", &L.settings, .{});
    _ = g.iconButton("更多", &L.ellipsis, .{});
    _ = g.iconButton("编辑", &L.pencil_line, .{ .variant = .solid, .tone = .accent });
    _ = g.iconButton("删除", &L.trash_2, .{ .tone = .danger });
}
