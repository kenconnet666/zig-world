// 预设按钮：CloseButton（关闭提示卡片）、CopyButton（复制一段文字）
const kit = @import("kit");
pub const source = @embedFile("presets.zig");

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
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
        defer row.end();
        g.icon(&L.key_round, .{ .tone = .muted });
        _ = g.text(api_key, .{ .text = .{ .family = .mono } });
        _ = g.copyButtonNamed(api_key, "复制 API 密钥", .{});
    }
}
