// 各端可空，倒序时对调；预算按元保存，输入框按万元显示和编辑。
const kit = @import("kit");
pub const source = @embedFile("range.zig");

const State = struct {
    saving: [2]?u64 = .{ 100000, 500000 },
    stores: [2]?u32 = .{ 20, null },
    price: [2]?f64 = .{ null, 1200 },
};

fn endpoint(g: *kit.Gui, value: anytype, suffix: []const u8, empty: []const u8) []const u8 {
    return if (value) |v| g.fmt("{d}{s}", .{ v, suffix }) else empty;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 16 } });
    defer grid.end();
    const column = kit.flex.Props{ .layout = .{ .direction = .column, .gap = .xs } };
    {
        const col = g.flex(column);
        defer col.end();
        {
            const f = g.field("预期收益量级", .{ .description = "填 50 和 10 试试：失焦后自动对调" });
            defer f.end();
            _ = g.numberRangeField("", &s.saving, .{ .scale = 10_000, .decimals = 2, .suffix = "万元", .min = 0 });
        }
        _ = g.text(g.fmt("保存的值：{s} ～ {s}", .{ endpoint(g, s.saving[0], " 元", "不限"), endpoint(g, s.saving[1], " 元", "不限") }), .{ .size = .sm, .tone = .muted });
    }
    {
        const col = g.flex(column);
        defer col.end();
        {
            const f = g.field("门店数量", .{ .description = "只填起：20 家以上" });
            defer f.end();
            _ = g.numberRangeField("", &s.stores, .{ .min = 0, .suffix = "家", .separator = "至" });
        }
        _ = g.text(g.fmt("值：[{s},{s}]", .{ endpoint(g, s.stores[0], "", "null"), endpoint(g, s.stores[1], "", "null") }), .{ .size = .sm, .tone = .muted });
    }
    const col = g.flex(column);
    defer col.end();
    {
        const f = g.field("单价", .{ .description = "筛选栏里常用：浅底、小号、胶囊形" });
        defer f.end();
        _ = g.numberRangeField("", &s.price, .{ .min = 0, .prefix = "$", .variant = .soft, .size = .sm, .radius = .full });
    }
    _ = g.text(g.fmt("值：[{s},{s}]", .{ endpoint(g, s.price[0], "", "null"), endpoint(g, s.price[1], "", "null") }), .{ .size = .sm, .tone = .muted });
}
