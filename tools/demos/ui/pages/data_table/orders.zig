//! 只读订单一次准备数据，滚动不重复生成行。
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("orders.zig");
const Order = struct { id: u32, customer: []const u8, status: []const u8, amount: u32 };
const State = struct {
    rows: std.ArrayList(Order) = .empty,
    widths: kit.data_table.ColumnWidths(Order) = .{},
    keyword: std.ArrayList(u8) = .empty,
    matches: std.ArrayList(Order) = .empty,
    version: u64 = 0,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.rows.deinit(gpa);
        s.keyword.deinit(gpa);
        s.matches.deinit(gpa);
    }
};
const customers = [_][]const u8{ "青山设计", "明川机械", "海棠科技", "华岭制造" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.rows.items.len == 0) {
        s.rows.resize(g.gpa(), 10000) catch @panic("OOM");
        for (s.rows.items, 0..) |*row, i| row.* = .{ .id = @intCast(i + 1), .customer = customers[i % customers.len], .status = ([_][]const u8{ "待审核", "处理中", "已完成" })[i % 3], .amount = @intCast(50 + (i * 31) % 8000) };
    }
    const column = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer column.end();
    {
        const bar = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .wrap = .on, .gap = .md } });
        defer bar.end();
        const search = g.textField("搜索订单", &s.keyword, .{ .placeholder = "订单号或客户", .icon = &kit.lucide.search, .clearable = true, .raw = .{ .width_px = 256 } });
        if (search.changed) {
            s.matches.clearRetainingCapacity();
            if (s.keyword.items.len != 0) {
                for (s.rows.items) |row| {
                    var buf: [10]u8 = undefined;
                    const id = std.fmt.bufPrint(&buf, "{d}", .{row.id}) catch unreachable;
                    if (std.mem.find(u8, id, s.keyword.items) != null or std.mem.find(u8, row.customer, s.keyword.items) != null) s.matches.append(g.gpa(), row) catch @panic("OOM");
                }
            }
            s.version +%= 1;
        }
        _ = g.small(if (s.keyword.items.len == 0) "共 10,000 单" else g.fmt("搜索命中 {d} 单", .{s.matches.items.len}), .{ .tone = .muted });
    }
    const rows = if (s.keyword.items.len == 0) s.rows.items else s.matches.items;
    _ = g.dataTable(Order, "订单", rows, .{
        .columns = .{ .id = .{ .title = "订单号", .width_px = 110, .sortable = true, .filter = .text }, .customer = .{ .title = "客户", .sortable = true, .filter = .values }, .status = .{ .title = "状态", .min_width_px = 112, .filter = .{ .options = &.{ .{ .value = "待审核" }, .{ .value = "处理中" }, .{ .value = "已完成" } } } }, .amount = .{ .title = "金额", .min_width_px = 130, .sortable = true } },
        .resizable = true,
        .column_widths = &s.widths,
        .row_height = 32,
        .viewport = 384,
        .data_version = s.version,
    });
}
