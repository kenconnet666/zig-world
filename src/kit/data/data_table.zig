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
const filter = @import("table_filter.zig");
pub const FilterState = filter.State;
pub const FilterOption = filter.Option;

pub const Part = enum {
    root,
    header,
    header_cell,
    header_label,
    filter_trigger,
    filter_panel,
    filter_search,
    filter_options,
    filter_option,
    filter_clear,
    resizer,
    body,
    spacer_before,
    spacer_after,
    row,
    /// 当前行起始边的竖线
    active_edge,
    cell,
    /// 给了 render_cell 时，没自己画的格子里的文字（格子变成容器）
    cell_text,
    empty,
    pub const component = "data_table";
};

pub const Look = struct {};

pub const Column = struct {
    pub const docs = .{
        .title = "表头显示并朗读的名称，必填",
        .sortable = "允许点击表头或按回车，在升序、降序、原顺序间切换",
        .filter = "筛选模式：按不同值多选、自定义选项或输入关键字",
        .editable = "受控编辑入口中允许编辑此列，提交后由调用方校验写回",
        .width = "逻辑尺寸档位；自动列分享剩余宽度",
        .width_px = "指定逻辑像素列宽，覆盖尺寸档位",
        .min_width_px = "最小逻辑像素宽度，自动列默认预留 120 像素",
        .max_width_px = "最大逻辑像素宽度，拖动和键盘调宽时也受此限",
        .resizable = "覆盖整表的可调宽设置，双击手柄恢复列定义",
        .alignment = "文字对齐，未指定时数字靠结束边，其余靠起始边",
        .nowrap = "单元格内容保持一行",
        .empty_value = "空值的显示文字，默认显示破折号",
        .format = "将非空值格式化成显示文字；排序、筛选及提交使用原值",
        .sum = "ColumnTable 在页脚合计该列",
    };

    title: []const u8,
    sortable: bool = false,
    filter: ?@import("table_filter.zig").Mode = null,
    /// 可编辑表格里的这一列可进入编辑；只读入口始终只展示。
    editable: bool = false,
    width: ui.Size = .auto,
    /// 指定逻辑像素时覆盖尺寸档位。
    width_px: ?f32 = null,
    /// 可用列宽的逻辑像素范围。自动列未指定最小宽度时保留 120px。
    min_width_px: ?f32 = null,
    max_width_px: ?f32 = null,
    resizable: ?bool = null,
    alignment: ui.TextAlign = .unset,
    nowrap: bool = true,
    empty_value: ?[]const u8 = null,
    /// 将非空值的原始文字格式化用于显示。筛选、排序和提交仍使用原值。
    format: ?*const fn (*Gui, []const u8) []const u8 = null,
    /// 静态明细表页脚合计这一列。
    sum: bool = false,
};

/// 列定义：行类型的每个字段一个 `?Column`，不写就不显示
pub fn Columns(comptime Row: type) type {
    return std.enums.EnumFieldStruct(std.meta.FieldEnum(Row), ?Column, @as(?Column, null));
}

/// 拖过的列按字段保存宽度；null 表示恢复列定义。
pub fn ColumnWidths(comptime Row: type) type {
    return std.enums.EnumFieldStruct(std.meta.FieldEnum(Row), ?f32, @as(?f32, null));
}

pub fn Sort(comptime Row: type) type {
    return struct { by: ?std.meta.FieldEnum(Row) = null, descending: bool = false };
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .min_width = .none, .overflow = .scroll_x }, .look = .{ .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md } }, .a11y = .{ .role = .grid } },
        .header = .{ .layout = .{ .direction = .row }, .a11y = .{ .role = .row } },
        // 同静态 Table 和对面 tablePartStyles.headerCell：浅底、次要色、字号 sm、字重 medium、左右 md、底边一条边框色的线；上下内边距按密度
        .header_cell = .{
            .layout = .{ .padding = .{ .x = .md } },
            .look = .{ .background = .fill, .foreground = .text_muted, .border = .{ .width = .xxs, .color = .border, .sides = .bottom } },
            .text = .{ .size = .sm, .weight = .medium, .wrap = .off, .truncate = .on },
            .a11y = .{ .role = .columnheader },
        },
        .body = .{ .layout = .{ .direction = .column, .min_height = .none, .overflow = .scroll_y } },
        .spacer_before = spacer,
        .spacer_after = spacer,
        .row = .{ .layout = .{ .direction = .row }, .a11y = .{ .role = .row }, .states = .{ .hover = .{ .background = .fill_hover } } },
        // 同对面 tablePartStyles.cell：左右 md、底边一条淡线、数字等宽（金额、数量、日期上下对齐）
        .cell = .{
            .layout = .{ .padding = .{ .x = .md }, .justify = .center },
            .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } },
            .text = .{ .wrap = .off, .truncate = .on, .tabular = .on },
            .a11y = .{ .role = .cell },
        },
        .cell_text = .{ .layout = .{ .min_width = .none }, .text = .{ .wrap = .off, .truncate = .on }, .a11y = .{ .hidden = .on } },
        // 主从视图里正在看的一行：起始边一条 3px 的强调色竖线（同对面 activeEdge 的 inset 3px 阴影，不占排版）
        .active_edge = .{
            .layout = .{ .position = .absolute, .inset = .{ .left = .none, .top = .none, .bottom = .none } },
            .look = .{ .background = .accent },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
            .raw = .{ .width_px = 3 },
        },
        .empty = .{ .look = .{ .foreground = .text_muted } },
    },
};

const spacer: ui.KitDiv = .{ .layout = .{ .shrink = .off }, .a11y = .{ .hidden = .on } };

fn autoMinimum(col: Column) f32 {
    return @max(0, col.min_width_px orelse @min(120, col.max_width_px orelse std.math.inf(f32)));
}

pub fn columnAlign(comptime T: type, col: Column) ui.TextAlign {
    if (col.alignment != .unset) return col.alignment;
    const V = if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
    return switch (@typeInfo(V)) {
        .int, .float => .end,
        else => .start,
    };
}

