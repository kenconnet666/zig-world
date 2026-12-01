// 竖排：标签在左、内容在右，键盘改用 ↑↓
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("vertical.zig");

const Section = enum { profile, security, notifications };

const State = struct {
    section: Section = .profile,
    nickname: std.ArrayList(u8) = .empty,
    homepage: std.ArrayList(u8) = .empty,
    two_factor: bool = true,
    alert: bool = false,
    orders: bool = true,
    mentions: bool = true,
    weekly: bool = false,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.nickname.deinit(gpa);
        s.homepage.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.nickname.items.len == 0) s.nickname.appendSlice(g.core.gpa, "周一航") catch {};
    var t = g.tabs(Section, &s.section, .{ .orientation = .vertical, .label = "设置", .parts = &.{ .list = .{ .raw = .{ .min_width_px = 9 * 16 } } } });
    defer t.end();
    _ = t.tab("个人资料", .profile, .{ .icon = &L.user });
    _ = t.tab("账号安全", .security, .{ .icon = &L.key_round });
    _ = t.tab("通知", .notifications, .{ .icon = &L.bell });
    if (t.panel(.profile)) |p| {
        defer p.end();
        const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
        defer c.end();
        {
            const f = g.field("昵称", .{});
            defer f.end();
            _ = g.textField("昵称", &s.nickname, .{});
        }
        const f = g.field("个人主页", .{});
        defer f.end();
        _ = g.textField("个人主页", &s.homepage, .{ .placeholder = "https://" });
    }
    if (t.panel(.security)) |p| {
        defer p.end();
        const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
        defer c.end();
        _ = g.switch_("两步验证", &s.two_factor, .{});
        _ = g.switch_("新设备登录时提醒", &s.alert, .{});
    }
    if (t.panel(.notifications)) |p| {
        defer p.end();
        const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer c.end();
        _ = g.checkbox("订单状态变化", &s.orders, .{});
        _ = g.checkbox("有人提到我", &s.mentions, .{});
        _ = g.checkbox("每周报告", &s.weekly, .{});
    }
}
