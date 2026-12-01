// 操作后才出现的提示用 live = .polite；进行中时图标换成转圈；size 是字号档位
const kit = @import("kit");
pub const source = @embedFile("status.zig");

const State = struct { checking_since: ?f64 = null, checked: bool = false };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.input().time;
    // 检查要 1.5 秒（模拟）
    if (s.checking_since) |t| {
        if (now - t >= 1.5) {
            s.checking_since = null;
            s.checked = true;
        } else g.core.wakeAt(t + 1.5);
    }
    const checking = s.checking_since != null;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .align_items = .start } });
        defer c.end();
        if (g.button("检查更新", .{ .variant = .outline, .tone = .neutral, .icon = &kit.lucide.refresh_cw, .loading = checking }).clicked) s.checking_since = now;
        if (checking or s.checked) g.alert(.{
            .live = .polite,
            .loading = checking,
            .tone = if (checking) .info else .success,
            .title = if (checking) "正在检查更新…" else "已是最新版本",
            .description = if (checking) "连接更新服务器" else "当前版本 2.4.0，发布于 10 月 18 日。",
        }).end();
    }
    const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer c.end();
    g.alert(.{ .size = .sm, .tone = .warning, .title = "size=\"sm\"", .description = "侧栏、表单字段旁的紧凑提示。" }).end();
    g.alert(.{ .size = .lg, .tone = .accent, .title = "size=\"lg\"", .description = "页面顶部的重要公告。" }).end();
}
