const kit = @import("kit");
pub const source = @embedFile("basic.zig");

const projects = [_][]const u8{ "项目 01", "项目 02", "项目 03", "项目 04", "项目 05", "项目 06" };
const planned = [_]?f64{ 272, 280, 246, 252, 157.5, 160 };
const actual = [_]?f64{ 438.4, 438.4, 257.4, 214.56, 210, 211 };

pub fn demo(g: *kit.Gui) void {
    _ = g.barChart("各项目销售额", &projects, &.{
        .{ .label = "预期销售", .values = &planned },
        .{ .label = "实际销售", .values = &actual },
    }, .{ .unit = "万元", .format = .{ .decimals = 2 } });
}
