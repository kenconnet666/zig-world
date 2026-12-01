const kit = @import("kit");
pub const source = @embedFile("disabled.zig");

pub fn demo(g: *kit.Gui) void {
    const row = g.flex(.{ .layout = .{ .gap = .md, .wrap = .on, .align_items = .center } });
    defer row.end();
    inline for (.{ .solid, .soft, .surface, .outline, .ghost, .link }) |v| _ = g.button(@tagName(v), .{ .variant = v, .disabled = true });
    // 不可用但仍可聚焦：要用提示说明为什么不能点
    _ = g.button("提交", .{ .disabled = true, .focusable_when_disabled = true });
    _ = g.button("保存", .{ .loading = true });
}
