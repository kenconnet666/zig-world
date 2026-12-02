// 远程搜索：input_text 拿到输入去“服务端”查，filter = false 表示 items 就是结果；查询期间 loading，晚到的旧结果丢掉
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("remote.zig");

const customers = [_][]const u8{ "林小满", "周一航", "陈思远", "王可欣", "赵子墨", "孙若溪" };
const statuses = [_][]const u8{ "待付款", "已发货", "已完成" };

const State = struct {
    open: bool = false,
    keyword: std.ArrayList(u8) = .empty,
    /// 模拟服务端：输入停下后 0.45 秒返回
    due: ?f64 = 0,
    results: [20]kit.ListOption(usize) = undefined,
    labels: [20][64]u8 = undefined,
    descs: [20][24]u8 = undefined,
    count: usize = 0,
    picked: ?usize = null,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.keyword.deinit(gpa);
    }
};

fn orderId(i: usize) usize {
    return 10200 + i * 7;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.core.input.time;
    if (s.due) |due| if (now >= due) {
        s.due = null;
        s.count = 0;
        const text = std.mem.trim(u8, s.keyword.items, " ");
        for (0..60) |i| {
            if (s.count == s.results.len) break;
            var idb: [16]u8 = undefined;
            const id = std.fmt.bufPrint(&idb, "A-{d}", .{orderId(i)}) catch unreachable;
            const customer = customers[i % customers.len];
            if (text.len > 0 and std.ascii.findIgnoreCase(id, text) == null and std.mem.find(u8, customer, text) == null) continue;
            const label = std.fmt.bufPrint(&s.labels[s.count], "{s} · {s}", .{ id, customer }) catch unreachable;
            const desc = std.fmt.bufPrint(&s.descs[s.count], "¥{d}", .{120 + (i * 389) % 2400}) catch unreachable;
            s.results[s.count] = .{ .value = i, .label = label, .description = desc, .group = statuses[i % statuses.len] };
            s.count += 1;
        }
    } else g.core.wakeAt(due);
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    if (kit.button.button(g, "搜索订单", .{ .variant = .outline, .tone = .neutral, .icon = &kit.lucide.search }).clicked) s.open = true;
    const r = g.commandPalette(&s.open, s.results[0..s.count], .{ .input_text = &s.keyword, .filter = false, .loading = s.due != null, .hotkey = .{}, .trigger = false, .label = "搜索订单", .placeholder = "订单号或客户名" });
    if (r.text_changed) s.due = now + 0.45;
    if (r.picked) |i| s.picked = i;
    if (s.picked) |i| {
        _ = g.small(g.core.fmt("打开了订单 A-{d}（{s}，{s}）", .{ orderId(i), customers[i % customers.len], statuses[i % statuses.len] }), .{ .tone = .muted });
    } else _ = g.small("每次输入都向“服务端”查询，结果约半秒后到", .{ .tone = .muted });
}
