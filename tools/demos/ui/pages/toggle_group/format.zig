// 多选的字形：每一项各自开关；对齐是单选。只有图标的项，名称只给读屏
const kit = @import("kit");
pub const source = @embedFile("format.zig");

const L = kit.lucide;
const Align = enum { left, center, right, justify };
const State = struct { bold: bool = true, italic: bool = false, underline: bool = false, strike: bool = false, @"align": Align = .left };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        {
            var grp = g.toggleGroup("字形", .{});
            defer grp.end();
            _ = grp.toggle("加粗", &s.bold, .{ .icon = &L.bold, .icon_only = true });
            _ = grp.toggle("斜体", &s.italic, .{ .icon = &L.italic, .icon_only = true });
            _ = grp.toggle("下划线", &s.underline, .{ .icon = &L.underline, .icon_only = true });
            _ = grp.toggle("删除线", &s.strike, .{ .icon = &L.strikethrough, .icon_only = true });
        }
        var grp = g.toggleGroup("对齐", .{ .required = true });
        defer grp.end();
        _ = grp.option("左对齐", &s.@"align", Align.left, .{ .icon = &L.align_left, .icon_only = true });
        _ = grp.option("居中", &s.@"align", Align.center, .{ .icon = &L.align_center, .icon_only = true });
        _ = grp.option("右对齐", &s.@"align", Align.right, .{ .icon = &L.align_right, .icon_only = true });
        _ = grp.option("两端对齐", &s.@"align", Align.justify, .{ .icon = &L.align_justify, .icon_only = true });
    }
    var card = g.card(.{});
    defer card.end();
    g.prose("分段控件是一组互斥或可多选的按钮：方向键在组内移动，整组只占一个 Tab 位置。只有图标的项要写名称（读屏念它）。", .{
        .weight = if (s.bold) .bold else .inherit,
        .@"align" = switch (s.@"align") {
            .left, .justify => .start,
            .center => .center,
            .right => .end,
        },
        .look = .{ .decoration = if (s.underline) .underline else if (s.strike) .strikethrough else .unset },
    });
}
