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
        // 不可用但仍可聚焦：要说明为什么不能点（提示框做好后套上 Tooltip）
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        _ = g.button("提交", .{ .disabled = true, .focusable_when_disabled = true });
        _ = g.button("注销账号", .{ .variant = .soft, .tone = .danger, .disabled = true, .focusable_when_disabled = true });
    }
}
