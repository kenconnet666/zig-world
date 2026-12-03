// 目标线与下钻：各团队的实现销售对着年度指标；点一个团队（实际项目里跳到筛好条件的台账）
const kit = @import("kit");
pub const source = @embedFile("targets.zig");

const teams = [_][]const u8{ "华东大区", "华南大区", "华北大区", "西南大区" };
const committed = [_]?f64{ 420, 260, 310, 180 };
const realized = [_]?f64{ 318, 274, 196, 142 };

pub fn demo(g: *kit.Gui) void {
    const picked = g.state(?usize, g.core.scopeId(0), null);
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    const r = g.barChart("各团队的销售额对着指标", &teams, &.{
        .{ .label = "承诺值", .values = &committed },
        .{ .label = "实现值", .values = &realized },
    }, .{ .unit = "万元", .clickable = true, .targets = &.{
        .{ .value = 300, .label = "团队指标" },
        .{ .value = 200, .label = "保底", .color = .warning },
    } });
    if (r.clicked) |i| picked.* = i;
    _ = g.small(if (picked.*) |i| g.fmt("点了：{s}", .{teams[i]}) else "点一组柱子试试", .{ .tone = .muted });
}
