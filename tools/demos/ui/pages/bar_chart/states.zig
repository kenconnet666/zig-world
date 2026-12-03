const kit = @import("kit");
pub const source = @embedFile("states.zig");

const names = [_][]const u8{ "A", "B", "C" };
const values = [_]?f64{ 40, 65, 52 };

const State = struct { loading: bool = false, empty: bool = false };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .lg, .wrap = .on } });
        defer row.end();
        _ = g.switch_("加载中", &s.loading, .{});
        _ = g.switch_("没有数据", &s.empty, .{});
    }
    _ = g.barChart("示例数据", if (s.empty) &.{} else &names, &.{.{ .label = "数值", .values = &values }}, .{ .loading = s.loading, .height_px = 200 });
}
