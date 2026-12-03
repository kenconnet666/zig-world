//! TimelineChart 时间条图页：章节和示例内容同 vue-tsx-pro 文档站 /components/timeline-chart（`zw ui diff timeline_chart`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "项目进度：计划与实际", "`items` 的每一项是一段：所在的行（`row`）、开始与结束（ISO 日期或日期时间，只有日期的结束含这一天）、系列。系列的 `track = true` 画成宽而浅的轨道、在下面（计划），默认的实心条画在上面（实际）；单独一段可以用 `color` 标红。`today` 画出今天，`markers` 是里程碑、截止日的竖线。悬停一段看起止与天数，点图例隐藏系列。", @import("projects.zig"));
    site.example(g, "按小时：设备排班", "时间带时分时按墙上时间画；`date_format` 决定刻度的写法（这里是“时:分”），`row_height` 是行高，图的高度按行数算。", @import("shifts.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.timeline_chart, "TimelineChart");
}
