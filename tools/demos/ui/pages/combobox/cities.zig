// 本地筛选与远程搜索：远程时不过滤（filter = false），输入停下 0.3 秒后“请求”，只采用最后一次
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("cities.zig");

const names = [_][]const u8{ "北京", "上海", "广州", "深圳", "杭州", "南京", "苏州", "成都", "重庆", "武汉", "西安", "天津", "长沙", "郑州", "青岛", "厦门", "宁波", "合肥", "福州", "昆明", "大连", "沈阳", "哈尔滨", "济南", "无锡", "东莞", "佛山", "珠海", "南宁", "贵阳" };
const cities = blk: {
    var out: [names.len]kit.ListOption([]const u8) = undefined;
    for (names, &out) |n, *o| o.* = .{ .value = n, .label = n };
    break :blk out;
};
const users = [_][]const u8{ "zhouyihang", "linxiaoman", "chenmo", "xuyou", "wangqing", "zhaohaoran", "sunsiyuan", "liyutong" };

const State = struct {
    city: ?[]const u8 = null,
    user: ?[]const u8 = null,
    keyword: std.ArrayList(u8) = .empty,
    /// 假的远程搜索：输入停下 0.3 秒后返回包含关键词的用户名（新的输入把还没返回的那次顶掉）
    due: ?f64 = null,
    results: [users.len]kit.ListOption([]const u8) = undefined,
    count: usize = 0,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.keyword.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.core.input.time;
    if (s.due) |due| {
        if (now >= due) {
            s.due = null;
            s.count = 0;
            if (s.keyword.items.len > 0) for (users) |u| if (std.ascii.findIgnoreCase(u, s.keyword.items) != null) {
                s.results[s.count] = .{ .value = u, .label = u };
                s.count += 1;
            };
        } else g.core.wakeAt(due);
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const f = g.field("城市", .{ .description = "本地过滤：输入“州”试试" });
        defer f.end();
        _ = g.combobox("城市", &s.city, &cities, .{ .clearable = true, .placeholder = "输入或选择" });
    }
    {
        const f = g.field("成员", .{ .description = "远程搜索：输入停下 300 ms 后请求，只采用最后一次" });
        defer f.end();
        const r = g.combobox("成员", &s.user, s.results[0..s.count], .{
            .input_text = &s.keyword,
            .filter = false,
            .loading = s.due != null,
            .placeholder = "输入用户名",
            .empty = if (s.keyword.items.len > 0) "没有匹配的成员" else "输入关键词开始搜索",
        });
        if (r.text_changed) s.due = now + 0.3;
    }
    _ = g.small(g.core.fmt("城市：{s} · 成员：{s}", .{ s.city orelse "未选", s.user orelse "未选" }), .{ .tone = .muted });
}
