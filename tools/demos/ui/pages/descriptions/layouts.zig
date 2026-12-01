// 同一份资料的四种样子：带边框、标签在上、小一号、一行排开
const kit = @import("kit");
pub const source = @embedFile("layouts.zig");

const items = [_][2][]const u8{ .{ "姓名", "周一航" }, .{ "部门", "设计中心" }, .{ "职位", "高级交互设计师" }, .{ "入职日期", "2021-03-15" } };

fn fill(d: *kit.descriptions.Descriptions) void {
    for (items) |it| d.text(it[0], it[1], .{});
}

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xl } });
    defer col.end();
    {
        var d = g.descriptions(.{ .title = "bordered：带边框的表格样式", .columns = 2, .bordered = true });
        defer d.end();
        fill(&d);
    }
    {
        var d = g.descriptions(.{ .title = "arrange = .vertical：标签在上", .columns = 4, .arrange = .vertical });
        defer d.end();
        fill(&d);
    }
    {
        var d = g.descriptions(.{ .title = "size = .sm", .columns = 2, .size = .sm, .bordered = true });
        defer d.end();
        fill(&d);
    }
    var d = g.descriptions(.{ .title = "arrange = .inline：一行排开（页头里的关键信息）", .size = .sm, .arrange = .@"inline" });
    defer d.end();
    fill(&d);
}
