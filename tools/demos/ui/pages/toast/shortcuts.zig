// 快捷方法；同一个 key 只留一条（连点保存不会堆一摘）；先 loading、完成后原地换成结果；关闭事件里有原因
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("shortcuts.zig");

const L = kit.lucide;

const State = struct {
    toaster: kit.Toaster,
    export_at: ?f64 = null,
    log: std.ArrayList(u8) = .empty,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.toaster.deinit();
        s.log.deinit(gpa);
    }
};

fn record(g: *kit.Gui, s: *State, line: []const u8) void {
    if (s.log.items.len > 0) s.log.insertSlice(g.gpa(), 0, "；") catch {};
    s.log.insertSlice(g.gpa(), 0, line) catch {};
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{ .toaster = .init(g.gpa(), .{}) });
    const now = g.input().time;
    if (s.export_at) |t0| {
        if (now - t0 >= 1.5) {
            s.export_at = null;
            _ = s.toaster.success("对账单已导出", .{ .key = "export", .description = "共 1,284 行，已保存到下载目录" });
        } else g.core.wakeAt(t0 + 1.5);
    }
    // 关闭事件：导出、同步两条记下原因
    while (s.toaster.nextClosed()) |c| {
        const why = if (c.reason == .timeout) "到时" else "手动";
        if (std.mem.eql(u8, c.key(), "export")) record(g, s, g.fmt("导出通知关闭：{s}", .{why}));
        if (std.mem.eql(u8, c.key(), "sync")) record(g, s, g.fmt("同步通知关闭：{s}", .{why}));
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        // 连点几次也只有一条：同一个 key 换掉原来的那条并重新计时
        if (g.button("保存草稿（连点试试）", .{ .size = .sm, .variant = .soft, .tone = .success, .icon = &L.save }).clicked)
            _ = s.toaster.success("草稿已保存", .{ .key = "draft" });
        if (g.button("导出（loading → success）", .{ .size = .sm, .variant = .surface, .tone = .neutral, .icon = &L.download }).clicked and s.export_at == null) {
            _ = s.toaster.loading("正在导出 10 月对账单", .{ .key = "export" });
            s.export_at = now;
        }
        if (g.button("同步失败", .{ .size = .sm, .variant = .soft, .tone = .danger, .icon = &L.refresh_cw }).clicked)
            _ = s.toaster.@"error"("同步失败", .{ .key = "sync", .description = "服务器暂时不可用，稍后会自动重试" });
    }
    _ = g.small(if (s.log.items.len > 0) s.log.items else "关闭事件的记录显示在这里", .{ .tone = .muted });
    _ = g.toaster(&s.toaster, .{ .placement = .bottom_end });
}
