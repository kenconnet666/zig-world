// 卡片外观：每个选项是一张卡片，整块可点；选中时边框与底色换成色调色。套餐、配送方式、模板选择这类带说明与价格的选项
const kit = @import("kit");
pub const source = @embedFile("cards.zig");

const Item = struct { name: []const u8, price: []const u8, detail: []const u8 };
const plans = [_]Item{
    .{ .name = "个人版", .price = "免费", .detail = "3 个项目 · 1 GB 存储" },
    .{ .name = "团队版", .price = "¥99 / 月", .detail = "不限项目 · 50 GB · 10 人" },
    .{ .name = "企业版", .price = "¥499 / 月", .detail = "SSO 登录 · 审计日志 · 专属支持" },
};
const addons = [_]Item{
    .{ .name = "异地备份", .price = "+¥20 / 月", .detail = "每天一次，保留 30 天" },
    .{ .name = "操作审计", .price = "+¥50 / 月", .detail = "谁在什么时候改了什么" },
};

const State = struct { plan: usize = 1, extras: [addons.len]bool = .{ true, false } };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const f = g.field("套餐", .{});
        defer f.end();
        var grp = g.radioGroup(usize, "套餐", &s.plan, .{ .card = true });
        defer grp.end();
        // 名称、价格加粗（对面包在 Strong 里）
        const strong: kit.choice.Props = .{ .parts = &.{ .text = .{ .text = .{ .weight = .semibold } }, .end = .{ .text = .{ .weight = .semibold } } } };
        for (plans, 0..) |p, i| {
            var o = strong;
            o.description = p.detail;
            o.end = p.price;
            _ = grp.radio(p.name, i, o);
        }
    }
    {
        const f = g.field("附加服务", .{ .description = "可以多选，按月计费" });
        defer f.end();
        const grp = g.checkboxGroup("附加服务", .{ .card = true, .orientation = .horizontal });
        defer grp.end();
        // 价格小一号（对面包在 Small 里）
        for (addons, &s.extras) |a, *v| _ = g.checkbox(a.name, v, .{ .description = a.detail, .end = a.price, .parts = &.{ .end = .{ .text = .{ .size = .sm } } } });
    }
}
