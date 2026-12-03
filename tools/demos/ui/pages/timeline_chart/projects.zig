// 项目的进度：计划是浅色的轨道，实际画在上面；拖期的一段标红（color），还在进行的实际到“今天”为止。
// 里程碑（年中评审、预算截止）是竖线；点图例隐藏“计划”只看实际
const kit = @import("kit");
pub const source = @embedFile("projects.zig");

const TC = kit.timeline_chart;
const today = "2026-10-24";

const items = [_]TC.Item{
    .{ .row = "官网首页改版", .series = 0, .start = "2026-03-01", .end = "2026-06-30" },
    .{ .row = "官网首页改版", .series = 1, .start = "2026-03-10", .end = "2026-06-30" },
    .{ .row = "官网首页改版", .series = 1, .start = "2026-07-01", .end = "2026-07-24", .color = .danger, .label = "官网首页改版（拖期）" },
    .{ .row = "线缆收纳夹国产化", .series = 0, .start = "2026-05-01", .end = "2026-09-30" },
    .{ .row = "线缆收纳夹国产化", .series = 1, .start = "2026-05-06", .end = "2026-09-12" },
    .{ .row = "门店照明改造", .series = 0, .start = "2026-06-15", .end = "2026-12-31" },
    .{ .row = "门店照明改造", .series = 1, .start = "2026-07-01", .end = today },
    .{ .row = "包装材料复用", .series = 0, .start = "2026-09-01", .end = "2027-01-31" },
    .{ .row = "包装材料复用", .series = 1, .start = "2026-09-20", .end = today },
    .{ .row = "供应商年度议价", .series = 0, .start = "2026-11-01", .end = "2026-12-15" },
};

pub fn demo(g: *kit.Gui) void {
    g.timelineChart("项目进度", &items, &.{
        .{ .label = "计划", .track = true, .color = .chart1 },
        .{ .label = "实际", .color = .chart1 },
    }, .{ .today = today, .markers = &.{
        .{ .at = "2026-07-15", .label = "年中评审" },
        .{ .at = "2026-12-20", .label = "预算截止", .color = .warning },
    } });
}
