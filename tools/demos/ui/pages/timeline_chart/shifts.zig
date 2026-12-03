// 设备的排班（按小时）：时间是 ISO 日期时间，刻度写成“时:分”；每个系列一种用途（生产、换模、保养），
// 同一台设备一天里排几段
const kit = @import("kit");
pub const source = @embedFile("shifts.zig");

const TC = kit.timeline_chart;

const items = [_]TC.Item{
    .{ .row = "1 号压铸机", .series = 0, .start = "2026-10-24T08:00", .end = "2026-10-24T11:30" },
    .{ .row = "1 号压铸机", .series = 1, .start = "2026-10-24T11:30", .end = "2026-10-24T12:15" },
    .{ .row = "1 号压铸机", .series = 0, .start = "2026-10-24T12:15", .end = "2026-10-24T17:00" },
    .{ .row = "2 号压铸机", .series = 2, .start = "2026-10-24T08:00", .end = "2026-10-24T10:00" },
    .{ .row = "2 号压铸机", .series = 0, .start = "2026-10-24T10:00", .end = "2026-10-24T18:30" },
    .{ .row = "数控 5 轴", .series = 0, .start = "2026-10-24T09:00", .end = "2026-10-24T13:00" },
    .{ .row = "数控 5 轴", .series = 1, .start = "2026-10-24T13:00", .end = "2026-10-24T13:40" },
    .{ .row = "数控 5 轴", .series = 0, .start = "2026-10-24T13:40", .end = "2026-10-24T20:00" },
};

pub fn demo(g: *kit.Gui) void {
    g.timelineChart("设备排班", &items, &.{
        .{ .label = "生产" },
        .{ .label = "换模", .color = .warning },
        .{ .label = "保养", .color = .info },
    }, .{ .row_height = 28, .date_format = .hour_minute });
}
