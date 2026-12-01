// 三种面包屑：默认、中间收进菜单、自定义分隔符与图标
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("paths.zig");

const L = kit.lucide;
fn section(g: *kit.Gui, note: []const u8) ui.Scope(kit.flex) {
    const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    _ = g.small(note, .{ .tone = .muted });
    return c;
}

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const c = section(g, "默认：最后一项是当前页，不是链接");
        defer c.end();
        _ = g.breadcrumbs("订单位置", &.{ .{ .label = "首页", .icon = &L.house }, .{ .label = "订单" }, .{ .label = "#10234" } }, .{});
    }
    {
        const c = section(g, "max_items = 4：中间几级收进菜单");
        defer c.end();
        _ = g.breadcrumbs("设计稿位置", &.{ .{ .label = "首页", .icon = &L.house }, .{ .label = "项目" }, .{ .label = "官网改版" }, .{ .label = "设计稿" }, .{ .label = "2026 秋季" }, .{ .label = "首页 v3.fig" } }, .{ .max_items = 4 });
    }
    const c = section(g, "自定义分隔符与图标");
    defer c.end();
    _ = g.breadcrumbs("代码位置", &.{ .{ .label = "vue-tsx-pro", .icon = &L.folder }, .{ .label = "packages", .icon = &L.folder }, .{ .label = "ui", .icon = &L.folder }, .{ .label = "src" } }, .{ .separator = &L.slash });
}
