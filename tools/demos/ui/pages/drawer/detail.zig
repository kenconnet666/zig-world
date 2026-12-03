// 详情抽屉：列表留在原处，点一行（或它的编号）从结束边滑出详情——关键信息、时限、流转记录；
// 正在看的那一行一直高亮（品牌色浅底、起始边一条竖线）；关上后焦点回到那一行的编号
const kit = @import("kit");
pub const source = @embedFile("detail.zig");

const Status = enum { designing, verifying, confirming };
const Tone = enum { accent, success, warning, neutral };
const Record = struct { title: []const u8, time: []const u8, tone: Tone = .neutral };
const Project = struct { code: []const u8, name: []const u8, team: []const u8, owner: []const u8, status: Status, saving: []const u8, due: []const u8, records: []const Record };

const today = "2026-10-21";
const projects = [_]Project{
    .{ .code = "PO-2026-0187", .name = "显示器支架合并为一体成型", .team = "研发中心", .owner = "林小满", .status = .verifying, .saving = "¥174,752", .due = "2026-10-23", .records = &.{
        .{ .title = "林小满 发起", .time = "09-02 10:12", .tone = .accent },
        .{ .title = "王晴 · 资料审核：通过", .time = "09-05 14:30", .tone = .success },
        .{ .title = "周宁 · 方案设计：提交方案", .time = "09-28 16:05", .tone = .success },
        .{ .title = "到达 验证实施", .time = "10-08 09:00" },
    } },
    .{ .code = "PO-2026-0214", .name = "线束卡箍改用铝合金", .team = "生产部", .owner = "周宁", .status = .designing, .saving = "¥86,400", .due = "2026-10-16", .records = &.{
        .{ .title = "周宁 发起", .time = "09-20 09:40", .tone = .accent },
        .{ .title = "陆川 · 部门审批：退回修改", .time = "10-10 11:20", .tone = .warning },
    } },
    .{ .code = "PO-2026-0233", .name = "机柜导轨第二供应商", .team = "供应链管理", .owner = "韩笑", .status = .confirming, .saving = "¥312,000", .due = "2026-10-30", .records = &.{
        .{ .title = "韩笑 发起", .time = "08-12 15:00", .tone = .accent },
        .{ .title = "方圆 · 费用核算：出测算", .time = "09-30 10:30", .tone = .success },
    } },
    .{ .code = "FA-2026-0142", .name = "密封件国产化", .team = "产品部", .owner = "陆川", .status = .verifying, .saving = "¥128,900", .due = today, .records = &.{.{ .title = "陆川 发起", .time = "09-11 08:50", .tone = .accent }} },
    .{ .code = "PO-2026-0179", .name = "货架紧固件减量", .team = "生产部", .owner = "方圆", .status = .designing, .saving = "¥52,600", .due = "2026-11-12", .records = &.{.{ .title = "方圆 发起", .time = "10-15 13:25", .tone = .accent }} },
};

const statuses: kit.badge.StatusMap(Status) = .init(.{
    .designing = .{ .label = "设计中", .tone = .info },
    .verifying = .{ .label = "测试中", .tone = .accent },
    .confirming = .{ .label = "待验收", .tone = .warning },
});

fn statusBadge(g: *kit.Gui, s: Status) void {
    _ = g.statusBadge(statuses, s, .{});
}

/// 时限：过了是危险色、当天是警告色（日期是同格式的字符串，按字典序比）
fn deadlineBadge(g: *kit.Gui, due: []const u8) void {
    const order = @import("std").mem.order(u8, due, today);
    _ = switch (order) {
        .lt => g.badge(g.core.fmt("已逾期 · {s}", .{due[5..]}), .{ .tone = .danger, .variant = .soft }),
        .eq => g.badge("今天到期", .{ .tone = .warning, .variant = .soft }),
        .gt => g.badge(g.core.fmt("{s} 到期", .{due[5..]}), .{ .tone = .neutral, .variant = .soft }),
    };
}

const State = struct { active: usize = 0, open: bool = false };

/// 一行里的一格：整行可点（只是鼠标的捷径，键盘用编号按钮）；正在看的一行品牌色浅底，第一格起始边一条 3px 的竖线
fn rowCell(g: *kit.Gui, s: *State, i: usize, first: bool, o: kit.table.Cell.Props) @typeInfo(@TypeOf(kit.table.tableCell)).@"fn".return_type.? {
    var p = o;
    const active = s.open and s.active == i;
    p.input.cursor = .pointer;
    p.input.focus_on_press = .off;
    if (active) p.look.background = .accent_soft;
    const c = g.tableCell(p);
    if (c.el.response().clicked) {
        s.active = i;
        s.open = true;
    }
    if (active and first) g.flex(.{ .layout = .{ .position = .absolute, .inset = .{ .left = .none, .top = .none, .bottom = .none } }, .look = .{ .background = .accent }, .raw = .{ .width_px = 3 } }).end();
    return c;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    {
        const tb = g.table(.{ .columns = 6, .density = .compact });
        defer tb.end();
        for ([_][]const u8{ "编号", "名称", "责任团队", "状态", "预计年节省", "当前环节时限" }) |h| g.tableHeaderCell(h, .{});
        for (projects, 0..) |p, i| {
            _ = g.core.key(@as(u64, i));
            {
                const c = rowCell(g, s, i, true, .{});
                defer c.end();
                if (g.button(p.code, .{ .size = .sm, .variant = .link }).clicked) {
                    s.active = i;
                    s.open = true;
                }
            }
            {
                const c = rowCell(g, s, i, false, .{});
                defer c.end();
                _ = g.text(p.name, .{});
            }
            {
                const c = rowCell(g, s, i, false, .{});
                defer c.end();
                _ = g.text(p.team, .{});
            }
            {
                const c = rowCell(g, s, i, false, .{});
                defer c.end();
                statusBadge(g, p.status);
            }
            {
                const c = rowCell(g, s, i, false, .{ .layout = .{ .justify = .end } });
                defer c.end();
                _ = g.text(p.saving, .{ .text = .{ .tabular = .on } });
            }
            const c = rowCell(g, s, i, false, .{});
            defer c.end();
            deadlineBadge(g, p.due);
        }
    }
    const p = projects[s.active];
    var d = g.drawer(p.name, &s.open, .{ .size = .sm, .description = g.core.fmt("{s} · {s}", .{ p.code, p.team }) }) orelse return;
    defer d.end();
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
        defer col.end();
        {
            const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
            defer row.end();
            statusBadge(g, p.status);
            deadlineBadge(g, p.due);
        }
        {
            var desc = g.descriptions(.{ .columns = 2 });
            defer desc.end();
            desc.text("主办", p.owner, .{});
            desc.text("责任团队", p.team, .{});
            desc.text("预计年节省", p.saving, .{});
            desc.text("当前环节截止", p.due, .{});
        }
        const rec = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer rec.end();
        _ = g.heading(3, "流转记录", .{ .size = .sm });
        // 时间线：新的在前
        var tl = g.timeline("流转记录", .{ .size = .sm, .newest_first = true });
        defer tl.end();
        var i: usize = p.records.len;
        while (i > 0) {
            i -= 1;
            const r = p.records[i];
            tl.add(r.title, .{ .time = r.time, .tone = switch (r.tone) {
                inline else => |t| @field(kit.timeline.Tone, @tagName(t)),
            } });
        }
    }
    d.footer();
    _ = g.button("打开完整详情", .{ .variant = .soft, .tone = .neutral, .icon = &kit.lucide.external_link });
}
