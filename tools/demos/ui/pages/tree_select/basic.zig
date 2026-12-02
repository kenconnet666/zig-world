// 单选：从组织机构树里选提出单位，可搜索；多选：勾选责任团队，勾上一个中心就是整枝，触发框里只列最上层
const std = @import("std");
const kit = @import("kit");
const o = @import("orgs.zig");
pub const source = @embedFile("basic.zig");

const State = struct {
    org: ?[]const u8 = "rd-frontend",
    teams: kit.KeySet = .{},
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.teams.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        for ([_][]const u8{ "mfg", "mfg-assembly", "mfg-testing", "mfg-packing", "finance-budget" }) |k| s.teams.put(g.gpa(), k);
        s.ready = true;
    }
    const grid = g.grid(.{ .layout = .{ .min_item = .item_lg, .gap = .lg } });
    defer grid.end();
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer col.end();
        {
            const f = g.field("提出单位", .{ .description = "打开后输入“团队”试试：命中节点的上级一起展开" });
            defer f.end();
            _ = g.treeSelect(o.Org, o.Orgs, "提出单位", &o.orgs, &s.org, .{ .searchable = true, .clearable = true });
        }
        value(g, "值：", s.org orelse "—");
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer col.end();
    {
        const f = g.field("责任团队（多选）", .{});
        defer f.end();
        _ = g.treeSelect(o.Org, o.Orgs, "责任团队（多选）", &o.orgs, &s.teams, .{ .searchable = true, .clearable = true });
    }
    const joined = std.mem.join(g.core.arena(), "、", s.teams.keys()) catch "";
    value(g, "勾上的全部：", if (joined.len > 0) joined else "—");
}

fn value(g: *kit.Gui, title: []const u8, v: []const u8) void {
    const p = g.paragraph(.{ .size = .sm, .tone = .muted });
    defer p.end();
    _ = g.text(title, .{});
    g.code(v, .{});
}
