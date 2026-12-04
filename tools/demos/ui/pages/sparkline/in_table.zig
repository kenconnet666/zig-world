// 表格里的一列走势：每行一条迷你图，高度跟行高；有缺的月份时折线在这里断开。
// tone 按走势选：单价降了是好事（success），涨了标危险色
const kit = @import("kit");
pub const source = @embedFile("in_table.zig");

const Part = struct { code: []const u8, name: []const u8, prices: []const ?f64 };

const parts = [_]Part{
    .{ .code = "SKU-21108", .name = "显示器支架", .prices = &.{ 128.6, 127.9, 126.2, 121.4, 119.4, 118.9, 116.8 } },
    .{ .code = "SKU-53214", .name = "线束卡箍", .prices = &.{ 3.2, 3.2, 3.3, null, 3.6, 3.7, 3.9 } },
    .{ .code = "SKU-11802", .name = "办公椅", .prices = &.{ 2150, 2120, 2080, 2075, 2060, 1990, 1985 } },
    .{ .code = "SKU-70431", .name = "包装胶带", .prices = &.{ 86, 88, 85, 91, 89, 93, 95 } },
};

pub fn demo(g: *kit.Gui) void {
    const tb = g.table(.{ .columns = 4 });
    defer tb.end();
    inline for (.{ "件号", "名称", "最新单价（元）", "近 7 个月" }) |h| g.tableHeaderCell(h, .{});
    for (parts, 0..) |p, i| {
        _ = g.core.key(@as(u64, i));
        cell(g, p.code, .start);
        cell(g, p.name, .start);
        cell(g, kit.number_field.display(g.core.arena(), p.prices[p.prices.len - 1].?, .{ .decimals = 1, .min_decimals = 1 }), .end);
        const c = g.tableCell(.{ .layout = .{ .align_items = .stretch }, .raw = .{ .width_px = 160 } });
        defer c.end();
        var first: f64 = 0;
        for (p.prices) |v| if (v) |x| {
            first = x;
            break;
        };
        g.sparkline(p.prices, .{ .tone = if (p.prices[p.prices.len - 1].? <= first) .success else .danger, .label = g.fmt("{s}近 7 个月单价", .{p.name}), .raw = .{ .height_em = 1.5 } });
    }
}

/// 一格文字（数字列靠结束边）
fn cell(g: *kit.Gui, text: []const u8, side: @import("ui").Align) void {
    const c = g.tableCell(.{ .nowrap = true, .layout = .{ .align_items = side } });
    defer c.end();
    _ = g.text(text, .{ .text = .{ .tabular = if (side == .end) .on else .unset } });
}
