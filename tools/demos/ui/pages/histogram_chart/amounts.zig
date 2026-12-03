// 订单金额的分布：每档一根柱子，高度是落在这一档的订单数
const kit = @import("kit");
pub const source = @embedFile("amounts.zig");

// 大多数订单在 200～600 元，少数大单拉出长尾
const amounts = blk: {
    var out: [240]f64 = undefined;
    for (&out, 0..) |*v, i| {
        const u: f64 = @as(f64, @floatFromInt((i * 37) % 101)) / 101;
        const w: f64 = @as(f64, @floatFromInt((i * 53) % 97)) / 97;
        const big: f64 = if (i % 17 == 0) 900 else 0;
        v.* = @floor(380 + 140 * (u + w - 1) * 2 + big + 0.5);
    }
    break :blk out;
};

pub fn demo(g: *kit.Gui) void {
    _ = g.histogramChart("订单金额的分布", &amounts, .{}, .{ .unit = "单" });
}
