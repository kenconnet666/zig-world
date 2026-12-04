// 网站一周的访问：新访客与回访访客两片面积重叠、半透明，看得出谁多谁少
const kit = @import("kit");
pub const source = @embedFile("traffic.zig");

const days = [_][]const u8{ "周一", "周二", "周三", "周四", "周五", "周六", "周日" };
const fresh = [_]?f64{ 3200, 3600, 3100, 4200, 4800, 5600, 5200 };
const returning = [_]?f64{ 2100, 2400, 2800, 3000, 3300, 2900, 2600 };

pub fn demo(g: *kit.Gui) void {
    _ = g.areaChart("一周的访问量", &days, &.{
        .{ .label = "新访客", .values = &fresh },
        .{ .label = "回访访客", .values = &returning },
    }, .{ .unit = "人次" });
}