fn columnSize(comptime T: type, col: Column) ui.KitDiv {
    var d: ui.KitDiv = .{ .layout = .{ .min_width = .none, .overflow = .clip } };
    d.text.@"align" = columnAlign(T, col);
    if (!col.nowrap) {
        d.text.wrap = .on;
        d.text.truncate = .off;
    }
    d.raw.min_width_px = col.min_width_px;
    if (col.max_width_px) |max| d.raw.max_width_px = @max(max, col.min_width_px orelse 0);
    if (col.width_px) |width| {
        d.raw.width_px = width;
        d.layout.shrink = .off;
    } else if (col.width == .auto or col.width == .unset or col.width == .fill) {
        d.raw.width_px = autoMinimum(col);
        d.raw.grow = 1;
        d.layout.shrink = .off;
    } else {
        d.layout.width = col.width;
        d.layout.shrink = .off;
    }
    return d;
}

pub const CellChange = @import("table_edit.zig").Change;

/// 行的色调：整行浅色底（导入校验的错误行、即将超期的行）
pub const RowTone = enum { info, success, warning, danger };

/// 按行类型生成的组件
pub fn Table(comptime Row: type) type {
    return struct {
        pub const Part = @import("data_table.zig").Part;
        pub const Own = struct {
            columns: ?Columns(Row) = null,
            /// 排序状态（受控）；不传时表格自己记
            sort: ?*Sort(Row) = null,
            filters: ?*FilterState(Row) = null,
            filter_match: ?*const fn (*const Row, std.meta.FieldEnum(Row), []const []const u8) ?bool = null,
            /// 密度：表头格的上下内边距和默认行高；compact 时字号也小一档（同静态 Table）
            density: ?@import("table.zig").Density = null,
            row_height: ?f32 = null,
            viewport: ?f32 = null,
            data_version: ?u64 = null,
            resizable: ?bool = null,
            column_widths: ?*ColumnWidths(Row) = null,
            /// 主从视图里正在看的一行（rows 里的下标）：整行品牌色浅底、起始边一条竖线、读屏 current；点一行就把它设成这一行
            active: ?*?usize = null,
            /// 行的色调：整行浅色底、悬停深一档；当前行的品牌色压过它
            row_tone: ?*const fn (*const Row) ?RowTone = null,
            /// 自定义单元格（同 ColumnTable）：在格子作用域里运行，返回 true 表示内容已经画了，false 时照常显示文字
            render_cell: ?*const fn (*Gui, *const Row, std.meta.FieldEnum(Row)) bool = null,
        };
        pub const docs = .{
            .columns = "列定义：行类型的每个字段一个可空的 Column",
            .sort = "排序状态（受控）；不传时表格自己记",
            .filters = "各列筛选值，用 set 恢复已保存的条件；不传时表格自己记",
            .filter_match = "自定义每列的匹配，返回 null 时采用该列默认规则",
            .resizable = "列标题的结束边可以拖动或用左右键调宽，双击恢复列定义",
            .column_widths = "按字段保存用户调整后的逻辑像素宽度；不传时由组件保存",
            .density = "密度：compact 紧凑（字号小一档）、standard 标准（默认）、comfortable 宽松；定表头的上下内边距和默认行高",
            .row_height = "定高虚拟行的逻辑像素高度；默认按密度：紧凑 27、标准 36、宽松 43（一行文字加上下内边距和底线）。有列写了 nowrap = false 时行高按内容（至少这么高），表体按量出来的行高虚拟化",
            .viewport = "表体最大可见高度，逻辑像素，默认 560",
            .data_version = "当行数据变化时递增的版本；给出后相同版本跳过排序字段扫描，省略时自动识别原地修改",
            .active = "主从视图里正在看的一行（rows 里的下标）：整行品牌色浅底、起始边一条竖线、读屏念当前项；点一行就把它设成这一行（打开详情抽屉），只是鼠标的捷径：行里要有键盘能到的入口",
            .render_cell = "在格内绘制组件（状态徽标、链接按钮），返回 true 时采用该内容；读屏名称、排序和筛选仍用列的显示文字；可编辑的列不走它",
            .row_tone = "行的色调（info / success / warning / danger）：导入校验的错误行、即将超期的行整行着浅色底，悬停深一档；返回 null 不着色",
        };
        pub const sub = .{
            .filter_trigger = @import("../base/button.zig"),
            .filter_panel = @import("../overlay/popover.zig"),
            .filter_search = @import("../input/text_field.zig"),
            .filter_options = @import("../layout/scroll_area.zig"),
            .filter_option = @import("../input/choice.zig"),
            .filter_clear = @import("../base/button.zig"),
            .resizer = @import("../layout/resize_handle.zig"),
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
        filter_signature: u64 = 0,
        matcher: @FieldType(filter.Query(Row), "match") = null,

        pub fn deinit(self: *@This(), gpa: std.mem.Allocator) void {
            self.indices.deinit(gpa);
        }
    };
}

pub fn dataTable(g: *Gui, comptime Row: type, label: []const u8, rows: []const Row, o: Table(Row).Props) ui.Response {
    return render(g, Row, label, rows, o, {});
}

/// key_field 指定稳定且唯一的行键。change 只在提交的那一帧有效；调用方校验后写回自己的集合。
pub fn editableDataTable(g: *Gui, comptime Row: type, comptime key_field: std.meta.FieldEnum(Row), label: []const u8, rows: []const Row, o: Table(Row).Props) @import("table_edit.zig").Result(Row, key_field) {
    var edit: @import("table_edit.zig").Driver(Row, key_field) = .{};
    const response = render(g, Row, label, rows, o, &edit);
    return .{ .response = response, .change = edit.change };
}

fn render(g: *Gui, comptime Row: type, label: []const u8, rows: []const Row, o: Table(Row).Props, edit: anytype) ui.Response {
    const editable = @TypeOf(edit) != void;
    const C = Table(Row);
    const F = std.meta.FieldEnum(Row);
    const m = g.resolve(C, o);
    const el = g.open(C, label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    var columns = m.columns orelse Columns(Row){};
    const widths = m.column_widths orelse g.state(ColumnWidths(Row), el.id(), .{});
    inline for (@typeInfo(F).@"enum".field_names) |name| if (@field(columns, name)) |*col| {
        const override = @field(widths.*, name);
        const lo = @max(0, col.min_width_px orelse if (override != null) @as(f32, 64) else 0);
        if (override orelse col.width_px) |w| {
            if (std.math.isFinite(w)) col.width_px = std.math.clamp(w, lo, @max(lo, col.max_width_px orelse std.math.inf(f32))) else col.width_px = null;
        }
    };
    if (editable) edit.bind(g, el.id(), rows, columns);
    var filters = m.filters;
    const sort = m.sort orelse g.state(Sort(Row), el.id(), .{});
    const density = m.density orelse .standard;
    const default_height: f32 = switch (density) {
        .compact => 27,
        .standard => 36,
        .comfortable => 43,
    };
    const size = m.row_height orelse default_height;
    const row_height = if (std.math.isFinite(size) and size > 0) size else default_height;
    // 紧凑时字号小一档（同静态 Table）；表头格的上下内边距按密度
    if (density == .compact) el.patchRoot(&.{ .text = .{ .size = .sm } });
    const header_pad: ui.Space = switch (density) {
        .compact => .xs,
        .standard => .sm,
        .comfortable => .md,
    };
    const viewport = @max(0, m.viewport orelse 560);
    el.patchRoot(&.{ .a11y = .{ .label = label, .role = if (editable) .grid else .table } });

    var minimum: f32 = 0;
    const header = el.child(.header, "");
    inline for (@typeInfo(F).@"enum".field_names) |name| {
        if (@field(columns, name)) |col| {
            const f = @field(F, name);
            const mark: []const u8 = if (sort.by == f) (if (sort.descending) " ↓" else " ↑") else "";
            const title = if (mark.len == 0) col.title else g.fmt("{s}{s}", .{ col.title, mark });
            var div = columnSize(@FieldType(Row, name), col);
            div.layout.padding.y = header_pad;
            if (col.sortable) {
                div.input = .{ .focusable = .on, .cursor = .pointer };
                div.states = .{ .hover = .{ .background = .fill_hover }, .focus = .{ .ring = .accent } };
                div.look.ring_place = .inset;
                div.a11y.label = col.title;
                if (sort.by == f) div.a11y.description = g.t(if (sort.descending) .sort_descending else .sort_ascending);
            }
            _ = g.key(@backingInt(f));
            const can_resize = col.resizable orelse m.resizable orelse false;
            const cell_id = if (col.filter != null or can_resize) blk: {
                if (can_resize) div.layout.padding.right = .md;
                div.layout.align_items = .center;
                div.a11y.label = col.title;
                const cell = header.childWith(.header_cell, title, &div);
                defer cell.close();
                cell.leafWith(.header_label, title, &.{ .layout = .{ .grow = .on, .min_width = .none }, .text = .{ .truncate = .on }, .input = .{ .follow_parent = .on } });
                if (col.filter != null) {
                    if (filters == null) filters = g.state(FilterState(Row), el.id(), .{});
                    filter.button(g, el, Row, f, rows, col, filters.?, m.data_version);
                }
                if (can_resize) {
                    const w = &@field(widths.*, name);
                    const lo = @max(0, col.min_width_px orelse 64);
                    const hi = @max(lo, col.max_width_px orelse std.math.inf(f32));
                    var effective = if (w.* != null) col.width_px else null;
                    if (g.key(0xC012).resizeHandle(g.tf(.table_resize_column, &.{col.title}), &effective, el.sub(.resizer, .{ .min = lo, .max = hi }))) {
                        w.* = effective;
                        g.core.wakeAt(g.input().time);
                    }
                }
                break :blk cell.id();
            } else header.leafId(.header_cell, title, &div);
            if (col.width_px) |w| {
                minimum += w;
            } else if (col.width == .auto or col.width == .unset or col.width == .fill) {
                minimum += autoMinimum(col);
            } else if (g.core.lastRect(cell_id)) |r| {
                // 档位最终取决于继承的字号与主题，采用排版器测出的逻辑宽度。
                minimum += r[2] / g.core.media.scale;
            } else g.core.wakeAt(g.input().time);
            if (col.sortable and g.input().clicked == cell_id) {
                if (sort.by != f) sort.* = .{ .by = f } else if (!sort.descending) sort.descending = true else sort.* = .{};
                g.core.wakeAt(g.input().time);
            }
        }
    }
    header.patchRoot(&.{ .raw = .{ .min_width_px = minimum } });
    header.close();

    const query = filter.Query(Row).init(columns, filters, m.filter_match);
    const order = if (sort.by != null or query.active.count() != 0) visibleIndices(Row, g, el.id(), rows, sort.*, m.data_version, query) else null;
    const row_count = if (order) |indices| indices.len else rows.len;
    const logical_rows: i32 = @intCast(@min(row_count +| 1, std.math.maxInt(i32)));
    header.patchRoot(&.{ .a11y = .{ .position_in_set = 1, .size_of_set = logical_rows } });
    if (row_count == 0) {
        if (editable) edit.empty();
        el.leaf(.empty, g.t(.empty));
        return el.response();
    }

    // 表头弹层和搜索框的节点数会变化，表体及其滚动、行焦点始终使用同一个键。
    _ = g.key(0xB0D1);
    const body = el.childWith(.body, "", &.{ .raw = .{ .max_height_px = viewport, .min_width_px = minimum } });
    defer body.close();
    if (filters != null) {
        const last = g.state(u64, body.id() ^ 0xF17E2, query.signature);
        if (last.* != query.signature) g.core.scrollTo(body.id(), 1, 0);
        last.* = query.signature;
    }
    if (!editable) @import("../layout/scroll_area.zig").keyboardScroll(g, body, 1);
    const scale = g.core.media.scale;
    const visible = if (g.core.lastRect(body.id())) |r| r[3] / scale else viewport;
    // 有折行的列（nowrap = false）时行高按内容：行至少默认行高，表体按量出来的行高虚拟化（同 VirtualList 的变高行，键是 rows 里的下标，
    // 排序、筛选后量过的高照旧用）；都不折行时定高，按下标直接算可见区
    var variable = false;
    inline for (@typeInfo(F).@"enum".field_names) |name| if (@field(columns, name)) |col| {
        if (!col.nowrap) variable = true;
    };
    const VL = @import("virtual_list.zig");
    const measured: ?*VL.MeasuredState = if (variable) blk: {
        const ms = g.state(VL.MeasuredState, body.id() ^ 0x7A21_0000, .{});
        const sig = g.state(u64, body.id() ^ 0x7A22_0000, 0);
        var h = std.hash.Wyhash.init(rows.len);
        if (order) |indices| h.update(std.mem.sliceAsBytes(indices));
        const now = h.final() | 1;
        if (now != sig.* or ms.count() != row_count) {
            const keys = g.core.arena().alloc(u64, row_count) catch @panic("OOM");
            for (keys, 0..) |*k, i| k.* = if (order) |indices| indices[i] else i;
            ms.replace(g.core.gpa, keys, row_height) catch @panic("OOM");
            sig.* = now;
        }
        break :blk ms;
    } else null;
    if (editable) {
        edit.body = body.id();
        edit.order = order;
        edit.row_height = row_height;
        edit.viewport = visible;
        edit.measured = measured;
    }
    const Range = struct { start: usize, stop: usize };
    const range: Range = if (measured) |ms| win: {
        const w = ms.window(ms.reconcile(&g.core, body.id(), visible, scale, 1), visible, 2);
        break :win .{ .start = w.start, .stop = w.stop };
    } else fixed: {
        const w = VL.fixedRange(row_count, row_height, visible, g.core.scrollOffset(body.id())[1] / scale, 2);
        break :fixed .{ .start = w.start, .stop = w.stop };
    };
    const before: f32 = if (measured) |ms| @floatCast(ms.sizes.offset(range.start)) else row_height * @as(f32, @floatFromInt(range.start));
    if (range.start > 0) body.leafWith(.spacer_before, "", &.{ .raw = .{ .height_px = before } });
    // 变高行的格子上下留内边距（一行字时刚好是默认行高），折成几行时不贴边
    // 同对面 densityStyles（紧凑 xs、标准 sm、宽松 md）
    const cell_pad: ui.Space = switch (density) {
        .compact => .xs,
        .standard => .sm,
        .comfortable => .md,
    };
    for (range.start..range.stop) |i| {
        const index = if (order) |indices| indices[i] else @as(u32, @intCast(i));
        const r = &rows[index];
        if (editable) {
            _ = g.key(@typeInfo(@TypeOf(edit)).pointer.child.keyOf(r));
        } else {
            _ = g.key(index);
        }
        const is_active = if (m.active) |act| act.* != null and act.*.? == index else false;
        var row_div: ui.KitDiv = .{
            .layout = .{ .shrink = .off },
            .raw = if (measured != null) .{ .min_height_px = row_height } else .{ .height_px = row_height },
            .a11y = .{ .position_in_set = @intCast(@min(i +| 2, std.math.maxInt(i32))), .size_of_set = logical_rows },
        };
        // 行的色调：整行浅色底、悬停深一档（同对面 dataTableRowToneStyles）
        if (m.row_tone) |tone_of| if (tone_of(r)) |tone| switch (tone) {
            inline else => |tn| {
                row_div.look.background = @field(ui.Color, @tagName(tn) ++ "_soft");
                row_div.states.hover.background = @field(ui.Color, @tagName(tn) ++ "_soft_hover");
            },
        };
        // 主从视图：整行可点（打开这一行的详情）；正在看的一行品牌色浅底（悬停深一档）、读屏 current
        if (m.active != null) {
            row_div.input = .{ .cursor = .pointer, .focus_on_press = .off };
            if (is_active) {
                row_div.look.background = .accent_soft;
                row_div.states.hover.background = .accent_soft_hover;
                row_div.a11y.current = .true;
            }
        }
        const row = body.childWith(.row, "", &row_div);
        defer row.close();
        if (measured) |ms| ms.watch(&g.core, i, row.id());
        if (m.active) |act| if (g.input().clicked == row.id()) {
            act.* = index;
            g.core.wakeAt(g.input().time);
        };
        if (is_active) {
            _ = g.key(0xAC7E);
            row.leaf(.active_edge, "");
        }
        inline for (@typeInfo(F).@"enum".field_names) |name| {
            if (@field(columns, name)) |col| {
                _ = g.key(@backingInt(@field(F, name)));
                const shown = displayText(g, @field(r, name), col);
                if (editable) {
                    var box = columnSize(@FieldType(Row, name), col);
                    if (measured != null) box.layout.padding.y = cell_pad;
                    edit.cell(g, row, r, i, @field(F, name), col, shown, box);
                } else if (m.render_cell) |draw| {
                    // 格子变成容器（读屏名称仍是显示文字），里面放调用方的内容；没画就放文字
                    var box = columnSize(@FieldType(Row, name), col);
                    if (measured != null) box.layout.padding.y = cell_pad;
                    box.layout.direction = .row;
                    box.layout.align_items = .center;
                    box.layout.gap = .xs;
                    // 容器里的内容按列的对齐放（数字靠结束边）
                    box.layout.justify = switch (box.text.@"align") {
                        .end => .end,
                        .center => .center,
                        else => .start,
                    };
                    const cell = row.childWith(.cell, shown, &box);
                    defer cell.close();
                    if (!draw(g, r, @field(F, name))) cell.leaf(.cell_text, shown);
                } else {
                    var box = columnSize(@FieldType(Row, name), col);
                    if (measured != null) box.layout.padding.y = cell_pad;
                    row.leafWith(.cell, shown, &box);
                }
            }
        }
    }
    if (editable) edit.finish(g, body.index);
    const after: f32 = if (measured) |ms| @floatCast(ms.sizes.offset(row_count) - ms.sizes.offset(range.stop)) else row_height * @as(f32, @floatFromInt(row_count - range.stop));
    if (range.stop < row_count) body.leafWith(.spacer_after, "", &.{ .raw = .{ .height_px = after } });
    return el.response();
}

test "数据表当前行：点一行设成当前行，整行品牌色浅底、起始边 3px 竖线、读屏 current；排序后按原下标认" {
    const kit = @import("../root.zig");
    const R = struct { id: u32, name: []const u8 };
    const D = struct {
        rows: []const R,
        active: ?usize = null,
        sort: Sort(R) = .{},
        fn build(g: *Gui, d: *@This()) void {
            _ = g.dataTable(R, "订单", d.rows, .{ .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "客户" } }, .active = &d.active, .sort = &d.sort });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    const data = [_]R{ .{ .id = 1, .name = "甲" }, .{ .id = 2, .name = "乙" }, .{ .id = 3, .name = "丙" } };
    var d: D = .{ .rows = &data };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    try h.frame();
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "data_table", .part = "active_edge" }));
    try h.click(.{ .component = "data_table", .part = "cell", .text = "乙" });
    try t.expectEqual(@as(?usize, 1), d.active);
    try h.frame();
    const rows = try h.all(.{ .component = "data_table", .part = "row" });
    try t.expectEqual(ui.Color.accent_soft, rows[1].node.props.look.background);
    try t.expectEqual(@TypeOf(rows[1].node.props.a11y.current).true, rows[1].node.props.a11y.current);
    const edge = try h.get(.{ .component = "data_table", .part = "active_edge" });
    try t.expectApproxEqAbs(rows[1].box.x, edge.box.x, 0.5);
    try t.expectApproxEqAbs(rows[1].box.h, edge.box.h, 0.5);
    try t.expectApproxEqAbs(@as(f32, 3), edge.box.w, 0.5);
    // 降序：“乙”仍是当前行（按 rows 的下标）
    d.sort = .{ .by = .id, .descending = true };
    try h.frame();
    try h.frame();
    const sorted = try h.all(.{ .component = "data_table", .part = "row" });
    try t.expectEqual(ui.Color.accent_soft, sorted[1].node.props.look.background);
    try t.expectEqual(ui.Color.unset, sorted[0].node.props.look.background);
}

