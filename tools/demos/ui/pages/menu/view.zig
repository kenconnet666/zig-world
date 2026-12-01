// 复选项勾选后菜单不关（方便连续勾几项）；单选组里选一项后关闭
const kit = @import("kit");
pub const source = @embedFile("view.zig");

const L = kit.lucide;
const Sort = enum { name, modified, size };
const sort_names = [_][]const u8{ "名称", "修改时间", "大小" };
const State = struct { grid: bool = true, hidden: bool = false, extensions: bool = true, sort: Sort = .modified, asc: bool = false };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm } });
        defer row.end();
        const show = g.button("显示", .{ .variant = .outline, .tone = .neutral, .icon = &L.eye });
        if (g.menu(show, .{})) |m| {
            defer m.end();
            m.groupLabel("视图");
            _ = m.checkboxItem("网格视图", &s.grid, .{});
            _ = m.checkboxItem("显示隐藏文件", &s.hidden, .{});
            _ = m.checkboxItem("显示扩展名", &s.extensions, .{});
        }
        const order = g.button(g.fmt("排序：{s}", .{sort_names[@intFromEnum(s.sort)]}), .{ .variant = .outline, .tone = .neutral, .icon = &L.arrow_down_up });
        if (g.menu(order, .{})) |m| {
            defer m.end();
            m.groupLabel("排序依据");
            inline for (.{ Sort.name, Sort.modified, Sort.size }, 0..) |v, i| _ = m.radioItem(sort_names[i], &s.sort, v, .{});
            m.groupLabel("顺序");
            _ = m.radioItem("升序", &s.asc, true, .{});
            _ = m.radioItem("降序", &s.asc, false, .{});
        }
    }
    _ = g.small(g.fmt("{s} · {s}隐藏文件 · {s}扩展名 · 按{s}{s}", .{
        if (s.grid) "网格" else "列表",
        if (s.hidden) "含" else "不含",
        if (s.extensions) "显示" else "隐藏",
        sort_names[@intFromEnum(s.sort)],
        if (s.asc) "升序" else "降序",
    }), .{ .tone = .muted });
}
