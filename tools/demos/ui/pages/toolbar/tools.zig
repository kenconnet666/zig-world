// 竖排的绘图工具：↑ ↓ 移动；选中的工具告诉读屏是按下的，图标按钮配提示
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("tools.zig");

const L = kit.lucide;
const Tool = struct { name: []const u8, icon: *const ui.Vector };
const tools = [_]Tool{
    .{ .name = "选择", .icon = &L.mouse_pointer_2 },
    .{ .name = "平移", .icon = &L.hand },
    .{ .name = "画笔", .icon = &L.pencil },
    .{ .name = "矩形", .icon = &L.square },
    .{ .name = "椭圆", .icon = &L.circle },
    .{ .name = "文字", .icon = &L.type },
    .{ .name = "橡皮", .icon = &L.eraser },
};
const State = struct { tool: usize = 2 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const row = g.flex(.{ .layout = .{ .gap = .md } });
    defer row.end();
    {
        var card = g.card(.{ .padding = .xs });
        defer card.end();
        const tb = g.toolbar("绘图工具", .{ .orientation = .vertical });
        defer tb.end();
        for (tools, 0..) |t, i| {
            const on = s.tool == i;
            _ = g.core.key(@as(u64, i));
            const r = g.iconButton(t.name, t.icon, .{ .variant = if (on) .soft else .ghost, .tone = if (on) .accent else .neutral, .a11y = .{ .checked = if (on) .yes else .no } });
            if (r.clicked) s.tool = i;
            g.tooltip(r, t.name, .{ .placement = .right });
        }
    }
    const canvas = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs, .grow = .on, .padding = .{ .all = .sm } }, .look = .{ .background = .fill, .radius = .{ .all = .md } }, .raw = .{ .min_height_px = 16 * 16, .grid_lines_px = 24 } });
    defer canvas.end();
    _ = g.small(g.core.fmt("当前工具：{s}", .{tools[s.tool].name}), .{ .tone = .muted });
}
