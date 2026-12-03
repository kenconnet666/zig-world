//! 单选：一组里选一项（配送方式、套餐）。结构和样式见 choice.zig，对照 vue-tsx-pro input/choice/Radio。
//!
//!   const grp = g.radioGroup(Shipping, "配送方式", &app.shipping, .{});
//!   defer grp.end();
//!   _ = grp.radio("标准快递", .standard, .{ .description = "3～5 天送达" });
//!   _ = grp.radio("次日达", .express, .{});
//!
//! 同原生 radio：整组一个 Tab 位置（停在选中项上，没有选中时停在第一项）；方向键在组里移动并选中（竖排上下、横排左右），
//! Tab 进来不选；点击已选中的不会取消。圆 1.125em，选中时是色调的实底、中间 0.45em 的圆点用色调的对比色。
//!
//! 和 vue-tsx-pro 的不同：值是任意类型 T（枚举、整数……），不是字符串；组是带类型的作用域，项写成 `grp.radio(...)`。
//! 方向键到头绕回另一头（同原生 radio）。未做（记下）：圆点放大的动画。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const choice = @import("choice.zig");

pub fn RadioGroup(comptime T: type) type {
    return struct {
        g: *Gui,
        el: ui.El(choice.Group),
        value: *T,
        /// 上一帧选中的值在这一组里出现过（没有时第一项是 Tab 位置）；存在内核里，这一帧结束时更新
        had_selected: *bool,
        /// 这一帧选中的值出现了
        matched: bool = false,
        /// 已经建了几项
        count: u32 = 0,

        const Self = @This();

        /// 一项；changed 表示这一帧选中了它
        pub fn radio(s: *Self, label: []const u8, v: T, o: choice.Props) ui.Response {
            var checked = std.meta.eql(s.value.*, v);
            // 整组一个 Tab 位置：选中项；没有选中时第一项
            const tab_skip = if (s.had_selected.*) !checked else s.count != 0;
            s.count += 1;
            const r = choice.build(s.g, .{ .kind = .radio, .role = .radio, .mode = .select, .tab_skip = tab_skip }, label, &checked, o);
            if (r.changed) s.value.* = v;
            if (checked) s.matched = true;
            return r;
        }

        pub fn end(s: Self) void {
            s.had_selected.* = s.matched;
            s.el.close();
        }
    };
}

/// 开一个单选组（`var grp = ...; defer grp.end();`）
pub fn radioGroup(g: *Gui, comptime T: type, label: []const u8, value: *T, o: choice.Group.Props) RadioGroup(T) {
    const look = ui.lookOf(choice.Group.Look, o);
    const el = choice.Group.open(g, label, o, choice.Group.arrowOf(look.orientation));
    return .{ .g = g, .el = el, .value = value, .had_selected = g.state(bool, el.id() ^ 0x5AD1_0000, true) };
}

// ───────────── 测试 ─────────────

const Shipping = enum { standard, express, pickup };

const Demo = struct {
    shipping: Shipping = .express,

    fn build(g: *Gui, d: *Demo) void {
        var grp = g.radioGroup(Shipping, "配送方式", &d.shipping, .{});
        defer grp.end();
        _ = grp.radio("标准快递", .standard, .{});
        _ = grp.radio("次日达", .express, .{});
        _ = grp.radio("门店自提", .pickup, .{});
    }
};

test "单选组：点击选中、再点不取消；整组一个 Tab 位置（选中项）；方向键移动并选中" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    try std.testing.expectEqual(ui.Role.group, (try h.get(.{ .component = "choice_group" })).node.props.a11y.role);
    try h.click(.{ .component = "choice", .text = "标准快递" });
    try std.testing.expectEqual(Shipping.standard, d.shipping);
    try h.click(.{ .component = "choice", .text = "标准快递" });
    try std.testing.expectEqual(Shipping.standard, d.shipping);
    // Tab 停在选中项上，不改选中
    try h.click(.{ .component = "choice", .text = "次日达" });
    try h.press(.tab);
    try h.press(.shift_tab);
    try std.testing.expectEqual((try h.get(.{ .component = "choice", .text = "次日达" })).id(), h.input.focused);
    try std.testing.expectEqual(Shipping.express, d.shipping);
    // 方向键：下移一项并选中
    try h.press(.down);
    try std.testing.expectEqual(Shipping.pickup, d.shipping);
    try std.testing.expectEqual(ui.Tri.yes, (try h.get(.{ .component = "choice", .text = "门店自提" })).node.props.a11y.checked);
    // 圆点从 0 放大：刚选中时还小，0.12 秒后 0.45em；取消选中的缩到 0
    try std.testing.expect((try h.all(.{ .component = "choice", .part = "indicator" }))[2].box.w < 14 * 0.45 - 1);
    // 上一项在同一帧里先建，下一帧才知道自己取消了：多走一段
    try h.advance(0.2);
    try h.advance(0.2);
    const dots = try h.all(.{ .component = "choice", .part = "indicator" });
    try std.testing.expectApproxEqAbs(@as(f32, 14 * 0.45), dots[2].box.w, 0.5);
    try std.testing.expectEqual(@as(f32, 0), dots[1].box.w);
}
