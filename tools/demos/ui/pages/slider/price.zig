// 价格区间：值是 [低, 高]，两个滑块不能交叉；marks 是刻度。拖动时实时写回，松手（或键盘改完）committed 才去查询
const kit = @import("kit");
pub const source = @embedFile("price.zig");

const State = struct { price: [2]f32 = .{ 800, 3500 }, committed: [2]f32 = .{ 800, 3500 }, rating: f32 = 4 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xl } });
    defer col.end();
    {
        const f = g.field("价格区间", .{ .description = "拖动时实时写回；松手（或键盘改完）时 committed 才去查询" });
        defer f.end();
        const texts = .{ g.fmt("¥{d}", .{s.price[0]}), g.fmt("¥{d}", .{s.price[1]}) };
        if (g.slider("价格区间", &s.price, .{
            .min = 0,
            .max = 5000,
            .step = 100,
            .marks = &.{ .{ .value = 0, .label = "¥0" }, .{ .value = 1000, .label = "¥1k" }, .{ .value = 2500, .label = "¥2.5k" }, .{ .value = 5000, .label = "¥5k+" } },
            .value_texts = texts,
        }).committed) s.committed = s.price;
    }
    _ = g.small(g.fmt("正在看 ¥{d}–¥{d}；已查询 ¥{d}–¥{d}", .{ s.price[0], s.price[1], s.committed[0], s.committed[1] }), .{ .tone = .muted });
    const f = g.field("最低评分", .{});
    defer f.end();
    _ = g.slider("最低评分", &s.rating, .{
        .min = 1,
        .max = 5,
        .tone = .success,
        .marks = &.{ .{ .value = 1, .label = "1 星" }, .{ .value = 2, .label = "2 星" }, .{ .value = 3, .label = "3 星" }, .{ .value = 4, .label = "4 星" }, .{ .value = 5, .label = "5 星" } },
        .value_text = g.fmt("{d} 星及以上", .{s.rating}),
    });
}
