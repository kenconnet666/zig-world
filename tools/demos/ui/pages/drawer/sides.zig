// 四个方向与宽度档位：左右两侧按档位定宽，上下两侧的高度随内容
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("sides.zig");

const L = kit.lucide;
const Side = kit.drawer.Side;
const Size = kit.drawer.Size;
const sides = [_]struct { Side, *const ui.Vector, []const u8 }{
    .{ .start, &L.arrow_right, "起始边" },
    .{ .end, &L.arrow_left, "结束边" },
    .{ .top, &L.arrow_down, "顶部" },
    .{ .bottom, &L.arrow_up, "底部" },
};
const sizes = [_]struct { Size, []const u8 }{ .{ .xs, "xs · 30rem" }, .{ .sm, "sm · 40rem" }, .{ .md, "md · 48rem" }, .{ .lg, "lg · 64rem" } };
const State = struct { side: Side = .end, size: Size = .xs, open: bool = false };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const f = g.field("宽度档位（左右两侧）", .{});
        defer f.end();
        var grp = g.toggleGroup("宽度档位", .{ .required = true, .size = .sm });
        defer grp.end();
        for (sizes) |z| _ = grp.option(z[1], &s.size, z[0], .{});
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        for (sides, 0..) |sd, i| {
            _ = g.core.key(@as(u64, i));
            if (g.button(g.core.fmt("从{s}滑入", .{sd[2]}), .{ .variant = .outline, .tone = .neutral, .icon = sd[1] }).clicked) {
                s.side = sd[0];
                s.open = true;
            }
        }
    }
    const d = g.drawer(g.core.fmt("side = .{s}  size = .{s}", .{ @tagName(s.side), @tagName(s.size) }), &s.open, .{ .side = s.side, .size = s.size }) orelse return;
    defer d.end();
    g.prose("start / end 是逻辑方向：从右到左排版时左右互换。左右两侧按 size 的档位定宽（与 Dialog 同档），靠正文的一边可以拖动调宽；顶部、底部的抽屉高度随内容，最多到视口高度。", .{});
}
