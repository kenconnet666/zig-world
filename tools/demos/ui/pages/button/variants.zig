const kit = @import("kit");
pub const source = @embedFile("variants.zig");

const variants = .{
    .{ .solid, "主要操作，每组最多一个" },
    .{ .soft, "需要突出的次要操作" },
    .{ .surface, "表单、设置页里的次要操作" },
    .{ .outline, "次要操作" },
    .{ .ghost, "工具栏、行内操作" },
    .{ .link, "句子中间的操作" },
};

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .min_item = .item_sm, .gap = .lg } });
    defer grid.end();
    inline for (variants) |v| {
        const cell = g.flex(.{ .layout = .{ .direction = .column, .align_items = .start, .gap = .xs } });
        defer cell.end();
        _ = g.button(@tagName(v[0]), .{ .variant = v[0] });
        _ = g.small(v[1], .{ .tone = .muted });
    }
}
