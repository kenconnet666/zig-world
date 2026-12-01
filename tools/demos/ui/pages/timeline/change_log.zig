// 报价单的操作记录：新的在前，每项有操作人与时间，改了哪些字段列在项里；完整的字段对比收在“查看详情”里。
// 记录多，只显示最新的 4 条，其余在“展开其余 N 条”后面
const std = @import("std");
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("change_log.zig");

const L = kit.lucide;
const Quote = struct { unit_price: []const u8, quantity: []const u8, lead_days: []const u8, supplier: []const u8, remark: []const u8 };
const field_names = [_][]const u8{ "单价", "数量", "交期（天）", "供应商", "备注" };

const v1: Quote = .{ .unit_price = "¥86.50", .quantity = "2,000", .lead_days = "30", .supplier = "华辰精密", .remark = "含税含运" };
const v2: Quote = .{ .unit_price = "¥82.00", .quantity = "2,000", .lead_days = "25", .supplier = "华辰精密", .remark = "含税含运" };
const v3: Quote = .{ .unit_price = "¥82.00", .quantity = "2,400", .lead_days = "25", .supplier = "华辰精密", .remark = "含税含运，分两批交付" };
const v4: Quote = .{ .unit_price = "¥79.80", .quantity = "2,400", .lead_days = "25", .supplier = "恒远五金", .remark = "含税含运，分两批交付" };

const Entry = struct { title: []const u8, actor: []const u8, time: []const u8, icon: *const ui.Vector, tone: kit.timeline.Tone = .neutral, description: ?[]const u8 = null, change: ?[2]Quote = null };
// 按时间先后
const entries = [_]Entry{
    .{ .title = "创建报价单", .actor = "周宁", .time = "10-14 09:02", .icon = &L.file_plus_2, .tone = .accent },
    .{ .title = "修改报价", .actor = "周宁", .time = "10-14 15:40", .icon = &L.pencil, .change = .{ v1, v2 } },
    .{ .title = "提交审批", .actor = "周宁", .time = "10-15 10:05", .icon = &L.send, .tone = .info },
    .{ .title = "退回修改", .actor = "陆川", .time = "10-16 11:20", .icon = &L.undo_2, .tone = .warning, .description = "数量按 Q4 排产计划补到 2,400，备注写明分批交付" },
    .{ .title = "修改报价", .actor = "周宁", .time = "10-16 16:48", .icon = &L.pencil, .change = .{ v2, v3 } },
    .{ .title = "换供应商重新比价", .actor = "方圆", .time = "10-18 09:30", .icon = &L.pencil, .change = .{ v3, v4 } },
    .{ .title = "审批通过", .actor = "陆川", .time = "10-18 14:12", .icon = &L.shield_check, .tone = .success },
};

fn values(q: Quote) [5][]const u8 {
    return .{ q.unit_price, q.quantity, q.lead_days, q.supplier, q.remark };
}

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{});
    defer card.end();
    var tl = g.timeline("操作记录", .{ .newest_first = true, .max_visible = 4 });
    defer tl.end();
    var i: usize = entries.len;
    while (i > 0) {
        i -= 1;
        const e = entries[i];
        const c = tl.item(e.title, .{ .actor = e.actor, .time = e.time, .icon = e.icon, .tone = e.tone, .description = e.description }) orelse continue;
        defer c.end();
        const ch = e.change orelse continue;
        const before = values(ch[0]);
        const after = values(ch[1]);
        // 改了哪些字段：一行一个
        for (field_names, before, after, 0..) |name, b, a, k| if (!std.mem.eql(u8, b, a)) {
            _ = g.core.key(@as(u64, k));
            const row = g.flex(.{ .layout = .{ .gap = .xs, .align_items = .baseline }, .text = .{ .size = .sm } });
            defer row.end();
            _ = g.text(name, .{ .tone = .muted });
            _ = g.text(b, .{ .tone = .muted, .look = .{ .decoration = .strikethrough } });
            _ = g.text("→", .{ .tone = .muted });
            _ = g.text(a, .{});
        };
        // 全部字段的对比表：点开才建
        const d = c.details() orelse continue;
        defer d.end();
        const tb = g.table(.{ .columns = 3, .density = .compact });
        defer tb.end();
        for ([_][]const u8{ "字段", "修改前", "修改后" }) |h| g.tableHeaderCell(h, .{});
        for (field_names, before, after, 0..) |name, b, a, k| {
            _ = g.core.key(@as(u64, k) + 100);
            inline for (.{ name, b, a }) |v| {
                const cell = g.tableCell(.{});
                defer cell.end();
                _ = g.text(v, .{});
            }
        }
    }
}
