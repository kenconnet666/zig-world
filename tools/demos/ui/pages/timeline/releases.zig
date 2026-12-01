// 版本记录：左右交替、小一号；节点按版本的性质着色（最新、功能、修复、破坏性变更），容器窄时自动排回一侧
const kit = @import("kit");
pub const source = @embedFile("releases.zig");

pub fn demo(g: *kit.Gui) void {
    var tl = g.timeline("版本记录", .{ .alternate = true, .size = .sm });
    defer tl.end();
    if (tl.item("v2.4.0", .{ .time = "2026-10-20", .tone = .accent, .description = "十二套内置主题、日期组件第 1 层、3D 效果。" })) |c| {
        defer c.end();
        _ = g.badge("最新", .{ .tone = .accent, .size = .xs });
    }
    tl.add("v2.3.0", .{ .time = "2026-09-02", .tone = .success, .description = "表单 schema 推出字段约束。" });
    tl.add("v2.2.1", .{ .time = "2026-08-11", .tone = .warning, .description = "修复 Safari 下弹层闪烁。" });
    tl.add("v2.2.0", .{ .time = "2026-07-25", .description = "虚拟列表与树组件。" });
    tl.add("v2.0.0", .{ .time = "2026-05-30", .tone = .danger, .description = "破坏性变更：符文改名。" });
}
