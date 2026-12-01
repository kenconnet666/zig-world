//! 数据表：列按行类型的字段名定义，字段名写错是编译错误；只建看得见的行；点表头排序。
//!
//!   _ = ui.dataTable(Entity, "实体", rows, .{
//!       .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "名称", .sortable = true } },
//!       .sort = &app.sort,
//!   });
//!
//! 组件参数随行类型变（`Table(Row)` 是按行类型生成的组件），所以不进主题的登记表；部件覆盖照常用 `.parts`。
const std = @import("std");
const ui = @import("ui");
const Context = @import("../root.zig").Context;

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

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column }, .look = .{ .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md } }, .a11y = .{ .role = .grid } },
        .header = .{ .layout = .{ .direction = .row }, .look = .{ .background = .surface_alt }, .text = .{ .weight = .semibold }, .a11y = .{ .role = .row } },
        .header_cell = .{ .layout = .{ .padding = .{ .x = .sm } }, .input = .{ .cursor = .pointer }, .a11y = .{ .role = .columnheader }, .states = .{ .hover = .{ .background = .fill_hover } } },
        .body = .{ .layout = .{ .direction = .column, .overflow = .scroll_y } },
        .row = .{ .layout = .{ .direction = .row }, .a11y = .{ .role = .row }, .states = .{ .hover = .{ .background = .fill_hover } } },
        .cell = .{ .layout = .{ .padding = .{ .x = .sm } }, .a11y = .{ .role = .cell } },
        .empty = .{ .look = .{ .foreground = .text_muted } },
    },
};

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
        };
        pub const docs = .{
            .columns = "列定义：行类型的每个字段一个可空的 Column",
            .sort = "排序状态（受控）；不传时表格自己记",
            .row_height = "行高（像素）",
            .viewport = "表体可见高度（像素）",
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

        pub fn deinit(self: *@This(), gpa: std.mem.Allocator) void {
            self.indices.deinit(gpa);
        }
    };
}

pub fn dataTable(u: *Context, comptime Row: type, label: []const u8, rows: []const Row, o: Table(Row).Props) ui.Response {
    const C = Table(Row);
    const F = std.meta.FieldEnum(Row);
    const m = u.resolve(C, o);
    const el = u.open(C, label, &m, u.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    const columns = m.columns orelse Columns(Row){};
    const sort = m.sort orelse u.state(Sort(Row), el.id(), .{});
    const row_height = m.row_height orelse 28;
    const viewport = m.viewport orelse 560;

    const header = el.child(.header, "");
    inline for (@typeInfo(F).@"enum".field_names) |name| {
        if (@field(columns, name)) |col| {
            const f = @field(F, name);
            const mark: []const u8 = if (sort.by == f) (if (sort.descending) " ↓" else " ↑") else "";
            const title = if (mark.len == 0) col.title else u.fmt("{s}{s}", .{ col.title, mark });
            const cell_id = header.leafId(.header_cell, title, null);
            if (col.sortable and u.input().clicked == cell_id) {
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

    const body = el.child(.body, "");
    defer body.close();
    const offset = u.state(f32, body.id(), 0);
    if (u.input().hovered == body.id() and u.input().scroll != 0) {
        const max = @max(0, @as(f32, @floatFromInt(rows.len)) * row_height - viewport);
        offset.* = std.math.clamp(offset.* + u.input().scroll * row_height, 0, max);
    }
    const first: usize = @intFromFloat(offset.* / row_height);
    const stop = @min(rows.len, first + @as(usize, @intFromFloat(@ceil(viewport / row_height))) + 2);
    for (first..stop) |i| {
        const r = &rows[order[i]];
        _ = u.key(order[i]);
        const row = body.child(.row, "");
        defer row.close();
        inline for (@typeInfo(F).@"enum".field_names) |name| {
            if (@field(columns, name) != null) row.leaf(.cell, cellText(u, @field(r, name)));
        }
    }
    return el.response();
}

fn cellText(u: *Context, v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (T == []const u8) return v;
    return switch (@typeInfo(T)) {
        .int, .float => u.fmt("{d}", .{v}),
        .@"enum" => @tagName(v),
        .bool => if (v) "是" else "否",
        else => @compileError("数据表不会显示 " ++ @typeName(T)),
    };
}

fn sortedIndices(comptime Row: type, u: *Context, id: u64, rows: []const Row, sort: Sort(Row)) []const u32 {
    const cache = u.state(SortCache(Row), id, .{});
    if (cache.valid and cache.rows_ptr == @intFromPtr(rows.ptr) and cache.rows_len == rows.len and std.meta.eql(cache.sort, sort))
        return cache.indices.items;
    cache.indices.resize(u.gpa(), rows.len) catch @panic("OOM");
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
        .@"enum" => std.math.order(@backingInt(a), @backingInt(b)),
        .bool => std.math.order(@intFromBool(a), @intFromBool(b)),
        else => @compileError("不能按 " ++ @typeName(T) ++ " 排序"),
    };
}