test "数据表自定义单元格：render_cell 给状态列画徽标，其余列照常是文字；格子的读屏名称仍是显示文字" {
    const kit = @import("../root.zig");
    const R = struct { id: u32, status: []const u8 };
    const Cells = struct {
        fn render(g: *Gui, r: *const R, f: std.meta.FieldEnum(R)) bool {
            if (f != .status) return false;
            _ = g.badge(r.status, .{ .tone = .success });
            return true;
        }
    };
    const D = struct {
        rows: []const R,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.dataTable(R, "项目", d.rows, .{ .columns = .{ .id = .{ .title = "编号" }, .status = .{ .title = "状态" } }, .render_cell = Cells.render });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    const data = [_]R{ .{ .id = 7, .status = "已完成" } };
    var d: D = .{ .rows = &data };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 300 });
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "badge", .part = "root", .text = "已完成" }));
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "data_table", .part = "cell_text", .text = "7" }));
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "data_table", .part = "cell", .text = "已完成" }));
}

test "数据表变高行：有折行的列时行高按内容（至少默认行高），表体按量出来的高虚拟化；排序后量过的高跟着行" {
    const kit = @import("../root.zig");
    const R = struct { id: u32, note: []const u8 };
    const long = "这是一段很长的备注，会折成好几行：供应商要求先付三成定金，剩下的到货验收后一周内结清，发票随货。";
    var data: [200]R = undefined;
    for (&data, 0..) |*r, i| r.* = .{ .id = @intCast(i), .note = if (i % 10 == 3) long else "短" };
    const D = struct {
        rows: []const R,
        sort: kit.data_table.Sort(R) = .{},
        fn build(g: *Gui, d: *@This()) void {
            _ = g.dataTable(R, "备注", d.rows, .{ .columns = .{ .id = .{ .title = "编号", .width_px = 80, .sortable = true }, .note = .{ .title = "备注", .nowrap = false } }, .sort = &d.sort, .viewport = 300 });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .rows = &data };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 360, .height = 400 });
    for (0..4) |_| try h.frame();
    const rows = try h.all(.{ .component = "data_table", .part = "row" });
    // 第 4 行（id 3）折成几行、比默认行高高；短的仍是 36
    const testing = std.testing;
    try testing.expectApproxEqAbs(@as(f32, 36), rows[0].box.h, 0.5);
    const tall = rows[3].box.h;
    try testing.expect(tall > 60);
    // 不是全部建出来：可见区 300 加前后各 2 行
    try testing.expect(rows.len < 20);
    // 按编号降序：id 193 在第 7 行，量过的高跟着它走（新量之前按估计，量完跟内容一致）
    d.sort = .{ .by = .id, .descending = true };
    for (0..4) |_| try h.frame();
    const sorted = try h.all(.{ .component = "data_table", .part = "row" });
    try testing.expectApproxEqAbs(tall, sorted[6].box.h, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 36), sorted[5].box.h, 0.5);
}

