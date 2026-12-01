// 变化量：百分比上升绿、下降红；越低越好的反过来；绝对数带符号
const kit = @import("kit");
pub const source = @embedFile("change.zig");

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .md, .balanced = .on }, .raw = .{ .min_item_em = 12 } });
    defer grid.end();
    inline for (.{
        .{ "订单数", kit.stat.Props{ .value = 1284, .change = 0.123, .change_label = "较上月" } },
        .{ "客单价", kit.stat.Props{ .value = 86.4, .unit = "元", .change = -0.042, .change_label = "较上月" } },
        .{ "平均响应时间", kit.stat.Props{ .value = 212, .unit = "ms", .change = -0.18, .change_label = "较上周", .invert_change = true, .description = "越低越好：下降显示为改善" } },
        // 变化量是绝对数而不是比例：带符号的整数
        .{ "新增会员", kit.stat.Props{ .value = 342, .unit = "人", .change = 58, .change_absolute = true, .change_label = "较昨日" } },
    }, 0..) |it, i| {
        _ = g.core.key(@as(u64, i));
        var card = g.card(.{});
        defer card.end();
        g.stat(it[0], it[1]).end();
    }
}
