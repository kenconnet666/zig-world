const kit = @import("kit");
pub const source = @embedFile("group.zig");

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const row = g.flex(.{ .layout = .{ .gap = .md, .wrap = .on, .align_items = .center } });
    defer row.end();
    {
        // 组上写的外观是组里按钮的默认值
        const group = g.buttonGroup(.{ .variant = .outline, .tone = .neutral });
        defer group.end();
        _ = g.button("上一页", .{ .icon = &L.chevron_left });
        _ = g.button("1", .{});
        _ = g.button("2", .{});
        _ = g.button("下一页", .{ .icon_end = &L.chevron_right });
    }
    {
        const group = g.buttonGroup(.{});
        defer group.end();
        _ = g.button("合并请求", .{});
        _ = g.iconButton("更多合并方式", &L.chevron_down, .{});
    }
}
