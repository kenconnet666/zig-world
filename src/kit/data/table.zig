//! 静态表格：表头格、单元格按顺序写，每行 columns 格（对照 vue-tsx-pro table/Table）。
//!
//!   const tb = g.table(.{ .columns = 2 });
//!   defer tb.end();
//!   g.tableHeaderCell("组件", .{});
//!   g.tableHeaderCell("说明", .{});
//!   { const c = g.tableCell(.{ .nowrap = true }); defer c.end(); g.code("CloseButton", .{}); }
//!   { const c = g.tableCell(.{}); defer c.end(); g.prose("关掉对话框、提示条", .{}); }
//!
//! 外观同 vue-tsx-pro：surface（表面色、外框、圆角 lg）/ ghost（页面底色、没有外框）；密度 compact / standard / comfortable
//! 是单元格的上下内边距（紧凑时字号也小一档）；表头浅底、次要色、字号 sm、字重 medium、不折行；单元格底边一条淡线。
//!
//! 列宽同对面的 table-layout: auto（内核 `tracks = .table`）：宽度在各列最窄和内容宽之间时按（内容宽 − 最窄）的比例长，
//! 都放开后还有富余按内容宽的比例分；放不下时横向滚动。
//! caption 是题注，striped 按实际数据行交替着色。按字段生成、合并和汇总明细可用 columnTable。
//! sticky_header：表格限了高、竖向滚动时表头一直看得到（给表格 `.layout = .{ .overflow = .scroll }` 和高度）；
//! 格子的 sticky：横向滚动时这一列（常是行标题）固定在起始边。都是内核的 raw.sticky_top / sticky_left（同 CSS sticky）。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    caption,
    pub const component = "table";
};

pub const Density = enum { compact, standard, comfortable };
pub const Variant = enum { surface, ghost };
pub const Look = struct { variant: Variant = .surface, density: Density = .standard };

pub const Own = struct {
    /// 每行几格
    columns: ?u8 = null,
    caption: ?[]const u8 = null,
    striped: ?bool = null,
    variant: ?Variant = null,
    density: ?Density = null,
    /// 表头吸顶：竖向滚动时列标题一直看得到
    sticky_header: ?bool = null,
};

pub const docs = .{
    .columns = "每行几格（表头格、单元格按顺序填）",
    .sticky_header = "表头吸顶：表格限了高（overflow = scroll 加高度）、竖向滚动时列标题一直看得到",
    .caption = "表格上方的说明，也可为没有显式名称的表格命名",
    .striped = "数据行交替使用底色",
    .variant = "样式：surface 表面色、外框和圆角（默认），ghost 没有外框、底色同页面（放在卡片、对话框里）",
    .density = "密度：单元格的上下内边距，compact 时字号也小一档；默认 standard",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{
        .layout = .{ .tracks = .table, .width = .fill, .min_width = .none, .overflow = .scroll_x },
        .look = .{ .foreground = .text },
        .text = .{ .line_height = .normal },
        .a11y = .{ .role = .table },
    }, .caption = .{ .layout = .{ .span = .full, .padding = .{ .x = .md, .y = .sm } }, .text = .{ .size = .sm }, .look = .{ .foreground = .text_muted } } },
    .variants = .{
        .variant = .{
            .surface = .{ .root = .{ .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .lg } } } },
            .ghost = .{ .root = .{ .look = .{ .background = .background } } },
        },
        .density = .{ .compact = .{ .root = .{ .text = .{ .size = .sm } } } },
    },
};

/// 表格提供给单元格的密度（单元格按它定上下内边距）
pub const Context = struct { density: Density, striped: bool, columns: u16, sticky_header: bool = false };

/// 所有格子建完后依文档顺序着色；记忆化子树直接复用的格子也参与计数。
pub fn finishScope(el: ui.El(@This())) void {
    const ctx = el.core.inject(Context) orelse return;
    if (!ctx.striped) return;
    const arena = el.core.arena();
    var cursor = ui.a11y.TableCursor.init(arena, ctx.columns) catch @panic("OOM");
    var first_data: ?u32 = null;
    for (el.core.nodes.items[el.index + 1 ..]) |*n| {
        if (n.parent != el.index) continue;
        const role = n.props.a11y.role;
        if (role != .cell and role != .rowheader and role != .columnheader) continue;
        const row = cursor.advance(n.props).row;
        if (role == .columnheader) continue;
        if (first_data == null) first_data = row;
        if ((row - first_data.?) % 2 == 0 or n.props.look.background != .unset) continue;
        const copy = arena.create(ui.Div) catch @panic("OOM");
        copy.* = n.props.*;
        copy.look.background = .surface_alt;
        n.props = copy;
    }
}

