// 远程搜索：加载中选项换成骨架行（不另加进度条）；没有结果时自己写空状态；点选报在 end() 的返回值里（再点已选的也算）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("remote.zig");

const people = [_][]const u8{ "林小满", "周一航", "陈默", "许悠", "王晴", "赵子墨", "孙可", "李想" };

const State = struct {
    query: std.ArrayList(u8) = .empty,
    /// 模拟接口：输入停下 0.6 秒后返回（按上一次返回时的搜索词过滤）
    asked: [32]u8 = undefined,
    asked_len: usize = 0,
    due: ?f64 = null,
    results: [people.len]kit.ListOption([]const u8) = undefined,
    count: usize = 0,
    ready: bool = false,
    picked: ?[]const u8 = null,
    last_pick: ?[]const u8 = null,
    picks: u32 = 0,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.query.deinit(gpa);
    }

    fn answer(s: *State, text: []const u8) void {
        s.count = 0;
        const q = std.mem.trim(u8, text, " ");
        for (people) |p| if (std.mem.find(u8, p, q) != null) {
            s.results[s.count] = .{ .value = p, .label = p };
            s.count += 1;
        };
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.core.input.time;
    if (!s.ready) {
        s.ready = true;
        s.answer("");
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var c = g.card(.{ .padding = .sm });
        defer c.end();
        const inner = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer inner.end();
        if (g.searchField(&s.query, .{ .variant = .soft, .placeholder = "搜索成员" }).changed) s.due = now + 0.6;
        if (s.due) |due| {
            if (now >= due) {
                s.answer(s.query.items);
                s.due = null;
            } else g.core.wakeAt(due);
        }
        var lb = g.listbox("成员", &s.picked, s.results[0..s.count], .{ .loading = s.due != null });
        if (lb.emptySlot()) {
            var e = g.empty(.{ .size = .sm, .title = "没有找到", .description = g.core.fmt("没有名字含“{s}”的成员", .{s.query.items}) });
            defer e.end();
            e.action();
            if (g.button("清空搜索", .{ .size = .sm, .variant = .soft }).clicked) {
                s.query.clearRetainingCapacity();
                s.answer("");
            }
        }
        if (lb.end().picked) |p| {
            s.last_pick = p;
            s.picks += 1;
        }
    }
    _ = g.small(if (s.last_pick) |p| g.core.fmt("最后点选：{s}（第 {d} 次）", .{ p, s.picks }) else "最后点选：无", .{ .tone = .muted });
}
