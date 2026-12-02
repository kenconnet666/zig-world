const kit = @import("kit");
pub const source = @embedFile("full_width.zig");

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    _ = g.button("登录", .{ .full_width = true, .size = .lg, .icon = &L.log_in });
    _ = g.small("或者", .{ .tone = .muted, .@"align" = .center });
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm } });
        defer row.end();
        _ = g.button("手机验证码", .{ .full_width = true, .variant = .surface, .tone = .neutral, .icon = &L.smartphone });
        _ = g.button("邮箱验证码", .{ .full_width = true, .variant = .surface, .tone = .neutral, .icon = &L.mail });
    }
    _ = g.button("忘记密码？", .{ .full_width = true, .variant = .link, .tone = .neutral });
}