test "数据表行色调：row_tone 给整行着浅色底、悬停深一档" {
    const kit = @import("../root.zig");
    const R = struct { id: u32, estimate: ?u32 };
    const Tone = struct {
        fn of(r: *const R) ?RowTone {
            return if (r.estimate == null) .danger else null;
        }
    };
    const D = struct {
        rows: []const R,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.dataTable(R, "台账", d.rows, .{ .columns = .{ .id = .{ .title = "编号" }, .estimate = .{ .title = "估算" } }, .row_tone = Tone.of });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    const data = [_]R{ .{ .id = 1, .estimate = 3 }, .{ .id = 2, .estimate = null } };
    var d: D = .{ .rows = &data };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 300 });
    try h.frame();
    const rows = try h.all(.{ .component = "data_table", .part = "row" });
    try t.expectEqual(ui.Color.unset, rows[0].node.props.look.background);
    try t.expectEqual(ui.Color.danger_soft, rows[1].node.props.look.background);
    try t.expectEqual(ui.Color.danger_soft_hover, rows[1].node.props.states.hover.background);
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
    {
        const tree = try ui.a11y.Tree.create(std.testing.allocator);
        defer tree.release();
        try ui.a11y.build(tree, &g.core, &h.arranged.?, .{ 1200, 500 }, 0);
        const grid = tree.get((try h.get(.{ .role = .table })).id()).?.grid.?;
        try std.testing.expectEqual(@as(u32, 1001), grid.rows);
        try std.testing.expectEqual(@as(u32, 2), grid.columns);
        try std.testing.expect(grid.cells.len < 26);
        try std.testing.expectEqualStrings("1000", tree.get(grid.at(1000, 0).?).?.name);
        try std.testing.expectEqual(@as(?u64, null), grid.at(1, 0));
        try std.testing.expectEqual(body_id, grid.virtual_body.?.id);
        try std.testing.expectEqual(@as(f32, 48), grid.virtual_body.?.row_height);
    }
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

