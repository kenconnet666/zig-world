// 接口返回：订单详情。大整数的编号、金额照原文显示；点一项看它的路径，复制值或路径
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("response.zig");

const response =
    \\{"code":"ok","data":{"id":9007199254740993,"number":"SO-2026-11-0042","status":"paid",
    \\"customer":{"name":"林小满","phone":"138****0000","vip":true},"total":1288.50,
    \\"placedAt":"2026-11-08T08:30:00.000Z","remark":null,"delivery-window":["09:00","12:00"],
    \\"items":[{"sku":"MUG-01","name":"青瓷马克杯","qty":2,"price":89.00},
    \\{"sku":"TEA-12","name":"龙井 250g","qty":1,"price":1110.50}],"tags":["首单","包邮"]}}
;

/// 解析一次、一直留着（示例的数据不变）
var parsed: ?std.json.Parsed(std.json.Value) = null;

pub fn demo(g: *kit.Gui) void {
    if (parsed == null) parsed = std.json.parseFromSlice(std.json.Value, std.heap.page_allocator, response, .{ .parse_numbers = false }) catch return;
    var card = g.card(.{ .padding = .sm });
    defer card.end();
    g.jsonViewer("订单详情", &parsed.?.value, .{ .expand_depth = 2 });
}
