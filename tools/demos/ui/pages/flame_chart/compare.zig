// 按类别、和上一帧对比：段写 category（脚本、物理、渲染）时同类同色，图例列出各类（点一项藏起那一类）；compare 给上一帧的段，
// 慢了一成以上的描危险色边、快了的描成功色边，悬停看比上一帧多了多少。图能聚焦：+ / − 缩放、← / → 平移、0 复原
const kit = @import("kit");
pub const source = @embedFile("compare.zig");

const FC = kit.flame_chart;

const now = [_]FC.Span{
    .{ .name = "Frame", .start = 0, .duration = 15.8, .category = "帧" },
    .{ .name = "Scripts", .start = 0.2, .duration = 3.1, .depth = 1, .category = "脚本" },
    .{ .name = "Physics", .start = 3.4, .duration = 4.6, .depth = 1, .category = "物理" },
    .{ .name = "Broadphase", .start = 3.5, .duration = 1.2, .depth = 2, .category = "物理" },
    .{ .name = "Solver", .start = 4.8, .duration = 3.0, .depth = 2, .category = "物理" },
    .{ .name = "Render", .start = 8.2, .duration = 7.4, .depth = 1, .category = "渲染" },
    .{ .name = "Culling", .start = 8.3, .duration = 1.1, .depth = 2, .category = "渲染" },
    .{ .name = "Draw lists", .start = 9.5, .duration = 5.9, .depth = 2, .category = "渲染" },
};

/// 上一帧：物理的求解快，录制绘制列表也快
const before = [_]FC.Span{
    .{ .name = "Frame", .start = 0, .duration = 13.1 },
    .{ .name = "Scripts", .start = 0.2, .duration = 3.0, .depth = 1 },
    .{ .name = "Physics", .start = 3.3, .duration = 3.2, .depth = 1 },
    .{ .name = "Broadphase", .start = 3.4, .duration = 1.2, .depth = 2 },
    .{ .name = "Solver", .start = 4.7, .duration = 1.7, .depth = 2 },
    .{ .name = "Render", .start = 6.6, .duration = 6.3, .depth = 1 },
    .{ .name = "Culling", .start = 6.7, .duration = 1.3, .depth = 2 },
    .{ .name = "Draw lists", .start = 8.1, .duration = 4.6, .depth = 2 },
};

pub fn demo(g: *kit.Gui) void {
    _ = g.flameChart("第 2048 帧（对比第 2047 帧）", &.{"CPU 主线程"}, &now, .{ .budget = 16.67, .compare = &before });
}
