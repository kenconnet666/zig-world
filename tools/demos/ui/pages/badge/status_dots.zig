// 状态色点：六种色调、两种大小；点本身就是信息时写 label（读屏念），否则只是装饰
const kit = @import("kit");
pub const source = @embedFile("status_dots.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .lg, .wrap = .on, .align_items = .center } });
        defer row.end();
        inline for (.{ .accent, .info, .success, .warning, .danger, .neutral }) |t| {
            const it = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs } });
            defer it.end();
            g.statusDot(.{ .tone = t });
            _ = g.small(@tagName(t), .{});
        }
    }
    const row = g.flex(.{ .layout = .{ .gap = .lg, .align_items = .center } });
    defer row.end();
    {
        const it = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs } });
        defer it.end();
        g.statusDot(.{ .size = .md, .color = 0x8e4ec6ff });
        _ = g.small("size = .md，任意颜色（图例）", .{});
    }
    const it = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs } });
    defer it.end();
    g.statusDot(.{ .tone = .danger, .label = "未读" });
    _ = g.small("写了 label：读屏念“未读”", .{});
}
