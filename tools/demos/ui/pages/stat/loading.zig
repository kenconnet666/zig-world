// 加载中：数值与变化量换成扫光的骨架，指标名照常显示；卡片的正文换成几行骨架
const kit = @import("kit");
pub const source = @embedFile("loading.zig");

const L = kit.lucide;
const State = struct { loading: bool = true };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    _ = g.switch_("加载中", &s.loading, .{});
    const grid = g.grid(.{ .layout = .{ .gap = .md, .balanced = .on }, .raw = .{ .min_item_em = 12 } });
    defer grid.end();
    {
        var card = g.card(.{});
        defer card.end();
        g.stat("项目总数", .{ .value = 6, .unit = "项", .icon = &L.clipboard_list, .loading = s.loading }).end();
    }
    {
        var card = g.card(.{});
        defer card.end();
        g.stat("实际销售额", .{ .value = 910.36, .min_decimals = 2, .unit = "万元", .icon = &L.japanese_yen, .change = 0.123, .change_label = "较上月", .loading = s.loading }).end();
    }
    var card = g.card(.{ .title = "本月说明" });
    defer card.end();
    const sk = g.skeletonScope(s.loading, .{});
    defer sk.end();
    g.prose("实际销售额按财务口径统计，每月 5 日更新上月数据。", .{});
}
