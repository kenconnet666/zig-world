// 确认操作：AlertDialog 焦点先落在取消上、点遮罩不关；确认要等接口时设 pending，完成后再关。
// 不想自己放对话框时用 Confirmer：ask 问一句、按票号取结果；要填理由时得到填的理由
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("confirm.zig");

const State = struct {
    open: bool = false,
    removing_since: ?f64 = null,
    confirms: kit.Confirmer = .{},
    sign_out: ?kit.confirmer.Ticket = null,
    reject: ?kit.confirmer.Ticket = null,
    buf: [256]u8 = undefined,
    result: []const u8 = "还没有操作",

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.confirms.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const gpa = g.gpa();
    const now = g.input().time;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        if (g.button("删除项目", .{ .variant = .soft, .tone = .danger, .icon = &kit.lucide.trash_2 }).clicked) s.open = true;
        if (g.button("退出登录（Confirmer）", .{ .variant = .outline, .tone = .neutral, .icon = &kit.lucide.log_out }).clicked)
            s.sign_out = s.confirms.ask(gpa, .{ .title = "退出登录？", .description = "未保存的草稿会保留在这台设备上。", .confirm_text = "退出" });
        if (g.button("驳回（填理由）", .{ .variant = .outline, .tone = .danger, .icon = &kit.lucide.undo_2 }).clicked)
            s.reject = s.confirms.ask(gpa, .{ .title = "驳回“10 月差旅报销”？", .tone = .danger, .confirm_text = "驳回", .reason = .{
                .label = "驳回理由",
                .required = true,
                .description = "申请人会在通知里看到这段理由",
                .placeholder = "如：缺少 10 月 12 日的酒店发票",
                .max_length = 200,
            } });
    }
    // 命令式的确认弹在这里（一般放在外壳里，全应用一个）；答了就按票号取
    g.confirmHost(&s.confirms);
    if (s.sign_out) |t| if (s.confirms.take(gpa, t)) |a| {
        s.sign_out = null;
        s.result = if (a == .confirmed) "已退出登录" else "取消了退出";
    };
    if (s.reject) |t| if (s.confirms.take(gpa, t)) |a| {
        s.reject = null;
        s.result = switch (a) {
            .confirmed => |reason| std.mem.print(&s.buf, "已驳回：{s}", .{reason}) catch "已驳回",
            .cancelled => "取消了驳回",
        };
    };
    _ = g.small(s.result, .{ .tone = .muted });
    // 删除要等 1 秒（模拟接口）：这期间确认按钮加载中、关不掉，完成后关闭
    if (s.removing_since) |t| {
        if (now - t >= 1) {
            s.removing_since = null;
            s.open = false;
            s.result = "项目“官网改版”已删除";
        } else g.core.wakeAt(t + 1);
    }
    const d = g.alertDialog("删除项目“官网改版”？", &s.open, .{
        .description = "项目里的 48 个文件和全部评论会一起删除，无法恢复。",
        .tone = .danger,
        .confirm_text = "删除",
        .pending = s.removing_since != null,
    }) orelse return;
    defer d.end();
    if (d.confirmed) {
        // 先不关：等“接口”回来
        s.open = true;
        s.removing_since = now;
    }
}
