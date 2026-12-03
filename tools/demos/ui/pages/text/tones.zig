const kit = @import("kit");
pub const source = @embedFile("tones.zig");

const Line = struct { []const u8, kit.text.Tone };

fn card(g: *kit.Gui, title: []const u8, lines: []const Line) void {
    var c = g.card(.{});
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer col.end();
    _ = g.strong(title, .{});
    for (lines) |l| _ = g.text(l[0], .{ .size = .sm, .tone = l[1] });
}

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .md }, .raw = .{ .min_item_em = 16 } });
    defer grid.end();
    card(g, "部署完成", &.{ .{ "production · 3 分钟前 · 由 @lin 触发", .muted }, .{ "全部 128 项检查通过", .success } });
    card(g, "账单即将到期", &.{ .{ "还有 2 天自动续费 ¥299", .warning }, .{ "查看账单详情", .accent } });
    {
        var c = g.card(.{});
        defer c.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer col.end();
        _ = g.strong("同步失败", .{});
        _ = g.text("网络连接中断，已暂停上传", .{ .size = .sm, .tone = .danger });
        g.prose("恢复联网后会自动重试，不用重新选择文件。", .{ .size = .sm, .tone = .info });
    }
}
