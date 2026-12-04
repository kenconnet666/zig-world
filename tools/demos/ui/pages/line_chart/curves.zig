const kit = @import("kit");
pub const source = @embedFile("curves.zig");

const days = [_][]const u8{ "周一", "周二", "周三", "周四", "周五", "周六", "周日" };
const visits = [_]?f64{ 820, 932, 901, 1290, 1330, 760, 680 };

const State = struct { curve: kit.xy_chart.Curve = .monotone };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var grp = g.toggleGroup("线的形状", .{ .required = true, .size = .sm });
        defer grp.end();
        _ = grp.option("折线", &s.curve, .linear, .{});
        _ = grp.option("平滑", &s.curve, .monotone, .{});
        _ = grp.option("阶梯", &s.curve, .step, .{});
    }
    _ = g.lineChart("一周访问量", &days, &.{.{ .label = "访问量", .values = &visits }}, .{ .curve = s.curve, .dots = .filled });
}
