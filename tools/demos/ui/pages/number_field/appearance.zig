// 外观同 TextField：variant、size、radius；可清空、不要加减按钮、只读、不可用、出错
const kit = @import("kit");
pub const source = @embedFile("appearance.zig");

const sizes = [_]kit.number_field.Size{ .sm, .md, .lg };
const State = struct { value: ?f64 = 12 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 13 } });
    defer grid.end();
    inline for (.{ kit.number_field.Variant.surface, kit.number_field.Variant.soft }) |variant| {
        inline for (sizes) |size| {
            const name = @tagName(variant) ++ " · " ++ @tagName(size);
            const f = g.field(name, .{});
            defer f.end();
            _ = g.numberField(name, &s.value, .{ .variant = variant, .size = size });
        }
    }
    {
        const f = g.field("胶囊形", .{});
        defer f.end();
        _ = g.numberField("胶囊形", &s.value, .{ .radius = .full });
    }
    {
        const f = g.field("可清空", .{ .description = "clearable：选填的数量，清空后值是 null" });
        defer f.end();
        _ = g.numberField("可清空", &s.value, .{ .clearable = true });
    }
    {
        const f = g.field("不要加减按钮", .{ .description = "stepper = false，方向键照常可用" });
        defer f.end();
        _ = g.numberField("不要加减按钮", &s.value, .{ .stepper = false });
    }
    {
        const f = g.field("只读", .{});
        defer f.end();
        _ = g.numberField("只读", &s.value, .{ .readonly = true });
    }
    {
        const f = g.field("不可用", .{});
        defer f.end();
        _ = g.numberField("不可用", &s.value, .{ .disabled = true });
    }
    const f = g.field("出错", .{ .err = "库存只剩 10 件" });
    defer f.end();
    _ = g.numberField("出错", &s.value, .{ .max = 10 });
}