test "受控数据表：提交返回稳定行键和类型化字段，拒绝、取消和非法输入保留原值" {
    const kit = @import("../root.zig");
    const R = struct { key: []const u8, name: []const u8, qty: u16 };
    const D = struct {
        rows: [2]R = .{ .{ .key = "b", .name = "支架", .qty = 7 }, .{ .key = "a", .name = "导轨", .qty = 3 } },
        order: Sort(R) = .{},
        submitted: usize = 0,
        accepted: usize = 0,
        last_key: [1]u8 = .{'?'},
        fn build(g: *Gui, d: *@This()) void {
            const result = g.editableDataTable(R, .key, "采购明细", &d.rows, .{
                .columns = .{ .name = .{ .title = "名称" }, .qty = .{ .title = "数量", .editable = true, .sortable = true } },
                .sort = &d.order,
            });
            if (result.change) |change| {
                std.testing.expectEqual(std.meta.FieldEnum(R).qty, change.column()) catch unreachable;
                d.last_key[0] = change.row_key[0];
                d.submitted += 1;
                if (change.value.qty <= 10) {
                    for (&d.rows) |*r| if (std.mem.eql(u8, r.key, change.row_key)) {
                        r.qty = change.value.qty;
                        break;
                    };
                    d.accepted += 1;
                }
            }
            _ = g.button("结束", .{});
        }
    };
    const Helpers = struct {
        fn start(h: anytype, shown: []const u8, value: []const u8) !void {
            const cell = try h.get(.{ .component = "data_table", .part = "cell", .text = shown });
            try h.frameWith(.{ .focus = cell.id() });
            try h.press(.f2);
            try h.frame();
            try h.frame();
            try h.press(.select_all);
            try h.typeText(value);
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try Helpers.start(&h, "7", "9");
    d.order = .{ .by = .qty };
    try h.frame();
    try h.press(.enter);
    try std.testing.expectEqualStrings("b", &d.last_key);
    try std.testing.expectEqual(@as(u16, 9), d.rows[0].qty);
    try h.frame();
    try Helpers.start(&h, "9", "11");
    try h.press(.enter);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 2), d.submitted);
    try std.testing.expectEqual(@as(usize, 1), d.accepted);
    try std.testing.expectEqual(@as(u16, 9), d.rows[0].qty);
    try Helpers.start(&h, "9", "wrong");
    try h.press(.enter);
    try h.frame();
    try std.testing.expectEqual(ui.Switch.on, (try h.get(.{ .role = .textbox })).node.props.a11y.invalid);
    try h.press(.escape);
    try h.frame();
    try std.testing.expect(h.find(.{ .role = .textbox }) == null);
    try std.testing.expectEqual(@as(usize, 2), d.submitted);
    try Helpers.start(&h, "3", "5");
    try h.press(.tab);
    try h.frame();
    try h.frame();
    try std.testing.expectEqual(@as(u16, 5), d.rows[1].qty);
    try std.testing.expectEqualStrings("支架", h.focused().?.node.text);

    // 第一段提交文字就在格上，第二段在刚获得焦点的编辑器里，不能覆盖第一段。
    const qty_cell = (try h.get(.{ .component = "data_table", .part = "cell", .text = "9" })).id();
    try h.frameWith(.{ .focus = qty_cell });
    try h.typeText("1");
    try h.typeText("0");
    try h.press(.enter);
    try h.frame();
    try h.frame();
    try std.testing.expectEqual(@as(u16, 10), d.rows[0].qty);
    try std.testing.expectEqual(qty_cell, h.focused().?.id());
    const before = d.submitted;
    try h.press(.f2);
    try h.frame();
    d.rows[0].qty = 6;
    try h.frame();
    try h.press(.enter);
    try std.testing.expectEqual(before, d.submitted);
    try std.testing.expectEqual(@as(u16, 6), d.rows[0].qty);
    try h.frame();
    try h.frameWith(.{ .activate = qty_cell });
    try h.frame();
    try std.testing.expect(h.find(.{ .role = .textbox }) != null);
}

