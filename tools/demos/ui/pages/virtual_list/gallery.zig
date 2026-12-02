//! 一千张缩略图只构建窗口附近的项，输入编号后按起始边对齐。
const kit = @import("kit");
const pictures = @import("../image/root.zig");
pub const source = @embedFile("gallery.zig");

pub fn demo(g: *kit.Gui) void {
    const number = g.state(i32, g.core.scopeId(0), 500);
    const pic = g.state(pictures.Drawing, g.core.scopeId(1), .{});
    if (pic.source() == .loading) pic.load(g.gpa(), pictures.bracket);
    const plate = g.state(pictures.Drawing, g.core.scopeId(2), .{});
    if (plate.source() == .loading) plate.load(g.gpa(), pictures.plate);
    const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill, .gap = .md } });
    defer col.end();
    var list = g.virtualList("相册", 1000, .{ .horizontal = true, .row_height = 135, .overscan = 2, .raw = .{ .height_px = 136 } });
    while (list.next()) |row| {
        defer row.end();
        const tile = g.flex(.{ .layout = .{ .direction = .column }, .raw = .{ .width_px = 128 } });
        defer tile.end();
        _ = g.image(if (row.index % 2 == 0) pic.source() else plate.source(), g.fmt("第 {d} 张", .{row.index + 1}), .{ .raw = .{ .width_px = 128, .height_px = 128 } });
        const caption = g.flex(.{ .layout = .{ .position = .absolute, .inset = .{ .left = .xs, .bottom = .xs }, .padding = .{ .x = .xs } }, .look = .{ .background = .surface, .radius = .{ .all = .sm } }, .a11y = .{ .hidden = .on } });
        defer caption.end();
        _ = g.small(g.fmt("第 {d} 张", .{row.index + 1}), .{});
    }
    list.end();
    const bar = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm, .wrap = .on } });
    defer bar.end();
    _ = g.numberField("跳到第几张", number, .{ .min = 1, .max = 1000, .size = .sm });
    if (g.button("跳过去", .{ .size = .sm, .variant = .outline, .tone = .neutral }).clicked) _ = list.scrollToIndex(@intCast(number.* - 1), .start);
}
