// 选项是 ListOption（值、文字、图标、说明、分组、不可用），值可以是枚举、字符串……；可空的值有占位文字、可以清空；
// multiSelect 多选，已选的在触发框里显示成标签
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("assign.zig");

const L = kit.lucide;
const Kind = enum { bug, feature, chore, question };

const types = [_]kit.ListOption(Kind){
    .{ .value = .bug, .label = "缺陷", .icon = &L.bug, .description = "功能不符合预期" },
    .{ .value = .feature, .label = "需求", .icon = &L.lightbulb, .description = "新功能或改进" },
    .{ .value = .chore, .label = "杂项", .icon = &L.wrench, .description = "依赖升级、重构" },
    .{ .value = .question, .label = "咨询", .icon = &L.circle_dot, .disabled = true },
};

const members = [_]kit.ListOption([]const u8){
    .{ .value = "zyh", .label = "周一航", .group = "设计" },
    .{ .value = "xy", .label = "许悠", .group = "设计" },
    .{ .value = "lxm", .label = "林小满", .group = "前端" },
    .{ .value = "zhr", .label = "赵浩然", .group = "前端" },
    .{ .value = "cm", .label = "陈默", .group = "后端" },
};

const labels = [_]kit.ListOption([]const u8){
    .{ .value = "紧急", .label = "紧急" },
    .{ .value = "前端", .label = "前端" },
    .{ .value = "后端", .label = "后端" },
    .{ .value = "设计", .label = "设计" },
    .{ .value = "文档", .label = "文档" },
    .{ .value = "性能", .label = "性能" },
    .{ .value = "无障碍", .label = "无障碍" },
};

const State = struct {
    kind: Kind = .bug,
    assignee: ?[]const u8 = "lxm",
    tags: std.ArrayList([]const u8) = .empty,
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.tags.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.tags.appendSlice(g.gpa(), &.{ "前端", "无障碍" }) catch {};
        s.ready = true;
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const grid = g.grid(.{ .layout = .{ .min_item = .item_md, .gap = .md } });
        defer grid.end();
        {
            const f = g.field("类型", .{});
            defer f.end();
            _ = g.select("类型", &s.kind, &types, .{});
        }
        const f = g.field("负责人", .{});
        defer f.end();
        // 作用域写法自定义选项内容：头像加名字
        var sc = g.selectScope("负责人", &s.assignee, &members, .{ .placeholder = "未分配", .clearable = true });
        while (sc.next()) |row| {
            defer row.end();
            _ = g.avatar(row.item.label, .{ .size = .xs });
            _ = g.text(row.item.label, .{});
        }
        _ = sc.end();
    }
    {
        const f = g.field("标签", .{ .description = "多选：已选的在触发框里显示成标签" });
        defer f.end();
        _ = g.multiSelect("标签", &s.tags, &labels, .{ .clearable = true });
    }
    const joined = std.mem.join(g.core.arena(), "、", s.tags.items) catch "";
    _ = g.small(g.fmt("{s} · {s} · {s}", .{ @tagName(s.kind), s.assignee orelse "未分配", if (joined.len > 0) joined else "无标签" }), .{ .tone = .muted });
}