test "数据表列宽：两倍缩放下拖动和键盘写回逻辑像素，表头与表体同步滚动，双击复位" {
    const kit = @import("../root.zig");
    const R = struct { id: u32, name: []const u8, qty: u16 };
    const D = struct {
        widths: ColumnWidths(R) = .{},
        fn build(g: *Gui, d: *@This()) void {
            const rows = [_]R{ .{ .id = 1, .name = "框架", .qty = 10 }, .{ .id = 2, .name = "底板", .qty = 20 } };
            _ = g.dataTable(R, "明细", &rows, .{
                .columns = .{ .id = .{ .title = "编号", .width_px = 100, .min_width_px = 80, .max_width_px = 140, .filter = .values }, .name = .{ .title = "名称", .min_width_px = 150, .resizable = false }, .qty = .{ .title = "数量", .width_px = 110 } },
                .resizable = true,
                .column_widths = &d.widths,
                .raw = .{ .width_px = 280 },
            });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 1000, .height = 500, .metrics = .{ .scale = 2 } });
    const t = std.testing;
    const header: ui.Query = .{ .role = .columnheader };
    const cell: ui.Query = .{ .component = "data_table", .part = "cell" };
    const grip: ui.Query = .{ .component = "resize_handle" };
    try h.frame();
    try h.frame();
    const id = (try h.get(.{ .component = "data_table", .part = "root" })).id();
    try t.expectEqual(@as(usize, 2), h.count(grip));
    try t.expectEqualStrings("调整“编号”的列宽", (try h.get(grip)).node.props.a11y.label.?);
    try t.expectApproxEqAbs(@as(f32, 200), (try h.get(header)).box.w, 1);
    try h.frameWith(.{ .focus = (try h.get(grip)).id() });
    try h.press(.right);
    try h.frame();
    try t.expectEqual(@as(f32, 116), d.widths.id.?);
    try t.expectEqual((try h.get(header)).box.w, (try h.get(cell)).box.w);
    try h.pressAt(grip);
    h.pointer.x += 60;
    try h.frame();
    try h.release();
    try h.frame();
    try t.expectEqual(@as(f32, 140), d.widths.id.?);
    try t.expectApproxEqAbs(@as(f32, 280), (try h.get(cell)).box.w, 1);
    const last_header: ui.Query = .{ .role = .columnheader, .nth = 2 };
    const last_cell: ui.Query = .{ .component = "data_table", .part = "cell", .nth = 2 };
    const before = (try h.get(last_header)).box.x;
    const scroll = g.core.scrollState(id).?;
    try t.expect(scroll.max[0] >= 240);
    g.core.scrollTo(id, 0, scroll.max[0]);
    try h.frame();
    try t.expect((try h.get(last_header)).box.x < before);
    try t.expectEqual((try h.get(last_cell)).box.x, (try h.get(last_header)).box.x);
    g.core.scrollTo(id, 0, 0);
    try h.frame();
    try h.doubleClick(grip);
    try h.frame();
    try t.expect(d.widths.id == null);
    try t.expectApproxEqAbs(@as(f32, 200), (try h.get(cell)).box.w, 1);

    d.widths.id = 800;
    try h.frame();
    try t.expectEqualStrings("140", (try h.get(grip)).node.props.a11y.value_text.?);
    try h.frameWith(.{ .focus = (try h.get(grip)).id() });
    try h.press(.left);
    try t.expectEqual(@as(f32, 124), d.widths.id.?);
}

