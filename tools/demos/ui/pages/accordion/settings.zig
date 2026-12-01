// 多开：每项独立展开收起；标题前是图标、后面是计数
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("settings.zig");

const L = kit.lucide;
const State = struct { notify: bool = true, privacy: bool = true, appearance: bool = false, email: bool = true, push: bool = false, public: bool = true, compact: bool = false };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        // 文档里示例的标题是 h2，各项标题接着用 h3
        var acc = g.accordion("设置", .{ .heading_level = .h3 });
        defer acc.end();
        if (acc.toggle("通知", &s.notify, .{ .icon = &L.bell, .count = 2 })) |c| {
            defer c.end();
            const inner = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
            defer inner.end();
            _ = g.switch_("邮件通知", &s.email, .{});
            _ = g.switch_("推送通知", &s.push, .{});
        }
        if (acc.toggle("隐私", &s.privacy, .{ .icon = &L.lock })) |c| {
            defer c.end();
            _ = g.switch_("公开个人主页", &s.public, .{});
        }
        if (acc.toggle("外观", &s.appearance, .{ .icon = &L.palette })) |c| {
            defer c.end();
            _ = g.switch_("紧凑模式", &s.compact, .{});
        }
    }
    var names: [3][]const u8 = undefined;
    var n: usize = 0;
    inline for (.{ .{ s.notify, "notify" }, .{ s.privacy, "privacy" }, .{ s.appearance, "appearance" } }) |p| if (p[0]) {
        names[n] = p[1];
        n += 1;
    };
    const joined = if (n == 0) "无" else std.mem.join(g.core.arena(), "、", names[0..n]) catch @panic("OOM");
    _ = g.small(g.core.fmt("展开着：{s}", .{joined}), .{ .tone = .muted });
}
