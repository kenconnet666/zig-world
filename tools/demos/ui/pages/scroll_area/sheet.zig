// 两个方向都能滚的明细表：表格的视口两个方向都滚、限高；表头吸顶（sticky_header），行号固定在起始边（sticky），
// 滚到哪都看得到。金额保留两位小数
const kit = @import("kit");
pub const source = @embedFile("sheet.zig");

pub fn demo(g: *kit.Gui) void {
    const table = g.table(.{ .columns = 15, .density = .compact, .sticky_header = true, .a11y = .{ .label = "销售明细表" }, .layout = .{ .overflow = .scroll }, .raw = .{ .height_px = 288 } });
    defer table.end();
    g.tableHeaderCell("", .{ .sticky = true, .a11y = .{ .label = "行号" } });
    for ("ABCDEFGHIJKLMN") |c| g.tableHeaderCell(g.fmt("{c}", .{c}), .{ .text = .{ .@"align" = .center } });
    for (1..31) |row| {
        g.tableHeaderCell(g.fmt("{d}", .{row}), .{ .scope = .row, .sticky = true });
        for (0..14) |column| {
            const cents = (row * 7919 + column * 104729) % 100000;
            const cell = g.tableCell(.{ .nowrap = true, .layout = .{ .align_items = .end } });
            defer cell.end();
            _ = g.text(g.fmt("{d}.{d:0>2}", .{ cents / 100, cents % 100 }), .{});
        }
    }
}
