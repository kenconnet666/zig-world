// 通知范围：同样勾上“生产中心”整枝加一个预算团队，三种取法提交的值不同；标签一行放不下时收进“+N”
const std = @import("std");
const kit = @import("kit");
const o = @import("orgs.zig");
pub const source = @embedFile("strategy.zig");

const Strategy = kit.tree_select.CheckedStrategy;
const strategies = [_]kit.ListOption(Strategy){
    .{ .value = .all, .label = "全部（默认）" },
    .{ .value = .parent, .label = "整枝只要父节点" },
    .{ .value = .child, .label = "只要叶子" },
};
/// 勾上的全部节点；按取法整理后才是提交的值
const initial = [_][]const u8{ "finance-budget", "mfg", "mfg-assembly", "mfg-testing", "mfg-packing" };

const State = struct {
    strategy: Strategy = .parent,
    shown: ?Strategy = null,
    scope: kit.KeySet = .{},
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.scope.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    // 换取法后按新的取法整理同一批勾选（演示用；实际表单里取法是固定的）
    if (s.shown != s.strategy) {
        s.scope.clear(g.gpa());
        for (initial) |k| {
            const leaf = !std.mem.eql(u8, k, "mfg");
            const take = switch (s.strategy) {
                .all => true,
                .parent => !std.mem.startsWith(u8, k, "mfg-"),
                .child => leaf,
            };
            if (take) s.scope.put(g.gpa(), k);
        }
        s.shown = s.strategy;
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var grp = g.toggleGroup("checkedStrategy", .{ .size = .sm, .required = true });
        defer grp.end();
        for (strategies) |it| _ = grp.option(it.label, &s.strategy, it.value, .{});
    }
    {
        const f = g.field("通知范围", .{ .description = "点标签的 × 取消整枝；Backspace 移除最后一个" });
        defer f.end();
        _ = g.treeSelect(o.Org, o.Orgs, "通知范围", &o.orgs, &s.scope, .{ .checked_strategy = s.strategy, .responsive_tags = true, .searchable = true, .clearable = true });
    }
    const p = g.paragraph(.{ .size = .sm, .tone = .muted });
    defer p.end();
    _ = g.text("提交的值：", .{});
    const joined = std.mem.join(g.core.arena(), "、", s.scope.keys()) catch "";
    g.code(if (joined.len > 0) joined else "—", .{});
}
