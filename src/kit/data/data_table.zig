//! 数据表：列按行类型的字段名定义，字段名写错是编译错误；只建看得见的行；点表头排序。
//!
//!   _ = g.dataTable(Entity, "实体", rows, .{
//!       .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "名称", .sortable = true } },
//!       .sort = &app.sort,
//!   });
//!
//! 组件参数随行类型变（`Table(Row)` 是按行类型生成的组件），所以不进主题的登记表；部件覆盖照常用 `.parts`。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    header,
    header_cell,
    body,
    spacer_before,
    spacer_after,
    row,
    cell,
    empty,
    pub const component = "data_table";
};

pub const Look = struct {};

pub const Column = struct {
    title: []const u8,
    sortable: bool = false,
    width: ui.Size = .auto,
    /// 指定逻辑像素时覆盖尺寸档位。
    width_px: ?f32 = null,
};

/// 列定义：行类型的每个字段一个 `?Column`，不写就不显示
pub fn Columns(comptime Row: type) type {
    return std.enums.EnumFieldStruct(std.meta.FieldEnum(Row), ?Column, @as(?Column, null));
}

pub fn Sort(comptime Row: type) type {
    return struct { by: ?std.meta.FieldEnum(Row) = null, descending: bool = false };
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column }, .look = .{ .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md } }, .a11y = .{ .role = .grid } },
        .header = .{ .layout = .{ .direction = .row }, .look = .{ .background = .surface_alt }, .text = .{ .weight = .semibold }, .a11y = .{ .role = .row } },
        .header_cell = .{ .layout = .{ .padding = .{ .x = .sm }, .min_height = .control }, .text = .{ .wrap = .off, .truncate = .on }, .a11y = .{ .role = .columnheader } },
        .body = .{ .layout = .{ .direction = .column, .min_height = .none, .overflow = .scroll_y } },
        .spacer_before = spacer,
        .spacer_after = spacer,
        .row = .{ .layout = .{ .direction = .row }, .a11y = .{ .role = .row }, .states = .{ .hover = .{ .background = .fill_hover } } },
        .cell = .{ .layout = .{ .padding = .{ .x = .sm } }, .text = .{ .wrap = .off, .truncate = .on }, .a11y = .{ .role = .cell } },
        .empty = .{ .look = .{ .foreground = .text_muted } },
    },
};

const spacer: ui.KitDiv = .{ .layout = .{ .shrink = .off }, .a11y = .{ .hidden = .on } };

fn columnSize(col: Column) ui.KitDiv {
    var d: ui.KitDiv = .{ .layout = .{ .min_width = .none, .overflow = .clip } };
    if (col.width_px) |width| {
        d.raw.width_px = @max(0, width);
        d.layout.shrink = .off;
    } else if (col.width == .auto or col.width == .unset) {
        d.raw.grow = 1;
    } else {
        d.layout.width = col.width;
        d.layout.shrink = .off;
    }
    return d;
}

/// 按行类型生成的组件
pub fn Table(comptime Row: type) type {
    return struct {
        pub const Part = @import("data_table.zig").Part;
        pub const Own = struct {
            columns: ?Columns(Row) = null,
            /// 排序状态（受控）；不传时表格自己记
            sort: ?*Sort(Row) = null,
            row_height: ?f32 = null,
            viewport: ?f32 = null,
            data_version: ?u64 = null,
        };
        pub const docs = .{
            .columns = "列定义：行类型的每个字段一个可空的 Column",
            .sort = "排序状态（受控）；不传时表格自己记",
            .row_height = "行高（像素）",
            .viewport = "表体最大可见高度（逻辑像素）",
            .data_version = "当行数据变化时递增的版本；给出后相同版本跳过排序字段扫描，省略时自动识别原地修改",
        };
        pub const managed = .{ .root = .{ .a11y = .{.role} }, .cell = .{ .a11y = .{.role} } };
        pub const Props = ui.PropsOf(@This());
    };
}

fn SortCache(comptime Row: type) type {
    return struct {
        indices: std.ArrayList(u32) = .empty,
        rows_ptr: usize = 0,
        rows_len: usize = 0,
        sort: Sort(Row) = .{},
        valid: bool = false,
        data_version: ?u64 = null,
        values_hash: u64 = 0,

        pub fn deinit(self: *@This(), gpa: std.mem.Allocator) void {
            self.indices.deinit(gpa);
        }
    };
}

