// 可以拖宽的明细面板：手柄放在面板里、贴着它的结束边；拖动、聚焦后按 ← / →、双击回到初始宽度。数据是虚构的
const kit = @import("kit");
pub const source = @embedFile("resize.zig");

const Part = struct { no: []const u8, name: []const u8, material: []const u8, quantity: u32 };
const parts = [_]Part{
    .{ .no = "SKU-0213", .name = "显示器支架", .material = "铝合金", .quantity = 2 },
    .{ .no = "SKU-0475", .name = "线缆收纳夹", .material = "ABS", .quantity = 8 },
    .{ .no = "SKU-0630", .name = "包装纸箱", .material = "瓦楞纸", .quantity = 4 },
    .{ .no = "SKU-0847", .name = "桌面挡板", .material = "亚克力", .quantity = 6 },
};

const State = struct { width: ?f32 = 220, current: usize = 0 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{ .variant = .outline, .padding = .none, .radius = .md });
    defer card.end();
    const body = g.flex(.{ .raw = .{ .height_px = 192 } });
    defer body.end();
    {
        // 手柄是绝对定位的，量的是这个面板的宽度
        const panel = g.flex(.{
            .layout = .{ .direction = .column, .shrink = .off, .padding = .{ .all = .sm }, .overflow = .clip },
            .look = .{ .border = .{ .width = .xxs, .color = .border, .sides = .right } },
            .raw = .{ .width_px = s.width orelse 220 },
        });
        defer panel.end();
        {
            const nav = g.navList("零件", .{});
            defer nav.end();
            for (parts, 0..) |p, i| {
                _ = g.core.key(i);
                if (g.navItem(p.name, .{ .current = i == s.current }).clicked) s.current = i;
            }
        }
        _ = g.resizeHandle("调整零件列表宽度", &s.width, .{ .min = 160, .max = 360, .default_width = 220 });
    }
    const p = parts[s.current];
    const detail = g.flex(.{ .grow = true, .layout = .{ .direction = .column, .gap = .md, .padding = .{ .all = .md } } });
    defer detail.end();
    _ = g.text(p.name, .{ .weight = .semibold });
    {
        var d = g.descriptions(.{ .columns = 2, .size = .sm });
        defer d.end();
        d.text("件号", p.no, .{});
        d.text("材料牌号", p.material, .{});
        d.text("数量", g.core.fmt("{d}", .{p.quantity}), .{});
        d.text("列表宽度", g.core.fmt("{d} px", .{@round(s.width orelse 220)}), .{});
    }
    _ = g.small("拖动列表的右边、聚焦后按 ← / →，或双击回到 220 px", .{ .tone = .muted });
}
