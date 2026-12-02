// 目录相对路径可供资产导入使用；文件选择器的结果属于一次选择。
const kit = @import("kit");
const Report = @import("root.zig").Report;
pub const source = @embedFile("folders.zig");

pub fn demo(g: *kit.Gui) void {
    const row = g.grid(.{ .raw = .{ .min_item_em = 16 }, .layout = .{ .gap = .lg } });
    defer row.end();
    inline for (.{ false, true }) |folder| {
        const col = g.key(@intFromBool(folder)).flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        const report = g.state(Report, g.core.scopeId(0), .{});
        report.show(g, if (folder) g.fileDrop("导入资源目录", .{ .directory = true, .hint = "选择或拖入资源目录", .description = "按相对路径列出里面的文件" }) else g.fileDrop("选择多张图片", .{ .multiple = true, .accept = "image/*", .hint = "选择或拖入图片", .description = "一次可选多个图片文件" }));
    }
}
