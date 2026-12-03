// 正文里的列表：无序（圆点）、有序（编号，start 是第一个编号）、嵌套
const kit = @import("kit");
pub const source = @embedFile("lists.zig");

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 16.0 * 16.0 / 15.0 } });
    defer grid.end();
    {
        var l = g.list(.{});
        defer l.end();
        l.text("支持亮色、暗色与纸张主题");
        {
            const it = l.item(.{});
            defer it.end();
            g.prose("组件按需引入，打包时只带用到的", .{});
            var sub = g.list(.{});
            defer sub.end();
            sub.text("图标单个引入");
            sub.text("图表、三维在单独的包");
        }
        l.text("键盘、读屏都可用");
    }
    {
        var ol = g.orderedList(.{});
        defer ol.end();
        ol.text("克隆仓库到 `C:\\code\\zig-world`");
        ol.text("装好 `zig 0.17.1`");
        ol.text("**zig build test** 跑一遍全部测试");
    }
    {
        var ol = g.orderedList(.{ .start = 4, .gap = .sm });
        defer ol.end();
        ol.text("写第一个页面（接着上一列，从 4 开始）");
        ol.text("开热重载跑演示，改代码立即看到效果");
    }
}
