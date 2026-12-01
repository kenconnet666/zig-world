// 套餐用量：用量是量出来的数（量表），越接近上限越醒目——八成以内正常，到上限为止警告，超出为危险
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("bars.zig");

const Quota = struct { name: []const u8, used: f32, total: f32, unit: []const u8, shown: []const u8 };
const quotas = [_]Quota{
    .{ .name = "存储空间", .used = 38.6, .total = 50, .unit = "GB", .shown = "38.6 / 50 GB" },
    .{ .name = "本月流量", .used = 912, .total = 1000, .unit = "GB", .shown = "912 / 1,000 GB" },
    .{ .name = "团队成员", .used = 7, .total = 20, .unit = "人", .shown = "7 / 20 人" },
    .{ .name = "API 调用", .used = 120_000, .total = 100_000, .unit = "次", .shown = "120,000 / 100,000 次" },
};

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    _ = g.strong("套餐用量", .{});
    for (quotas, 0..) |q, i| {
        _ = g.core.key(@as(u64, i));
        const bands: []const kit.progress.Band = &.{ .{ .to = q.total * 0.8, .tone = .accent }, .{ .to = q.total, .tone = .warning }, .{ .to = std.math.inf(f32), .tone = .danger } };
        _ = g.progress(.{
            .value = q.used,
            .max = q.total,
            .bands = g.core.arena().dupe(kit.progress.Band, bands) catch @panic("OOM"),
            .label = q.name,
            .value_label = q.shown,
            .value_text = g.core.fmt("{d} / {d} {s}", .{ q.used, q.total, q.unit }),
            .parts = &.{ .value_label = .{ .look = .{ .foreground = if (q.used > q.total) .danger_text else .text_muted } } },
        });
    }
    _ = g.progress(.{ .value = 64, .label = "资料完善度" });
    // 只要标签、不要右侧的数值：show_value_label = false
    _ = g.progress(.{ .value = 3, .max = 5, .label = "新手任务", .show_value_label = false, .tone = .success });
}
