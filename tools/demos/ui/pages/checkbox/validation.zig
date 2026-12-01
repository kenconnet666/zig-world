// 必选与出错：提交时才显示错误；Field 的 err 让整组标红
const kit = @import("kit");
pub const source = @embedFile("validation.zig");

const State = struct { email: bool = false, sms: bool = false, inbox: bool = false, agreed: bool = false, submitted: bool = false, done: bool = false };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const any = s.email or s.sms or s.inbox;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg, .align_items = .start } });
    defer col.end();
    {
        const f = g.field("通知方式", .{ .required = true, .err = if (s.submitted and !any) "至少选一种通知方式" else null });
        defer f.end();
        const grp = g.checkboxGroup("通知方式", .{ .orientation = .horizontal });
        defer grp.end();
        _ = g.checkbox("邮件", &s.email, .{});
        _ = g.checkbox("短信", &s.sms, .{});
        _ = g.checkbox("站内信", &s.inbox, .{});
    }
    {
        const f = g.field("", .{ .err = if (s.submitted and !s.agreed) "请先同意服务条款" else null });
        defer f.end();
        _ = g.checkbox("我已阅读并同意服务条款", &s.agreed, .{});
    }
    const row = g.flex(.{ .layout = .{ .gap = .sm, .align_items = .center } });
    defer row.end();
    if (g.button("保存设置", .{}).clicked) {
        s.submitted = true;
        s.done = any and s.agreed;
    }
    if (s.done) _ = g.text("已保存", .{ .size = .sm, .tone = .success });
}
