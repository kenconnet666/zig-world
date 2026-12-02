// 左列表、右详情：拖分隔条调比例（双击回到初始比例），右栏可以收起
const kit = @import("kit");
pub const source = @embedFile("master_detail.zig");

const Mail = struct { from: []const u8, title: []const u8, body: []const u8 };
const mails = [_]Mail{
    .{ .from = "财务部", .title = "费用核算待复核", .body = "测算参数与报价不一致，请复核材料单价。" },
    .{ .from = "PMO", .title = "派单：机柜导轨第二供应商", .body = "请在 5 个工作日内完成方案设计。" },
    .{ .from = "财务", .title = "结算超 30 天提醒", .body = "显示器支架的结算已经 32 天。" },
};
const items = blk: {
    var out: [mails.len]kit.ListOption(usize) = undefined;
    for (mails, &out, 0..) |m, *o, i| o.* = .{ .value = i, .label = m.title, .description = m.from };
    break :blk out;
};

const State = struct { size: f32 = 40, hidden: bool = false, current: usize = 0 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{ .variant = .outline, .padding = .none, .radius = .md });
    defer card.end();
    var sp = g.splitter(&s.size, .{ .collapsible = .end, .collapsed = &s.hidden, .raw = .{ .height_px = 256 } });
    defer sp.end();
    if (sp.pane(.start)) {
        var list = g.listbox("消息", &s.current, &items, .{ .layout = .{ .padding = .{ .all = .md } }, .look = .{ .border = .{ .width = .none } } });
        _ = list.end();
    }
    if (sp.pane(.end)) {
        const m = mails[s.current];
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .padding = .{ .all = .md } } });
        defer col.end();
        _ = g.text(m.title, .{ .weight = .semibold });
        _ = g.small(g.core.fmt("来自 {s}", .{m.from}), .{ .tone = .muted });
        _ = g.text(m.body, .{ .size = .sm });
    }
}