pub fn table(g: *Gui, o: Props) ui.Scope(@This()) {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    el.patchRoot(&.{ .layout = .{ .columns = .of(m.columns orelse 1) } });
    if (m.input.focusable != .off) @import("../layout/scroll_area.zig").keyboardScroll(g, el, if (el.node().props.layout.overflow == .scroll_x) 0 else 1);
    if (m.caption) |caption| {
        el.leaf(.caption, caption);
        if (m.a11y.label == null) el.patchRoot(&.{ .a11y = .{ .label = caption } });
    }
    g.provide(Context, .{ .density = look.density, .striped = m.striped orelse false, .columns = @max(1, m.raw.grid_columns orelse @as(u16, m.columns orelse 1)), .sticky_header = m.sticky_header orelse false });
    return el.scope();
}

/// 单元格上下的内边距（按表格的密度）
fn densityPad(g: *Gui) ui.Space {
    const ctx = g.core.inject(Context) orelse return .sm;
    return switch (ctx.density) {
        .compact => .xs,
        .standard => .sm,
        .comfortable => .md,
    };
}

/// 表头格：浅底、次要色、字号 sm、字重 medium、不折行，底边一条边框色的线
pub const HeaderCell = struct {
    pub const Part = enum {
        root,
        pub const component = "table_header_cell";
    };
    pub const Scope = enum { column, row };
    pub const Look = struct { scope: Scope = .column };
    pub const Own = struct {
        scope: ?Scope = null,
        /// 固定在起始边（第一列，常是行标题）：横向滚动时一直看得到
        sticky: ?bool = null,
    };
    pub const docs = .{ .scope = "列标题或数据行的标题，默认 column", .sticky = "固定在起始边（第一列，常是行标题）：横向滚动时一直看得到" };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{ .base = .{ .root = .{
        .layout = .{ .padding = .{ .x = .md } },
        .look = .{ .border = .{ .width = .xxs, .color = .border, .sides = .bottom } },
        .text = .{ .weight = .medium, .wrap = .off },
    } }, .variants = .{ .scope = .{
        .column = .{ .root = .{ .look = .{ .background = .fill, .foreground = .text_muted }, .text = .{ .size = .sm }, .a11y = .{ .role = .columnheader } } },
        .row = .{ .root = .{ .a11y = .{ .role = .rowheader } } },
    } } };
};

pub fn tableHeaderCell(g: *Gui, label: []const u8, o: HeaderCell.Props) void {
    tableHeaderCellScope(g, label, o).end();
}

pub fn tableHeaderCellScope(g: *Gui, label: []const u8, o: HeaderCell.Props) ui.Scope(HeaderCell) {
    const m = g.resolve(HeaderCell, o);
    const el = g.open(HeaderCell, label, &m, g.recipeParts(@TypeOf(HeaderCell.recipe), &HeaderCell.recipe, ui.lookOf(HeaderCell.Look, m)));
    el.patchRoot(&.{ .layout = .{ .padding = .{ .y = densityPad(g) } } });
    // 列标题随表格吸顶；固定列贴起始边（行标题没有底色时补上表面色，滚动的内容从下面过去不透出来）
    const head = (m.scope orelse .column) == .column and if (g.core.inject(Context)) |c| c.sticky_header else false;
    const pin = m.sticky orelse false;
    if (head or pin) el.patchRoot(&.{
        .raw = .{ .sticky_top = if (head) true else null, .sticky_left = if (pin) true else null },
        .look = .{ .background = if (el.node().props.look.background == .unset) .surface else .unset },
    });
    return el.scope();
}

