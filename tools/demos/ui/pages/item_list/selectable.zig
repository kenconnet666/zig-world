// 可选中的行：主从视图左边的列表，点一条在右边看详情；正在看的一条是选中色
const ui = @import("ui");
const kit = @import("kit");
pub const source = @embedFile("selectable.zig");

const Folder = struct { name: []const u8, icon: *const ui.Vector, count: u32, note: []const u8, disabled: bool = false };
const folders = [_]Folder{
    .{ .name = "收件箱", .icon = &kit.lucide.inbox, .count = 12, .note = "12 封未读" },
    .{ .name = "项目", .icon = &kit.lucide.folder_kanban, .count = 3, .note = "3 个进行中" },
    .{ .name = "已发送", .icon = &kit.lucide.send, .count = 0, .note = "最近一封在 10:42" },
    .{ .name = "回收站", .icon = &kit.lucide.trash_2, .count = 0, .note = "30 天后自动清空", .disabled = true },
};

const State = struct { current: usize = 0 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const row = g.flex(.{ .layout = .{ .gap = .md, .wrap = .on } });
    defer row.end();
    {
        var c = g.card(.{ .padding = .xs, .raw = .{ .grow = 1, .width_px = 224 } });
        defer c.end();
        var list = g.itemList("文件夹", .{ .inset = .sm });
        defer list.end();
        for (folders, 0..) |f, i| {
            _ = g.core.key(i);
            var it = list.item(f.name, .{ .action = .button, .selected = i == s.current, .disabled = f.disabled });
            if (it.start()) |st| {
                defer st.end();
                g.icon(f.icon, .{ .tone = .muted });
            }
            if (f.count > 0) if (it.trailing()) |e| {
                defer e.end();
                _ = g.badge(g.core.fmt("{d}", .{f.count}), .{ .radius = .full });
            };
            if (it.end().clicked) s.current = i;
        }
    }
    const f = folders[s.current];
    var c = g.card(.{ .raw = .{ .grow = 2, .width_px = 256 } });
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer col.end();
    _ = g.text(f.name, .{ .weight = .semibold });
    _ = g.small(f.note, .{ .tone = .muted });
}
