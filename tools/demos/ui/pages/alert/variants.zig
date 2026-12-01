// 三种样式；右侧放操作（a.action() 之后写），closable 有关闭按钮
const kit = @import("kit");
pub const source = @embedFile("variants.zig");

const State = struct { dismissed: bool = false, retry_since: ?f64 = null };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.input().time;
    if (s.retry_since) |t| {
        if (now - t >= 1.5) s.retry_since = null else g.core.wakeAt(t + 1.5);
    }
    const retrying = s.retry_since != null;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    g.alert(.{ .variant = .soft, .tone = .accent, .icon = &kit.lucide.sparkles, .title = "soft（默认）", .description = "浅色底，没有描边。" }).end();
    g.alert(.{ .variant = .surface, .tone = .accent, .title = "surface", .description = "浅色底加描边：放在白色卡片里也看得清边界。" }).end();
    g.alert(.{ .variant = .outline, .tone = .accent, .title = "outline", .description = "只有描边：信息不那么紧急时用。" }).end();
    {
        var a = g.alert(.{ .variant = .surface, .tone = .danger, .title = "保存失败", .loading = retrying, .description = "服务器暂时不可用。loading 时图标换成旋转指示。" });
        defer a.end();
        a.action();
        if (g.button("重试", .{ .size = .sm, .variant = .soft, .tone = .danger, .loading = retrying }).clicked) s.retry_since = now;
    }
    if (!s.dismissed) {
        const a = g.alert(.{ .tone = .info, .title = "可以关闭", .description = "写了 closable 就有关闭按钮。", .closable = true });
        defer a.end();
        if (a.closed) s.dismissed = true;
    }
}
