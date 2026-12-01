// 单位与缩放：值以元保存，输入框里按万元显示与输入（scale）；单位文字用 suffix / prefix 放在输入框里
const kit = @import("kit");
pub const source = @embedFile("units.zig");

const State = struct { budget: ?f64 = 155353.2, freight: ?f64 = 12.5, stores: ?f64 = 40 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const a = g.core.arena();
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 16 } });
    defer grid.end();
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        {
            const f = g.field("年度预算", .{ .description = "值是元，按万元输入；步长 100 元" });
            defer f.end();
            _ = g.numberField("年度预算", &s.budget, .{ .scale = 10_000, .decimals = 2, .step = 100, .min = 0, .prefix = "¥", .suffix = "万元" });
        }
        _ = g.text(if (s.budget) |b| g.fmt("保存的值：{d} 元", .{b}) else "保存的值：null", .{ .size = .sm, .tone = .muted });
    }
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        {
            const f = g.field("运费目标", .{});
            defer f.end();
            _ = g.numberField("运费目标", &s.freight, .{ .step = 0.01, .min = 0, .min_decimals = 2, .suffix = "元/单", .stepper = false });
        }
        _ = g.text(if (s.freight) |v| g.fmt("每千单：{s}", .{kit.number_field.display(a, v * 1000, .{ .unit = "元" })}) else "每千单：—", .{ .size = .sm, .tone = .muted });
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const f = g.field("门店数量", .{});
        defer f.end();
        _ = g.numberField("门店数量", &s.stores, .{ .min = 0, .suffix = "家" });
    }
    _ = g.text("只读时不显示加减按钮：", .{ .size = .sm, .tone = .muted });
    _ = g.numberField("门店数量（只读）", &s.stores, .{ .suffix = "家", .readonly = true });
}
