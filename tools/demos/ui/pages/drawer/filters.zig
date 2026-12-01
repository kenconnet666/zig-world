// 筛选抽屉：条件多、页面放不下时收进抽屉；改的是草稿，确认（查看结果）时才生效，页脚里的“重置”排在它前面
const kit = @import("kit");
pub const source = @embedFile("filters.zig");

const teams = [_]kit.ListOption([]const u8){ .{ .value = "生产部", .label = "生产部" }, .{ .value = "研发中心", .label = "研发中心" }, .{ .value = "产品部", .label = "产品部" }, .{ .value = "供应链管理", .label = "供应链管理" } };
const status_names = [_][]const u8{ "设计中", "测试中", "待验收", "已结算" };

const Filters = struct {
    team: ?[]const u8 = null,
    status: [4]bool = .{ false, false, false, false },
    min: ?f64 = null,
    max: ?f64 = null,

    fn count(f: Filters) u32 {
        var n: u32 = 0;
        if (f.team != null) n += 1;
        for (f.status) |b| if (b) {
            n += 1;
            break;
        };
        if (f.min != null or f.max != null) n += 1;
        return n;
    }
};
const State = struct { open: bool = false, applied: Filters = .{}, draft: Filters = .{} };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md, .wrap = .on } });
    defer row.end();
    const n = s.applied.count();
    {
        const b = g.buttonScope("筛选", .{ .variant = .outline, .tone = .neutral, .icon = &kit.lucide.funnel });
        defer b.end();
        if (b.clicked) {
            s.draft = s.applied;
            s.open = true;
        }
        _ = g.text("筛选", .{});
        if (n > 0) _ = g.badge(g.core.fmt("{d}", .{n}), .{ .size = .xs, .radius = .full });
    }
    _ = g.small(if (n > 0) g.core.fmt("已设 {d} 项条件", .{n}) else "没有筛选条件：显示全部 128 个项目", .{ .tone = .muted });
    var d = g.drawer("筛选项目", &s.open, .{ .size = .xs, .confirm = true, .confirm_text = g.core.fmt("查看结果（已设 {d} 项）", .{s.draft.count()}) }) orelse return;
    defer d.end();
    if (d.confirmed) s.applied = s.draft;
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
        defer col.end();
        {
            const f = g.field("责任团队", .{});
            defer f.end();
            _ = g.select("责任团队", &s.draft.team, &teams, .{ .placeholder = "全部团队" });
        }
        {
            const f = g.field("状态", .{});
            defer f.end();
            const grp = g.checkboxGroup("状态", .{});
            defer grp.end();
            for (status_names, &s.draft.status) |name, *v| _ = g.checkbox(name, v, .{});
        }
        const f = g.field("预计年节省（万元）", .{});
        defer f.end();
        const range = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
        defer range.end();
        _ = g.numberField("最少", &s.draft.min, .{ .placeholder = "不限" });
        _ = g.text("～", .{ .tone = .muted });
        _ = g.numberField("最多", &s.draft.max, .{ .placeholder = "不限" });
    }
    d.footer();
    if (g.button("重置", .{ .variant = .ghost, .tone = .neutral }).clicked) s.draft = .{};
}
