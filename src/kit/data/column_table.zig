//! 按字段定义列的静态表格。相邻值可逐层合并，单格也可跨行、跨列。数据和计算列由调用方提供。
const std = @import("std");
const kit = @import("../root.zig");
const ui = @import("ui");
const data = @import("data_table.zig");
const static = @import("table.zig");

pub const Span = struct { rows: usize = 1, columns: usize = 1 };

pub fn Options(comptime Row: type) type {
    const Field = std.meta.FieldEnum(Row);
    return struct {
        pub const docs = .{
            .columns = "要显示的字段，共用 DataTable 的列定义；数值默认靠结束边",
            .table = "透传给静态 Table，设置题注、密度、外框或交替底色",
            .merge_repeated = "依次合并各列上下相邻的相同值；后面的列受前面分组的边界限制",
            .cell_span = "给单格指定跨行和跨列数，优先于自动合并；零表示跳过该格",
            .row_key = "稳定的行键，不传时使用数据下标",
            .render_cell = "在格内绘制组件，返回 true 时采用该内容",
            .render_summary = "自定义页脚各格，返回 false 时沿用列合计或首格标签",
            .summary_label = "合计行首格的默认文字，省略时从语言包取",
            .empty = "没有数据时占满整行的文字，省略时从语言包取",
        };
        columns: data.Columns(Row),
        table: static.Props = .{},
        merge_repeated: []const Field = &.{},
        cell_span: ?*const fn (*const Row, Field, usize) ?Span = null,
        row_key: ?*const fn (*const Row) u64 = null,
        /// 回调在单元格作用域中运行，返回 true 表示内容已经由调用方渲染。
        render_cell: ?*const fn (*kit.Gui, *const Row, Field) bool = null,
        render_summary: ?*const fn (*kit.Gui, []const Row, Field) bool = null,
        summary_label: ?[]const u8 = null,
        empty: ?[]const u8 = null,
    };
}

test "列定义表：分组按列逐层合并，横向说明占两格，整数合计保留全部精度" {
    const R = struct { supplier: []const u8, kind: []const u8, title: []const u8, units: ?u64 };
    const D = struct {
        rows: []const R,
        fn span(r: *const R, field: std.meta.FieldEnum(R), _: usize) ?Span {
            if (r.units == null and field == .title) return .{ .columns = 2 };
            return null;
        }
        fn build(g: *kit.Gui, d: *@This()) void {
            g.columnTable(R, "询价", d.rows, .{
                .columns = .{ .supplier = .{ .title = "供应商" }, .kind = .{ .title = "类别" }, .title = .{ .title = "零件" }, .units = .{ .title = "数量", .sum = true } },
                .merge_repeated = &.{ .supplier, .kind },
                .cell_span = span,
            });
        }
    };
    const rows = [_]R{
        .{ .supplier = "甲厂", .kind = "机械", .title = "一号", .units = 9_007_199_254_740_993 },
        .{ .supplier = "甲厂", .kind = "机械", .title = "二号", .units = 2 },
        .{ .supplier = "甲厂", .kind = "钣金", .title = "待报价", .units = null },
        .{ .supplier = "乙厂", .kind = "钣金", .title = "三号", .units = 1 },
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .rows = &rows };
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const t_ = std.testing;
    try t_.expectEqual(@as(usize, 1), h.count(.{ .text = "甲厂" }));
    try t_.expectEqual(@as(usize, 2), h.count(.{ .text = "钣金" }));
    const boxes = h.arranged.?.boxes;
    const supplier = boxes[(try h.get(.{ .text = "甲厂" })).node.parent];
    const one = boxes[(try h.get(.{ .text = "一号" })).node.parent];
    const note = boxes[(try h.get(.{ .text = "待报价" })).node.parent];
    try t_.expectApproxEqAbs(one.y, supplier.y, 1);
    try t_.expectApproxEqAbs(note.y + note.h, supplier.y + supplier.h, 1);
    try t_.expect(note.w > one.w);
    try t_.expect(h.find(.{ .text = "9007199254740996" }) != null);
    try t_.expectEqualStrings("询价", (try h.get(.{ .role = .table })).node.props.a11y.label.?);
    d.rows = &.{};
    try h.frame();
    try t_.expect(h.find(.{ .text = "暂无数据" }) != null);
}

