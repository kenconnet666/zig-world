//! 开关：立即生效的开 / 关设置（如“接收通知”）；需要提交才生效的选项用 Checkbox。结构和样式见 choice.zig，对照 vue-tsx-pro input/choice/Switch。
//!
//!   _ = g.switch_("接收通知", &app.notify, .{});
//!
//! 读屏念“开关，开 / 关”；点击或空格切换。轨道 2.25em × 1.25em，滑块 0.875em、离轨道外边 0.1875em；关着时轨道是强调边框色，
//! 悬停混进一点正文色；打开后是色调的实底，滑块用色调的对比色。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const choice = @import("choice.zig");

pub fn switch_(g: *Gui, label: []const u8, on: *bool, o: choice.Props) ui.Response {
    return choice.build(g, .{ .kind = .switch_, .role = .@"switch" }, label, on, o);
}

// ───────────── 测试 ─────────────

test "开关：点击切换，滑块从起始边移到结束边；读屏是 switch" {
    const Demo = struct {
        fn build(g: *Gui, on: *bool) void {
            _ = g.switch_("接收通知", on, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var on = false;
    var h = ui.Harness(Gui, *bool).init(&g, &on, Demo.build, .{});
    try h.frame();
    const track = try h.get(.{ .component = "choice", .part = "input" });
    const thumb = try h.get(.{ .component = "choice", .part = "indicator" });
    try std.testing.expectEqual(ui.Role.@"switch", (try h.get(.{ .component = "choice", .part = "root" })).node.props.a11y.role);
    // 关着：滑块离轨道起始边 0.1875em（同对面；排版取整到像素）
    try std.testing.expectApproxEqAbs(track.box.x + 14 * 0.1875, thumb.box.x, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 14 * 2.25), track.box.w, 0.5);
    try h.click(.{ .component = "choice", .part = "root" });
    try std.testing.expect(on);
    try h.advance(0.2);
    const track2 = try h.get(.{ .component = "choice", .part = "input" });
    const thumb2 = try h.get(.{ .component = "choice", .part = "indicator" });
    try std.testing.expectApproxEqAbs(track2.box.x + track2.box.w - 14 * 0.1875, thumb2.box.x + thumb2.box.w, 0.5);
    try std.testing.expectEqual(ui.Color.accent, track2.node.props.look.background);
}

test "开关：滑块 0.12 秒滑过去；切换中滑块里转圈、点击无效、读屏 busy" {
    const D = struct {
        on: bool = false,
        loading: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.switch_("接收通知", &d.on, .{ .loading = d.loading });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const track = try h.get(.{ .component = "choice", .part = "input" });
    const start = (try h.get(.{ .component = "choice", .part = "indicator" })).box.x;
    const end = track.box.x + track.box.w - 14 * 0.1875 - 14 * 0.875;
    try h.click(.{ .component = "choice", .part = "root" });
    try t.expect(d.on);
    // 刚点：还在起始边；过一半在中间；0.12 秒后到结束边
    // 排版取整到像素、行程按上一帧的轨道算：差 1px 以内
    try t.expectApproxEqAbs(start, (try h.get(.{ .component = "choice", .part = "indicator" })).box.x, 1);
    try h.advance(0.06);
    const mid = (try h.get(.{ .component = "choice", .part = "indicator" })).box.x;
    try t.expect(mid > start + 1 and mid < end - 1);
    try h.advance(0.1);
    try t.expectApproxEqAbs(end, (try h.get(.{ .component = "choice", .part = "indicator" })).box.x, 1);
    // 切换中：滑块里有转圈，点了不变
    d.loading = true;
    try h.frame();
    try t.expectEqual(ui.Switch.on, (try h.get(.{ .component = "choice", .part = "root" })).node.props.a11y.busy);
    // 转圈防闪烁：开始加载 0.2 秒后才出现（busy 立即生效）
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "spinner", .part = "root" }));
    try h.advance(0.25);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "spinner", .part = "root" }));
    try h.click(.{ .component = "choice", .part = "root" });
    try t.expect(d.on);
}

test "开关：轨道里的文字在滑块另一侧，轨道取两份里较宽的、切换时宽度不变；对读屏隐藏" {
    const D = struct {
        on: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.switch_("自动保存", &d.on, .{ .checked_content = "开启中", .unchecked_content = "关" });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const track = try h.get(.{ .component = "choice", .part = "input" });
    const thumb = try h.get(.{ .component = "choice", .part = "indicator" });
    const content = try h.get(.{ .component = "choice", .part = "content" });
    try t.expect(content.node.props.a11y.hidden == .on);
    // 关着：文字在滑块右边，轨道按较宽的“开启中”加宽
    try t.expect(content.box.x >= thumb.box.x + thumb.box.w - 0.5);
    try t.expect(track.box.w > 14 * 2.25 + 4);
    try h.click(.{ .component = "choice", .part = "root" });
    try h.advance(0.2);
    const track2 = try h.get(.{ .component = "choice", .part = "input" });
    const thumb2 = try h.get(.{ .component = "choice", .part = "indicator" });
    const content2 = try h.get(.{ .component = "choice", .part = "content" });
    try t.expectApproxEqAbs(track.box.w, track2.box.w, 0.5);
    try t.expect(content2.box.x + content2.box.w <= thumb2.box.x + 0.5);
    try t.expectApproxEqAbs(track2.box.x + track2.box.w - 14 * 0.1875, thumb2.box.x + thumb2.box.w, 1);
    try t.expectEqual(ui.Color.accent_contrast, content2.node.props.look.foreground);
}
