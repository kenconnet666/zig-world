// 给图标按钮补一句用途和快捷键：提示里放文字和 Kbd（tooltipScope）
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
pub const source = @embedFile("toolbar.zig");

const Item = struct { icon: *const ui.Vector, label: []const u8, shortcut: ?[]const u8 = null };
const L = kit.lucide;
const groups = [_][]const Item{
    &.{ .{ .icon = &L.bold, .label = "加粗", .shortcut = "Ctrl B" }, .{ .icon = &L.italic, .label = "斜体", .shortcut = "Ctrl I" }, .{ .icon = &L.underline, .label = "下划线", .shortcut = "Ctrl U" }, .{ .icon = &L.strikethrough, .label = "删除线" } },
    &.{ .{ .icon = &L.list, .label = "无序列表" }, .{ .icon = &L.list_ordered, .label = "有序列表" }, .{ .icon = &L.quote, .label = "引用" } },
    &.{.{ .icon = &L.link_2, .label = "插入链接", .shortcut = "Ctrl K" }},
};

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{ .padding = .xs });
    defer card.end();
    const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs, .wrap = .on } });
    defer row.end();
    for (groups, 0..) |group, gi| {
        if (gi > 0) _ = g.separator(.{ .orientation = .vertical });
        for (group) |it| {
            const r = g.iconButton(it.label, it.icon, .{});
            if (g.tooltipScope(r, it.label, .{})) |t| {
                defer t.end();
                _ = g.text(it.label, .{});
                if (it.shortcut) |sc| {
                    var keys = std.mem.tokenizeScalar(u8, sc, ' ');
                    var first = true;
                    while (keys.next()) |k| {
                        if (!first) _ = g.text("+", .{});
                        first = false;
                        _ = g.kbd(k, .{});
                    }
                }
            }
        }
    }
    _ = g.separator(.{ .orientation = .vertical });
    // 同一个按钮既有提示又打开菜单：两个都传它的返回值
    const more = g.iconButton("更多格式", &L.ellipsis, .{});
    g.tooltip(more, "更多格式", .{});
    if (g.menu(more, .{})) |m| {
        defer m.end();
        _ = m.item("上标", .{});
        _ = m.item("下标", .{});
        _ = m.item("清除格式", .{});
    }
}
