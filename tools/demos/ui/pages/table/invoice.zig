//! 切换密度、交替底色和表面样式。
const kit = @import("kit");
const money = @import("quotes.zig").money;
pub const source = @embedFile("invoice.zig");
const Line = struct { item: []const u8, quantity: u32, price: u64 };
const lines = [_]Line{
    .{ .item = "UI 设计（首页、列表、详情）", .quantity = 3, .price = 120000 },
    .{ .item = "组件开发（人天）", .quantity = 8, .price = 150050 },
    .{ .item = "无障碍检查与修复", .quantity = 2, .price = 98000 },
    .{ .item = "部署与上线支持", .quantity = 1, .price = 60000 },
};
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
        _ = g.switch_("无外框（ghost）", &s.ghost, .{ .size = .sm });
    }
    {
        const table = g.table(.{ .columns = 4, .density = s.density, .striped = s.striped, .variant = if (s.ghost) .ghost else .surface, .a11y = .{ .label = "报价明细" } });
        defer table.end();
        g.tableHeaderCell("项目", .{});
        for ([_][]const u8{ "数量", "单价", "小计" }) |title| g.tableHeaderCell(title, .{ .text = .{ .@"align" = .end } });
        var sum: u64 = 0;
        for (lines) |l| {
            const subtotal = l.price * l.quantity;
            sum += subtotal;
            const name = g.tableCell(.{});
            _ = g.text(l.item, .{});
            name.end();
            const numbers = [_][]const u8{ g.fmt("{d}", .{l.quantity}), money(g, g.fmt("{d}", .{l.price})), money(g, g.fmt("{d}", .{subtotal})) };
            for (numbers) |number| {
                const cell = g.tableCell(.{ .nowrap = true, .layout = .{ .align_items = .end } });
                defer cell.end();
                _ = g.text(number, .{});
            }
        }
        const foot: @FieldType(kit.table.Cell.Props, "look") = .{ .background = .transparent, .border = .{ .sides = .top, .width = .xs, .color = .border } };
        g.tableHeaderCell("合计", .{ .scope = .row, .layout = .{ .span = .of(3) }, .look = foot, .text = .{ .weight = .semibold } });
        const total = g.tableCell(.{ .nowrap = true, .layout = .{ .align_items = .end }, .look = foot });
        defer total.end();
        _ = g.strong(money(g, g.fmt("{d}", .{sum})), .{});
    }
    _ = g.small("数字右对齐、不换行，表格超出容器时可以横向滚动。", .{ .tone = .muted });
}
