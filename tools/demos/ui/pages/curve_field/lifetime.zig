// 粒子的大小随寿命：拖关键帧改形状，空处双击加一帧，右键删一帧；三种插值对比，下面是曲线上取的值
const kit = @import("kit");
pub const source = @embedFile("lifetime.zig");
const Curve = kit.curve_field.Curve;

const State = struct {
    keys: Curve = .init(&.{ .{ .x = 0, .y = 0.2 }, .{ .x = 0.3, .y = 1 }, .{ .x = 1, .y = 0 } }),
    interpolation: kit.curve_field.Interpolation = .smooth,
    committed: u32 = 0,
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var grp = g.toggleGroup("插值", .{ .required = true });
        defer grp.end();
        _ = grp.option("折线", &s.interpolation, .linear, .{});
        _ = grp.option("平滑", &s.interpolation, .smooth, .{});
        _ = grp.option("阶梯", &s.interpolation, .step, .{});
    }
    if (g.curveField("大小随寿命", &s.keys, .{ .interpolation = s.interpolation, .y_min = 0, .y_max = 1.2 }).committed) s.committed += 1;
    _ = g.small(g.fmt("一半寿命时的大小 {d:.2}；提交了 {d} 次", .{ s.keys.evaluate(0.5, s.interpolation), s.committed }), .{ .tone = .muted });
}
