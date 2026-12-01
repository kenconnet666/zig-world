// 全选：部分勾选时 indeterminate，读屏念“部分选中”；一组复选框各绑自己的 bool
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("permissions.zig");

const permissions = [_][]const u8{ "查看订单", "修改订单", "处理退款", "导出报表" };

const State = struct {
    granted: [permissions.len]bool = .{ true, false, false, true },
    email: bool = true,
    sms: bool = false,
    push: bool = false,
    phone: bool = false,
    agreed: bool = false,
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        var card = g.card(.{ .padding = .sm });
        defer card.end();
        const inner = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer inner.end();
        var n: usize = 0;
        for (s.granted) |v| n += @intFromBool(v);
        const all = n == permissions.len;
        var all_now = all;
        if (g.checkbox("订单管理员（全部权限）", &all_now, .{ .indeterminate = n > 0 and !all }).changed) {
            for (&s.granted) |*v| v.* = !all;
        }
        // 组往里缩一个方框加间距
        const grp = g.checkboxGroup("权限", .{ .raw = .{ .padding_px = .{ 0, 0, 0, 1.75 * 14 } } });
        defer grp.end();
        for (permissions, &s.granted) |p, *v| _ = g.checkbox(p, v, .{});
    }
    {
        const none = !(s.email or s.sms or s.push);
        const f = g.field("通知方式", .{ .description = "至少选一种", .err = if (none) "请至少选一种" else null });
        defer f.end();
        const grp = g.checkboxGroup("", .{ .orientation = .horizontal });
        defer grp.end();
        _ = g.checkbox("邮件", &s.email, .{});
        _ = g.checkbox("短信", &s.sms, .{});
        _ = g.checkbox("App 推送", &s.push, .{});
        _ = g.checkbox("电话（企业版）", &s.phone, .{ .disabled = true });
    }
    {
        const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer c.end();
        _ = g.checkbox("我已阅读并同意《服务条款》", &s.agreed, .{ .tone = .success });
        var buf: [256]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        w.writeAll("已授予：") catch {};
        var any = false;
        for (permissions, s.granted) |p, v| if (v) {
            if (any) w.writeAll("、") catch {};
            w.writeAll(p) catch {};
            any = true;
        };
        if (!any) w.writeAll("无") catch {};
        _ = g.text(g.core.fmt("{s}", .{w.buffered()}), .{ .size = .sm, .tone = .muted });
    }
}
