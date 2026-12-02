//! 采购明细。行只读地传给组件，校验通过后按稳定行号写回本地模型。
const kit = @import("kit");
pub const source = @embedFile("editable.zig");
const Line = struct { id: u32, part: []const u8, quantity: u32, price: f64 };
const State = struct {
    lines: [4]Line = .{
        .{ .id = 1, .part = "显示器支架", .quantity = 40, .price = 128 },
        .{ .id = 2, .part = "铰链底座", .quantity = 80, .price = 76.5 },
        .{ .id = 3, .part = "检修口盖板", .quantity = 24, .price = 212 },
        .{ .id = 4, .part = "线束卡箍", .quantity = 300, .price = 3.5 },
    },
    revision: u64 = 0,
    last_row: u32 = 0,
    status: enum { initial, saved, invalid_quantity, invalid_price } = .initial,
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    const result = g.editableDataTable(Line, .id, "采购申请明细", &s.lines, .{
        .columns = .{
            .id = .{ .title = "行号", .width_px = 70, .sortable = true },
            .part = .{ .title = "零件", .sortable = true, .filter = .text },
            .quantity = .{ .title = "数量", .width_px = 100, .editable = true, .sortable = true, .filter = .values },
            .price = .{ .title = "单价", .width_px = 120, .editable = true },
        },
        .row_height = 36,
        .data_version = s.revision,
    });
    if (result.change) |change| {
        for (&s.lines) |*line| {
            if (line.id != change.row_key) continue;
            s.last_row = line.id;
            switch (change.value) {
                .quantity => |value| {
                    if (value < 1 or value > 999) {
                        s.status = .invalid_quantity;
                        break;
                    }
                    line.quantity = value;
                },
                .price => |value| {
                    if (value < 0) {
                        s.status = .invalid_price;
                        break;
                    }
                    line.price = value;
                },
                else => unreachable,
            }
            s.revision += 1;
            s.status = .saved;
            break;
        }
    }
    const msg = switch (s.status) {
        .initial => "可编辑数量和单价",
        .saved => g.fmt("已保存行号 {d}", .{s.last_row}),
        .invalid_quantity => "数量应为 1 至 999 的整数，已保留原值",
        .invalid_price => "单价不能为负，已保留原值",
    };
    const failed = s.status == .invalid_quantity or s.status == .invalid_price;
    _ = g.small(msg, .{ .tone = if (failed) .danger else .muted, .a11y = .{ .live = if (failed) .assertive else .polite } });
}
