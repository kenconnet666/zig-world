// 一排指标：按宽度换行，同一行里之间一条竖线；要引起注意的数用 tone 标红
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("group.zig");

const L = kit.lucide;
const Item = struct { label: []const u8, icon: *const ui.Vector, value: f64, urgent: bool = false };
const items = [_]Item{
    .{ .label = "超时", .icon = &L.alarm_clock, .value = 10, .urgent = true },
    .{ .label = "7 天内到期", .icon = &L.calendar_clock, .value = 6 },
    .{ .label = "待验收", .icon = &L.badge_check, .value = 5 },
    .{ .label = "可关闭", .icon = &L.package_check, .value = 0 },
};

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{ .variant = .outline, .padding = .md, .title = "需要处理" });
    defer card.end();
    const grp = g.statGroup(.{});
    defer grp.end();
    for (items, 0..) |it, i| {
        _ = g.core.key(@as(u64, i));
        var s = g.stat(it.label, .{ .value = it.value, .unit = "项", .icon = it.icon, .tone = if (it.urgent and it.value > 0) .danger else null });
        defer s.end();
        s.footer();
        if (it.value > 0) _ = g.link("去处理", .{}) else _ = g.small("没有", .{ .tone = .muted });
    }
}
