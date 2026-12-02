//! 一万条联系人；只在初始化或搜索词变化时提交数据顺序，普通帧只构建可见项。
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("contacts.zig");

const State = struct {
    model: kit.virtual_list.MeasuredState = .{},
    query: std.ArrayList(u8) = .empty,
    initialized: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.model.deinit(gpa);
        s.query.deinit(gpa);
    }
};
const surnames = [_][]const u8{ "赵", "钱", "孙", "李", "周", "吴", "郑", "王", "冯", "陈", "褚", "卫", "蒋", "沈", "韩", "杨", "朱", "秦", "尤", "许", "何", "吕", "施", "张", "孔", "曹", "严", "华", "金", "魏", "陶", "姜" };
const names = [_][]const u8{ "小满", "一航", "默", "悠", "晴", "浩然", "思远", "雨桐", "子墨", "若溪", "安" };
const teams = [_][]const u8{ "设计中心", "研发部", "市场部", "财务部", "客服部" };

fn fullName(buf: []u8, i: usize) []const u8 {
    return std.mem.print(buf, "{s}{s}", .{ surnames[i % surnames.len], names[i % names.len] }) catch unreachable;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const card = g.card(.{ .padding = .none });
    defer card.end();
    {
        const bar = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .md, .padding = .{ .y = .sm, .x = .md } } });
        defer bar.end();
        const input = g.textField("搜索联系人", &s.query, .{ .clearable = true, .placeholder = "姓名或电话", .raw = .{ .width_px = 182 } });
        if (!s.initialized or input.changed) {
            var keys: std.ArrayList(u64) = .empty;
            const arena = g.core.arena();
            for (0..10000) |i| {
                if (s.query.items.len != 0) {
                    var buf: [32]u8 = undefined;
                    if (std.mem.find(u8, fullName(&buf, i), s.query.items) == null) {
                        const phone = std.mem.print(&buf, "138{d:0>8}", .{i}) catch unreachable;
                        if (std.mem.find(u8, phone, s.query.items) == null) continue;
                    }
                }
                keys.append(arena, i) catch @panic("OOM");
            }
            s.model.replace(g.gpa(), keys.items, 56) catch @panic("invalid contact keys");
            s.initialized = true;
        }
        const count = s.model.count();
        const total = if (count < 1000) g.fmt("{d}", .{count}) else g.fmt("{d},{d:0>3}", .{ count / 1000, count % 1000 });
        _ = g.small(g.fmt("共 {s} 人", .{total}), .{ .tone = .muted });
    }
    var list = g.measuredVirtualList("联系人", &s.model, .{ .raw = .{ .height_px = 352 }, .viewport = 352, .overscan = 3 });
    defer list.end();
    if (list.count == 0) _ = g.text(g.fmt("没有找到“{s}”", .{s.query.items}), .{ .tone = .muted, .layout = .{ .padding = .{ .all = .md } } });
    while (list.next()) |row| {
        defer row.end();
        const i: usize = @intCast(row.key);
        var buf: [32]u8 = undefined;
        const name = g.fmt("{s}", .{fullName(&buf, i)});
        const body = g.flex(.{ .layout = .{ .width = .fill, .align_items = .center, .gap = .md, .padding = .{ .y = .sm, .x = .md } } });
        defer body.end();
        _ = g.avatar(name, .{ .size = .sm, .decorative = true });
        const lines = g.flex(.{ .layout = .{ .direction = .column } });
        defer lines.end();
        _ = g.text(name, .{ .text = .{ .weight = .medium } });
        _ = g.small(g.fmt("{s} · 138{d:0>8}", .{ teams[i % teams.len], i }), .{ .tone = .muted });
    }
}
