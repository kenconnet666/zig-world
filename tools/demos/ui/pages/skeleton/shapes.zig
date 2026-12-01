// 常用形状：同一行的格子一样高，形状在剩下的空间里居中，说明文字都落在格子底部
const ui = @import("ui");
const kit = @import("kit");
pub const source = @embedFile("shapes.zig");

const Shape = kit.skeleton.Shape;
const shapes = [_]struct { Shape, []const u8 }{
    .{ .text, "文字行 shape=\"text\"" },
    .{ .heading, "标题 shape=\"heading\"" },
    .{ .circle, "头像 shape=\"circle\"" },
    .{ .button, "按钮 shape=\"button\"" },
    .{ .image, "图片 shape=\"image\"" },
};

fn stage(g: *kit.Gui) ui.Scope(kit.flex) {
    return g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .justify = .center } });
}

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 10 } });
    defer grid.end();
    for (shapes, 0..) |s, i| {
        _ = g.key(i);
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        {
            const st = stage(g);
            defer st.end();
            g.skeleton(.{ .shape = s[0] });
        }
        _ = g.small(s[1], .{ .tone = .muted });
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const st = stage(g);
        defer st.end();
        g.skeletonText(.{ .lines = 3 });
    }
    _ = g.small("段落 skeletonText", .{ .tone = .muted });
}