test "列定义表：相同列值连续超过 255 行保持同一格" {
    const R = struct { group: u8, index: usize };
    const D = struct {
        rows: [260]R = undefined,
        fn build(g: *kit.Gui, d: *@This()) void {
            g.columnTable(R, "分组明细", &d.rows, .{ .columns = .{ .group = .{ .title = "组" }, .index = .{ .title = "序号" } }, .merge_repeated = &.{.group} });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    for (&d.rows, 0..) |*r, i| r.* = .{ .group = 7, .index = i };
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 12000 });
    try h.frame();
    const merged = try h.get(.{ .component = "table_cell", .part = "root" });
    try std.testing.expectEqual(@as(u16, 260), merged.node.props.raw.row_span.?);
    const last = h.arranged.?.boxes[(try h.get(.{ .text = "259" })).node.parent];
    try std.testing.expectApproxEqAbs(merged.box.y + merged.box.h, last.y + last.h, 1);
}

fn repeated(g: *kit.Gui, comptime Row: type, rows: []const Row, o: Options(Row)) std.enums.EnumArray(std.meta.FieldEnum(Row), ?[]usize) {
    const F = std.meta.FieldEnum(Row);
    var result: std.enums.EnumArray(F, ?[]usize) = .initFill(null);
    if (o.merge_repeated.len == 0 or rows.len == 0) return result;
    const arena = g.core.arena();
    const boundaries = arena.alloc(bool, rows.len) catch @panic("OOM");
    @memset(boundaries, false);
    for (o.merge_repeated) |field| switch (field) {
        inline else => |f| {
            if (@field(o.columns, @tagName(f)) == null or result.get(f) != null) continue;
            const lengths = arena.alloc(usize, rows.len) catch @panic("OOM");
            var start: usize = 0;
            for (rows, 0..) |*row, i| {
                if (i != 0 and !boundaries[i] and data.compare(@field(row, @tagName(f)), @field(rows[start], @tagName(f))) == .eq) {
                    lengths[start] += 1;
                    lengths[i] = 0;
                } else {
                    boundaries[i] = true;
                    lengths[i] = 1;
                    start = i;
                }
            }
            result.set(f, lengths);
        },
    };
    return result;
}

fn total(g: *kit.Gui, comptime Row: type, rows: []const Row, comptime name: []const u8) ?[]const u8 {
    const Field = @FieldType(Row, name);
    const optional = @typeInfo(Field) == .optional;
    const T = if (optional) @typeInfo(Field).optional.child else Field;
    const Sum = switch (@typeInfo(T)) {
        .int => |i| @Int(i.signedness, i.bits + @bitSizeOf(usize)),
        .float => if (@bitSizeOf(T) > 64) T else f64,
        else => return null,
    };
    var sum: Sum = 0;
    var any = false;
    for (rows) |*row| {
        const value = @field(row, name);
        sum += if (optional) value orelse continue else value;
        any = true;
    }
    return if (any) g.fmt("{d}", .{sum}) else null;
}