pub fn dataTable(g: *Gui, comptime Row: type, label: []const u8, rows: []const Row, o: Table(Row).Props) ui.Response {
    const C = Table(Row);
    const F = std.meta.FieldEnum(Row);
    const m = g.resolve(C, o);
    const el = g.open(C, label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    const columns = m.columns orelse Columns(Row){};
    const sort = m.sort orelse g.state(Sort(Row), el.id(), .{});
    const size = m.row_height orelse 28;
    const row_height = if (std.math.isFinite(size) and size > 0) size else 28;
    const viewport = @max(0, m.viewport orelse 560);
    el.patchRoot(&.{ .a11y = .{ .label = label } });

    const header = el.child(.header, "");
    inline for (@typeInfo(F).@"enum".field_names) |name| {
        if (@field(columns, name)) |col| {
            const f = @field(F, name);
            const mark: []const u8 = if (sort.by == f) (if (sort.descending) " ↓" else " ↑") else "";
            const title = if (mark.len == 0) col.title else g.fmt("{s}{s}", .{ col.title, mark });
            var div = columnSize(col);
            if (col.sortable) {
                div.input = .{ .focusable = .on, .cursor = .pointer };
                div.states = .{ .hover = .{ .background = .fill_hover }, .focus = .{ .ring = .accent } };
                div.look.ring_place = .inset;
                div.a11y.label = col.title;
                if (sort.by == f) div.a11y.description = g.t(if (sort.descending) .sort_descending else .sort_ascending);
            }
            _ = g.key(@backingInt(f));
            const cell_id = header.leafId(.header_cell, title, &div);
            if (col.sortable and g.input().clicked == cell_id) {
                if (sort.by != f) sort.* = .{ .by = f } else if (!sort.descending) sort.descending = true else sort.* = .{};
                g.core.wakeAt(g.input().time);
            }
        }
    }
    header.close();

    if (rows.len == 0) {
        el.leaf(.empty, g.t(.empty));
        return el.response();
    }

    const order = if (sort.by != null) sortedIndices(Row, g, el.id(), rows, sort.*, m.data_version) else null;
    const body = el.childWith(.body, "", &.{ .raw = .{ .max_height_px = viewport } });
    defer body.close();
    @import("../layout/scroll_area.zig").keyboardScroll(g, body, 1);
    const scale = g.core.media.scale;
    const visible = if (g.core.lastRect(body.id())) |r| r[3] / scale else viewport;
    const range = @import("virtual_list.zig").fixedRange(rows.len, row_height, visible, g.core.scrollOffset(body.id())[1] / scale, 2);
    if (range.start > 0) body.leafWith(.spacer_before, "", &.{ .raw = .{ .height_px = row_height * @as(f32, @floatFromInt(range.start)) } });
    for (range.start..range.stop) |i| {
        const index = if (order) |indices| indices[i] else @as(u32, @intCast(i));
        const r = &rows[index];
        _ = g.key(index);
        const row = body.childWith(.row, "", &.{ .layout = .{ .shrink = .off }, .raw = .{ .height_px = row_height } });
        defer row.close();
        inline for (@typeInfo(F).@"enum".field_names) |name| {
            if (@field(columns, name)) |col| {
                _ = g.key(@backingInt(@field(F, name)));
                row.leafWith(.cell, cellText(g, @field(r, name)), &columnSize(col));
            }
        }
    }
    if (range.stop < rows.len) body.leafWith(.spacer_after, "", &.{ .raw = .{ .height_px = row_height * @as(f32, @floatFromInt(rows.len - range.stop)) } });
    return el.response();
}

test "数据表：虚拟滚到末行、缩短和原地改值，表头与数据列保持同宽" {
    const kit = @import("../root.zig");
    const R = struct { id: u32, name: []const u8 };
    const D = struct {
        rows: []R,
        sort: Sort(R) = .{ .by = .id },
        fn build(g: *Gui, d: *@This()) void {
            _ = g.dataTable(R, "实体", d.rows, .{
                .columns = .{ .id = .{ .title = "编号", .width = .item_sm, .sortable = true }, .name = .{ .title = "名称" } },
                .row_height = 24,
                .viewport = 96,
                .sort = &d.sort,
            });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var data: [1000]R = undefined;
    for (&data, 0..) |*r, i| r.* = .{ .id = @intCast(data.len - i), .name = "名字" };
    var d: D = .{ .rows = &data };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 1200, .height = 500, .metrics = .{ .scale = 2 } });
    try h.frame();
    try h.frame();
    const body = try h.get(.{ .component = "data_table", .part = "body" });
    const body_id = body.id();
    const hdr = try h.get(.{ .role = .columnheader });
    const cell: ui.Query = .{ .component = "data_table", .part = "cell" };
    try std.testing.expectEqualStrings("1", (try h.get(cell)).node.text);
    try std.testing.expectApproxEqAbs(@as(f32, 288), hdr.box.w, 1);
    try std.testing.expectEqual(hdr.box.w, (try h.get(cell)).box.w);
    try std.testing.expectApproxEqAbs(@as(f32, 192), body.box.h, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 47808), g.core.scrollState(body_id).?.max[1], 1);
    g.core.scrollTo(body_id, 1, 47808);
    try h.frame();
    try std.testing.expect(h.find(.{ .component = "data_table", .part = "cell", .text = "1000" }) != null);
    try std.testing.expect(h.count(.{ .component = "data_table", .part = "row" }) < 12);
    d.rows = data[0..3];
    try h.frame();
    try std.testing.expectEqual(@as(usize, 3), h.count(.{ .component = "data_table", .part = "row" }));
    data[0].id = 2;
    try h.frame();
    try std.testing.expectEqualStrings("2", (try h.get(cell)).node.text);
    try h.press(.tab);
    try h.press(.enter);
    try h.frame();
    try std.testing.expect(d.sort.descending);
    try std.testing.expectEqualStrings("999", (try h.get(cell)).node.text);
    try std.testing.expectEqualStrings(g.t(.sort_descending), (try h.get(.{ .role = .columnheader })).node.props.a11y.description.?);
    d.rows = data[0..0];
    try h.frame();
    try std.testing.expect(h.find(.{ .component = "data_table", .part = "empty" }) != null);
}

