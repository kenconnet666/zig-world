// 打开时才去取选项（请求期间列表里是骨架行，这里用 0.9 秒模拟）；作用域写法自定义触发框里的已选内容和每个选项
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("members.zig");

const Member = struct { id: []const u8, name: []const u8, role: []const u8 };
const directory = [_]Member{
    .{ .id = "zyh", .name = "周一航", .role = "设计" },
    .{ .id = "xy", .name = "许悠", .role = "设计" },
    .{ .id = "lxm", .name = "林小满", .role = "前端" },
    .{ .id = "zhr", .name = "赵浩然", .role = "前端" },
    .{ .id = "cm", .name = "陈默", .role = "后端" },
    .{ .id = "wq", .name = "王晴", .role = "测试" },
};
/// 选项的分组来自角色
const options = blk: {
    var out: [directory.len]kit.ListOption([]const u8) = undefined;
    for (directory, &out) |d, *o| o.* = .{ .value = d.id, .label = d.name, .group = d.role };
    break :blk out;
};

fn find(id: []const u8) ?Member {
    for (directory) |d| if (std.mem.eql(u8, d.id, id)) return d;
    return null;
}

const State = struct {
    picked: std.ArrayList([]const u8) = .empty,
    /// 成员列表已经取回来了；请求回来的时刻（请求中）
    loaded: bool = false,
    done_at: ?f64 = null,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.picked.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.input().time;
    if (s.done_at) |at| {
        if (now >= at) {
            s.loaded = true;
            s.done_at = null;
        } else g.core.wakeAt(at);
    }
    const f = g.field("项目成员", .{ .description = "打开时才加载成员列表" });
    defer f.end();
    const items: []const kit.ListOption([]const u8) = if (s.loaded) &options else &.{};
    var sc = g.multiSelectScope("项目成员", &s.picked, items, .{ .clearable = true, .placeholder = "添加成员", .loading = s.done_at != null });
    // 触发框里：前三个人的头像叠放，再是名字（多于三个写“…等 N 人”）
    if (sc.value()) {
        const picked = s.picked.items;
        {
            var grp = g.avatarGroup("已选成员", .{});
            defer grp.end();
            for (picked[0..@min(3, picked.len)]) |id| _ = g.avatar(if (find(id)) |m| m.name else id, .{ .size = .xs });
        }
        var w: std.Io.Writer.Allocating = .init(g.core.arena());
        if (picked.len > 3) {
            w.writer.print("{s} 等 {d} 人", .{ if (find(picked[0])) |m| m.name else picked[0], picked.len }) catch {};
        } else for (picked, 0..) |id, k| w.writer.print("{s}{s}", .{ if (k > 0) "、" else "", if (find(id)) |m| m.name else id }) catch {};
        _ = g.text(w.written(), .{ .size = .sm });
    }
    // 每个选项：头像、名字和角色
    while (sc.next()) |row| {
        defer row.end();
        const m = find(row.item.value) orelse continue;
        _ = g.avatar(m.name, .{ .size = .sm });
        const col = g.flex(.{ .layout = .{ .direction = .column } });
        defer col.end();
        _ = g.text(m.name, .{ .size = .sm });
        _ = g.small(m.role, .{ .tone = .muted });
    }
    // 第一次打开时发请求
    if (sc.end().opened and !s.loaded and s.done_at == null) {
        s.done_at = now + 0.9;
        g.core.wakeAt(now + 0.9);
    }
}
