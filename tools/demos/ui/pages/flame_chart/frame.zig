// 一帧的计时：主线程更新与录制命令、渲染线程提交、GPU 各个通道；预算 16.67 ms；点一段在下面显示它
const kit = @import("kit");
pub const source = @embedFile("frame.zig");

const FC = kit.flame_chart;

const spans = [_]FC.Span{
    .{ .name = "Frame", .start = 0, .duration = 14.6 },
    .{ .name = "Input", .start = 0.1, .duration = 0.4, .depth = 1 },
    .{ .name = "Update", .start = 0.6, .duration = 5.2, .depth = 1 },
    .{ .name = "Physics", .start = 0.7, .duration = 2.9, .depth = 2 },
    .{ .name = "Navigation", .start = 3.7, .duration = 1.1, .depth = 2 },
    .{ .name = "Animation", .start = 4.9, .duration = 0.8, .depth = 2 },
    .{ .name = "UI", .start = 6.0, .duration = 2.1, .depth = 1 },
    .{ .name = "Layout", .start = 6.1, .duration = 0.9, .depth = 2 },
    .{ .name = "Paint", .start = 7.1, .duration = 0.9, .depth = 2 },
    .{ .name = "Record", .start = 8.3, .duration = 5.9, .depth = 1 },
    .{ .name = "Culling", .start = 8.4, .duration = 1.6, .depth = 2 },
    .{ .name = "Draw lists", .start = 10.1, .duration = 3.9, .depth = 2 },
    .{ .name = "Submit", .lane = 1, .start = 14.2, .duration = 0.8 },
    .{ .name = "Present", .lane = 1, .start = 15.1, .duration = 0.4 },
    .{ .name = "Shadow", .lane = 2, .start = 2.0, .duration = 2.6 },
    .{ .name = "GBuffer", .lane = 2, .start = 4.7, .duration = 4.1 },
    .{ .name = "Lighting", .lane = 2, .start = 8.9, .duration = 3.2 },
    .{ .name = "Post", .lane = 2, .start = 12.2, .duration = 1.9 },
    .{ .name = "Bloom", .lane = 2, .start = 12.3, .duration = 0.9, .depth = 1 },
    .{ .name = "Tonemap", .lane = 2, .start = 13.3, .duration = 0.5, .depth = 1 },
    .{ .name = "UI", .lane = 2, .start = 14.2, .duration = 0.7 },
};

pub fn demo(g: *kit.Gui) void {
    const picked = g.state(?usize, g.core.scopeId(0), null);
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    const r = g.flameChart("第 1024 帧", &.{ "CPU 主线程", "渲染线程", "GPU" }, &spans, .{ .budget = 16.67 });
    if (r.clicked) |i| picked.* = i;
    _ = g.small(if (picked.*) |i| g.fmt("选中：{s}，{d:.1} ms（自身 {d:.1} ms）", .{ spans[i].name, spans[i].duration, FC.selfTime(&spans, i) }) else "点一段看它的耗时", .{ .tone = .muted });
}
