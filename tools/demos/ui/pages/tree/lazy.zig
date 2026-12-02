// 组织架构：子部门展开时才去“服务端”取（t.load 报告要取的节点，取回前显示转圈）；已停用的部门可以展开、不能选中；
// 行里自己写内容：名字后面加人数
const std = @import("std");
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("lazy.zig");

const Department = struct {
    id: []const u8,
    name: []const u8,
    people: u32,
    has_teams: bool,
    retired: bool = false,
    teams: ?[]const Department = null,
};

const Org = struct {
    pub fn key(d: *const Department) []const u8 {
        return d.id;
    }
    pub fn label(d: *const Department) []const u8 {
        return d.name;
    }
    pub fn children(d: *const Department) ?[]const Department {
        return d.teams;
    }
    pub fn hasChildren(d: *const Department) bool {
        return d.has_teams;
    }
    pub fn disabled(d: *const Department) bool {
        return d.retired;
    }
    pub fn icon(d: *const Department, _: bool) ?*const ui.Vector {
        return if (d.has_teams) &kit.lucide.building_2 else &kit.lucide.users;
    }
};

/// 模拟的服务端：按部门取下一级，0.6 秒后返回
const Fetch = struct { index: usize, at: f64 };

const State = struct {
    tree: kit.TreeState = .{},
    departments: [4]Department = .{
        .{ .id = "product", .name = "产品部", .people = 24, .has_teams = true },
        .{ .id = "rd", .name = "研发部", .people = 86, .has_teams = true },
        .{ .id = "market", .name = "市场部", .people = 15, .has_teams = true },
        .{ .id = "legal", .name = "法务部（已停用）", .people = 0, .has_teams = false, .retired = true },
    },
    teams: [4][4]Department = undefined,
    names: [4][4][48]u8 = undefined,
    ids: [4][4][16]u8 = undefined,
    pending: [4]?f64 = .{ null, null, null, null },
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.tree.deinit(gpa);
    }

    fn fill(s: *State, i: usize) void {
        const parent = &s.departments[i];
        const base = parent.name[0 .. parent.name.len - "部".len];
        for ([_][]const u8{ "产品", "设计", "研发", "测试" }, 0..) |n, k| {
            s.teams[i][k] = .{
                .id = std.fmt.bufPrint(&s.ids[i][k], "{s}-{d}", .{ parent.id, k }) catch "",
                .name = std.fmt.bufPrint(&s.names[i][k], "{s}{s}组", .{ base, n }) catch "",
                .people = 3 + @as(u32, @intCast((k * 7 + parent.people) % 9)),
                .has_teams = false,
                .retired = k == 3 and std.mem.eql(u8, parent.id, "rd"),
            };
        }
        parent.teams = &s.teams[i];
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.core.input.time;
    for (&s.pending, 0..) |*p, i| if (p.*) |at| {
        if (now >= at) {
            s.fill(i);
            p.* = null;
        } else g.core.wakeAt(at);
    };
    var c = g.card(.{ .padding = .sm });
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var t = g.tree(Department, Org, "组织架构", &s.departments, &s.tree, .{ .selection = .single, .indent = 1.5, .raw = .{ .max_height_px = 16 * 16 } });
        defer t.end();
        if (t.load) |node| for (&s.departments, 0..) |*d, i| if (d == node) {
            s.pending[i] = now + 0.6;
            g.core.wakeAt(now + 0.6);
        };
        while (t.next()) |row| {
            defer row.end();
            _ = g.text(row.node.name, .{});
            _ = g.badge(g.core.fmt("{d} 人", .{row.node.people}), .{ .size = .sm, .variant = .soft, .tone = .neutral, .layout = .{ .margin = .{ .left = .xs } } });
        }
    }
    const sel = if (s.tree.selected.count() > 0) g.core.fmt("选中了 {s}", .{s.tree.selected.keys()[0]}) else "展开部门时才加载下面的小组";
    _ = g.small(sel, .{ .tone = .muted });
}
