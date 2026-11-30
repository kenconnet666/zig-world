//! 虚拟列表：迭代器只交出看得见的行，看不见的行根本不建节点。一万行也只建几十行。
//!
//!   var list = ui.virtualList("日志", lines.len, .{ .row_height = 20, .viewport = 600 });
//!   defer list.end();
//!   while (list.next()) |row| {
//!       defer row.end();
//!       _ = ui.text(lines[row.index], .{});
//!   }
const std = @import("std");
const ui = @import("../ui/root.zig");

pub const Part = enum {
    root,
    spacer_before,
    row,
    spacer_after,
    pub const component = "virtual_list";
};

pub const Look = struct {};

pub const Options = struct {
    /// 行高（像素）。真实实现里由排版量出，或按档位换算
    row_height: f32 = 24,
    /// 可见区域高度（像素）。真实实现里来自上一帧的排版结果
    viewport: f32 = 480,
    /// 可见区外多建几行，滚动时不闪
    overscan: usize = 4,
    sx: ui.Sx = .{},
    parts: ui.PartStyles(Part) = .{},

    pub const docs = .{
        .row_height = "行高（像素）",
        .viewport = "可见区域高度（像素）",
        .overscan = "可见区外多建的行数",
        .sx = "改根部件的样式",
        .parts = "改部件的样式",
    };
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .base = .{ .direction = .column, .height = .fill } } },
};

pub const VirtualList = struct {
    el: ui.El(Part),
    next_index: usize,
    end_index: usize,
    count: usize,

    /// 下一行：打开一个行元素（身份按行号），调用方在里面建这一行的内容
    pub fn next(list: *VirtualList) ?Row {
        if (list.next_index >= list.end_index) return null;
        const i = list.next_index;
        list.next_index += 1;
        _ = list.el.ui.key(i);
        return .{ .index = i, .el = list.el.child(.row, "") };
    }

    pub fn end(list: *VirtualList) void {
        // 后面看不见的行用一个占位撑出滚动范围（真实实现里设高度）
        if (list.end_index < list.count) list.el.leaf(.spacer_after, "");
        list.el.close();
    }
};

pub const Row = struct {
    index: usize,
    el: ui.El(Part),
    pub fn end(r: Row) void {
        r.el.close();
    }
};

pub fn virtualList(u: *ui.Ui, label: []const u8, count: usize, o: Options) VirtualList {
    const el = u.open(Part, label, u.recipeParts(@TypeOf(recipe), &recipe, .{}), o.sx, o.parts);
    const offset = u.state(f32, el.id(), 0);
    if (u.input.hovered == el.id() and u.input.scroll != 0) {
        const max = @max(0, @as(f32, @floatFromInt(count)) * o.row_height - o.viewport);
        offset.* = std.math.clamp(offset.* + u.input.scroll * o.row_height, 0, max);
    }
    const first: usize = @intFromFloat(offset.* / o.row_height);
    const visible: usize = @intFromFloat(@ceil(o.viewport / o.row_height));
    const start = first -| o.overscan;
    const stop = @min(count, first + visible + o.overscan);
    if (start > 0) el.leaf(.spacer_before, "");
    return .{ .el = el, .next_index = start, .end_index = stop, .count = count };
}
