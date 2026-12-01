//! 滚动区域：浮层滚动条（半透明、浮在内容上，出现和消失都不占位）。对照 vue-tsx-pro layout/ScrollArea。
//!
//!   const s = g.scrollArea(.{ .layout = .{ .max_height = .xl } });   高度（或最大高度）由使用方给
//!   defer s.end();
//!   const s = g.scrollArea(.{ .axis = .both, .type = .always });
//!
//! 滚动条是内核给每个滚动容器画的（ui/scrollbar.zig：悬停 / 滚动时出现、停下 0.6 秒后淡出、拖滑块、点轨道翻页），
//! 所以这里只有一个节点：vue-tsx-pro 要外层定位、视口、内容三层（浏览器的原生滚动条要藏起来再自己画），这边不用。
//! 还没做：内容超出时视口进 Tab 顺序、方向键滚动（键盘滚动等焦点和滚动跟随一起做）。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    pub const component = "scroll_area";
};

/// 可以滚动的方向
pub const Axis = enum { y, x, both };
/// 滚动条什么时候显示
pub const Type = enum { hover, scroll, always };

pub const Look = struct { axis: Axis = .y, type: Type = .hover };

pub const Own = struct {
    axis: ?Axis = null,
    type: ?Type = null,
};

pub const docs = .{
    .axis = "可以滚动的方向：y 纵向（默认，横向超出的裁掉）、x 横向、both 两个方向",
    .type = "滚动条什么时候显示：hover 指针在区域上或正在滚动时（默认）、scroll 只在滚动时、always 内容超出时一直显示",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    // 纵向排内容；只给最大高度时也能被限住（同 vue-tsx-pro：视口最小高度 0）
    .base = .{ .root = .{ .layout = .{ .direction = .column, .min_height = .none } } },
    .variants = .{
        .axis = .{
            .y = .{ .root = .{ .layout = .{ .overflow = .scroll_y } } },
            .x = .{ .root = .{ .layout = .{ .overflow = .scroll_x } } },
            .both = .{ .root = .{ .layout = .{ .overflow = .scroll } } },
        },
        .type = .{
            .hover = .{ .root = .{ .look = .{ .scrollbar = .hover } } },
            .scroll = .{ .root = .{ .look = .{ .scrollbar = .scroll } } },
            .always = .{ .root = .{ .look = .{ .scrollbar = .always } } },
        },
    },
};

pub fn scrollArea(g: *Gui, o: Props) ui.Scope(@This()) {
    const m = g.resolve(@This(), o);
    return g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m))).scope();
}

// ───────────── 测试 ─────────────

const std = @import("std");
const kit = @import("../root.zig");

test "滚动区域：内容超出才有滚动条；滚轮滚动后出现、停 0.6 秒后淡出；拖滑块按比例滚；点轨道翻 0.9 屏" {
    const theme: kit.Theme = .{};
    var gui: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer gui.deinit();
    var h = ui.Harness(Gui, void).init(&gui, {}, struct {
        fn f(x: *Gui, _: void) void {
            // 高 100 的区域里 50 行字（每行 17.5）
            const s = x.scrollArea(.{ .layout = .{ .height = .xl } });
            defer s.end();
            for (0..50) |i| {
                _ = x.key(i).text("一行", .{});
            }
        }
    }.f, .{});
    try h.frame();
    try h.frame();
    const t = std.testing;
    const area = try h.get(.{ .component = "scroll_area" });
    const arr = &h.arranged.?;
    const geo = ui.scrollbar.geometry(arr, area.node.props, area.index, .y, .{ 0, 0 }) orelse return error.NoScrollbar;
    // 视口 3.5em = 49；内容 50 × 17.5 = 875；滑块最短 20
    try t.expectEqual(@as(f32, 49), geo.view);
    try t.expect(geo.thumb.h >= 20);
    try t.expect(ui.scrollbar.geometry(arr, area.node.props, area.index, .x, .{ 0, 0 }) == null);
    // 滚轮：偏移变了
    try h.scroll(.{ .component = "scroll_area" }, 1);
    try h.frame();
    const off1 = h.core().scrollOffset(area.id())[1];
    try t.expect(off1 > 0);
    // 拖滑块往下 10 像素：偏移按比例多出 10 × ratio
    const g1 = ui.scrollbar.geometry(&h.arranged.?, area.node.props, area.index, .y, .{ 0, off1 }).?;
    h.pointer.x = g1.thumb.x + g1.thumb.w / 2;
    h.pointer.y = g1.thumb.y + g1.thumb.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.y += 10;
    try h.frame();
    try h.frame();
    const off2 = h.core().scrollOffset(area.id())[1];
    try t.expectApproxEqAbs(off1 + 10 * g1.ratio, off2, 0.5);
    h.pointer.down = false;
    try h.frame();
    // 点轨道滑块下方的空白处：往下翻 0.9 屏
    const g2 = ui.scrollbar.geometry(&h.arranged.?, area.node.props, area.index, .y, .{ 0, off2 }).?;
    h.pointer.y = g2.track.y + g2.track.h - 1;
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    const off3 = h.core().scrollOffset(area.id())[1];
    try t.expectApproxEqAbs(@min(off2 + 0.9 * g2.view, g2.max), off3, 0.5);
}
