// 正文换页仅更新当前项。重建期间仍保留滚动位置和用户的键盘焦点。
const kit = @import("kit");
pub const source = @embedFile("reveal.zig");

pub fn demo(g: *kit.Gui) void {
    const current = g.state(usize, g.core.scopeId(0), 0);
    const row = g.flex(.{ .layout = .{ .gap = .sm } });
    if (g.button("第一章", .{ .size = .sm }).clicked) current.* = 0;
    if (g.button("最后一章", .{ .size = .sm }).clicked) current.* = 29;
    row.end();
    const area = g.scrollArea(.{ .raw = .{ .width_px = 240, .height_px = 144 }, .a11y = .{ .role = .region, .label = "章节滚动区" } });
    defer area.end();
    const nav = g.navList("章节索引", .{});
    defer nav.end();
    for (0..30) |i| {
        const label = if (i == 29) "第三十章：跨团队的设备资产盘点与年度复核" else g.fmt("第 {d} 章", .{i + 1});
        if (g.key(i).navItem(label, .{ .current = current.* == i, .badge = if (i == 29) 130 else null }).clicked) current.* = i;
    }
}