/// 单元格：内容写在作用域里，上下居中；底边一条淡线
pub const Cell = struct {
    pub const Part = enum {
        root,
        pub const component = "table_cell";
    };
    pub const Look = struct { nowrap: bool = false };
    pub const Own = struct {
        /// 不折行（名字、代码这类的列）
        nowrap: ?bool = null,
        /// 固定在起始边：横向滚动时一直看得到
        sticky: ?bool = null,
    };
    pub const docs = .{ .nowrap = "不折行（名字、代码这类的列）", .sticky = "固定在起始边：横向滚动时一直看得到" };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{ .base = .{ .root = .{
        .layout = .{ .direction = .column, .justify = .center, .align_items = .start, .padding = .{ .x = .md }, .min_width = .none },
        .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } },
        .a11y = .{ .role = .cell },
    } }, .variants = .{ .nowrap = .{ .true = .{ .root = .{ .layout = .{ .min_width = .auto }, .text = .{ .wrap = .off } } } } } };
};

pub fn tableCell(g: *Gui, o: Cell.Props) ui.Scope(Cell) {
    const m = g.resolve(Cell, o);
    // 不折行的数字与两侧内边距一起决定最小列宽，窄视口由表格滚动。
    const el = g.open(Cell, "", &m, g.recipeParts(@TypeOf(Cell.recipe), &Cell.recipe, ui.lookOf(Cell.Look, m)));
    el.patchRoot(&.{ .layout = .{ .padding = .{ .y = densityPad(g) } } });
    if (m.sticky orelse false) el.patchRoot(&.{ .raw = .{ .sticky_left = true }, .look = .{ .background = if (el.node().props.look.background == .unset) .surface else .unset } });
    return el.scope();
}

// ───────────── 测试 ─────────────

const std = @import("std");

test "表头吸顶、第一列固定：竖向滚动时列标题停在表格顶边、横向滚动时行标题停在起始边，都画在其余格子上面" {
    const kit = @import("../root.zig");
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, struct {
        fn build(x: *Gui, _: void) void {
            const tb = x.table(.{ .columns = 4, .sticky_header = true, .layout = .{ .overflow = .scroll }, .raw = .{ .width_px = 200, .height_px = 120 } });
            defer tb.end();
            inline for (.{ "仓库", "一月入库数量", "二月入库数量", "三月入库数量" }) |label| x.tableHeaderCell(label, .{ .sticky = std.mem.eql(u8, label, "仓库") });
            for (0..12) |i| {
                _ = x.key(i);
                x.tableHeaderCell(x.fmt("仓{d}", .{i}), .{ .scope = .row, .sticky = true });
                for (0..3) |_| {
                    const c = x.tableCell(.{ .nowrap = true });
                    defer c.end();
                    _ = x.text("1,280,000", .{});
                }
            }
        }
    }.build, .{ .width = 400, .height = 400 });
    try h.frame();
    const table_node = try h.get(.{ .role = .table });
    const id = table_node.id();
    const top0 = table_node.box.y;
    const left0 = table_node.box.x;
    g.core.scrollTo(id, 1, 80);
    g.core.scrollTo(id, 0, 60);
    try h.frame();
    // 列标题停在表格的内边距盒顶边（去掉 1px 外框），行标题停在起始边
    const head = try h.get(.{ .component = "table_header_cell", .text = "一月入库数量" });
    try t.expectApproxEqAbs(top0 + 1, head.box.y, 0.5);
    const corner = try h.get(.{ .component = "table_header_cell", .text = "仓库" });
    try t.expectApproxEqAbs(top0 + 1, corner.box.y, 0.5);
    try t.expectApproxEqAbs(left0 + 1, corner.box.x, 0.5);
    const row = try h.get(.{ .component = "table_header_cell", .text = "仓5" });
    try t.expectApproxEqAbs(left0 + 1, row.box.x, 0.5);
    // 画在普通格子之后（滚动的内容从下面过去）
    try t.expect(h.arranged.?.paint_order != null);
    try t.expectEqual(ui.Color.surface, row.node.props.look.background);
}

