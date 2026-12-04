// 装饰效果：三张特性卡片是 spotlight（指针划过，一团光跟着、靠近边框处点亮边框），团队版 tilt（悬停放大、高光跟着指针），
// 企业版 beam（一段光沿边框转圈）
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("effects.zig");

const L = kit.lucide;
const features = [_]struct { *const ui.Vector, []const u8, []const u8 }{
    .{ &L.rocket, "开箱即用", "一行 createUi 配好主题、语言与路由。" },
    .{ &L.gauge, "性能优先", "虚拟滚动、按需绘制，大表格也流畅。" },
    .{ &L.layers, "可组合", "每个内部节点都开放部件属性。" },
};

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const grid = g.grid(.{ .layout = .{ .min_item = .item_sm, .gap = .sm } });
        defer grid.end();
        for (features, 0..) |f, i| {
            _ = g.core.key(@as(u64, i));
            var c = g.card(.{ .padding = .md, .effect = .spotlight });
            defer c.end();
            const inner = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
            defer inner.end();
            g.icon(f[0], .{ .tone = .accent, .raw = .{ .font_px = 20 } });
            _ = g.strong(f[1], .{});
            g.prose(f[2], .{ .size = .sm, .tone = .muted });
        }
    }
    const grid = g.grid(.{ .layout = .{ .gap = .md }, .raw = .{ .min_item_em = 12 * 16.0 / 14.0 } });
    defer grid.end();
    {
        var c = g.card(.{ .variant = .elevated, .title = "团队版", .effect = .tilt });
        defer c.end();
        _ = g.text("¥99", .{ .weight = .semibold, .raw = .{ .font_px = 28 } });
        g.prose("每人每月；指针放上来，卡片稍稍浮起、高光跟着指针", .{ .size = .sm, .tone = .muted });
        const f = c.footer(.{});
        defer f.end();
        _ = g.button("试用", .{ .variant = .soft });
    }
    var c = g.card(.{ .title = "企业版", .extra = true, .effect = .beam });
    defer c.end();
    {
        const x = c.extra();
        defer x.end();
        _ = g.badge("推荐", .{ .tone = .accent });
    }
    _ = g.text("¥299", .{ .weight = .semibold, .raw = .{ .font_px = 28 } });
    g.prose("每人每月；流光沿边框转圈，突出推荐的方案", .{ .size = .sm, .tone = .muted });
    const f = c.footer(.{});
    defer f.end();
    _ = g.button("联系销售", .{});
}
