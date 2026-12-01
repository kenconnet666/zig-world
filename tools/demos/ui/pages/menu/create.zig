// 带说明的菜单项：说明在名称下方，读屏念完名称再念说明；分组标题
const kit = @import("kit");
pub const source = @embedFile("create.zig");

const L = kit.lucide;
const State = struct { created: []const u8 = "" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    const trigger = g.button("新建", .{ .icon = &L.plus });
    if (g.menu(trigger, .{})) |m| {
        defer m.end();
        m.groupLabel("文档");
        if (m.item("文档", .{ .icon = &L.file_text, .description = "空白的文字文档" })) s.created = "文档";
        if (m.item("表格", .{ .icon = &L.file_spreadsheet, .description = "行列、公式与图表" })) s.created = "表格";
        if (m.item("演示文稿", .{ .icon = &L.presentation, .description = "一页页的幻灯片，可以全屏演示" })) s.created = "演示文稿";
        m.separator();
        if (m.item("文件夹", .{ .icon = &L.folder_plus })) s.created = "文件夹";
        if (m.item("上传文件…", .{ .icon = &L.upload })) s.created = "上传的文件";
    }
    _ = g.small(if (s.created.len > 0) g.fmt("新建了：{s}", .{s.created}) else "说明文字在名称下方，读屏念完名称再念说明", .{ .tone = .muted });
}
