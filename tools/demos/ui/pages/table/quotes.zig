//! 询价比价单。单价和小计都以整数分保存，自定义格使用普通的 Small 和 StatusBadge。
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("quotes.zig");
const Status = enum { valid, expiring, missing };
const map: kit.badge.StatusMap(Status) = .init(.{
    .valid = .{ .label = "有效", .tone = .success },
    .expiring = .{ .label = "即将过期", .tone = .warning },
    .missing = .{ .label = "未报价" },
});
const Quote = struct { supplier: []const u8, category: []const u8, part: []const u8, quantity: u32, price: ?u64, subtotal: ?u64, status: Status };
const F = std.meta.FieldEnum(Quote);

fn quote(s: []const u8, c: []const u8, p: []const u8, q: u32, price: ?u64, status: Status) Quote {
    return .{ .supplier = s, .category = c, .part = p, .quantity = q, .price = price, .subtotal = if (price) |v| v * q else null, .status = status };
}
const quotes = [_]Quote{
    quote("华辰精密", "机械件", "显示器支架", 40, 12800, .valid),
    quote("华辰精密", "机械件", "铰链底座", 80, 7650, .valid),
    quote("华辰精密", "钣金件", "检修口盖板", 24, 21200, .expiring),
    quote("启航塑胶", "塑料件", "笔记本电脑", 12, 186000, .valid),
    quote("启航塑胶", "塑料件", "加强筋", 60, null, .missing),
    quote("远山钣金", "钣金件", "检修口盖板", 24, 19800, .valid),
};

/// 原值已经是十进制整数分，直接放千分位和小数点，合计也保留精度。
pub fn money(g: *kit.Gui, cents: []const u8) []const u8 {
    const negative = cents.len > 0 and cents[0] == '-';
    const digits = if (negative) cents[1..] else cents;
    const n = digits.len -| 2;
    var out: std.ArrayList(u8) = .empty;
    const a = g.core.arena();
    out.appendSlice(a, if (negative) "-¥" else "¥") catch @panic("OOM");
    if (n == 0) out.append(a, '0') catch @panic("OOM");
    for (digits[0..n], 0..) |b, i| {
        if (i != 0 and (n - i) % 3 == 0) out.append(a, ',') catch @panic("OOM");
        out.append(a, b) catch @panic("OOM");
    }
    out.append(a, '.') catch @panic("OOM");
    if (digits.len < 2) out.append(a, '0') catch @panic("OOM");
    out.appendSlice(a, digits[n..]) catch @panic("OOM");
    return out.items;
}
fn cell(g: *kit.Gui, r: *const Quote, f: F) bool {
    if (f == .status) {
        _ = g.statusBadge(map, r.status, .{});
    } else if (f == .price and r.price == null) {
        _ = g.small("工艺评审中，预计 10 月 30 日报价", .{ .tone = .muted });
    } else return false;
    return true;
}
fn summary(g: *kit.Gui, all: []const Quote, f: F) bool {
    if (f != .supplier) return false;
    _ = g.strong(g.fmt("{d} 项", .{all.len}), .{});
    return true;
}
fn span(r: *const Quote, f: F, _: usize) ?kit.column_table.Span {
    return if (r.price == null and f == .price) .{ .columns = 2 } else null;
}
pub fn demo(g: *kit.Gui) void {
    g.columnTable(Quote, "询价比价单", &quotes, .{
        .columns = .{ .supplier = .{ .title = "供应商" }, .category = .{ .title = "品类" }, .part = .{ .title = "零件" }, .quantity = .{ .title = "数量" }, .price = .{ .title = "单价", .format = money }, .subtotal = .{ .title = "小计", .format = money, .sum = true }, .status = .{ .title = "状态" } },
        .table = .{ .density = .compact },
        .merge_repeated = &.{ .supplier, .category },
        .cell_span = span,
        .render_cell = cell,
        .render_summary = summary,
    });
}
