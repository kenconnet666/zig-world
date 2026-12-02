// 面板保存读到哪里；隐藏日志时，视口和里面的条目都能正常回收。
const kit = @import("kit");
pub const source = @embedFile("remember.zig");

const State = struct { open: bool = true, position: kit.scroll_area.Position = .{} };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    _ = g.checkbox("显示构建日志", &s.open, .{});
    if (s.open) {
        const area = g.rememberedScrollArea(&s.position, .{ .raw = .{ .height_px = 128 }, .a11y = .{ .role = .region, .label = "构建日志" } });
        defer area.end();
        for (0..32) |i| _ = g.key(i).text(g.fmt("批次 {d} · 已完成资源检查", .{i + 1}), .{});
    }
}
