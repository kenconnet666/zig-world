// 竖排的均衡器：orientation = .vertical，↑ 增大、↓ 减小；预设一换，七个频段一起改
const kit = @import("kit");
pub const source = @embedFile("equalizer.zig");

const bands = [_][]const u8{ "60", "150", "400", "1k", "2.4k", "6k", "15k" };
const Preset = enum { flat, bass, vocal, bright };
const presets = std.enums.EnumArray(Preset, [7]f32).init(.{
    .flat = .{ 0, 0, 0, 0, 0, 0, 0 },
    .bass = .{ 8, 6, 3, 0, -1, -2, -2 },
    .vocal = .{ -2, -1, 2, 5, 4, 1, 0 },
    .bright = .{ -1, -1, 0, 1, 3, 6, 8 },
});
const std = @import("std");

const State = struct { preset: Preset = .bass, gains: [7]f32 = presets.get(.bass) };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        var grp = g.toggleGroup("预设", .{ .required = true, .size = .sm });
        defer grp.end();
        inline for (.{ .{ Preset.flat, "平直" }, .{ Preset.bass, "低音" }, .{ Preset.vocal, "人声" }, .{ Preset.bright, "明亮" } }) |p| {
            if (grp.option(p[1], &s.preset, p[0], .{})) s.gains = presets.get(p[0]);
        }
    }
    const row = g.flex(.{ .layout = .{ .justify = .between, .gap = .sm } });
    defer row.end();
    for (bands, 0..) |band, i| {
        _ = g.key(i);
        const c = g.flex(.{ .layout = .{ .direction = .column, .align_items = .center, .gap = .xs } });
        defer c.end();
        const v = s.gains[i];
        _ = g.slider(g.fmt("{s} Hz", .{band}), &s.gains[i], .{ .orientation = .vertical, .min = -12, .max = 12, .size = .sm, .value_text = g.fmt("{s}{d} dB", .{ if (v > 0) "+" else "", v }) });
        _ = g.small(band, .{ .tone = .muted });
    }
}
