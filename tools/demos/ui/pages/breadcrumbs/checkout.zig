// 下单流程：已完成的步骤可以点回去修改
const kit = @import("kit");
pub const source = @embedFile("checkout.zig");

const L = kit.lucide;
const items = [_]kit.steps.Step{
    .{ .title = "购物车", .description = "3 件商品", .icon = &L.shopping_cart },
    .{ .title = "收货地址", .description = "上海市徐汇区", .icon = &L.map_pin },
    .{ .title = "支付", .description = "微信 / 支付宝", .icon = &L.credit_card },
    .{ .title = "完成", .icon = &L.package_check },
};
const State = struct { step: usize = 1 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    _ = g.steps("下单流程", &s.step, &items, .{ .navigable = true });
    var card = g.card(.{});
    defer card.end();
    g.prose(if (s.step < items.len - 1) g.core.fmt("第 {d} 步：{s}。已完成的步骤可以点回去修改。", .{ s.step + 1, items[s.step].title }) else "订单已提交，预计明天送达。", .{ .raw = .{ .min_height_px = 64 } });
    const row = g.flex(.{ .layout = .{ .justify = .end, .gap = .sm } });
    defer row.end();
    if (g.button("上一步", .{ .variant = .ghost, .tone = .neutral, .disabled = s.step == 0 }).clicked) s.step -= 1;
    if (g.button(if (s.step == items.len - 2) "提交订单" else "下一步", .{ .disabled = s.step == items.len - 1 }).clicked) s.step += 1;
}
