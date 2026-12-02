//! 切换密度、交替底色和表面样式。
const kit = @import("kit");
const money = @import("quotes.zig").money;
pub const source = @embedFile("invoice.zig");
const Line = struct { item: []const u8, quantity: u32, price: u64, subtotal: u64 };
fn line(item: []const u8, quantity: u32, price: u64) Line {
    return .{ .item = item, .quantity = quantity, .price = price, .subtotal = price * quantity };
}
const lines = [_]Line{ line("UI 设计（首页、列表、详情）", 3, 120000), line("组件开发（人天）", 8, 150050), line("无障碍检查与修复", 2, 98000), line("部署与上线支持", 1, 60000) };
const State = struct { density: kit.table.Density = .standard, striped: bool = true, ghost: bool = false };
pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md, .wrap = .on } });
        defer row.end();
        var group = g.toggleGroup("密度", .{ .size = .sm });
        inline for (.{ kit.table.Density.compact, kit.table.Density.standard, kit.table.Density.comfortable }, .{ "紧凑", "标准", "宽松" }) |density, label| _ = group.option(label, &s.density, density, .{});
        group.end();
        _ = g.switch_("斑马纹", &s.striped, .{ .size = .sm });
        _ = g.switch_("无外框", &s.ghost, .{ .size = .sm });
    }
    g.columnTable(Line, "报价明细", &lines, .{ .columns = .{ .item = .{ .title = "项目" }, .quantity = .{ .title = "数量" }, .price = .{ .title = "单价", .format = money }, .subtotal = .{ .title = "小计", .format = money, .sum = true } }, .table = .{ .density = s.density, .striped = s.striped, .variant = if (s.ghost) .ghost else .surface } });
    _ = g.small("数字右对齐、不换行，表格超出容器时可以横向滚动。", .{ .tone = .muted });
}
