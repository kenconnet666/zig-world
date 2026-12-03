// 远程搜索加分页：按名称或编码搜，每页 20 家（这里用 0.5 秒模拟请求）；滚到列表末尾时取下一页，骨架接在已有的选项后面
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("suppliers.zig");

const Option = kit.ListOption([]const u8);
const cities = [_][]const u8{ "苏州", "宁波", "东莞", "成都", "西安", "沈阳", "青岛", "无锡" };
const marks = [_][]const u8{ "恒", "华", "瑞", "鑫", "永" };
const trades = [_][]const u8{ "精工", "液压", "紧固件", "电子", "包装", "模具", "轴承", "铸造" };
/// 全部供应商：值是编码（S0001…）、文字是名称
const suppliers = blk: {
    @setEvalBranchQuota(200_000);
    var out: [cities.len * marks.len * trades.len]Option = undefined;
    for (cities, 0..) |city, c| for (marks, 0..) |mark, m| for (trades, 0..) |trade, t| {
        const k = c * 40 + m * 8 + t;
        out[k] = .{ .value = std.fmt.comptimePrint("S{d:0>4}", .{k + 1}), .label = city ++ mark ++ trade ++ "有限公司" };
    };
    break :blk out;
};
const page_size = 20;

const State = struct {
    picked: ?[]const u8 = null,
    keyword: std.ArrayList(u8) = .empty,
    /// 已经取回来的几页；下一页的页码（没有更多时为 null）
    results: std.ArrayList(Option) = .empty,
    next: ?usize = null,
    /// 请求中：哪一页、用的搜索词、什么时候回来
    page: usize = 0,
    query: std.ArrayList(u8) = .empty,
    done_at: ?f64 = null,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.keyword.deinit(gpa);
        s.results.deinit(gpa);
        s.query.deinit(gpa);
    }

    /// 发起请求（之前没回来的作废）：第一页先清掉旧结果
    fn request(s: *State, g: *kit.Gui, page: usize) void {
        const gpa = g.gpa();
        if (page == 1) {
            s.results.clearRetainingCapacity();
            s.next = null;
        }
        s.page = page;
        s.query.clearRetainingCapacity();
        s.query.appendSlice(gpa, std.mem.trim(u8, s.keyword.items, " ")) catch {};
        const now = g.input().time;
        s.done_at = now + 0.5;
        g.core.wakeAt(now + 0.5);
    }

    /// 请求回来了：按名称或编码（忽略大小写）筛出这一页，接在后面
    fn receive(s: *State, gpa: std.mem.Allocator) void {
        var matched: usize = 0;
        for (suppliers) |sp| {
            if (s.query.items.len > 0 and std.mem.find(u8, sp.label, s.query.items) == null and std.ascii.findIgnoreCase(sp.value, s.query.items) == null) continue;
            if (matched >= (s.page - 1) * page_size and matched < s.page * page_size) s.results.append(gpa, sp) catch {};
            matched += 1;
        }
        s.next = if (s.page * page_size < matched) s.page + 1 else null;
        s.done_at = null;
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.done_at) |at| {
        if (g.input().time >= at) s.receive(g.gpa()) else g.core.wakeAt(at);
    }
    const f = g.field("供应商", .{ .description = g.fmt("共 {d} 家，每次取 {d} 家", .{ suppliers.len, page_size }) });
    defer f.end();
    const busy = s.done_at != null;
    var sc = g.selectScope("供应商", &s.picked, s.results.items, .{
        .searchable = true,
        .search_text = &s.keyword,
        .filter = false,
        .loading = busy and s.page == 1,
        .loading_more = busy and s.page > 1,
        .clearable = true,
        .placeholder = "搜索名称或编码",
    });
    // 选项：名称后面跟着等宽的编码
    while (sc.next()) |row| {
        defer row.end();
        const p = g.paragraph(.{});
        defer p.end();
        _ = g.text(row.item.label, .{});
        _ = g.text(" ", .{});
        _ = g.small(row.item.value, .{ .tone = .muted, .mono = true });
    }
    const r = sc.end();
    // 打开时、搜索词变了取第一页；滚到末尾且还有下一页时取下一页
    if (r.search_changed or (r.opened and s.results.items.len == 0 and !busy)) {
        s.request(g, 1);
    } else if (r.reached_end and !busy) if (s.next) |n| s.request(g, n);
}
