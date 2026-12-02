// 接收区只有一个键盘焦点，错误和说明随 Field 传给它。
const kit = @import("kit");
const Report = @import("root.zig").Report;
pub const source = @embedFile("states.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const field = g.field("发布清单", .{ .required = true, .err = "请选择 JSON 文件" });
        defer field.end();
        const report = g.state(Report, g.core.scopeId(0), .{});
        report.show(g, g.fileDrop("", .{ .accept = ".json" }));
    }
    _ = g.fileDrop("只读附件", .{ .readonly = true, .hint = "只读附件" });
    _ = g.fileDrop("不可用附件", .{ .disabled = true, .hint = "不可用附件" });
    {
        const report = g.state(Report, g.core.scopeId(7), .{});
        const area = g.fileDropScope("添加材质说明", .{ .accept = ".txt,.md" });
        _ = g.strong("添加材质说明", .{});
        _ = g.small("支持 TXT 与 Markdown", .{ .tone = .muted });
        report.show(g, area.end());
    }
}
