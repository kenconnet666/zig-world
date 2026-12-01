//! 虚拟列表：迭代器只交出看得见的行，看不见的行根本不执行界面代码。
//!
//!   var list = ui.virtualList("日志", lines.len, .{ .row_height = 20, .viewport = 600 });
//!   defer list.end();
//!   while (list.next()) |row| {
//!       defer row.end();
//!       _ = ui.text(lines[row.index], .{});
//!   }
const std = @import("std");
const ui = @import("ui");
const Context = @import("../root.zig").Context;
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
    .row_height = "行高（像素）；真实实现里由排版量出",
    .viewport = "可见区域高度（像素）；真实实现里来自上一帧的排版结果",
    .overscan = "可见区外多建的行数，滚动时不闪",
};

pub const managed = .{ .row = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .height = .fill, .overflow = .scroll_y }, .a11y = .{ .role = .listbox } },
        .row = .{ .a11y = .{ .role = .option } },
    },
};

pub const VirtualList = struct {
    el: ui.El(Component),
    next_index: usize,
    end_index: usize,
    count: usize,

    pub fn next(list: *VirtualList) ?Row {
        if (list.next_index >= list.end_index) return null;
        const i = list.next_index;
        list.next_index += 1;
        _ = list.el.core.key(i);
        return .{ .index = i, .el = list.el.child(.row, "") };
    }

    pub fn end(list: *VirtualList) void {
        if (list.end_index < list.count) list.el.leaf(.spacer_after, "");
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

pub fn virtualList(u: *Context, label: []const u8, count: usize, o: Props) VirtualList {
    const m = u.resolve(@This(), o);
    const el = u.open(@This(), label, &m, u.recipeParts(@TypeOf(recipe), &recipe, .{}));
    const row_height = m.row_height orelse 24;
    const viewport = m.viewport orelse 480;
    const overscan = m.overscan orelse 4;
    const offset = u.state(f32, el.id(), 0);
    if (u.input().hovered == el.id() and u.input().scroll != 0) {
        const max = @max(0, @as(f32, @floatFromInt(count)) * row_height - viewport);
        offset.* = std.math.clamp(offset.* + u.input().scroll * row_height, 0, max);
    }
    const first: usize = @intFromFloat(offset.* / row_height);
    const visible: usize = @intFromFloat(@ceil(viewport / row_height));
    const start = first -| overscan;
    const stop = @min(count, first + visible + overscan);
    if (start > 0) el.leaf(.spacer_before, "");
    return .{ .el = el, .next_index = start, .end_index = stop, .count = count };
}
