//! 只读订单一次准备数据，滚动不重复生成行。
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("orders.zig");
const Order = struct { id: u32, customer: []const u8, status: []const u8, amount: u32 };
const State = struct {
    rows: std.ArrayList(Order) = .empty,
    widths: kit.data_table.ColumnWidths(Order) = .{},
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.rows.deinit(gpa);
    }
};
const customers = [_][]const u8{ "青山设计", "明川机械", "海棠科技", "华岭制造" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.rows.items.len == 0) {
        s.rows.resize(g.gpa(), 10000) catch @panic("OOM");
        for (s.rows.items, 0..) |*row, i| row.* = .{ .id = @intCast(i + 1), .customer = customers[i % customers.len], .status = ([_][]const u8{ "待审核", "处理中", "已完成" })[i % 3], .amount = @intCast(50 + i * 31 % 8000) };
    }
    _ = g.dataTable(Order, "订单", s.rows.items, .{
        .columns = .{ .id = .{ .title = "订单号", .width_px = 110, .sortable = true, .filter = .text }, .customer = .{ .title = "客户", .sortable = true, .filter = .values }, .status = .{ .title = "状态", .width_px = 112, .filter = .{ .options = &.{ .{ .value = "待审核" }, .{ .value = "处理中" }, .{ .value = "已完成" } } } }, .amount = .{ .title = "金额", .width_px = 130, .sortable = true } },
        .resizable = true,
        .column_widths = &s.widths,
        .row_height = 32,
        .viewport = 320,
        .data_version = 0,
    });
}
