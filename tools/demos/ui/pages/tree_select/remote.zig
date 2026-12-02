// 远程搜索：filter = false，按 opened / text_changed 去“服务端”查，服务端返回命中的节点连同它们的上级，结果全部展开；
// items 一开始放上已选节点的那一枝（编辑页从详情接口拿到），触发框一开始就有文字
const std = @import("std");
const kit = @import("kit");
const o = @import("orgs.zig");
pub const source = @embedFile("remote.zig");

const State = struct {
    org: ?[]const u8 = "finance-settle",
    query: std.ArrayList(u8) = .empty,
    /// 结果放在自己的分配器里，换结果时整个丢掉
    arena: ?std.heap.ArenaAllocator = null,
    items: []const o.Org = &.{},
    /// 模拟服务端：请求后约 0.4 秒返回（输入停下 0.3 秒才请求）
    due: ?f64 = null,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.query.deinit(gpa);
        if (s.arena) |*a| a.deinit();
    }
};

/// 只留命中的节点与它们的上级（裁掉没有命中的分枝）
fn prune(a: std.mem.Allocator, nodes: []const o.Org, ctx: anytype, comptime hit: fn (@TypeOf(ctx), *const o.Org) bool) []const o.Org {
    var out: std.ArrayList(o.Org) = .empty;
    for (nodes) |*n| {
        const kids = prune(a, n.children orelse &.{}, ctx, hit);
        if (!hit(ctx, n) and kids.len == 0) continue;
        out.append(a, .{ .id = n.id, .name = n.name, .children = if (kids.len > 0) kids else null }) catch break;
    }
    return out.items;
}

fn nameHas(q: []const u8, n: *const o.Org) bool {
    return std.mem.find(u8, n.name, q) != null;
}
fn idIs(id: []const u8, n: *const o.Org) bool {
    return std.mem.eql(u8, n.id, id);
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.core.input.time;
    if (s.arena == null) {
        s.arena = .init(g.gpa());
        s.items = prune(s.arena.?.allocator(), &o.orgs, @as([]const u8, "finance-settle"), idIs);
    }
    if (s.due) |due| if (now >= due) {
        s.due = null;
        _ = s.arena.?.reset(.retain_capacity);
        const q = std.mem.trim(u8, s.query.items, " ");
        s.items = if (q.len > 0) prune(s.arena.?.allocator(), &o.orgs, q, nameHas) else &o.orgs;
    } else g.core.wakeAt(due);

    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer col.end();
    {
        const f = g.field("归口部门", .{ .description = "打开后输入“团队”：服务端返回命中的节点与它们的上级" });
        defer f.end();
        const r = g.treeSelect(o.Org, o.Orgs, "归口部门", s.items, &s.org, .{ .searchable = true, .clearable = true, .filter = false, .input_text = &s.query, .loading = s.due != null and s.items.len == 0 });
        if (r.opened) s.due = now + 0.4;
        if (r.text_changed) s.due = now + 0.7;
    }
    const p = g.paragraph(.{ .size = .sm, .tone = .muted });
    defer p.end();
    _ = g.text("值：", .{});
    g.code(s.org orelse "—", .{});
}
