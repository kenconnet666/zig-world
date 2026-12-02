// 一千个可选的列：多选，始终虚拟滚动（只建看得见的几十个）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("columns.zig");

const common = [_][]const u8{ "订单号", "客户", "金额", "状态", "下单时间", "收货地址" };
var fields: [1000]kit.ListOption(u32) = undefined;
var names: [1000][24]u8 = undefined;
var ready = false;

const State = struct {
    visible: std.ArrayList(u32) = .empty,
    init: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.visible.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    if (!ready) {
        ready = true;
        for (&fields, 0..) |*f, i| f.* = .{
            .value = @intCast(i),
            .label = if (i < 6) common[i] else std.fmt.bufPrint(&names[i], "自定义字段 {d}", .{i - 5}) catch "",
            .group = if (i < 6) "常用" else "自定义",
        };
    }
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.init) {
        s.init = true;
        s.visible.appendSlice(g.core.gpa, &.{ 0, 1, 2, 3 }) catch {};
    }
    var c = g.card(.{ .padding = .sm });
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var lb = g.multiListbox("显示的列", &s.visible, &fields, .{ .raw = .{ .height_px = 16 * 16 } });
        _ = lb.end();
    }
    _ = g.small(g.core.fmt("显示 {d} 列 / 共 {d} 个字段", .{ s.visible.items.len, fields.len }), .{ .tone = .muted });
}
