// 三档内边距的卡片一起加载：正文换成骨架，页头照常
const kit = @import("kit");
pub const source = @embedFile("loading.zig");

const State = struct { loading: bool = true };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    _ = g.switch_("加载中", &s.loading, .{});
    const grid = g.grid(.{ .layout = .{ .gap = .md, .balanced = .on }, .raw = .{ .min_item_em = 11 } });
    defer grid.end();
    inline for (.{ .sm, .md, .lg }, 0..) |p, i| {
        _ = g.core.key(@as(u64, i));
        var c = g.card(.{ .padding = p, .loading = s.loading });
        defer c.end();
        {
            const h = c.header(.{});
            defer h.end();
            _ = g.heading(3, "padding = ." ++ @tagName(p), .{ .size = .sm });
        }
        const b = c.body(.{});
        defer b.end();
        g.prose("正文加载中换成几行扫光的骨架，页头照常显示，卡片带 a11y.busy。", .{ .size = .sm });
        _ = g.small("很快完成的加载不出现骨架", .{ .tone = .muted });
    }
}
