//! 路径：在一个盒子里画几段声明式路径（`ui.Shape`：直线、三次曲线，填充和描边，颜色用令牌）——插件自己画的小图用
//!（Git 日志的提交图、行号栏的标记）。盒子的大小由调用方给（layout / raw），路径的坐标是盒子内容区里的逻辑像素
//!（或 Shape.units = .fraction 时 0～1 的比例）。路径不参与命中，读屏看不见（装饰）。
//!
//!   const line = a.create(ui.Shape); line.* = .{ .cmds = &.{ .{ .move = .{ 6, 0 } }, .{ .line = .{ 6, 24 } } }, .stroke = .{ .width = 1.5 } };
//!   g.shape(&.{line}, .{ .raw = .{ .width_px = 12, .height_px = 24 } });
//!
//! 自己定的：组件库里画任意路径原来只有各组件自己的部件（图表、流程图）；给插件开一个通用的，不让它们去借别的组件的节点。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    /// 一段路径（铺满盒子）
    path,
    pub const component = "shape";
};

pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{ .layout = .{ .shrink = .off }, .a11y = .{ .hidden = .on } },
    .path = .{ .layout = .{ .position = .absolute, .width = .fill, .height = .fill }, .raw = .{ .left_pct = 0, .top_pct = 0 }, .input = .{ .passthrough = .on } },
} };

/// 画几段路径（要活到这一帧画完：放在帧 arena 里）
pub fn shape(g: *Gui, paths: []const *const ui.Shape, o: Props) void {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    for (paths, 0..) |p, i| {
        _ = g.core.key(i);
        _ = el.shapeLeaf(.path, p, null);
    }
}

test "路径：盒子按给的大小，路径叶子铺满盒子、带着 Shape" {
    const std = @import("std");
    const kit = @import("../root.zig");
    const D = struct {
        shapes: [2]ui.Shape = .{
            .{ .cmds = &.{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 10, 20 } } }, .stroke = .{} },
            .{ .cmds = &.{ .{ .move = .{ 10, 0 } }, .{ .line = .{ 0, 20 } } }, .stroke = .{} },
        },
        fn build(g: *Gui, d: *@This()) void {
            g.shape(&.{ &d.shapes[0], &d.shapes[1] }, .{ .raw = .{ .width_px = 10, .height_px = 20 } });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 100, .height = 100 });
    try h.frame();
    const root = try h.get(.{ .component = "shape", .part = "root" });
    try std.testing.expectApproxEqAbs(@as(f32, 10), root.box.w, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 20), root.box.h, 0.5);
    const paths = try h.all(.{ .component = "shape", .part = "path" });
    try std.testing.expectEqual(@as(usize, 2), paths.len);
    try std.testing.expectApproxEqAbs(@as(f32, 20), paths[1].box.h, 0.5);
}
