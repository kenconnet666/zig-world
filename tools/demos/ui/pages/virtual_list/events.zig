//! 事件日志按内容测高，前插一条可以验证当前阅读位置。
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("events.zig");

const State = struct {
    model: kit.virtual_list.MeasuredState = .{},
    keys: std.ArrayList(u64) = .empty,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.model.deinit(gpa);
        s.keys.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const card = g.card(.{ .padding = .none });
    defer card.end();
    {
        const bar = g.flex(.{ .layout = .{ .gap = .sm, .padding = .{ .all = .sm } } });
        defer bar.end();
        const add = g.button("前插一条", .{ .size = .sm, .variant = .outline, .tone = .neutral }).clicked;
        if (s.keys.items.len == 0 or add) {
            if (s.keys.items.len == 0) {
                s.keys.resize(g.gpa(), 10000) catch @panic("OOM");
                for (s.keys.items, 0..) |*key, i| key.* = i;
            }
            if (add) s.keys.insert(g.gpa(), 0, s.keys.items.len) catch @panic("OOM");
            s.model.replace(g.gpa(), s.keys.items, 32) catch @panic("invalid log keys");
        }
        if (g.button("跳到第 5000 条", .{ .size = .sm, .variant = .ghost }).clicked) _ = s.model.scrollToKey(4999, .start);
    }
    var list = g.measuredVirtualList("运行日志", &s.model, .{ .viewport = 352, .raw = .{ .height_px = 352 } });
    defer list.end();
    const messages = [_][]const u8{ "订单服务健康检查通过", "支付回调重试第 2 次", "缓存命中率 97.4%", "库存同步超时，已放入重试队列", "用户 1024 登录成功", "定时任务 report:daily 开始执行" };
    while (list.next()) |row| {
        defer row.end();
        const lines = g.flex(.{ .layout = .{ .direction = .column, .width = .fill, .padding = .{ .y = .xs, .x = .md } } });
        defer lines.end();
        _ = g.text(g.fmt("#{d}  {s}", .{ row.key + 1, messages[row.key % messages.len] }), .{ .size = .sm });
        if (row.key % messages.len == 5) _ = g.small("预计耗时 3 分钟，完成后会把结果推送到运营群。", .{ .tone = .muted });
    }
}
