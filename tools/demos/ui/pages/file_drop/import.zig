// CSV 按扩展名或 MIME 匹配。业务可根据返回的路径自行读取数据。
const kit = @import("kit");
const Report = @import("root.zig").Report;
pub const source = @embedFile("import.zig");

pub fn demo(g: *kit.Gui) void {
    const report = g.state(Report, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    report.show(g, g.fileDrop("导入 CSV", .{ .accept = ".csv,text/csv", .icon = &kit.lucide.file_spreadsheet, .description = "第一行是表头：姓名、手机号、部门" }));
}
