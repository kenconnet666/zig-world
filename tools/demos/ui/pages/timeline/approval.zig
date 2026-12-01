// 采购申请的流转记录：每条事件一项，actor 是处理人，处理结果按种类换图标与色调（同意、退回、超时自动处理）；
// 意见写在 description，附件做成链接；新的在前
const std = @import("std");
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("approval.zig");

const L = kit.lucide;
const Record = struct { title: []const u8, actor: []const u8, time: []const u8, tone: kit.timeline.Tone = .neutral, icon: *const ui.Vector, description: ?[]const u8 = null, attachments: bool = false };
// 按时间先后
const records = [_]Record{
    .{ .title = "发起", .actor = "周宁", .time = "10-14 09:02", .tone = .accent, .icon = &L.circle_play },
    .{ .title = "认领了 部门审批", .actor = "陆川", .time = "10-14 10:15", .icon = &L.hand },
    .{ .title = "部门审批：退回修改", .actor = "陆川", .time = "10-14 10:40", .tone = .warning, .icon = &L.corner_up_left, .description = "报价只有一家，请再比价一家后提交" },
    .{ .title = "修改申请：重新提交", .actor = "周宁", .time = "10-15 16:20", .tone = .success, .icon = &L.check, .attachments = true },
    .{ .title = "部门审批：同意", .actor = "陆川", .time = "10-16 09:05", .tone = .success, .icon = &L.check },
    .{ .title = "催办 预算核对", .actor = "周宁", .time = "10-19 09:30", .tone = .info, .icon = &L.bell_ring, .description = "供应商月底调价，麻烦尽快" },
    .{ .title = "预算核对 没人认领，转负责人指定", .actor = "系统", .time = "10-21 09:00", .tone = .warning, .icon = &L.hourglass },
    .{ .title = "指定 方圆 处理 预算核对", .actor = "韩笑", .time = "10-21 09:12", .tone = .accent, .icon = &L.user_check },
    .{ .title = "预算核对：核对无误（超时自动处理）", .actor = "系统", .time = "10-24 00:00", .tone = .info, .icon = &L.clock, .description = "超过时限，视为无异议" },
};

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{});
    defer card.end();
    var tl = g.timeline("流转记录", .{ .newest_first = true });
    defer tl.end();
    var i: usize = records.len;
    while (i > 0) {
        i -= 1;
        const r = records[i];
        const c = tl.item(r.title, .{ .actor = r.actor, .time = r.time, .tone = r.tone, .icon = r.icon, .description = r.description }) orelse continue;
        defer c.end();
        if (r.attachments) {
            const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
            defer row.end();
            _ = g.link("比价单.xlsx", .{});
            _ = g.link("报价-乙公司.pdf", .{});
        }
    }
    _ = std;
}
