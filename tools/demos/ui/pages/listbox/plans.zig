// 单选：选项带图标、说明与分组，不可用的项跳过；required 时再点已选项不会取消
const kit = @import("kit");
pub const source = @embedFile("plans.zig");

const plans = [_]kit.ListOption([]const u8){
    .{ .value = "free", .label = "免费版", .icon = &kit.lucide.sprout, .description = "3 个项目、1 GB 存储", .group = "个人" },
    .{ .value = "pro", .label = "专业版", .icon = &kit.lucide.rocket, .description = "不限项目、100 GB 存储", .group = "个人" },
    .{ .value = "team", .label = "团队版", .icon = &kit.lucide.users, .description = "20 人以内，共享空间", .group = "团队" },
    .{ .value = "enterprise", .label = "企业版", .icon = &kit.lucide.building_2, .description = "单点登录、审计日志（请联系销售）", .group = "团队", .disabled = true },
};

const State = struct { plan: ?[]const u8 = "pro" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const f = g.field("套餐", .{ .required = true });
        defer f.end();
        var lb = g.listbox("套餐", &s.plan, &plans, .{ .required = true });
        _ = lb.end();
    }
    const chosen = for (plans) |p| {
        if (s.plan != null and std.mem.eql(u8, p.value, s.plan.?)) break p.label;
    } else "无";
    _ = g.small(g.core.fmt("选了：{s}", .{chosen}), .{ .tone = .muted });
}
const std = @import("std");
