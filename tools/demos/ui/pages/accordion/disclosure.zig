// 单个展开区域：触发按钮先建，把它的返回值传给 collapsible；箭头展开时翻过来
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("disclosure.zig");

const L = kit.lucide;
const Sort = enum { relevance, sales, price };
const sorts = [_]kit.ListOption(Sort){ .{ .value = .relevance, .label = "综合" }, .{ .value = .sales, .label = "销量" }, .{ .value = .price, .label = "价格" } };
const State = struct {
    open: bool = false,
    keyword: std.ArrayList(u8) = .empty,
    min: ?f64 = 200,
    max: ?f64 = 800,
    sort: Sort = .relevance,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.keyword.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.keyword.items.len == 0) s.keyword.appendSlice(g.core.gpa, "机械键盘") catch {};
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const f = g.field("搜索商品", .{});
        defer f.end();
        _ = g.textField("搜索商品", &s.keyword, .{});
    }
    // 触发按钮靠左放（纵向的 Flex 里会被拉满整行）
    const r = g.button("高级筛选", .{
        .variant = .ghost,
        .tone = .neutral,
        .icon = &L.sliders_horizontal,
        .icon_end = &L.chevron_down,
        .layout = .{ .align_self = .start },
        .parts = &.{ .icon_end = .{ .look = .{ .rotate = if (s.open) .half else .none } } },
    });
    const c = g.collapsible(r, &s.open, .{}) orelse return;
    defer c.end();
    const grid = g.grid(.{ .layout = .{ .gap = .md }, .raw = .{ .min_item_em = 9 } });
    defer grid.end();
    {
        const f = g.field("最低价", .{});
        defer f.end();
        _ = g.numberField("最低价", &s.min, .{ .min = 0 });
    }
    {
        const f = g.field("最高价", .{});
        defer f.end();
        _ = g.numberField("最高价", &s.max, .{ .min = 0 });
    }
    const f = g.field("排序", .{});
    defer f.end();
    _ = g.select("排序", &s.sort, &sorts, .{});
}
