//! 属性层层合并的测试：主题 → provider（外到内）→ 调用方 → 部件透传到子组件。
const std = @import("std");
const ui = @import("../ui/root.zig");
const kit = @import("root.zig");
const expectEqual = std.testing.expectEqual;

fn find(u: *ui.Ui, component: []const u8, part: []const u8, text: []const u8) *const ui.Node {
    for (u.nodes.items) |*n| if (std.mem.eql(u8, n.component, component) and std.mem.eql(u8, n.part, part) and std.mem.eql(u8, n.text, text)) return n;
    std.debug.panic("没找到 {s}.{s}「{s}」", .{ component, part, text });
}

/// 跑一帧：build 是 `fn(*ui.Ui, Ctx) void`
fn frame(u: *ui.Ui, ctx: anytype, comptime build: anytype) void {
    u.beginFrame(.{});
    build(u, ctx);
    u.endFrame();
}

const theme: ui.Theme = .{ .button = .{ .radius = .full, .layout = .{ .padding = .{ .x = .sm } } } };

test "主题 < provider < 调用方，provider 嵌套时内层盖外层，作用域结束后恢复" {
    var u: ui.Ui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer u.deinit();
    frame(&u, {}, struct {
        fn f(x: *ui.Ui, _: void) void {
            const outer = x.provider(.{ .button = .{ .variant = .ghost, .layout = .{ .padding = .{ .x = .xl } } } });
            {
                const inner = x.provider(.{ .button = .{ .tone = .danger } });
                defer inner.end();
                _ = x.button("内层", .{});
                _ = x.button("显式", .{ .variant = .solid, .layout = .{ .padding = .{ .all = .none } } });
            }
            _ = x.button("外层", .{});
            outer.end();
            _ = x.button("之后", .{});
        }
    }.f);
    const a = find(&u, "button", "root", "内层").props;
    try expectEqual(ui.Color.danger_text, a.look.foreground); // ghost（外层）+ danger（内层）
    try expectEqual(ui.Color.transparent, a.look.background);
    try expectEqual(ui.Radius.full, a.look.radius.all); // 主题
    try expectEqual(ui.Space.xl, a.layout.padding.get(.left)); // provider 盖过主题的 sm
    const b = find(&u, "button", "root", "显式").props;
    try expectEqual(ui.Color.danger, b.look.background); // 显式 solid + 内层 danger
    try expectEqual(ui.Space.none, b.layout.padding.get(.left)); // 显式的 all 盖掉 provider 的 x
    const c = find(&u, "button", "root", "外层").props;
    try expectEqual(ui.Color.accent_text, c.look.foreground); // 内层结束：ghost + 默认 accent
    const d = find(&u, "button", "root", "之后").props;
    try expectEqual(ui.Color.accent, d.look.background); // 外层也结束：回到 solid
    try expectEqual(ui.Space.sm, d.layout.padding.get(.left)); // 主题
    try expectEqual(ui.Role.button, d.a11y.role); // 受管的角色一直在
}

test "按钮组就是 provider：组里的按钮继承外观，自己写的优先，组关闭后不再生效" {
    var u: ui.Ui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer u.deinit();
    frame(&u, {}, struct {
        fn f(x: *ui.Ui, _: void) void {
            const g = x.buttonGroup(.{ .variant = .outline, .tone = .neutral });
            _ = x.button("继承", .{});
            _ = x.button("自己写", .{ .tone = .accent });
            g.end();
            _ = x.button("组外", .{});
        }
    }.f);
    try expectEqual(ui.Color.neutral_border, find(&u, "button", "root", "继承").props.look.border.color);
    try expectEqual(ui.Color.accent_border, find(&u, "button", "root", "自己写").props.look.border.color);
    try expectEqual(ui.Color.accent, find(&u, "button", "root", "组外").props.look.background);
}

test "部件透传到子组件：输入框的 clear 是 Button，能一路改到按钮的 icon 部件" {
    var u: ui.Ui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer u.deinit();
    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(std.testing.allocator);
    try name.appendSlice(std.testing.allocator, "玄武岩");
    frame(&u, &name, struct {
        fn f(x: *ui.Ui, n: *std.ArrayList(u8)) void {
            _ = x.textField("名称", n, .{
                .clearable = true,
                .parts = &.{ .clear = .{ .tone = .danger, .parts = &.{ .icon = .{ .look = .{ .foreground = .danger_text } } } } },
            });
        }
    }.f);
    const clear = find(&u, "button", "root", "清除").props;
    try expectEqual(ui.Color.danger_text, clear.look.foreground); // 调用方：tone = danger（组件默认 ghost）
    try expectEqual(ui.Color.transparent, clear.look.background); // 组件给的默认：ghost
    try expectEqual(ui.Space.xs, clear.layout.padding.get(.left)); // 输入框配方里 clear 部件的 Div 盖过主题的 sm
    try expectEqual(ui.Radius.full, clear.look.radius.all); // 按钮自己的主题照样生效
    try expectEqual(ui.Role.button, clear.a11y.role);
    const icon = find(&u, "button", "icon", "close").props;
    try expectEqual(ui.Color.danger_text, icon.look.foreground); // 透传了两层
}
