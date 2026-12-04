//! 把一张表导出成 CSV（RFC 4180，同 vue-tsx-pro table/csv.ts）：第一行是表头，单元格是界面上看到的文字；开头带 BOM（Excel 按 UTF-8 读，
//! 中文不乱码），行之间是 CRLF。含逗号、引号、换行的格子加引号（引号写两遍）；以 = + - @ 制表符 回车开头、又不是数字的文字
//! 前面加 '，表格软件打开时不会当成公式执行（CSV 注入）。图表的“导出数据”用它。
//!
//!   const bytes = try csv.write(arena, &.{ "类目", "销售额（万元）" }, rows);   // rows: []const []const []const u8
const std = @import("std");

pub fn write(a: std.mem.Allocator, header: []const []const u8, rows: []const []const []const u8) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "\u{FEFF}");
    try line(a, &out, header);
    for (rows) |r| {
        try out.appendSlice(a, "\r\n");
        try line(a, &out, r);
    }
    return out.items;
}

fn line(a: std.mem.Allocator, out: *std.ArrayList(u8), cells: []const []const u8) !void {
    for (cells, 0..) |c, k| {
        if (k > 0) try out.append(a, ',');
        try field(a, out, c);
    }
}

/// 一格：先防公式，再按需加引号
fn field(a: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    const guard = text.len > 0 and std.mem.findScalar(u8, "=+-@\t\r", text[0]) != null and !numeric(text);
    const quote = std.mem.findAny(u8, text, "\",\r\n") != null;
    if (quote) try out.append(a, '"');
    if (guard) try out.append(a, '\'');
    for (text) |ch| {
        if (ch == '"') try out.append(a, '"');
        try out.append(a, ch);
    }
    if (quote) try out.append(a, '"');
}

/// 看起来是一个数（可以带千分位的逗号）：负数、“+3”不加 '
fn numeric(text: []const u8) bool {
    var buf: [64]u8 = undefined;
    var n: usize = 0;
    for (text) |ch| {
        if (ch == ',') continue;
        if (n == buf.len) return false;
        buf[n] = ch;
        n += 1;
    }
    _ = std.fmt.parseFloat(f64, buf[0..n]) catch return false;
    return true;
}

test "CSV：开头 BOM、CRLF，含逗号引号换行的加引号，公式开头的文字加 '，负数不加" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const rows = [_][]const []const u8{ &.{ "一月", "1,234.5", "-12" }, &.{ "=SUM(A1)", "说\"明\"", "两\n行" } };
    const out = try write(arena.allocator(), &.{ "类目", "销售额（万元）", "利润" }, &rows);
    try std.testing.expectEqualStrings("\u{FEFF}类目,销售额（万元）,利润\r\n一月,\"1,234.5\",-12\r\n'=SUM(A1),\"说\"\"明\"\"\",\"两\n行\"", out);
}
