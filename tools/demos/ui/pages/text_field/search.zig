// 搜索框：文字每敲一个字都更新（本地过滤用它）；committed 只在停手、回车、清空时为真（发请求用它）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("search.zig");

const parts = [_][]const u8{ "显示器支架", "支架底座", "铰链盖板", "夹持环", "加强筋", "防尘罩" };

const State = struct {
    keyword: std.ArrayList(u8) = .empty,
    /// 最近三次“查询”
    requests: [3][]const u8 = @splat(""),
    count: usize = 0,
    buf: [3][64]u8 = undefined,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.keyword.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    if (g.searchField(&s.keyword, .{ .placeholder = "搜索零件", .a11y = .{ .label = "搜索零件" } }).committed) {
        // 留最近三次（对面 onSearch 的记录）
        const text = if (s.keyword.items.len > 0) s.keyword.items else "（清空）";
        const slot = s.count % 3;
        const n = @min(text.len, s.buf[slot].len);
        @memcpy(s.buf[slot][0..n], text[0..n]);
        s.requests[slot] = s.buf[slot][0..n];
        s.count += 1;
    }
    {
        const list = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer list.end();
        const kw = std.mem.trim(u8, s.keyword.items, " ");
        for (parts) |p| if (std.mem.find(u8, p, kw) != null) {
            _ = g.text(p, .{});
        };
    }
    var w_buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&w_buf);
    if (s.count == 0) w.writeAll("还没有") catch {} else {
        const shown = @min(s.count, 3);
        var i: usize = 0;
        while (i < shown) : (i += 1) {
            if (i > 0) w.writeAll("、") catch {};
            w.writeAll(s.requests[(s.count - shown + i) % 3]) catch {};
        }
    }
    _ = g.text(g.core.fmt("列表跟着每个字过滤；committed 只在停手 0.3 秒、回车、清空时为真，最近几次：{s}", .{w.buffered()}), .{ .size = .sm, .tone = .muted });
}
