// 环形进度与目标：仪表盘里的完成率，目标线标出要达到的位置
const kit = @import("kit");
pub const source = @embedFile("rings.zig");

const Plant = struct { name: []const u8, done: f32, target: f32, tone: kit.progress.Tone };
const plants = [_]Plant{
    .{ .name = "一车间", .done = 86, .target = 80, .tone = .success },
    .{ .name = "二车间", .done = 64, .target = 80, .tone = .warning },
    .{ .name = "三车间", .done = 38, .target = 75, .tone = .danger },
};

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const grid = g.grid(.{ .layout = .{ .min_item = .item_sm, .gap = .md, .balanced = .on } });
        defer grid.end();
        for (plants, 0..) |p, i| {
            _ = g.core.key(@as(u64, i));
            var card = g.card(.{});
            defer card.end();
            const c = g.flex(.{ .layout = .{ .direction = .column, .align_items = .center, .gap = .xs } });
            defer c.end();
            _ = g.progress(.{ .shape = .circle, .size = .lg, .value = p.done, .target = p.target, .tone = p.tone, .label = g.core.fmt("{s} 产量完成率", .{p.name}) });
            _ = g.small(g.core.fmt("目标 {d}%", .{p.target}), .{ .tone = .muted });
        }
    }
    {
        const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
        defer c.end();
        _ = g.progress(.{ .value = 6.4, .max = 10, .target = 8, .label = "年度产量（万件）", .value_label = "6.4 / 10" });
        _ = g.progress(.{ .value = 92, .target = 85, .tone = .success, .label = "交付准时率" });
    }
    const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md } });
    defer row.end();
    _ = g.progress(.{ .shape = .circle, .size = .sm, .a11y = .{ .label = "正在同步" } });
    _ = g.text("不确定进度：弧线一直转", .{ .size = .sm, .tone = .muted });
    _ = g.progress(.{ .shape = .circle, .value = 100, .size = .sm, .tone = .success, .a11y = .{ .label = "已完成" } });
}
