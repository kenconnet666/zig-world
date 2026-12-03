// 侧栏宽度由应用选择，紧凑状态由 NavList 提供给所有后代；分组悬停时子项从右边弹出来。
const kit = @import("kit");
pub const source = @embedFile("compact.zig");
const L = kit.lucide;

pub fn demo(g: *kit.Gui) void {
    const State = struct { compact: bool = true, current: usize = 1 };
    const s = g.state(State, g.core.scopeId(0), .{});
    const column = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer column.end();
    _ = g.switch_("只显示图标", &s.compact, .{});
    var card = g.card(.{ .padding = .xs, .raw = .{ .width_px = if (s.compact) 56 else 240 } });
    defer card.end();
    const nav = g.navList("销售管理", .{ .compact = s.compact });
    defer nav.end();
    if (g.navItem("首页", .{ .icon = &L.house, .current = s.current == 0 }).clicked) s.current = 0;
    if (g.navGroup("审批", .{ .icon = &L.clipboard_check, .current = s.current == 5 or s.current == 6 })) |grp| {
        defer grp.end();
        if (g.navItem("待我审批", .{ .badge = 4, .current = s.current == 5 }).clicked) s.current = 5;
        if (g.navItem("我发起的", .{ .current = s.current == 6 }).clicked) s.current = 6;
    }
    {
        const group = g.navSection("项目", .{ .icon = &L.folder_kanban });
        defer group.end();
        if (g.navItem("单价台账", .{ .icon = &L.wrench, .current = s.current == 1 }).clicked) s.current = 1;
        if (g.navItem("库存台账", .{ .icon = &L.gauge, .current = s.current == 2 }).clicked) s.current = 2;
    }
    {
        const group = g.navSection("收益", .{ .icon = &L.circle_dollar_sign });
        defer group.end();
        if (g.navItem("财务复核", .{ .icon = &L.badge_check, .badge = 12, .current = s.current == 3 }).clicked) s.current = 3;
        if (g.navItem("总账", .{ .icon = &L.book_open_text, .current = s.current == 4 }).clicked) s.current = 4;
    }
}
