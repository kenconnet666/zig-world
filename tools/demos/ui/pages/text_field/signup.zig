// 注册表单：放进 Field，标签、说明、错误关联起来；密码框带显示密码的按钮；prefix / suffix 是固定的文字，不进值里；用户名显示字数
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("signup.zig");

const State = struct {
    email: std.ArrayList(u8) = .empty,
    password: std.ArrayList(u8) = .empty,
    handle: std.ArrayList(u8) = .empty,
    phone: std.ArrayList(u8) = .empty,
    site: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        inline for (.{ "email", "password", "handle", "phone", "site" }) |f| @field(s, f).deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const grid = g.grid(.{ .layout = .{ .min_item = .item_md, .gap = .lg } });
        defer grid.end();
        {
            const f = g.field("邮箱", .{ .required = true });
            defer f.end();
            _ = g.textField("邮箱", &s.email, .{ .icon = &L.mail, .placeholder = "you@example.com" });
        }
        {
            const short = s.password.items.len > 0 and s.password.items.len < 8;
            const f = g.field("密码", .{ .required = true, .description = "至少 8 位，包含字母和数字", .err = if (short) g.core.fmt("还差 {d} 位", .{8 - s.password.items.len}) else null });
            defer f.end();
            _ = g.textField("密码", &s.password, .{ .password = true });
        }
        {
            const f = g.field("用户名", .{});
            defer f.end();
            _ = g.textField("用户名", &s.handle, .{ .icon = &L.at_sign, .max_length = 20, .show_count = true });
        }
        {
            const f = g.field("手机号", .{});
            defer f.end();
            _ = g.textField("手机号", &s.phone, .{ .icon = &L.phone, .prefix = "+86" });
        }
    }
    {
        const f = g.field("个人站点", .{});
        defer f.end();
        _ = g.textField("个人站点", &s.site, .{ .icon = &L.globe, .prefix = "https://", .suffix = ".example.com" });
    }
    const row = g.flex(.{ .layout = .{ .justify = .end } });
    defer row.end();
    _ = g.button("注册", .{});
}
