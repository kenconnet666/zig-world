// 相对的输入：+=、-=、*=、/= 按当前值算，再夹到范围、对齐步长
const kit = @import("kit");
pub const source = @embedFile("relative.zig");

const State = struct { price: ?f64 = 120 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    const f = g.field("单价", .{ .description = "输入 *=1.1 涨一成，-=20 降 20" });
    defer f.end();
    _ = g.numberField("单价", &s.price, .{ .min = 0, .step = 0.01, .suffix = "元" });
}
