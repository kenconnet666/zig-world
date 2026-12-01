// 单独用会滚动的数字：金额、涨跌（按正负着色）、大整数、带前后缀的评分
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("numbers.zig");

const State = struct { balance: f64 = 12880.35, growth: f64 = 0.124, downloads: f64 = 9_007_199_254, rating: f64 = 4.6, rng: std.Random.DefaultPrng = .init(3) };

fn between(r: std.Random, lo: f64, hi: f64) f64 {
    return lo + r.float(f64) * (hi - lo);
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    {
        var d = g.descriptions(.{ .columns = 2 });
        defer d.end();
        {
            const v = d.item("余额", .{});
            defer v.end();
            _ = g.animatedNumber(s.balance, .{ .decimals = 2, .min_decimals = 2, .prefix = "¥" });
        }
        {
            const v = d.item("环比", .{});
            defer v.end();
            _ = g.animatedNumber(s.growth, .{ .percent = true, .decimals = 1, .trend = true });
        }
        {
            const v = d.item("累计下载", .{});
            defer v.end();
            _ = g.animatedNumber(s.downloads, .{});
        }
        const v = d.item("评分", .{});
        defer v.end();
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xxs } });
        defer row.end();
        g.icon(&kit.lucide.star, .{ .tone = .warning });
        _ = g.animatedNumber(s.rating, .{ .min_decimals = 1, .suffix = " / 5", .duration = .xl });
    }
    if (g.button("换一组数", .{ .size = .sm, .variant = .soft, .icon = &kit.lucide.refresh_cw }).clicked) {
        const r = s.rng.random();
        s.balance = @round((s.balance + between(r, -2000, 2000)) * 100) / 100;
        s.growth = between(r, -0.2, 0.3);
        s.downloads += @round(between(r, 1000, 50_000));
        s.rating = @round(between(r, 3, 5) * 10) / 10;
    }
}
