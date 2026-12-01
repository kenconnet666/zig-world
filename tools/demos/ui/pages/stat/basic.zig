// 接口给的金额以元为单位，卡片上按万元显示（scale = 10000）
const kit = @import("kit");
pub const source = @embedFile("basic.zig");

const L = kit.lucide;
const expected = 10875000.0;
const actual = 9103600.35;

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .md, .balanced = .on }, .raw = .{ .min_item_em = 14 } });
    defer grid.end();
    inline for (.{
        .{ "项目总数", kit.stat.Props{ .value = 6, .unit = "项", .icon = &L.clipboard_list } },
        .{ "预期销售额", kit.stat.Props{ .value = expected, .scale = 10000, .decimals = 2, .min_decimals = 2, .unit = "万元", .icon = &L.japanese_yen } },
        .{ "实际销售额", kit.stat.Props{ .value = actual, .scale = 10000, .decimals = 2, .min_decimals = 2, .unit = "万元", .icon = &L.chart_column } },
        .{ "销售达成率", kit.stat.Props{ .value = actual / expected, .percent = true, .decimals = 1, .icon = &L.trending_up } },
    }, 0..) |it, i| {
        _ = g.core.key(@as(u64, i));
        var card = g.card(.{});
        defer card.end();
        g.stat(it[0], it[1]).end();
    }
}
