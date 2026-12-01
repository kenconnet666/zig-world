// 页头结束边的操作：extra 和标题排在一行，放不下时换行
const kit = @import("kit");
pub const source = @embedFile("extra.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var c = g.card(.{ .variant = .outline, .padding = .md, .title = "超时最久的项目", .extra = true });
        defer c.end();
        {
            const x = c.extra();
            defer x.end();
            const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xxs } });
            defer row.end();
            _ = g.link("全部超时", .{});
            g.icon(&kit.lucide.arrow_up_right, .{ .tone = .accent });
        }
        _ = g.small("PO-2026-0276 线缆收纳夹改版 · 超时 15 天", .{ .tone = .muted });
    }
    var c = g.card(.{ .variant = .outline, .padding = .md, .title = "结项材料", .extra = true });
    defer c.end();
    {
        const x = c.extra();
        defer x.end();
        _ = g.badge("缺 2 项", .{ .tone = .warning });
    }
    _ = g.small("验收报告、财务复核意见、合同签订记录，缺一不能结项", .{ .tone = .muted });
}
