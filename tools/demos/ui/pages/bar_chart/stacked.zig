// 堆叠：同一季度的成本叠成一根柱子看总量；切到“占比”是 .percent，每根叠满 100%，只看构成的变化，
// 提示框里同时有金额与占比
const kit = @import("kit");
pub const source = @embedFile("stacked.zig");

const quarters = [_][]const u8{ "一季度", "二季度", "三季度", "四季度" };
const material = [_]?f64{ 120, 150, 110, 170 };
const labor = [_]?f64{ 80, 85, 90, 95 };
const overhead = [_]?f64{ 40, 45, 38, 52 };

const Mode = enum { amount, percent };

pub fn demo(g: *kit.Gui) void {
    const mode = g.state(Mode, g.core.scopeId(0), .amount);
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var grp = g.toggleGroup("显示方式", .{ .required = true, .size = .sm });
        defer grp.end();
        _ = grp.option("金额", mode, Mode.amount, .{});
        _ = grp.option("占比", mode, Mode.percent, .{});
    }
    _ = g.barChart("各季度成本构成", &quarters, &.{
        .{ .label = "材料", .values = &material },
        .{ .label = "人工", .values = &labor },
        .{ .label = "制造费用", .values = &overhead },
    }, .{ .unit = "万元", .stacked = if (mode.* == .percent) .percent else .stacked });
}
