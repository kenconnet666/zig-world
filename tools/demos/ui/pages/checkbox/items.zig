// 选项来自数据（字典、接口）：循环生成，说明写在 description
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("items.zig");

const Plan = struct { id: []const u8, name: []const u8, price: []const u8, seats: ?u32 };
const plans = [_]Plan{
    .{ .id = "team", .name = "团队版", .price = "¥49 / 人 / 月", .seats = 50 },
    .{ .id = "business", .name = "企业版", .price = "¥99 / 人 / 月", .seats = 500 },
    .{ .id = "enterprise", .name = "私有部署", .price = "按需报价", .seats = null },
};

const Channel = struct { label: []const u8, description: []const u8, disabled: bool = false };
const channels = [_]Channel{
    .{ .label = "邮件", .description = "每天 9:00 汇总一封" },
    .{ .label = "站内信", .description = "实时推送，登录后可见" },
    .{ .label = "短信", .description = "只发紧急的待办（需要绑定手机号）", .disabled = true },
};

const periods = [_][]const u8{ "按日", "按周", "按月" };

const State = struct {
    plan: usize = 1,
    notify: [channels.len]bool = .{ true, true, false },
    period: usize = 1,
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const f = g.field("套餐", .{});
        defer f.end();
        var grp = g.radioGroup(usize, "套餐", &s.plan, .{});
        defer grp.end();
        for (plans, 0..) |p, i| {
            const desc = if (p.seats) |n| g.core.fmt("{s}，最多 {d} 人", .{ p.price, n }) else g.core.fmt("{s}，人数不限", .{p.price});
            _ = grp.radio(p.name, i, .{ .description = desc });
        }
    }
    {
        var buf: [128]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        var any = false;
        for (channels, s.notify) |c, v| if (v) {
            if (any) w.writeAll("、") catch {};
            w.writeAll(c.label) catch {};
            any = true;
        };
        const f = g.field("通知方式", .{ .description = g.core.fmt("已选：{s}", .{if (any) w.buffered() else "（无）"}) });
        defer f.end();
        const grp = g.checkboxGroup("通知方式", .{});
        defer grp.end();
        for (channels, &s.notify) |c, *v| _ = g.checkbox(c.label, v, .{ .description = c.description, .disabled = c.disabled });
    }
    {
        const f = g.field("横排的字符串选项", .{});
        defer f.end();
        var grp = g.radioGroup(usize, "横排的字符串选项", &s.period, .{ .orientation = .horizontal });
        defer grp.end();
        for (periods, 0..) |p, i| _ = grp.radio(p, i, .{});
    }
}
