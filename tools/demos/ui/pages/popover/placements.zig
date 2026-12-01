// 三行三列围着中间：每条边三个对齐方式，都带箭头
const kit = @import("kit");
pub const source = @embedFile("placements.zig");

const P = kit.tooltip.Placement;
const rows = [_][5]?P{
    .{ null, .top_start, .top, .top_end, null },
    .{ .left_start, null, null, null, .right_start },
    .{ .left, null, null, null, .right },
    .{ .left_end, null, null, null, .right_end },
    .{ null, .bottom_start, .bottom, .bottom_end, null },
};

/// 按钮上的名字写成对面的样子（top-start）
fn dashed(g: *kit.Gui, p: P) []const u8 {
    const name = @tagName(p);
    const out = g.core.arena().dupe(u8, name) catch return name;
    for (out) |*c| if (c.* == '_') {
        c.* = '-';
    };
    return out;
}

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .columns = .of(5), .tracks = .auto, .gap = .sm, .justify = .center } });
    defer grid.end();
    for (rows, 0..) |row, ri| for (row, 0..) |cell, ci| {
        _ = g.key(ri * 5 + ci);
        if (cell) |p| {
            const name = dashed(g, p);
            const r = g.button(name, .{ .size = .sm, .variant = .outline, .tone = .neutral });
            g.tooltip(r, g.core.fmt("placement=\"{s}\"", .{name}), .{ .placement = p, .arrow = true });
        } else _ = g.flex(.{}).end();
    };
}
