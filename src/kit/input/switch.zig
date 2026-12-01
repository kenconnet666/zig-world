//! 开关：立即生效的开 / 关设置（如“接收通知”）；需要提交才生效的选项用 Checkbox。结构和样式见 choice.zig，对照 vue-tsx-pro input/choice/Switch。
//!
//!   _ = g.switch_("接收通知", &app.notify, .{});
//!
//! 读屏念“开关，开 / 关”；点击或空格切换。轨道 2.25em × 1.25em，滑块 0.875em、离两端 0.1875em；关着时轨道是强调边框色，
//! 悬停混进一点正文色；打开后是色调的实底，滑块用色调的对比色。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const choice = @import("choice.zig");

pub fn switch_(g: *Gui, label: []const u8, on: *bool, o: choice.Props) ui.Response {
    return choice.build(g, .{ .kind = .switch_, .role = .switch_ }, label, on, o);
}

// ───────────── 测试 ─────────────

test "开关：点击切换，滑块从起始边移到结束边；读屏是 switch" {
    const Demo = struct {
        fn build(g: *Gui, on: *bool) void {
            _ = g.switch_("接收通知", on, .{});
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var on = false;
    var h = ui.Harness(Gui, *bool).init(&g, &on, Demo.build, .{});
    try h.frame();
    const track = try h.get(.{ .component = "choice", .part = "input" });
    const thumb = try h.get(.{ .component = "choice", .part = "indicator" });
    try std.testing.expectEqual(ui.Role.switch_, (try h.get(.{ .component = "choice", .part = "root" })).node.props.a11y.role);
    // 关着：滑块离轨道起始边 边框 2px + 0.1875em（排版取整到像素）
    try std.testing.expectApproxEqAbs(track.box.x + 2 + 14 * 0.1875, thumb.box.x, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 14 * 2.25), track.box.w, 0.5);
    try h.click(.{ .component = "choice", .part = "root" });
    try std.testing.expect(on);
    try h.frame();
    const track2 = try h.get(.{ .component = "choice", .part = "input" });
    const thumb2 = try h.get(.{ .component = "choice", .part = "indicator" });
    try std.testing.expectApproxEqAbs(track2.box.x + track2.box.w - 2 - 14 * 0.1875, thumb2.box.x + thumb2.box.w, 0.5);
    try std.testing.expectEqual(ui.Color.accent, track2.node.props.look.background);
}