test "排序：同一文字缓冲原地改写后重新排列，相同值保持原行序，数据版本可显式失效" {
    const kit = @import("../root.zig");
    const R = struct { title: []const u8 };
    var g = kit.testGui();
    defer g.deinit();
    var buf = [_]u8{'c'};
    const rows = [_]R{ .{ .title = &buf }, .{ .title = "b" }, .{ .title = "b" } };
    g.beginFrame(.{});
    defer g.endFrame();
    const by_title: Sort(R) = .{ .by = .title };
    const t = std.testing;
    try t.expectEqualSlices(u32, &.{ 1, 2, 0 }, sortedIndices(R, &g, 10, &rows, by_title, null));
    buf[0] = 'a';
    try t.expectEqualSlices(u32, &.{ 0, 1, 2 }, sortedIndices(R, &g, 10, &rows, by_title, null));
    _ = sortedIndices(R, &g, 20, &rows, by_title, 7);
    buf[0] = 'z';
    try t.expectEqualSlices(u32, &.{ 1, 2, 0 }, sortedIndices(R, &g, 20, &rows, by_title, 8));
}

fn cellText(g: *Gui, v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (T == []const u8) return v;
    return switch (@typeInfo(T)) {
        .int, .float => g.fmt("{d}", .{v}),
        .@"enum" => @tagName(v),
        .bool => if (v) "是" else "否",
        else => @compileError("数据表不会显示 " ++ @typeName(T)),
    };
}

fn sortedIndices(comptime Row: type, g: *Gui, id: u64, rows: []const Row, sort: Sort(Row), version: ?u64) []const u32 {
    const cache = g.state(SortCache(Row), id, .{});
    // 借用的切片和文字缓冲都可能原地更新；没给版本时只对当前排序列按值散列。
    const signature = if (version != null) 0 else blk: {
        var hash = std.hash.Wyhash.init(0);
        switch (sort.by.?) {
            inline else => |f| for (rows) |*row| {
                const val = @field(row, @tagName(f));
                if (@TypeOf(val) == []const u8) {
                    hash.update(std.mem.asBytes(&val.len));
                    hash.update(val);
                } else hash.update(std.mem.asBytes(&val));
            },
        }
        break :blk hash.final();
    };
    if (cache.valid and cache.data_version == version and cache.values_hash == signature and cache.rows_ptr == @intFromPtr(rows.ptr) and cache.rows_len == rows.len and std.meta.eql(cache.sort, sort))
        return cache.indices.items;
    cache.indices.resize(g.gpa(), rows.len) catch @panic("OOM");
    for (cache.indices.items, 0..) |*x, i| x.* = @intCast(i);
    if (sort.by) |by| {
        const Ctx = struct {
            rows: []const Row,
            by: std.meta.FieldEnum(Row),
            descending: bool,
            fn less(ctx: @This(), a: u32, b: u32) bool {
                const ord = switch (ctx.by) {
                    inline else => |f| compare(@field(ctx.rows[a], @tagName(f)), @field(ctx.rows[b], @tagName(f))),
                };
                if (ord == .eq) return a < b;
                return if (ctx.descending) ord == .gt else ord == .lt;
            }
        };
        std.sort.pdq(u32, cache.indices.items, Ctx{ .rows = rows, .by = by, .descending = sort.descending }, Ctx.less);
    }
    cache.* = .{ .indices = cache.indices, .rows_ptr = @intFromPtr(rows.ptr), .rows_len = rows.len, .sort = sort, .valid = true, .data_version = version, .values_hash = signature };
    return cache.indices.items;
}

fn compare(a: anytype, b: @TypeOf(a)) std.math.Order {
    const T = @TypeOf(a);
    if (T == []const u8) return std.mem.order(u8, a, b);
    return switch (@typeInfo(T)) {
        .int, .float => std.math.order(a, b),
        .@"enum" => std.math.order(@backingInt(a), @backingInt(b)),
        .bool => std.math.order(@intFromBool(a), @intFromBool(b)),
        else => @compileError("不能按 " ++ @typeName(T) ++ " 排序"),
    };
}
