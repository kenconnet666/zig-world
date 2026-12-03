// 开关：立即生效的设置；每行标题、说明在左，开关在右。暗色模式的轨道里放图标；云端同步要等接口（这里用 1.2 秒模拟）
const kit = @import("kit");
pub const source = @embedFile("settings.zig");

const State = struct {
    notify: bool = true,
    digest: bool = false,
    dark: bool = true,
    sync: bool = false,
    /// 云端同步切换中：接口回来的时刻和要写回的值
    sync_done_at: ?f64 = null,
    sync_next: bool = false,
};

fn row(g: *kit.Gui, title: []const u8, description: []const u8, on: *bool, o: kit.choice.Props) bool {
    const r = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .lg } });
    defer r.end();
    {
        const t = g.flex(.{ .grow = true, .layout = .{ .direction = .column } });
        defer t.end();
        _ = g.text(title, .{ .weight = .medium });
        _ = g.small(description, .{ .tone = .muted });
    }
    // 读屏名称是标题（开关自己不显示文字）
    var opts = o;
    opts.a11y.label = title;
    return g.switch_("", on, opts).changed;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.input().time;
    // 接口回来了：写回值、结束切换中
    if (s.sync_done_at) |at| {
        if (now >= at) {
            s.sync = s.sync_next;
            s.sync_done_at = null;
        } else g.core.wakeAt(at);
    }
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    _ = row(g, "接收通知", "订单状态变化时推送", &s.notify, .{});
    _ = g.separator(.{});
    _ = row(g, "每周摘要", "每周一早上发送上周数据", &s.digest, .{ .disabled = !s.notify });
    _ = g.separator(.{});
    _ = row(g, "暗色模式", "轨道里可以放图标或文字", &s.dark, .{ .checked_icon = &kit.lucide.moon, .unchecked_icon = &kit.lucide.sun });
    _ = g.separator(.{});
    // 切换要等接口：开关绑一份副本，切了就发请求、loading 时滑块里转圈、点击无效，接口回来再写回
    const syncing = s.sync_done_at != null;
    var shown = s.sync;
    if (row(g, "云端同步", if (syncing) "正在保存…" else "在所有设备上保持一致", &shown, .{ .tone = .success, .loading = syncing })) {
        s.sync_next = shown;
        s.sync_done_at = now + 1.2;
        g.core.wakeAt(now + 1.2);
    }
}
