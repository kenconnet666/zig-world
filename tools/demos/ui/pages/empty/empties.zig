// 三种空状态：带操作的列表、搜索没有结果（sm，给一个建议）、只有标题的空文件夹
const kit = @import("kit");
pub const source = @embedFile("empties.zig");

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .md, .balanced = .on }, .raw = .{ .min_item_em = 14 } });
    defer grid.end();
    {
        var c = g.card(.{});
        defer c.end();
        var e = g.empty(.{ .icon = &kit.lucide.inbox, .title = "还没有订单", .description = "顾客下单后会显示在这里，也可以先手动录入一张。" });
        defer e.end();
        e.action();
        _ = g.button("新建订单", .{ .size = .sm, .icon = &kit.lucide.plus });
    }
    {
        var c = g.card(.{});
        defer c.end();
        var e = g.empty(.{ .icon = &kit.lucide.search_x, .size = .sm, .title = "没有找到“vue-tsx”", .description = "换个关键词，或者检查拼写。" });
        defer e.end();
        e.action();
        const row = g.flex(.{ .layout = .{ .align_items = .baseline }, .text = .{ .size = .sm } });
        defer row.end();
        _ = g.text("试试 ", .{});
        _ = g.link("button", .{});
    }
    var c = g.card(.{});
    defer c.end();
    g.empty(.{ .icon = &kit.lucide.folder_open, .size = .sm, .title = "文件夹是空的" }).end();
}
