// 同一个视口横向查看十四列、纵向查看三十行。金额保留两位小数。
const kit = @import("kit");
pub const source = @embedFile("sheet.zig");

pub fn demo(g: *kit.Gui) void {
    const table = g.table(.{ .columns = 15, .density = .compact, .a11y = .{ .label = "销售明细表" }, .layout = .{ .overflow = .scroll }, .raw = .{ .height_px = 288 } });
    defer table.end();
    g.tableHeaderCell("", .{ .a11y = .{ .label = "行号" } });
    for ("ABCDEFGHIJKLMN") |c| g.tableHeaderCell(g.fmt("{c}", .{c}), .{ .text = .{ .@"align" = .center } });
    for (1..31) |row| {
        g.tableHeaderCell(g.fmt("{d}", .{row}), .{ .scope = .row });
        for (0..14) |column| {
            const cents = (row * 7919 + column * 104729) % 100000;
            const cell = g.tableCell(.{ .nowrap = true, .layout = .{ .align_items = .end } });
            defer cell.end();
            _ = g.text(g.fmt("{d}.{d:0>2}", .{ cents / 100, cents % 100 }), .{});
        }
    }
}