pub fn columnTable(g: *kit.Gui, comptime Row: type, label: []const u8, rows: []const Row, o: Options(Row)) void {
    const F = std.meta.FieldEnum(Row);
    var shown: std.ArrayList(F) = .empty;
    const arena = g.core.arena();
    var footer = o.render_summary != null;
    inline for (@typeInfo(F).@"enum".field_names) |name| {
        if (@field(o.columns, name)) |col| {
            shown.append(arena, @field(F, name)) catch @panic("OOM");
            footer = footer or col.sum;
        }
    }
    var table_props = o.table;
    const count = @max(1, shown.items.len);
    table_props.columns = @intCast(@min(count, std.math.maxInt(u8)));
    if (count > std.math.maxInt(u8)) table_props.raw.grid_columns = @intCast(@min(count, std.math.maxInt(u16)));
    table_props.a11y.label = label;
    const table = g.table(table_props);
    defer table.end();
    for (shown.items) |field| switch (field) {
        inline else => |f| {
            const col = @field(o.columns, @tagName(f)).?;
            const align_ = data.columnAlign(@FieldType(Row, @tagName(f)), col);
            _ = g.key(@backingInt(f));
            g.tableHeaderCell(col.title, .{ .text = .{ .@"align" = align_ }, .layout = .{ .width = col.width }, .raw = .{ .width_px = col.width_px } });
        },
    };
    if (rows.len == 0 or shown.items.len == 0) {
        const cell = g.tableCell(.{ .layout = .{ .span = .full, .align_items = .center } });
        defer cell.end();
        _ = g.text(o.empty orelse g.t(.empty), .{ .tone = .muted });
        if (shown.items.len == 0) return;
    }

    const merged = repeated(g, Row, rows, o);
    const until = arena.alloc(usize, shown.items.len) catch @panic("OOM");
    @memset(until, 0);
    for (rows, 0..) |*row, i| {
        const key = if (o.row_key) |keyOf| keyOf(row) else @as(u64, i);
        for (shown.items, 0..) |field, j| {
            if (until[j] > i) continue;
            const custom = if (o.cell_span) |spanOf| spanOf(row, field, i) else null;
            var span = custom orelse Span{ .rows = if (merged.get(field)) |spans| spans[i] else 1 };
            if (span.rows == 0 or span.columns == 0) continue;
            span.rows = @min(span.rows, rows.len - i);
            span.columns = @min(span.columns, shown.items.len - j);
            for (j..j + span.columns) |k| if (until[k] > i) {
                span.columns = k - j;
                break;
            };
            @memset(until[j..][0..span.columns], i + span.rows);
            switch (field) {
                inline else => |f| {
                    const col = @field(o.columns, @tagName(f)).?;
                    const align_ = data.columnAlign(@FieldType(Row, @tagName(f)), col);
                    _ = g.key([2]u64{ key, @backingInt(f) });
                    const cell = g.tableCell(.{
                        .nowrap = col.nowrap,
                        .layout = .{ .span = if (span.columns > 1 and span.columns < 255) .of(@intCast(span.columns)) else .unset, .align_items = switch (align_) {
                            .end => .end,
                            .center => .center,
                            else => .start,
                        } },
                        .raw = .{ .column_span = if (span.columns >= 255) @intCast(@min(span.columns, std.math.maxInt(u16))) else null, .row_span = if (span.rows == 1) null else @intCast(@min(span.rows, std.math.maxInt(u16))) },
                    });
                    defer cell.end();
                    if (o.render_cell) |render| if (render(g, row, f)) continue;
                    _ = g.text(data.displayText(g, @field(row, @tagName(f)), col), .{});
                },
            }
        }
    }
    if (footer) for (shown.items, 0..) |field, j| switch (field) {
        inline else => |f| {
            const col = @field(o.columns, @tagName(f)).?;
            const align_ = data.columnAlign(@FieldType(Row, @tagName(f)), col);
            _ = g.key([1]u64{@backingInt(f)});
            const cell = g.tableCell(.{ .layout = .{ .align_items = switch (align_) {
                .end => .end,
                .center => .center,
                else => .start,
            } }, .look = .{ .background = .fill } });
            defer cell.end();
            if (o.render_summary) |render| if (render(g, rows, f)) continue;
            if (col.sum) {
                const text = if (total(g, Row, rows, @tagName(f))) |raw| (if (col.format) |format| format(g, raw) else raw) else col.empty_value orelse "—";
                _ = g.strong(text, .{});
            } else if (j == 0) _ = g.strong(o.summary_label orelse g.t(.table_summary), .{});
        },
    };
}
