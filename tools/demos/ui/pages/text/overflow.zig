// 截断与换行：多行截断和 pretty / balance 管的是一段文字（g.text）
const kit = @import("kit");
pub const source = @embedFile("overflow.zig");

const long = "组件库按源码使用时，改了组件立刻热重载；发布的包是编译好的动态库与接口声明，使用方不需要任何额外配置就能按需引入，样式在用到时由配方生成，增量编译把组件库整个缓存。";

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .md, .balanced = .on }, .raw = .{ .min_item_em = 18 } });
    defer grid.end();
    inline for (.{ "truncate：单行省略", "line_clamp = 2：最多两行", "wrap = .pretty：最后一行不只剩一个字", "wrap = .balance：各行长度均衡" }, 0..) |caption, k| {
        var c = g.card(.{});
        defer c.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer col.end();
        _ = g.small(caption, .{ .tone = .muted });
        switch (k) {
            0 => {
                _ = g.strong("zig-world / src / kit / data / virtual_list.zig", .{ .truncate = true });
                _ = g.text(long, .{ .truncate = true, .tone = .muted });
            },
            1 => _ = g.text(long, .{ .line_clamp = 2 }),
            2 => _ = g.text("验收完成后 10 个工作日内付款；逾期按日万分之五计收违约金，由采购部统一结算。", .{ .wrap = .pretty }),
            else => _ = g.text("用即时模式写界面，组件的状态就是普通的变量", .{ .wrap = .balance, .size = .lg, .weight = .semibold, .@"align" = .center }),
        }
    }
}
