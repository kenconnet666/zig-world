// 格式与透明度：输入任何 CSS 颜色，失焦或回车时规范成 #hex；#rrggbbaa 带透明度；只读
const kit = @import("kit");
pub const source = @embedFile("formats.zig");

const State = struct { color: u32 = 0x0EA5E9FF, overlay: u32 = 0x11182799, readonly: u32 = 0x16A34AFF };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const f = g.field("任意格式", .{ .description = "输入 rgb(255 99 71)、hsl(…)、颜色名（tomato）后回车或失焦，规范成 #hex 写回" });
        defer f.end();
        _ = g.colorField("任意格式", &s.color, .{});
    }
    {
        var buf: [kit.color.max_len]u8 = undefined;
        const line = g.flex(.{ .layout = .{ .align_items = .center } });
        defer line.end();
        _ = g.small("值：", .{ .tone = .muted });
        _ = g.code(g.core.fmt("{s}", .{kit.color.format(&buf, s.color, .hex)}), .{});
    }
    {
        const f = g.field("带透明度", .{ .description = "#rrggbbaa；用原生取色器选色时透明度会去掉（它不支持透明度）" });
        defer f.end();
        _ = g.colorField("带透明度", &s.overlay, .{});
    }
    const f = g.field("只读", .{ .readonly = true });
    defer f.end();
    _ = g.colorField("只读", &s.readonly, .{});
}
