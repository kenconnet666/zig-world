// 输入时是普通文字，失焦或回车时解析、夹到 min–max、对齐到 step；没在编辑时按格式显示
const kit = @import("kit");
pub const source = @embedFile("basic.zig");

const State = struct { quantity: ?f64 = 2, weight: ?f64 = 1.5, discount: ?f64 = 0.85, temperature: ?f64 = -4, rating: ?f64 = null };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 14 } });
    defer grid.end();
    {
        const f = g.field("数量", .{ .description = "1–99，↑ ↓ 加减 1，Page Up / Down 加减 10" });
        defer f.end();
        _ = g.numberField("数量", &s.quantity, .{ .min = 1, .max = 99 });
    }
    {
        const f = g.field("重量", .{ .description = "步长 0.1，提交时对齐，没有浮点误差" });
        defer f.end();
        _ = g.numberField("重量", &s.weight, .{ .min = 0, .step = 0.1, .unit = " kg" });
    }
    {
        const f = g.field("折扣", .{ .description = "存 0–1 的小数，显示成百分比" });
        defer f.end();
        _ = g.numberField("折扣", &s.discount, .{ .min = 0, .max = 1, .step = 0.05, .percent = true });
    }
    {
        const f = g.field("室外温度", .{ .description = "可以是负数，Home / End 到两端" });
        defer f.end();
        _ = g.numberField("室外温度", &s.temperature, .{ .min = -40, .max = 60, .unit = "°C" });
    }
    const f = g.field("评分", .{ .description = "空着时为 null，按 ↑ 从 min 开始" });
    defer f.end();
    _ = g.numberField("评分", &s.rating, .{ .min = 1, .max = 5, .placeholder = "1–5" });
}
