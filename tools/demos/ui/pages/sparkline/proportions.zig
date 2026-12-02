// 横条靠份额表达数量，图例同时给出名称、单位和补充信息。
const kit = @import("kit");
pub const source = @embedFile("proportions.zig");

pub fn demo(g: *kit.Gui) void {
    const group = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer group.end();
    g.proportionBar("工单构成", &.{
        .{ .key = "done", .label = "已完成", .value = 25, .tone = .success, .value_text = "25 项" },
        .{ .key = "blocked", .label = "受阻", .value = 4, .tone = .warning, .value_text = "4 项", .extra = "等外部回复" },
        .{ .key = "open", .label = "进行中", .value = 35, .tone = .info, .value_text = "35 项" },
    }, .{});
    g.proportionBar("存储空间", &.{
        .{ .key = "docs", .label = "文档", .value = 42, .color = 0x3e63ddff, .value_text = "42 GB" },
        .{ .key = "images", .label = "图片", .value = 28, .color = 0x12a594ff, .value_text = "28 GB" },
        .{ .key = "free", .label = "剩余", .value = 30, .tone = .neutral, .value_text = "30 GB" },
    }, .{ .size = .sm });
}
