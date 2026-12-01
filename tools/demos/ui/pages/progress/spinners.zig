// 旋转指示：跟随文字的大小和颜色；单独出现、旁边没有文字时写 label（role status，读屏会念出来）
const kit = @import("kit");
pub const source = @embedFile("spinners.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .lg, .wrap = .on } });
        defer row.end();
        inline for (.{ .xs, .sm, .md, .lg, .xl }) |s| g.spinner(.{ .size = s });
        {
            const t = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs }, .look = .{ .foreground = .accent_text } });
            defer t.end();
            g.spinner(.{});
            _ = g.text("跟随文字颜色", .{});
        }
        const t = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs }, .look = .{ .foreground = .success_text }, .text = .{ .size = .sm } });
        defer t.end();
        g.spinner(.{});
        _ = g.text("同步中", .{});
    }
    var card = g.card(.{});
    defer card.end();
    const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .md } });
    defer row.end();
    {
        const l = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
        defer l.end();
        g.spinner(.{ .label = "正在生成报表" });
        _ = g.small("正在生成报表，大约需要 30 秒", .{ .tone = .muted });
    }
    _ = g.button("取消", .{ .size = .sm, .variant = .ghost });
}
