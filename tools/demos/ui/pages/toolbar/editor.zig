// 编辑器工具栏：整栏一个 Tab 位置；里面的 ToggleGroup 并入工具栏的方向键移动，下拉框单独占 Tab 位置
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("editor.zig");

const L = kit.lucide;
const Align = enum { left, center, right };
const fonts = [_]kit.ListOption([]const u8){ .{ .value = "正文", .label = "正文" }, .{ .value = "标题 1", .label = "标题 1" }, .{ .value = "标题 2", .label = "标题 2" }, .{ .value = "引用", .label = "引用" } };
const State = struct { font: []const u8 = "正文", bold: bool = true, italic: bool = false, underline: bool = false, @"align": Align = .left };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var card = g.card(.{ .padding = .xs });
        defer card.end();
        const tb = g.toolbar("文字格式", .{ .gap = .xs });
        defer tb.end();
        _ = g.iconButton("撤销", &L.undo_2, .{});
        _ = g.iconButton("重做", &L.redo_2, .{});
        g.separator(.{ .orientation = .vertical });
        _ = g.select("段落样式", &s.font, &fonts, .{ .size = .sm, .raw = .{ .width_px = 7 * 16 } });
        g.separator(.{ .orientation = .vertical });
        {
            var grp = g.toggleGroup("字形", .{ .size = .sm });
            defer grp.end();
            _ = grp.toggle("加粗", &s.bold, .{ .icon = &L.bold, .icon_only = true });
            _ = grp.toggle("斜体", &s.italic, .{ .icon = &L.italic, .icon_only = true });
            _ = grp.toggle("下划线", &s.underline, .{ .icon = &L.underline, .icon_only = true });
        }
        {
            var grp = g.toggleGroup("对齐", .{ .size = .sm, .required = true });
            defer grp.end();
            _ = grp.option("左对齐", &s.@"align", Align.left, .{ .icon = &L.align_left, .icon_only = true });
            _ = grp.option("居中", &s.@"align", Align.center, .{ .icon = &L.align_center, .icon_only = true });
            _ = grp.option("右对齐", &s.@"align", Align.right, .{ .icon = &L.align_right, .icon_only = true });
        }
        g.separator(.{ .orientation = .vertical });
        _ = g.iconButton("插入链接", &L.link_2, .{});
    }
    // 同对面：字形列的是值（bold、italic、underline）
    var marks: [3][]const u8 = undefined;
    var n: usize = 0;
    if (s.bold) marks[n] = "bold";
    if (s.bold) n += 1;
    if (s.italic) marks[n] = "italic";
    if (s.italic) n += 1;
    if (s.underline) marks[n] = "underline";
    if (s.underline) n += 1;
    const joined = if (n == 0) "无字形" else std.mem.join(g.core.arena(), "、", marks[0..n]) catch @panic("OOM");
    _ = g.small(g.core.fmt("{s} · {s} · {s}", .{ s.font, joined, @tagName(s.@"align") }), .{ .tone = .muted });
}
