// 开始日加几个工作日，按工作日历跳过节假日：国庆前后开始的几件事，只按周末算与按工作日历（放假、调休补班）对照
const kit = @import("kit");
pub const source = @embedFile("calendar.zig");
const dl = kit.deadline_badge;

const today = "2026-10-09";
const holidays: kit.WorkCalendar = .{
    .holidays = &.{.{ dl.day("2026-10-01"), dl.day("2026-10-08") }},
    .workdays = &.{ dl.day("2026-09-27"), dl.day("2026-10-10") },
};

const rows = [_]struct { name: []const u8, code: []const u8, start: []const u8, workdays: i32 }{
    .{ .name = "资料审核", .code = "PO-2026-0187", .start = "2026-09-28", .workdays = 3 },
    .{ .name = "财务复核", .code = "PO-2026-0233", .start = "2026-09-28", .workdays = 10 },
    .{ .name = "方案评审", .code = "PO-2026-0214", .start = "2026-09-25", .workdays = 5 },
    .{ .name = "供应商报价回复", .code = "PO-2026-0102", .start = "2026-09-30", .workdays = 2 },
    .{ .name = "验收结论确认", .code = "PO-2026-0308", .start = "2026-10-09", .workdays = 1 },
    .{ .name = "计划调整审批", .code = "PO-2026-0276", .start = "2026-10-08", .workdays = 5 },
};

/// 截止日（次要色）和时限标记，中间一个空格的距离
fn due(g: *kit.Gui, start: []const u8, workdays: i32, cal: *const kit.WorkCalendar) void {
    const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs } });
    defer row.end();
    var buf: [10]u8 = undefined;
    // 文字要活到这一帧画完：从栈上的缓冲区复制到帧分配器
    _ = g.small(g.core.fmt("{s}", .{dl.format(&buf, dl.addWorkdays(cal, dl.parse(start).?, workdays))}), .{ .tone = .muted });
    _ = g.deadlineBadge(.{ .start = start, .workdays = workdays, .today = today }, .{});
}

pub fn demo(g: *kit.Gui) void {
    const tb = g.table(.{ .columns = 5, .density = .compact, .a11y = .{ .label = "国庆前后开始的事项" } });
    defer tb.end();
    g.tableHeaderCell("事项", .{});
    g.tableHeaderCell("开始", .{});
    g.tableHeaderCell("时限", .{ .layout = .{ .justify = .end } });
    g.tableHeaderCell("只按周末", .{});
    g.tableHeaderCell("按工作日历", .{});
    for (rows, 0..) |r, i| {
        _ = g.core.key(i);
        {
            const c = g.tableCell(.{});
            defer c.end();
            _ = g.text(r.name, .{});
            _ = g.small(r.code, .{ .tone = .muted });
        }
        {
            const c = g.tableCell(.{ .nowrap = true });
            defer c.end();
            _ = g.text(r.start, .{ .numeric = true });
        }
        {
            const c = g.tableCell(.{ .nowrap = true, .layout = .{ .align_items = .end } });
            defer c.end();
            _ = g.text(g.core.fmt("{d} 个工作日", .{r.workdays}), .{ .numeric = true });
        }
        {
            const c = g.tableCell(.{ .nowrap = true });
            defer c.end();
            due(g, r.start, r.workdays, &kit.WorkCalendar.weekdays);
        }
        const c = g.tableCell(.{ .nowrap = true });
        defer c.end();
        // 这一格里的时限标记按节假日历算（对面是包一层 Provider）
        g.provide(kit.WorkCalendar, holidays);
        due(g, r.start, r.workdays, &holidays);
    }
}
