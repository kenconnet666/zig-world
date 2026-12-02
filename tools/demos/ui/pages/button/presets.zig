// 预设按钮：CloseButton（关闭提示卡片）、CopyButton（复制一段文字）
const kit = @import("kit");
pub const source = @embedFile("presets.zig");

const Invite = struct {
    now: f64 = 0,
    ready_at: f64 = 0,
    sequence: usize = 0,
    copies: usize = 0,
    g: *kit.Gui,

    pub fn read(job: *Invite, phase: kit.copy_button.Phase) !?[]const u8 {
        if (phase == .start) {
            job.ready_at = job.now + 0.8;
            job.sequence += 1;
        }
        if (job.now < job.ready_at) return null;
        return job.g.fmt("https://example.com/invite/{d}", .{job.sequence});
    }
};

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const dismissed = g.state(bool, g.core.scopeId(0), false);
    const api_key = "sk-live-3f9a7c21e8b44d0a";
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    if (dismissed.*) {
        _ = g.small("提示已关闭（刷新示例可以恢复）", .{ .tone = .muted });
    } else {
        const card = g.card(.{});
        defer card.end();
        const row = g.flex(.{ .layout = .{ .align_items = .start, .justify = .between, .gap = .sm } });
        defer row.end();
        {
            const text = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
            defer text.end();
            _ = g.strong("新版本已发布", .{});
            _ = g.text("右上角的 CloseButton 读屏念语言包里的“关闭”。", .{ .size = .sm, .tone = .muted });
        }
        if (g.closeButton(.{}).clicked) dismissed.* = true;
    }
    {
        const card = g.card(.{});
        defer card.end();
        const body = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer body.end();
        {
            const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
            defer row.end();
            g.icon(&L.key_round, .{ .tone = .muted });
            _ = g.code(api_key, .{});
            _ = g.copyButtonNamed(api_key, "复制 API 密钥", .{});
        }
        {
            const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
            defer row.end();
            g.icon(&L.link, .{ .tone = .muted });
            _ = g.text("邀请链接（点击时才生成）", .{ .size = .sm });
            const job = g.state(Invite, g.core.scopeId(0), .{ .g = g });
            job.now = g.input().time;
            const result = g.copyButtonWith(job, .{ .label = "复制邀请链接", .timeout = 3 });
            if (result.completed) |done| if (done == .copied) {
                job.copies += 1;
            };
            _ = g.small(g.fmt("已复制 {d} 次", .{job.copies}), .{ .tone = .muted });
        }
    }
}
