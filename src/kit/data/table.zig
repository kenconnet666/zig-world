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
//! 和 vue-tsx-pro 的不同（自己定的）：排版用内核的网格（列是 auto 轨道，按内容定宽），不是 HTML 表格的列宽算法：
//! 内容都放得下、宽度还有富余时网格把富余平均分给各列，HTML 表格按各列的最大内容宽按比例分；没有行节点（行的悬停底色、斑马纹、
//! 吸顶表头、表尾、标题行）——要这些时用 DataTable。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    pub const component = "table";
};

pub const Density = enum { compact, standard, comfortable };
pub const Variant = enum { surface, ghost };
pub const Look = struct { variant: Variant = .surface, density: Density = .standard };

pub const Own = struct {
    /// 每行几格
    columns: ?u8 = null,
    variant: ?Variant = null,
    density: ?Density = null,
};

pub const docs = .{
    .columns = "每行几格（表头格、单元格按顺序填）",
    .variant = "样式：surface 表面色、外框和圆角（默认），ghost 没有外框、底色同页面（放在卡片、对话框里）",
    .density = "密度：单元格的上下内边距，compact 时字号也小一档；默认 standard",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{
        .layout = .{ .tracks = .auto, .width = .fill, .min_width = .none, .overflow = .clip },
        .look = .{ .foreground = .text },
        .text = .{ .line_height = .normal },
        .a11y = .{ .role = .grid },
    } },
    .variants = .{
        .variant = .{
            .surface = .{ .root = .{ .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .lg } } } },
            .ghost = .{ .root = .{ .look = .{ .background = .background } } },
        },
        .density = .{ .compact = .{ .root = .{ .text = .{ .size = .sm } } } },
    },
};

/// 表格提供给单元格的密度（单元格按它定上下内边距）
pub const Context = struct { density: Density };

pub fn table(g: *Gui, o: Props) ui.Scope(@This()) {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    el.patchRoot(&.{ .layout = .{ .columns = .of(m.columns orelse 1) } });
    g.provide(Context, .{ .density = look.density });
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
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{ .base = .{ .root = .{
        .layout = .{ .padding = .{ .x = .md } },
        .look = .{ .background = .fill, .foreground = .text_muted, .border = .{ .width = .xxs, .color = .border, .sides = .bottom } },
        .text = .{ .size = .sm, .weight = .medium, .wrap = .off },
        .a11y = .{ .role = .columnheader },
    } } };
};

pub fn tableHeaderCell(g: *Gui, label: []const u8, o: HeaderCell.Props) void {
    const m = g.resolve(HeaderCell, o);
    const el = g.open(HeaderCell, label, &m, g.recipeParts(@TypeOf(HeaderCell.recipe), &HeaderCell.recipe, .{}));
    el.patchRoot(&.{ .layout = .{ .padding = .{ .y = densityPad(g) } } });
    el.close();
}

/// 单元格：内容写在作用域里，上下居中；底边一条淡线
pub const Cell = struct {
    pub const Part = enum {
        root,
        pub const component = "table_cell";
    };
    pub const Look = struct {};
    pub const Own = struct {
        /// 不折行（名字、代码这类的列）
        nowrap: ?bool = null,
    };
    pub const docs = .{ .nowrap = "不折行（名字、代码这类的列）" };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{ .base = .{ .root = .{
        .layout = .{ .direction = .column, .justify = .center, .align_items = .start, .padding = .{ .x = .md }, .min_width = .none },
        .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } },
        .a11y = .{ .role = .cell },
    } } };
};

pub fn tableCell(g: *Gui, o: Cell.Props) ui.Scope(Cell) {
    const m = g.resolve(Cell, o);
    const el = g.open(Cell, "", &m, g.recipeParts(@TypeOf(Cell.recipe), &Cell.recipe, .{}));
    var d: ui.KitDiv = .{ .layout = .{ .padding = .{ .y = densityPad(g) } } };
    if (m.nowrap orelse false) d.text.wrap = .off;
    el.patchRoot(&d);
    return el.scope();
}

// ───────────── 测试 ─────────────

const std = @import("std");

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
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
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