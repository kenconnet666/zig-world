const kit = @import("kit");
pub const source = @embedFile("horizontal.zig");

const departments = [_][]const u8{ "结构设计部", "工艺研究所", "采购中心", "组装车间", "质量管理部" };
const counts = [_]?f64{ 18, 14, 11, 9, 6 };

pub fn demo(g: *kit.Gui) void {
    _ = g.barChart("各部门提出的项目数", &departments, &.{.{ .label = "项目数", .values = &counts }}, .{ .unit = "项", .orientation = .horizontal, .height_px = 220 });
}
