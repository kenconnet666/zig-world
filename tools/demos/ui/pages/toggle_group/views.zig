// 视图切换：单选，required 时至少保留一项，再点已选项不会取消（分段控件）
const kit = @import("kit");
pub const source = @embedFile("views.zig");

const L = kit.lucide;
const View = enum { list, board, grid, calendar };
const Period = enum { day, week, month, year };
const State = struct { view: View = .board, period: Period = .week };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .md, .wrap = .on } });
        defer row.end();
        {
            var grp = g.toggleGroup("视图", .{ .required = true });
            defer grp.end();
            _ = grp.option("列表", &s.view, View.list, .{ .icon = &L.list });
            _ = grp.option("看板", &s.view, View.board, .{ .icon = &L.columns_3 });
            _ = grp.option("卡片", &s.view, View.grid, .{ .icon = &L.layout_grid });
            _ = grp.option("日历", &s.view, View.calendar, .{ .icon = &L.calendar_days });
        }
        var grp = g.toggleGroup("时间范围", .{ .required = true, .size = .sm });
        defer grp.end();
        _ = grp.option("日", &s.period, Period.day, .{});
        _ = grp.option("周", &s.period, Period.week, .{});
        _ = grp.option("月", &s.period, Period.month, .{});
        _ = grp.option("年", &s.period, Period.year, .{});
    }
    _ = g.small(g.fmt("{s} · {s}：required 时至少保留一项，再点已选项不会取消（分段控件）", .{ @tagName(s.view), @tagName(s.period) }), .{ .tone = .muted });
}