test "紧凑表格：窄视口中的不折行数字保留两边的内边距，表体横向滚动" {
    const kit = @import("../root.zig");
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, struct {
        fn build(x: *Gui, _: void) void {
            const tb = x.table(.{ .columns = 2, .density = .compact, .raw = .{ .width_px = 80 } });
            defer tb.end();
            for ([_][]const u8{ "123.45", "678.90" }) |v| {
                const c = x.tableCell(.{ .nowrap = true, .layout = .{ .align_items = .end } });
                defer c.end();
                _ = x.text(v, .{});
            }
        }
    }.build, .{ .width = 120, .height = 100 });
    try h.frame();
    const cell = try h.get(.{ .component = "table_cell" });
    const label = try h.get(.{ .text = "123.45" });
    const inset = h.arranged.?.layouts[cell.index].padding;
    try std.testing.expect(cell.box.w + 1 >= label.box.w + inset.left + inset.right);
    try std.testing.expect(g.core.scrollState((try h.get(.{ .role = .table })).id()).?.max[0] > 0);
}

test "静态表格：列宽同 table-layout: auto，短内容的列不和长文字列平分富余" {
    const kit = @import("../root.zig");
    const t = std.testing;
    const D = struct {
        width: f32,
        fn build(x: *Gui, d: *@This()) void {
            const tb = x.table(.{ .columns = 2, .variant = .ghost, .raw = .{ .width_px = d.width } });
            defer tb.end();
            inline for (.{ "一二三四五六七八九十", "长说明长说明长说明长说明长说明长说明长说明长说明长说明长说明长说明长说明" }) |s| {
                const c = x.tableCell(.{});
                defer c.end();
                _ = x.text(s, .{});
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .width = 300 };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 1600, .height = 300 });
    try h.frame();
    // 窄：两列都折行，第一列按差额的比例只长一点（网格平分时它会长到放下整行）
    var cells = try h.all(.{ .component = "table_cell" });
    const one = try h.get(.{ .text = "一二三四五六七八九十" });
    try t.expect(cells[0].box.w < cells[1].box.w / 2);
    try t.expect(one.box.h > 30);
    // 宽：都放开后富余按内容宽的比例分，两列宽度之比等于内容宽（含内边距）之比
    d.width = 1500;
    try h.frame();
    try h.frame();
    cells = try h.all(.{ .component = "table_cell" });
    const texts = [2]f32{ (try h.get(.{ .text = "一二三四五六七八九十" })).box.w, (try h.all(.{ .component = "text" }))[1].box.w };
    const pad = h.arranged.?.layouts[cells[0].index].padding;
    const inset = pad.left + pad.right;
    try t.expectApproxEqAbs((texts[0] + inset) / (texts[1] + inset), cells[0].box.w / cells[1].box.w, 0.01);
    try t.expectApproxEqAbs(@as(f32, 1500), cells[0].box.w + cells[1].box.w, 1);
}

