// 色调决定颜色和默认图标；没有标题时只显示正文
const kit = @import("kit");
pub const source = @embedFile("tones.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    g.alert(.{ .tone = .info, .title = "维护通知", .description = "本周六 02:00–04:00 系统升级，期间无法下单。" }).end();
    g.alert(.{ .tone = .success, .title = "付款成功", .description = "订单 #10234 已付款 ¥1,280.00，预计明天发货。" }).end();
    g.alert(.{ .tone = .warning, .title = "订阅即将到期", .description = "你的专业版将在 3 天后到期，现在续费可享 8 折。" }).end();
    g.alert(.{ .tone = .danger, .title = "同步失败", .description = "网络连接中断，3 个文件没有上传。" }).end();
    g.alert(.{ .tone = .neutral, .description = "没有标题时只显示正文：适合一行就说清楚的提示。" }).end();
}
