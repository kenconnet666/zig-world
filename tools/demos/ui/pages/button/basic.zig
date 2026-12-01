// 一组操作里只有“发布”用实底；删除放到另一侧，离主要操作远一点
const kit = @import("kit");
pub const source = @embedFile("basic.zig");

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const published = g.state(bool, g.core.scopeId(0), false);
    var card = g.card(.{});
    defer card.end();
    {
        const h = card.header(.{});
        defer h.end();
        const row = g.flex(.{ .layout = .{ .justify = .between, .align_items = .center, .gap = .sm, .wrap = .on } });
        defer row.end();
        _ = g.strong("Zig 0.17 的 std.Io 接口", .{});
        _ = g.text(if (published.*) "已发布" else "草稿 · 3 分钟前保存", .{ .size = .sm, .tone = .muted });
    }
    {
        const b = card.body(.{});
        defer b.end();
        _ = g.text("一组操作里只有“发布”用实底；“预览”“取消”依次减弱，“删除”放在另一侧，离主要操作远一点。", .{ .tone = .muted });
    }
    {
        // 页脚默认靠右排；删除放到另一侧
        const f = card.footer(.{ .layout = .{ .justify = .between, .wrap = .on } });
        defer f.end();
        _ = g.button("删除", .{ .variant = .ghost, .tone = .danger, .icon = &L.trash_2 });
        const right = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer right.end();
        _ = g.button("取消", .{ .variant = .soft, .tone = .neutral });
        _ = g.button("预览", .{ .variant = .outline, .icon = &L.eye });
        if (g.button(if (published.*) "撤回" else "发布", .{ .icon = &L.send }).clicked) published.* = !published.*;
    }
}
