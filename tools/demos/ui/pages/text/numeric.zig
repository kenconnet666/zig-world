// 编号用等宽字体（mono），金额、计数用等宽数字（numeric）：上下对齐，变化时不跳动
const kit = @import("kit");
pub const source = @embedFile("numeric.zig");

const rows = [_][2][]const u8{
    .{ "PO-2026-0276", "1,117.48" },
    .{ "PO-2026-0233", "9.10" },
    .{ "PO-2026-02114", "211.06" },
};

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer col.end();
    for (rows, 0..) |r, k| {
        _ = g.core.key(k);
        const row = g.flex(.{ .layout = .{ .justify = .between, .gap = .xl } });
        defer row.end();
        _ = g.text(r[0], .{ .mono = true, .size = .sm });
        _ = g.text(g.core.fmt("{s} 万元", .{r[1]}), .{ .numeric = true });
    }
    _ = g.text("超时 11 天", .{ .numeric = true, .tone = .danger, .weight = .semibold });
}
