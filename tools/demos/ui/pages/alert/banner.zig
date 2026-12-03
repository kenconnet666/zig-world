// 页面顶部的横幅：维护公告（实底、最醒目）、试用到期（可关闭，关掉后记住）、只读模式
const kit = @import("kit");
pub const source = @embedFile("banner.zig");

const L = kit.lucide;
const State = struct { trial_closed: bool = false, maintenance_closed: bool = false };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{ .padding = .none });
    defer card.end();
    if (!s.maintenance_closed) {
        var b = g.banner("今晚 22:00–23:00 暂停服务，请提前保存草稿", .{ .variant = .solid, .tone = .warning, .icon = &L.wrench, .title = "系统维护", .closable = true });
        defer b.end();
        if (b.closed) s.maintenance_closed = true;
        b.action();
        // 实底上的链接跟着横幅的文字色，对比度才够
        _ = g.link("查看公告", .{ .tone = .inherit, .underline = .always });
    }
    if (!s.trial_closed) {
        var b = g.banner("试用还剩 3 天，到期后项目将变为只读", .{ .tone = .accent, .closable = true });
        defer b.end();
        if (b.closed) s.trial_closed = true;
        b.action();
        _ = g.button("升级到正式版", .{ .size = .xs, .variant = .solid });
    }
    g.banner("当前项目已归档，只能查看", .{ .tone = .neutral, .icon = &L.lock, .size = .sm }).end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs }, .raw = .{ .padding_px = .{ 16, 20, 16, 20 } } });
    defer col.end();
    _ = g.text("项目台账", .{ .weight = .semibold });
    _ = g.small("横幅占满宽度、一行说完，放在页面最上方；关掉的写进本地存储，下次不再出现。", .{ .tone = .muted });
    if (s.trial_closed or s.maintenance_closed) {
        if (g.button("重新显示关掉的横幅", .{ .size = .sm, .variant = .ghost }).clicked) s.* = .{};
    }
}
