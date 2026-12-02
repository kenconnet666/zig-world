// 品牌配色：三个颜色输入共用品牌色板做预设，下面的卡片实时预览
const kit = @import("kit");
pub const source = @embedFile("brand.zig");

// 品牌色板：取色器里的预设
const palette = [_]u32{ 0x6E56CFFF, 0x3E63DDFF, 0x12A594FF, 0xE5484DFF, 0xF76B15FF, 0xFFC53DFF, 0x2F265FFF, 0xF4F0FEFF };

const State = struct { brand: u32 = 0x6E56CFFF, background: u32 = 0xF4F0FEFF, text: u32 = 0x2F265FFF };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const grid = g.grid(.{ .layout = .{ .gap = .md }, .raw = .{ .min_item_em = 10.0 * 16.0 / 15.0 } });
        defer grid.end();
        inline for (.{ .{ "品牌色", "brand" }, .{ "卡片底色", "background" }, .{ "文字色", "text" } }) |f| {
            const fl = g.field(f[0], .{});
            defer fl.end();
            _ = g.colorField(f[0], &@field(s, f[1]), .{ .presets = &palette });
        }
    }
    var card = g.card(.{ .padding = .none });
    defer card.end();
    const preview = g.flex(.{
        .layout = .{ .align_items = .center, .gap = .md, .padding = .{ .all = .lg } },
        .look = .{ .radius = .{ .all = .lg } },
        .raw = .{ .background_rgba = s.background, .foreground_rgba = s.text },
    });
    defer preview.end();
    {
        const badge = g.flex(.{
            .layout = .{ .align_items = .center, .justify = .center, .shrink = .off },
            .look = .{ .radius = .{ .all = .md } },
            .raw = .{ .width_px = 40, .height_px = 40, .font_px = 20, .background_rgba = s.brand, .foreground_rgba = 0xFFFFFFFF },
        });
        defer badge.end();
        g.icon(&kit.lucide.sparkles, .{});
    }
    const text = g.flex(.{ .layout = .{ .direction = .column } });
    defer text.end();
    _ = g.strong("小满商城 · 会员日", .{});
    _ = g.small("全场满 300 减 50，今晚 24:00 截止", .{});
}