test "静态表格：题注与行标题保留名称，部分复用的行仍按文档位置交替着色" {
    const kit = @import("../root.zig");
    const Demo = struct {
        fn build(g: *Gui, _: void) void {
            const tb = g.table(.{ .columns = 2, .striped = true, .caption = "计价说明" });
            defer tb.end();
            g.tableHeaderCell("名称", .{});
            g.tableHeaderCell("金额", .{});
            if (g.memo(.{})) |memo| {
                defer memo.end();
                g.tableHeaderCell("首行", .{ .scope = .row });
                g.tableCell(.{}).end();
            }
            g.tableHeaderCell("第二行", .{ .scope = .row });
            g.tableCell(.{}).end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, Demo.build, .{});
    for (0..3) |_| {
        try h.frame();
        try std.testing.expectEqualStrings("计价说明", (try h.get(.{ .role = .table })).node.props.a11y.label.?);
        try std.testing.expectEqual(ui.Color.surface_alt, (try h.get(.{ .role = .rowheader, .text = "第二行" })).node.props.look.background);
        try std.testing.expectEqual(ui.Color.surface_alt, (try h.get(.{ .role = .cell, .nth = 1 })).node.props.look.background);
    }
}

test "表格读屏：合并格所有坐标指向同一节点，内嵌表格的标题不进入外表" {
    const kit = @import("../root.zig");
    const D = struct {
        fn build(g: *Gui, _: void) void {
            const outer = g.table(.{ .columns = 3, .caption = "外表" });
            defer outer.end();
            g.tableHeaderCell("项目", .{});
            g.tableHeaderCell("两列金额", .{ .layout = .{ .span = .of(2) } });
            g.tableHeaderCell("同组", .{ .scope = .row, .raw = .{ .row_span = 2 } });
            {
                const cell = g.tableCell(.{ .layout = .{ .span = .of(2) } });
                defer cell.end();
                const inner = g.table(.{ .columns = 1, .caption = "内表" });
                defer inner.end();
                g.tableHeaderCell("内部标题", .{});
            }
            g.tableCell(.{ .a11y = .{ .label = "末格" } }).end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, D.build, .{});
    try h.frame();
    const tree = try ui.a11y.Tree.create(std.testing.allocator);
    defer tree.release();
    try ui.a11y.build(tree, &g.core, &h.arranged.?, .{ 800, 600 }, 0);
    const outer_id = (try h.get(.{ .role = .table })).id();
    const grid = tree.get(outer_id).?.grid.?;
    try std.testing.expectEqual(@as(u32, 3), grid.rows);
    try std.testing.expectEqual(@as(u32, 3), grid.columns);
    try std.testing.expectEqual(@as(usize, 5), grid.cells.len);
    try std.testing.expectEqual(grid.at(0, 1), grid.at(0, 2));
    try std.testing.expectEqual(grid.at(1, 0), grid.at(2, 0));
    try std.testing.expectEqual(grid.at(1, 1), grid.at(1, 2));
    try std.testing.expectEqual(@as(?u64, null), grid.at(2, 2));
    const bottom = tree.get(grid.at(2, 1).?).?;
    try std.testing.expectEqualStrings("末格", bottom.name);
    try std.testing.expectEqual(outer_id, bottom.grid_cell.?.owner);
    const nested = (try h.get(.{ .role = .columnheader, .text = "内部标题" })).id();
    try std.testing.expect(tree.get(nested).?.grid_cell.?.owner != outer_id);
}

test "静态表格：宽列留在横向滚动区，键盘 End 可以看到末列" {
    const kit = @import("../root.zig");
    const D = struct {
        fn build(g: *Gui, _: void) void {
            const tb = g.table(.{ .columns = 2, .raw = .{ .width_px = 180 } });
            defer tb.end();
            g.tableHeaderCell("项目", .{ .raw = .{ .min_width_px = 145 } });
            g.tableHeaderCell("说明", .{ .raw = .{ .min_width_px = 155 } });
            g.tableCell(.{}).end();
            g.tableCell(.{}).end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, D.build, .{});
    try h.frame();
    try h.frame();
    const table_id = (try h.get(.{ .role = .table })).id();
    const max = g.core.scrollState(table_id).?.max[0];
    try std.testing.expect(max >= 119);
    try h.frameWith(.{ .focus = table_id });
    try h.press(.end);
    try h.frame();
    try std.testing.expectApproxEqAbs(max, g.core.scrollOffset(table_id)[0], 1);
}

test "表格：列按内容定宽、表头格浅底、单元格按密度的上下内边距" {
    const kit = @import("../root.zig");
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            const box = g.flex(.{ .layout = .{ .direction = .column, .width = .page_xs } });
            defer box.end();
            const tb = g.table(.{ .columns = 2, .density = .compact });
            defer tb.end();
            g.tableHeaderCell("组件", .{});
            g.tableHeaderCell("说明", .{});
            {
                const c = g.tableCell(.{ .nowrap = true });
                defer c.end();
                _ = g.text("CloseButton", .{});
            }
            {
                const c = g.tableCell(.{});
                defer c.end();
                _ = g.text("关掉对话框", .{});
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 800, .height = 400 });
    try h.frame();
    const head = try h.get(.{ .component = "table_header_cell", .text = "组件" });
    try std.testing.expectEqual(ui.Color.fill, head.node.props.look.background);
    const name = try h.get(.{ .component = "table_cell", .nth = 0 });
    const desc = try h.get(.{ .component = "table_cell", .nth = 1 });
    // 同一行的两格一样高、并排；第一列按内容（不是平分）
    try std.testing.expectEqual(name.box.y, desc.box.y);
    try std.testing.expectEqual(name.box.h, desc.box.h);
    try std.testing.expect(desc.box.x > name.box.x);
    try std.testing.expectEqual(head.box.x, name.box.x);
    try std.testing.expectEqual(ui.Space.xs, name.node.props.layout.padding.y);
}
