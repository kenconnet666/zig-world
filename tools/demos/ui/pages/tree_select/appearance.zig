// 前置图标、外观与状态：与 Select 同一套；disabled 让中心、部这一级不能选，只能选到团队
const kit = @import("kit");
const o = @import("orgs.zig");
pub const source = @embedFile("appearance.zig");

const L = kit.lucide;
/// 有子节点的（中心、部）不能选，只用来展开
const TeamsOnly = struct {
    pub const key = o.Orgs.key;
    pub const label = o.Orgs.label;
    pub const children = o.Orgs.children;
    pub fn disabled(org: *const o.Org) bool {
        return org.children != null;
    }
};

const State = struct { team: ?[]const u8 = null, department: ?[]const u8 = "finance", readonly: ?[]const u8 = "finance-settle", disabled: ?[]const u8 = "purchase" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 20 } });
    defer grid.end();
    {
        const f = g.field("承接团队", .{ .description = "中心、部这一级不能选" });
        defer f.end();
        _ = g.treeSelect(o.Org, TeamsOnly, "承接团队", &o.orgs, &s.team, .{ .icon = &L.users, .placeholder = "选择团队" });
    }
    {
        const f = g.field("variant=\"soft\" radius=\"full\"", .{});
        defer f.end();
        _ = g.treeSelect(o.Org, o.Orgs, "部门", &o.orgs, &s.department, .{ .icon = &L.building_2, .variant = .soft, .radius = .full, .clearable = true });
    }
    {
        const f = g.field("必填", .{ .required = true, .err = if (s.team == null) "请选择承接团队" else null });
        defer f.end();
        _ = g.treeSelect(o.Org, o.Orgs, "必填", &o.orgs, &s.team, .{ .placeholder = "选择团队" });
    }
    {
        const f = g.field("size=\"sm\"", .{});
        defer f.end();
        _ = g.treeSelect(o.Org, o.Orgs, "部门（小）", &o.orgs, &s.department, .{ .size = .sm });
    }
    {
        const f = g.field("只读", .{ .readonly = true, .description = "能聚焦、能看，不能打开" });
        defer f.end();
        _ = g.treeSelect(o.Org, o.Orgs, "只读", &o.orgs, &s.readonly, .{ .icon = &L.building_2 });
    }
    const f = g.field("不可用", .{ .disabled = true });
    defer f.end();
    _ = g.treeSelect(o.Org, o.Orgs, "不可用", &o.orgs, &s.disabled, .{});
}
