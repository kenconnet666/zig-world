// 数据驱动的侧栏菜单：一棵树交给 navMenu；示例里不真的换页，用一个状态当“当前页”
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("menu_tree.zig");
const L = kit.lucide;
const Item = kit.nav_list.MenuItem;

const State = struct { path: []const u8 = "降本项目", top: kit.nav_list.TopLevel = .section };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const at = struct {
        fn f(st: *State, name: []const u8) bool {
            return std.mem.eql(u8, st.path, name);
        }
    }.f;
    const menu = [_]Item{
        .{ .label = "首页", .icon = &L.house, .current = at(s, "首页") },
        .{ .label = "降本管理", .icon = &L.boxes, .children = &.{
            .{ .label = "降本项目", .badge = 3, .current = at(s, "降本项目") },
            .{ .label = "台账", .icon = &L.clipboard_list, .current = at(s, "台账") },
            .{ .label = "已停用的入口", .disabled = true },
        } },
        .{ .label = "系统", .icon = &L.settings, .children = &.{
            .{ .label = "用户与角色", .current = at(s, "用户与角色") },
            .{ .label = "数据字典", .children = &.{.{ .label = "字典类型", .current = at(s, "字典类型") }} },
        } },
        // 后端返回的目录下没有该用户能看的页面：不显示
        .{ .label = "审批", .group = true },
    };
    const row = g.flex(.{ .layout = .{ .gap = .lg, .align_items = .start, .wrap = .on } });
    defer row.end();
    {
        var card = g.card(.{ .padding = .sm, .raw = .{ .width_px = 16 * 16 } });
        defer card.end();
        if (g.navMenu("主菜单", &menu, .{ .top_level = s.top })) |it| s.path = it.label;
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var grp = g.toggleGroup("顶层目录", .{ .required = true, .size = .sm });
        defer grp.end();
        _ = grp.option("小节", &s.top, kit.nav_list.TopLevel.section, .{});
        _ = grp.option("分组", &s.top, kit.nav_list.TopLevel.group, .{});
    }
    _ = g.small(g.fmt("当前页：{s}", .{s.path}), .{ .tone = .muted });
}
