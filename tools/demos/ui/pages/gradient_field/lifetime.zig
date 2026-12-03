// 粒子的颜色随寿命：拖色标改位置，双击渐变条加一个色标，选中的在下面改颜色（带透明度）和位置；下面是渐变在中间的颜色
const kit = @import("kit");
pub const source = @embedFile("lifetime.zig");

pub fn demo(g: *kit.Gui) void {
    const stops = g.state(kit.gradient_field.Gradient, g.core.scopeId(0), .init(&.{
        .{ .offset = 0, .color = 0xffe680ff },
        .{ .offset = 0.5, .color = 0xff661aff },
        .{ .offset = 1, .color = 0x33333300 },
    }));
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    _ = g.gradientField("颜色随寿命", stops, .{});
    _ = g.small(g.fmt("一半寿命时的颜色 #{x:0>8}", .{stops.sample(0.5)}), .{ .tone = .muted });
}
