const kit = @import("kit");
pub const source = @embedFile("disabled.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        inline for (.{ .solid, .soft, .surface, .outline, .ghost, .link }) |v| _ = g.button(@tagName(v), .{ .variant = v, .disabled = true });
    }
    {
        // 不可用但仍可聚焦：悬停或聚焦时用提示说明为什么不能点
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        g.tooltip(g.button("提交", .{ .disabled = true, .focusable_when_disabled = true }), "填完必填项后才能提交", .{});
        g.tooltip(g.button("注销账号", .{ .variant = .soft, .tone = .danger, .disabled = true, .focusable_when_disabled = true }), "还有未结清的订单", .{});
    }
}
