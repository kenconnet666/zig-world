const kit = @import("kit");
pub const source = @embedFile("palette.zig");

const weeks = [_][]const u8{ "第 1 周", "第 2 周", "第 3 周", "第 4 周", "第 5 周", "第 6 周", "第 7 周", "第 8 周", "第 9 周", "第 10 周" };

/// 各端的周活跃：第 i 周按一个简单的式子算（同对面的示例数据）
fn series(comptime f: fn (f64) f64) [10]?f64 {
    var out: [10]?f64 = undefined;
    for (&out, 0..) |*v, i| v.* = f(@floatFromInt(i));
    return out;
}
const web = series(struct {
    fn f(i: f64) f64 {
        return 40 + i * 6 + @mod(i, 3) * 4;
    }
}.f);
const ios = series(struct {
    fn f(i: f64) f64 {
        return 30 + i * 4 + @mod(i, 2) * 6;
    }
}.f);
const android = series(struct {
    fn f(i: f64) f64 {
        return 35 + i * 5 - @mod(i, 4) * 3;
    }
}.f);
const mini = series(struct {
    fn f(i: f64) f64 {
        return 10 + i * 7;
    }
}.f);
const desktop = series(struct {
    fn f(i: f64) f64 {
        return 20 + i * 2;
    }
}.f);

pub fn demo(g: *kit.Gui) void {
    _ = g.lineChart("各端周活跃用户", &weeks, &.{
        .{ .label = "网页", .values = &web },
        .{ .label = "iOS", .values = &ios },
        .{ .label = "Android", .values = &android },
        .{ .label = "小程序", .values = &mini },
        .{ .label = "桌面端", .values = &desktop },
    }, .{ .unit = "千人", .curve = .monotone });
}