test "可空文字格：直接输入保留连续字符，提交空值带原行键，行数据仍由调用方持有" {
    const kit = @import("../root.zig");
    const R = struct { id: u32, note: ?[]const u8 };
    const D = struct {
        rows: [1]R = .{.{ .id = 22, .note = "已有备注" }},
        cleared: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const result = g.editableDataTable(R, .id, "备注", &d.rows, .{
                .columns = .{ .note = .{ .title = "备注", .editable = true, .sortable = true } },
            });
            if (result.change) |change| d.cleared = change.row_key == 22 and change.column() == .note and change.value.note == null;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try h.doubleClick(.{ .component = "data_table", .part = "cell", .text = "已有备注" });
    try h.frame();
    try h.press(.select_all);
    try h.press(.backspace);
    try h.press(.enter);
    try std.testing.expect(d.cleared);
    try std.testing.expectEqualStrings("已有备注", d.rows[0].note.?);
}

test "数据表筛选：列内多选、列间交集，关键字停手生效，清除和外部恢复只影响指定列" {
    const kit = @import("../root.zig");
    const R = struct { id: u32, client: []const u8, city: []const u8, qty: u16 };
    const D = struct {
        rows: [4]R = .{
            .{ .id = 1, .client = "Crème A", .city = "北", .qty = 40 },
            .{ .id = 2, .client = "Other", .city = "北", .qty = 30 },
            .{ .id = 3, .client = "Creme B", .city = "南", .qty = 20 },
            .{ .id = 4, .client = "Creme C", .city = "西", .qty = 10 },
        },
        filters: FilterState(R) = .{},
        sort: Sort(R) = .{ .by = .qty },
        changed: ?u32 = null,
        fn build(g: *Gui, d: *@This()) void {
            const result = g.editableDataTable(R, .id, "采购", &d.rows, .{
                .columns = .{ .client = .{ .title = "客户", .filter = .text }, .city = .{ .title = "城市", .filter = .{ .options = &.{ .{ .value = "北", .label = "北区" }, .{ .value = "南", .label = "南区" }, .{ .value = "西", .label = "西区" } } } }, .qty = .{ .title = "数量", .editable = true } },
                .filters = &d.filters,
                .sort = &d.sort,
            });
            if (result.change) |change| {
                d.changed = change.row_key;
                for (&d.rows) |*r| if (r.id == change.row_key) {
                    r.qty = change.value.qty;
                    break;
                };
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.filters.deinit(g.gpa());
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 900, .height = 600 });
    const t = std.testing;
    const row: ui.Query = .{ .component = "data_table", .part = "row" };
    try h.frame();
    try h.click(.{ .component = "button", .part = "root", .text = "筛选“城市”" });
    try h.frame();
    try t.expectEqual(ui.Role.checkbox, h.focused().?.node.props.a11y.role);
    try h.click(.{ .role = .checkbox, .text = "北区" });
    try h.frame();
    try t.expectEqual(@as(usize, 2), h.count(row));
    try h.click(.{ .role = .checkbox, .text = "南区" });
    try h.frame();
    try t.expectEqual(@as(usize, 3), h.count(row));
    try h.press(.escape);
    try h.frame();
    try t.expectEqualStrings("筛选“城市”（已筛选）", h.focused().?.node.props.a11y.label.?);
    try h.click(.{ .component = "button", .part = "root", .text = "筛选“客户”" });
    try h.frame();
    try t.expectEqual(ui.Role.textbox, h.focused().?.node.props.a11y.role);
    try t.expectEqual(@as(usize, 2), d.filters.get(.city).len);
    try t.expectEqual(@as(usize, 3), h.count(row));
    try h.typeText("creme");
    try h.advance(0.1);
    try t.expectEqual(@as(usize, 0), d.filters.get(.client).len);
    try t.expectEqual(@as(usize, 3), h.count(row));
    try h.advance(0.25);
    try t.expectEqual(@as(usize, 2), h.count(row));
    try t.expectEqualStrings("Creme B", (try h.get(.{ .component = "data_table", .part = "cell" })).node.text);
    try h.press(.escape);
    try h.frame();
    const qty = try h.get(.{ .component = "data_table", .part = "cell", .text = "20" });
    try h.frameWith(.{ .focus = qty.id() });
    try h.typeText("9");
    try h.frame();
    try h.press(.enter);
    try t.expectEqual(@as(?u32, 3), d.changed);
    try t.expectEqual(@as(u16, 9), d.rows[2].qty);
    try h.frame();
    try h.click(.{ .component = "button", .text = "筛选“客户”（已筛选）" });
    try h.frame();
    try h.click(.{ .component = "button", .text = "清除筛选" });
    try h.frame();
    try t.expectEqual(@as(usize, 3), h.count(row));
    var external = [_]u8{ 'n', 'o' };
    try d.filters.set(g.gpa(), .city, &.{&external});
    external[0] = 'x';
    try h.frame();
    try t.expectEqualStrings("no", d.filters.get(.city)[0]);
    try t.expectEqual(@as(usize, 0), h.count(row));
    try t.expect(h.find(.{ .component = "data_table", .part = "empty" }) != null);
    d.filters.clear(g.gpa(), .city);
    try h.frame();
    try t.expectEqual(@as(usize, 4), h.count(row));
    // 草稿在关闭面板后到期，重新打开时从外部恢复的条件同步。
    const search = try h.get(.{ .role = .textbox });
    try h.frameWith(.{ .focus = search.id() });
    try h.typeText("Other");
    try h.press(.escape);
    try h.advance(0.35);
    try t.expectEqual(@as(usize, 1), h.count(row));
    try t.expectEqualStrings("Other", d.filters.get(.client)[0]);
}

test "数据表筛选：推导选项按数值排序并排除空值，超过八项可以搜索，原地改写自动失效" {
    const kit = @import("../root.zig");
    const R = struct { level: ?i32 };
    const D = struct {
        rows: [12]R = undefined,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.dataTable(R, "等级", &d.rows, .{ .columns = .{ .level = .{ .title = "等级", .filter = .values } } });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    for (&d.rows, [_]?i32{ 10, 2, -4, -12, 7, 4, 3, 5, 6, 9, 2, null }) |*r, value| r.* = .{ .level = value };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try h.click(.{ .component = "button", .text = "筛选“等级”" });
    try h.frame();
    try std.testing.expectEqual(@as(usize, 10), h.count(.{ .role = .checkbox }));
    try std.testing.expectEqualStrings("-12", (try h.get(.{ .role = .checkbox })).node.text);
    try std.testing.expectEqual(ui.Role.textbox, h.focused().?.node.props.a11y.role);
    try h.typeText("10");
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .role = .checkbox }));
    d.rows[0].level = 100;
    try h.frame();
    try std.testing.expectEqualStrings("100", (try h.get(.{ .role = .checkbox })).node.text);
    try h.click(.{ .role = .checkbox, .text = "100" });
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "data_table", .part = "row" }));
    try h.press(.escape);
    try h.frame();
    d.rows[0].level = 14;
    try h.frame();
    try std.testing.expect(h.find(.{ .component = "data_table", .part = "empty" }) != null);
}

