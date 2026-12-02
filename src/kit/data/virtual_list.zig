//! 虚拟列表：迭代器只交出看得见的行，看不见的行根本不执行界面代码。
//!
//!   var list = g.virtualList("日志", lines.len, .{ .row_height = 20, .viewport = 600 });
//!   defer list.end();
//!   while (list.next()) |row| {
//!       defer row.end();
//!       _ = g.text(lines[row.index], .{});
//!   }
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
/// 这个文件本身就是组件（Part、Own、Props……都在这里）
const Component = @This();

pub const Part = enum {
    root,
    spacer_before,
    row,
    spacer_after,
    pub const component = "virtual_list";
};

pub const Look = struct {};

pub const Own = struct {
    row_height: ?f32 = null,
    viewport: ?f32 = null,
    overscan: ?usize = null,
};

pub const docs = .{
    .row_height = "固定行高（逻辑像素，默认 24）",
    .viewport = "首帧估计的视口高度（逻辑像素）；排版后使用实际高度",
    .overscan = "可见区外多建的行数，滚动时不闪",
};

pub const managed = .{ .row = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .height = .fill, .overflow = .scroll_y }, .a11y = .{ .role = .list } },
        .row = .{ .layout = .{ .shrink = .off }, .a11y = .{ .role = .listitem } },
        .spacer_before = spacer,
        .spacer_after = spacer,
    },
};

const spacer: ui.KitDiv = .{ .layout = .{ .shrink = .off }, .a11y = .{ .hidden = .on } };

pub const VirtualList = struct {
    el: ui.El(Component),
    next_index: usize,
    end_index: usize,
    count: usize,
    row_height: f32,

    pub fn next(list: *VirtualList) ?Row {
        if (list.next_index >= list.end_index) return null;
        const i = list.next_index;
        list.next_index += 1;
        _ = list.el.core.key(i);
        return .{ .index = i, .el = list.el.childWith(.row, "", &.{
            .raw = .{ .height_px = list.row_height },
            .a11y = .{ .position_in_set = @intCast(@min(i + 1, std.math.maxInt(i32))), .size_of_set = @intCast(@min(list.count, std.math.maxInt(i32))) },
        }) };
    }

    pub fn end(list: *VirtualList) void {
        if (list.end_index < list.count) {
            const remaining: f32 = @floatFromInt(list.count - list.end_index);
            list.el.leafWith(.spacer_after, "", &.{ .raw = .{ .height_px = remaining * list.row_height } });
        }
        list.el.close();
    }
};

pub const Row = struct {
    index: usize,
    el: ui.El(Component),
    pub fn end(r: Row) void {
        r.el.close();
    }
};

fn rowIndex(index: f32, count: usize) usize {
    return if (index >= @as(f32, @floatFromInt(count))) count else @intFromFloat(index);
}

pub fn virtualList(g: *Gui, label: []const u8, count: usize, o: Props) VirtualList {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .label = label, .role = if (count == 0) .group else .list } });
    const height = m.row_height orelse 24;
    const row_height = if (std.math.isFinite(height) and height > 0) height else 24;
    const scale = g.core.media.scale;
    const viewport = if (g.core.lastRect(el.id())) |r| r[3] / scale else @max(0, m.viewport orelse 480);
    const overscan = m.overscan orelse 4;
    const total = @as(f32, @floatFromInt(count)) * row_height;
    const offset = std.math.clamp(g.core.scrollOffset(el.id())[1] / scale, 0, @max(0, total - viewport));
    const first = rowIndex(@floor(offset / row_height), count);
    const last = rowIndex(@ceil((offset + viewport) / row_height), count);
    const start = first -| overscan;
    const stop = @min(count, last +| overscan);
    if (start > 0) el.leafWith(.spacer_before, "", &.{ .raw = .{ .height_px = @as(f32, @floatFromInt(start)) * row_height } });
    return .{ .el = el, .next_index = start, .end_index = stop, .count = count, .row_height = row_height };
}

test "定高虚拟列表：两倍缩放滚到末行，只构建可见行和缓冲行；数据缩短后回到有效范围" {
    const kit = @import("../root.zig");
    const D = struct {
        count: usize = 10_000,
        first: usize = 0,
        stop: usize = 0,
        fn build(g: *Gui, d: *@This()) void {
            var list = g.virtualList("日志", d.count, .{ .row_height = 20, .overscan = 2, .raw = .{ .height_px = 100 } });
            defer list.end();
            d.first = list.next_index;
            d.stop = list.end_index;
            while (list.next()) |row| {
                defer row.end();
                _ = g.text(g.fmt("行{d}", .{row.index}), .{});
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 200, .metrics = .{ .scale = 2 } });
    try h.frame();
    try h.frame();
    const root = try h.get(.{ .component = "virtual_list", .part = "root" });
    try std.testing.expectEqual(ui.Role.list, root.node.props.a11y.role);
    try std.testing.expectEqual(7, d.stop);
    try std.testing.expectApproxEqAbs(@as(f32, 399_800), g.core.scrollState(root.id()).?.max[1], 1);
    try h.scroll(.{ .component = "virtual_list", .part = "row" }, 2);
    try std.testing.expect(d.first > 0);
    const id = (try h.get(.{ .component = "virtual_list", .part = "root" })).id();
    g.core.scrollTo(id, 1, 399_800);
    try h.frame();
    try std.testing.expectEqual(9_993, d.first);
    try std.testing.expectEqual(10_000, d.stop);
    const row = try h.get(.{ .component = "virtual_list", .part = "row" });
    try std.testing.expectEqual(ui.Role.listitem, row.node.props.a11y.role);
    try std.testing.expectEqual(@as(i32, 9994), row.node.props.a11y.position_in_set.?);
    try std.testing.expectEqual(@as(i32, 10_000), row.node.props.a11y.size_of_set.?);
    try std.testing.expectEqual(@as(f32, 40), row.box.h);
    d.count = 2;
    try h.frame();
    try std.testing.expectEqual(0, d.first);
    try std.testing.expectEqual(2, d.stop);
    try std.testing.expectEqual(@as(f32, 0), g.core.scrollOffset(id)[1]);
    d.count = 0;
    try h.frame();
    try std.testing.expectEqual(ui.Role.group, (try h.get(.{ .component = "virtual_list", .part = "root" })).node.props.a11y.role);
    try std.testing.expectEqual(0, h.count(.{ .component = "virtual_list", .part = "row" }));
}
