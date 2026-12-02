//! 二维布局（网格）。对照 vue-tsx-pro layout/Grid：
//!
//!   const gr = g.grid(.{ .layout = .{ .columns = .of(3), .gap = .md } });          固定列数，等宽
//!   const gr = g.grid(.{ .layout = .{ .min_item = .item_md, .gap = .md } });       按宽度自动换列：容器多宽就放几列
//!   const gr = g.grid(.{ .layout = .{ .min_item = .item_md, .balanced = .on } });  均衡：最后一行最多空一格（4 项放得下 3 列 → 2 × 2）
//!   defer gr.end();
//!   任何孩子写 `.layout = .{ .span = .of(2) }` 跨两列，`.span = .full` 占满一整行，`.row_span = .of(2)` 跨两行。
//!
//! 和 vue-tsx-pro 的不同（写法）：同 Flex，列数、最小宽、对齐、放置方向、间距都写在 `layout` 分组里（每个 Div 写了
//! columns / min_item 就是网格容器），这个组件只给一个名字和默认的列数；不另做 GridItem（跨列是孩子自己的 layout 字段）。
//! align → layout.align_items，justify → layout.justify_items，flow → layout.flow，rowGap → layout.row_gap。
//! balanced 在内核排版里按上一帧的宽度算（第一帧先按自动换列排，宽度变了再排一帧）。
//! 数字跨度最多占本次排版的显式列数。列表写 a11y.role = .list，子项写 .listitem，保留网格本身的排版。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    pub const component = "grid";
};

pub const Look = struct {};

pub const Own = struct {};

pub const docs = .{};

pub const Props = ui.PropsOf(@This());

/// 没写列数也没写最小宽时一列（仍是网格容器，跨列、间距照常）
pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{ .root = .{ .layout = .{ .columns = .of(1) } } } };

pub fn grid(g: *Gui, o: Props) ui.Scope(@This()) {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    return el.scope();
}

// ───────────── 测试 ─────────────

const std = @import("std");
const testing = std.testing;
const kit = @import("../root.zig");

const Demo = struct {
    props: Props = .{},
    span_second: ui.Span = .unset,
    width: f32 = 768,

    fn build(g: *Gui, d: *Demo) void {
        const box = g.flex(.{ .layout = .{ .direction = .column }, .raw = .{ .width_px = d.width } });
        defer box.end();
        const gr = g.grid(d.props);
        defer gr.end();
        const names = [_][]const u8{ "a", "b", "c", "d" };
        for (names, 0..) |n, i| {
            const cell = g.flex(.{ .layout = .{ .height = .md, .span = if (i == 1) d.span_second else .unset } });
            defer cell.end();
            _ = g.text(n, .{});
        }
    }
};

const test_theme: kit.Theme = .{};

test "网格：跨列上限跟随本次排版的实际列数，收窄和放宽都不用等第二帧" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{ .props = .{ .layout = .{ .min_item = .item_sm, .gap = .md } }, .span_second = .of(3) };
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    for ([_]f32{ 320, 120, 480, 320 }) |width| {
        d.width = width;
        try h.frame();
        const a = try cellBox(&h, "a");
        const b = try cellBox(&h, "b");
        try testing.expectApproxEqAbs(a.x, b.x, 0.5);
        try testing.expectApproxEqAbs(width, b.w, 0.5);
        try testing.expect(b.y > a.y);
        try testing.expect((try cellBox(&h, "c")).y > b.y);
    }
    d.props = .{ .layout = .{ .columns = .of(2) } };
    try h.frame();
    try testing.expectApproxEqAbs(d.width, (try cellBox(&h, "b")).w, 0.5);
}

fn cellBox(h: anytype, text: []const u8) !ui.Box {
    const f = try h.get(.{ .text = text });
    return h.arranged.?.boxes[f.node.parent];
}

test "网格：固定列数等宽、跨列；按最小宽自动换列，项目少时空列收起" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();

    // 768 宽（48rem）、3 列、间距 md：每列 (768 - 2 × gap) / 3
    var d: Demo = .{ .props = .{ .layout = .{ .columns = .of(3), .gap = .md } } };
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 1000, .height = 600 });
    try h.frame();
    const a = try cellBox(&h, "a");
    const b = try cellBox(&h, "b");
    const dd = try cellBox(&h, "d");
    const gap = b.x - (a.x + a.w);
    try testing.expect(gap > 0);
    try testing.expectApproxEqAbs(@as(f32, 768), a.w * 3 + gap * 2, 1);
    try testing.expectApproxEqAbs(a.w, b.w, 1);
    // 第四个换到第二行第一列
    try testing.expectApproxEqAbs(a.x, dd.x, 0.5);
    try testing.expect(dd.y > a.y);

    // 第二个跨两列：宽 = 两列 + 一个间距，第三个换行
    d.span_second = .of(2);
    try h.frame();
    const b2 = try cellBox(&h, "b");
    try testing.expectApproxEqAbs(a.w * 2 + gap, b2.w, 1);
    try testing.expect((try cellBox(&h, "c")).y > b2.y);

    // 按最小宽 9rem 自动换列：768 放得下 5 列（含间距），只有 4 项时空列收起、4 项平分整行
    d = .{ .props = .{ .layout = .{ .min_item = .item_sm } } };
    try h.frame();
    const a3 = try cellBox(&h, "a");
    try testing.expectApproxEqAbs(@as(f32, 768 / 4), a3.w, 1);
    try testing.expectApproxEqAbs(a3.y, (try cellBox(&h, "d")).y, 0.5);
}

test "网格：均衡的自动换列——4 项放得下 3 列时排成 2 × 2（第一帧先自动换列，第二帧按宽度均衡）" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    // 768 宽、每项至少 14rem（224）、间距 md：放得下 3 列
    var d: Demo = .{ .props = .{ .layout = .{ .min_item = .item_md, .gap = .md, .balanced = .on } } };
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 1000, .height = 600 });
    try h.frame();
    try testing.expect((try cellBox(&h, "d")).y > (try cellBox(&h, "a")).y);
    try testing.expectApproxEqAbs((try cellBox(&h, "a")).y, (try cellBox(&h, "c")).y, 0.5);
    try h.frame();
    const a = try cellBox(&h, "a");
    const b = try cellBox(&h, "b");
    const c = try cellBox(&h, "c");
    try testing.expectApproxEqAbs(a.y, b.y, 0.5);
    try testing.expect(c.y > a.y);
    try testing.expectApproxEqAbs(a.x, c.x, 0.5);
}