test "数据表筛选：自定义匹配能检查其他字段，未提供版本时原地修改立即生效" {
    const kit = @import("../root.zig");
    const R = struct { category: []const u8, blocked: bool };
    const match = struct {
        fn accept(r: *const R, _: std.meta.FieldEnum(R), values: []const []const u8) ?bool {
            return !r.blocked and std.mem.eql(u8, r.category, values[0]);
        }
    }.accept;
    var g = kit.testGui();
    defer g.deinit();
    var rows = [_]R{ .{ .category = "A", .blocked = true }, .{ .category = "A", .blocked = false } };
    var filters: FilterState(R) = .{};
    defer filters.deinit(g.gpa());
    try filters.set(g.gpa(), .category, &.{ "A", "A" });
    try std.testing.expectEqual(@as(usize, 1), filters.get(.category).len);
    try filters.set(g.gpa(), .category, filters.get(.category));
    const q = filter.Query(R).init(.{ .category = .{ .title = "品类", .filter = .values } }, &filters, match);
    g.beginFrame(.{});
    defer g.endFrame();
    try std.testing.expectEqualSlices(u32, &.{1}, visibleIndices(R, &g, 77, &rows, .{}, null, q));
    rows[0].blocked = false;
    try std.testing.expectEqualSlices(u32, &.{ 0, 1 }, visibleIndices(R, &g, 77, &rows, .{}, null, q));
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
    try t.expectEqualSlices(u32, &.{ 1, 2, 0 }, visibleIndices(R, &g, 10, &rows, by_title, null, .{}));
    buf[0] = 'a';
    try t.expectEqualSlices(u32, &.{ 0, 1, 2 }, visibleIndices(R, &g, 10, &rows, by_title, null, .{}));
    _ = visibleIndices(R, &g, 20, &rows, by_title, 7, .{});
    buf[0] = 'z';
    try t.expectEqualSlices(u32, &.{ 1, 2, 0 }, visibleIndices(R, &g, 20, &rows, by_title, 8, .{}));
}

pub fn displayText(g: *Gui, v: anytype, col: Column) []const u8 {
    if (@typeInfo(@TypeOf(v)) == .optional and v == null) return col.empty_value orelse "—";
    const raw = cellText(g, v);
    return if (col.format) |format| format(g, raw) else raw;
}

/// 单元格的文字：文字、数字、枚举、布尔、可空；别的类型（结构、切片……）是空串——行类型里可以有这种字段（详情里的记录），
/// 不配列就不显示，配了列就用 render_cell 自己画；它们也不参与排序和筛选
pub fn cellText(g: *Gui, v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (T == []const u8 or T == []u8) return v;
    return switch (@typeInfo(T)) {
        .int, .float => g.fmt("{d}", .{v}),
        .@"enum" => @tagName(v),
        .bool => if (v) "是" else "否",
        .optional => if (v) |value| cellText(g, value) else "—",
        else => "",
    };
}

fn visibleIndices(comptime Row: type, g: *Gui, id: u64, rows: []const Row, sort: Sort(Row), version: ?u64, query: filter.Query(Row)) []const u32 {
    const cache = g.state(SortCache(Row), id, .{});
    // 借用的切片和文字缓冲都可能原地更新；没给版本时只对当前排序列按值散列。
    const signature = if (version != null) 0 else blk: {
        var hash = std.hash.Wyhash.init(0);
        var watched = query.active;
        if (sort.by) |by| watched.insert(by);
        var fields = watched.iterator();
        while (fields.next()) |f| switch (f) {
            inline else => |tag| for (rows) |*row| hashValue(&hash, @field(row, @tagName(tag))),
        };
        break :blk hash.final();
    };
    if (cache.valid and (query.match == null or version != null) and cache.matcher == query.match and cache.filter_signature == query.signature and cache.data_version == version and cache.values_hash == signature and cache.rows_ptr == @intFromPtr(rows.ptr) and cache.rows_len == rows.len and std.meta.eql(cache.sort, sort))
        return cache.indices.items;
    cache.indices.clearRetainingCapacity();
    cache.indices.ensureTotalCapacity(g.gpa(), rows.len) catch @panic("OOM");
    for (rows, 0..) |*row, i| if (query.accepts(g, row)) {
        cache.indices.appendAssumeCapacity(@intCast(i));
    };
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
    cache.* = .{ .indices = cache.indices, .rows_ptr = @intFromPtr(rows.ptr), .rows_len = rows.len, .sort = sort, .valid = true, .data_version = version, .values_hash = signature, .filter_signature = query.signature, .matcher = query.match };
    return cache.indices.items;
}

pub fn hashValue(hash: *std.hash.Wyhash, value: anytype) void {
    const T = @TypeOf(value);
    if (T == []const u8 or T == []u8) {
        hash.update(std.mem.asBytes(&value.len));
        hash.update(value);
    } else if (@typeInfo(T) == .optional) {
        hash.update(if (value != null) "\x01" else "\x00");
        if (value) |v| hashValue(hash, v);
    } else hash.update(std.mem.asBytes(&value));
}

pub fn compare(a: anytype, b: @TypeOf(a)) std.math.Order {
    const T = @TypeOf(a);
    if (T == []const u8 or T == []u8) return std.mem.order(u8, a, b);
    return switch (@typeInfo(T)) {
        .int => std.math.order(a, b),
        .float => if (std.math.isNan(a)) (if (std.math.isNan(b)) .eq else .gt) else if (std.math.isNan(b)) .lt else std.math.order(a, b),
        .optional => if (a) |left| (if (b) |right| compare(left, right) else .lt) else (if (b == null) .eq else .gt),
        .@"enum" => std.math.order(@backingInt(a), @backingInt(b)),
        .bool => std.math.order(@intFromBool(a), @intFromBool(b)),
        // 不认识的类型不参与排序：都算相等，保留原序
        else => .eq,
    };
}
