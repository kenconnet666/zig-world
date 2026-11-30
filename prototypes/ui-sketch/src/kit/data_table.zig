//! 数据表：列按行类型的字段名定义，字段名写错是编译错误；只建看得见的行（虚拟滚动）；点表头排序。
//!
//!   const Entity = struct { id: u32, name: []const u8, kind: Kind };
//!   _ = ui.dataTable(Entity, "实体", rows, .{
//!       .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "名称", .sortable = true } },
//!       .sort = &app.sort,
//!   });
//!
//! 和 vue-tsx-pro 的 DataTable 比：那边列是 `{ key: 'name', ... }` 的数组，键写错要靠类型体操才查得出；
//! 这里列定义的类型就是"行类型的每个字段一个可空的 Column"，取值、排序都按字段编译期展开。
const std = @import("std");
const ui = @import("../ui/root.zig");

pub const Part = enum {
    root,
    header,
    header_cell,
    body,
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
};

/// 列定义：行类型的每个字段一个 `?Column`，不写就不显示
pub fn Columns(comptime Row: type) type {
    return std.enums.EnumFieldStruct(std.meta.FieldEnum(Row), ?Column, @as(?Column, null));
}

pub fn Sort(comptime Row: type) type {
    return struct { by: ?std.meta.FieldEnum(Row) = null, descending: bool = false };
}

pub fn Options(comptime Row: type) type {
    return struct {
        columns: Columns(Row),
        /// 排序状态（受控）；不传时表格自己记
        sort: ?*Sort(Row) = null,
        row_height: f32 = 28,
        viewport: f32 = 560,
        sx: ui.Sx = .{},
        parts: ui.PartStyles(Part) = .{},
    };
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .base = .{ .direction = .column, .border = .border, .border_width = .xxs, .radius = .md } },
        .header = .{ .base = .{ .direction = .row, .background = .surface_alt, .weight = .semibold } },
        .header_cell = .{ .base = .{ .padding_x = .sm }, .hover = .{ .background = .fill_hover } },
        .row = .{ .base = .{ .direction = .row }, .hover = .{ .background = .fill_hover } },
        .cell = .{ .base = .{ .padding_x = .sm } },
        .empty = .{ .base = .{ .foreground = .text_muted } },
    },
};

/// 排好序的行下标：行数据、排序变了才重排（跨帧保存在表格的 id 上）
fn SortCache(comptime Row: type) type {
    return struct {
        indices: std.ArrayList(u32) = .empty,
        rows_ptr: usize = 0,
        rows_len: usize = 0,
        sort: Sort(Row) = .{ .by = null },
        valid: bool = false,

        pub fn deinit(self: *@This(), gpa: std.mem.Allocator) void {
            self.indices.deinit(gpa);
        }
    };
}

pub fn dataTable(u: *ui.Ui, comptime Row: type, label: []const u8, rows: []const Row, o: Options(Row)) ui.Response {
    const F = std.meta.FieldEnum(Row);
    const el = u.open(Part, label, u.recipeParts(@TypeOf(recipe), &recipe, .{}), o.sx, o.parts);
    defer el.close();
    const sort = o.sort orelse u.state(Sort(Row), el.id(), .{});

    // 表头：每个写了的列一个单元格，点可排序的列在 升序 → 降序 → 不排 之间切换
    const header = el.child(.header, "");
    inline for (@typeInfo(F).@"enum".field_names) |name| {
        if (@field(o.columns, name)) |col| {
            const f = @field(F, name);
            const mark: []const u8 = if (sort.by == f) (if (sort.descending) " ↓" else " ↑") else "";
            const title = if (mark.len == 0) col.title else u.fmt("{s}{s}", .{ col.title, mark });
            const cell_id = header.leafId(.header_cell, title, null);
            if (col.sortable and u.input.clicked == cell_id) {
                if (sort.by != f) sort.* = .{ .by = f } else if (!sort.descending) sort.descending = true else sort.* = .{};
            }
        }
    }
    header.close();

    if (rows.len == 0) {
        el.leaf(.empty, u.t(.empty));
        return el.response();
    }

    const order = sortedIndices(Row, u, el.id(), rows, sort.*);

    // 表体：只建看得见的行
    const body = el.child(.body, "");
    defer body.close();
    const offset = u.state(f32, body.id(), 0);
    if (u.input.hovered == body.id() and u.input.scroll != 0) {
        const max = @max(0, @as(f32, @floatFromInt(rows.len)) * o.row_height - o.viewport);
        offset.* = std.math.clamp(offset.* + u.input.scroll * o.row_height, 0, max);
    }
    const first: usize = @intFromFloat(offset.* / o.row_height);
    const stop = @min(rows.len, first + @as(usize, @intFromFloat(@ceil(o.viewport / o.row_height))) + 2);
    for (first..stop) |i| {
        const r = &rows[order[i]];
        _ = u.key(order[i]);
        const row = body.child(.row, "");
        defer row.close();
        inline for (@typeInfo(F).@"enum".field_names) |name| {
            if (@field(o.columns, name) != null) row.leaf(.cell, cellText(u, @field(r, name)));
        }
    }
    return el.response();
}

/// 单元格文字：字符串直接引用行数据（不复制），数字和枚举格式化进帧 arena
fn cellText(u: *ui.Ui, v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (T == []const u8) return v;
    return switch (@typeInfo(T)) {
        .int, .float => u.fmt("{d}", .{v}),
        .@"enum" => @tagName(v),
        .bool => if (v) "是" else "否",
        else => @compileError("数据表不会显示 " ++ @typeName(T)),
    };
}

fn sortedIndices(comptime Row: type, u: *ui.Ui, id: u64, rows: []const Row, sort: Sort(Row)) []const u32 {
    const cache = u.state(SortCache(Row), id, .{});
    if (cache.valid and cache.rows_ptr == @intFromPtr(rows.ptr) and cache.rows_len == rows.len and std.meta.eql(cache.sort, sort))
        return cache.indices.items;
    cache.indices.resize(u.gpa, rows.len) catch @panic("OOM");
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
                return if (ctx.descending) ord == .gt else ord == .lt;
            }
        };
        std.sort.pdq(u32, cache.indices.items, Ctx{ .rows = rows, .by = by, .descending = sort.descending }, Ctx.less);
    }
    cache.* = .{ .indices = cache.indices, .rows_ptr = @intFromPtr(rows.ptr), .rows_len = rows.len, .sort = sort, .valid = true };
    return cache.indices.items;
}

fn compare(a: anytype, b: @TypeOf(a)) std.math.Order {
    const T = @TypeOf(a);
    if (T == []const u8) return std.mem.order(u8, a, b);
    return switch (@typeInfo(T)) {
        .int, .float => std.math.order(a, b),
        .@"enum" => std.math.order(@intFromEnum(a), @intFromEnum(b)),
        .bool => std.math.order(@intFromBool(a), @intFromBool(b)),
        else => @compileError("不能按 " ++ @typeName(T) ++ " 排序"),
    };
}
