// 横排：调整表格列的顺序；项多、放不下时外面的 ScrollArea 横向滚动
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
pub const source = @embedFile("columns.zig");

const L = kit.lucide;
const Column = struct { key: []const u8, label: []const u8, icon: *const ui.Vector };
const Columns = struct {
    pub fn key(c: *const Column) []const u8 {
        return c.key;
    }
    pub fn label(c: *const Column) []const u8 {
        return c.label;
    }
};

const State = struct {
    columns: [5]Column = .{
        .{ .key = "id", .label = "编号", .icon = &L.hash },
        .{ .key = "name", .label = "姓名", .icon = &L.user },
        .{ .key = "phone", .label = "电话", .icon = &L.phone },
        .{ .key = "email", .label = "邮箱", .icon = &L.mail },
        .{ .key = "joined", .label = "入职日期", .icon = &L.calendar_days },
    },
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const sa = g.scrollArea(.{ .axis = .x });
        defer sa.end();
        var list = g.sortable(Column, Columns, "表格列的顺序", &s.columns, .{ .orientation = .horizontal });
        defer list.end();
        while (list.next()) |row| {
            defer row.end();
            const line = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs } });
            defer line.end();
            g.icon(row.item.icon, .{});
            _ = g.text(row.item.label, .{});
        }
    }
    var labels: [5][]const u8 = undefined;
    for (s.columns, 0..) |c, i| labels[i] = c.label;
    _ = g.small(g.fmt("表头：{s}", .{std.mem.join(g.core.arena(), " | ", &labels) catch ""}), .{ .tone = .muted });
}
