//! 复选框：勾上 / 取消一项（需要提交才生效的选项、同意条款、多选列表里的一项）。结构和样式见 choice.zig，对照 vue-tsx-pro input/choice/Checkbox。
//!
//!   _ = g.checkbox("我已阅读并同意", &app.agreed, .{});
//!   if (g.checkbox("全选", &all, .{ .indeterminate = some }).changed) toggleAll();
//!
//! 点击或空格切换（Enter 不切换，同原生）；部分勾选显示横线，读屏念“部分选中”。立即生效的开 / 关用 Switch。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const choice = @import("choice.zig");

pub fn checkbox(g: *Gui, label: []const u8, checked: *bool, o: choice.Props) ui.Response {
    const icon: *const ui.Vector = if (o.indeterminate orelse false) &kit.lucide.minus else &kit.lucide.check;
    return choice.build(g, .{ .kind = .checkbox, .role = .checkbox, .indicator = icon }, label, checked, o);
}

/// 一组复选框的外层：排版和 role group，组上的 disabled / readonly / invalid 传给组里的每一项；每一项各自绑一个 bool。
///
///   const grp = g.checkboxGroup("权限", .{});
///   defer grp.end();
///   _ = g.checkbox("查看订单", &perm.read, .{});
///
/// 和 vue-tsx-pro 的不同：组不管值（对面绑字符串数组），立即模式里每项绑自己的状态更直接（自己定的）
pub fn checkboxGroup(g: *Gui, label: []const u8, o: choice.Group.Props) ui.Scope(choice.Group) {
    return choice.Group.open(g, label, o, .unset).scope();
}

// ───────────── 测试 ─────────────

const Demo = struct {
    agreed: bool = false,
    changes: u32 = 0,
    locked: bool = true,

    fn build(g: *Gui, d: *Demo) void {
        const box = g.flex(.{ .layout = .{ .direction = .column } });
        defer box.end();
        if (g.checkbox("我已阅读并同意", &d.agreed, .{}).changed) d.changes += 1;
        _ = g.checkbox("只读", &d.locked, .{ .readonly = true });
        _ = g.checkbox("接收通知", &d.agreed, .{ .description = "每天汇总一封" });
    }
};

test "复选框：点击切换、这一帧就画新状态；读屏是 checkbox 和勾选状态；只读的点了不变" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    const q: ui.Query = .{ .component = "choice", .text = "我已阅读并同意" };
    try std.testing.expectEqual(ui.Role.checkbox, (try h.get(q)).node.props.a11y.role);
    try std.testing.expectEqual(ui.Tri.no, (try h.get(q)).node.props.a11y.checked);
    try h.click(q);
    try std.testing.expect(d.agreed);
    try std.testing.expectEqual(@as(u32, 1), d.changes);
    try std.testing.expectEqual(ui.Tri.yes, (try h.get(q)).node.props.a11y.checked);
    // 点击的那一帧，方框已经是勾上的实底色
    const box = try h.get(.{ .component = "choice", .part = "input" });
    try std.testing.expectEqual(ui.Color.accent, box.node.props.look.background);
    // 方框 1.125em（默认 14px 字号；排版取整到像素）
    try std.testing.expectApproxEqAbs(@as(f32, 14 * 1.125), box.box.w, 0.5);
    // 对勾一笔画出：点的那一帧从 0 开始，0.1 秒时画了一部分，0.5 秒后画完；跟着同一个值变的另一个复选框（外部改值）不播
    const marks = try h.all(.{ .component = "choice", .part = "indicator" });
    try std.testing.expectEqual(@as(f32, 0), marks[0].node.props.raw.draw_progress.?);
    try std.testing.expect(marks[2].node.props.raw.draw_progress == null);
    try h.advance(0.1);
    const mid = (try h.all(.{ .component = "choice", .part = "indicator" }))[0].node.props.raw.draw_progress.?;
    try std.testing.expect(mid > 0 and mid < 1);
    try h.advance(0.45);
    try std.testing.expect((try h.all(.{ .component = "choice", .part = "indicator" }))[0].node.props.raw.draw_progress == null);

    try h.click(.{ .component = "choice", .text = "只读" });
    try std.testing.expect(d.locked);
}

test "复选组：组上的 disabled 传给每一项，点了不变；横排时一行" {
    const G = struct {
        a: bool = false,
        b: bool = false,
        fn build(g: *Gui, s: *@This()) void {
            const grp = g.checkboxGroup("通知方式", .{ .orientation = .horizontal, .disabled = true });
            defer grp.end();
            _ = g.checkbox("邮件", &s.a, .{});
            _ = g.checkbox("短信", &s.b, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var s: G = .{};
    var h = ui.Harness(Gui, *G).init(&g, &s, G.build, .{});
    try h.frame();
    try h.click(.{ .component = "choice", .text = "邮件" });
    try std.testing.expect(!s.a);
    const a = try h.get(.{ .component = "choice", .text = "邮件" });
    const b = try h.get(.{ .component = "choice", .text = "短信" });
    try std.testing.expect(a.node.flags.disabled);
    try std.testing.expectEqual(a.box.y, b.box.y);
    try std.testing.expect(b.box.x > a.box.x + a.box.w);
}

test "复选框：Tab 聚焦后空格切换、Enter 不切换；焦点环画在方框上" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    try h.press(.tab);
    try h.press(.enter);
    try std.testing.expect(!d.agreed);
    try h.press(.space);
    try std.testing.expect(d.agreed);
    const box = try h.get(.{ .component = "choice", .part = "input" });
    try std.testing.expect(box.node.flags.focus_visible);
}
