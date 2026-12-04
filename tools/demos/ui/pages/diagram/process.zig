// 流程图（只看）：状态用色调。走过的节点与连线用 success，正在处理的 accent 加 active（实色边框与光晕），出错的 danger，
// 还没走到的虚线边框；连线没给折线时是两个节点之间的直线，退回的线给了折线、从上面绕回去。不开 selectable、draggable 就是只看
const kit = @import("kit");
pub const source = @embedFile("process.zig");
const D = kit.diagram;

const Status = enum { done, current, failed, todo };
const Step = struct { name: []const u8, note: ?[]const u8 = null, status: Status };

const steps = [_]Step{
    .{ .name = "提交", .status = .done },
    .{ .name = "部门经理审批", .note = "王经理", .status = .done },
    .{ .name = "总经理审批", .note = "李总", .status = .current },
    .{ .name = "同步预算", .note = "预算接口超时", .status = .failed },
    .{ .name = "财务付款", .note = "财务部", .status = .todo },
    .{ .name = "结束", .status = .todo },
};

fn toneOf(s: Status) kit.status_dot.Tone {
    return switch (s) {
        .done => .success,
        .current => .accent,
        .failed => .danger,
        .todo => .neutral,
    };
}

const status_names = [_][]const u8{ "已走过", "正在处理", "出错", "还没走到" };

const nodes = [_]D.Node{
    .{ .id = 1, .x = 0, .y = 76, .width = 88, .height = 56, .label = "提交，已走过" },
    .{ .id = 2, .x = 152, .y = 76, .width = 136, .height = 56, .label = "部门经理审批，已走过，王经理" },
    .{ .id = 3, .x = 368, .y = 0, .width = 136, .height = 56, .label = "总经理审批，正在处理，李总" },
    .{ .id = 4, .x = 368, .y = 152, .width = 136, .height = 56, .label = "同步预算，出错，预算接口超时" },
    .{ .id = 5, .x = 584, .y = 76, .width = 136, .height = 56, .label = "财务付款，还没走到，财务部" },
    .{ .id = 6, .x = 784, .y = 76, .width = 88, .height = 56, .label = "结束，还没走到" },
};

// 退回：从总经理审批的顶边出去，绕到部门经理审批的顶边
const back = [_]D.Point{ .{ 436, 0 }, .{ 436, -32 }, .{ 220, -32 }, .{ 220, 76 } };

const edges = [_]D.Edge{
    .{ .id = 12, .from = 1, .to = 2, .tone = .success },
    .{ .id = 23, .from = 2, .to = 3, .tone = .success, .label = "同意" },
    .{ .id = 24, .from = 2, .to = 4, .tone = .success },
    .{ .id = 35, .from = 3, .to = 5 },
    .{ .id = 45, .from = 4, .to = 5 },
    .{ .id = 56, .from = 5, .to = 6 },
    .{ .id = 32, .from = 3, .to = 2, .points = &back, .tone = .danger, .label = "退回" },
};

pub fn demo(g: *kit.Gui) void {
    const view = g.state(D.State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var d = g.diagram("采购申请的审批进度", &nodes, &edges, view, .{ .fit_view = true, .height_px = 320 });
        defer d.end();
        while (d.next()) |n| {
            const s = steps[n.index];
            g.diagramNode(.{ .title = s.name, .description = s.note, .tone = toneOf(s.status), .active = s.status == .current, .dashed = s.status == .todo });
        }
        d.controls(.{});
    }
    const legend = g.flex(.{ .layout = .{ .gap = .lg, .wrap = .on } });
    defer legend.end();
    for (status_names, 0..) |name, i| {
        _ = g.core.key(i);
        const item = g.flex(.{ .layout = .{ .gap = .xs, .align_items = .center } });
        defer item.end();
        g.statusDot(.{ .tone = toneOf(@enumFromInt(i)) });
        _ = g.text(name, .{ .tone = .muted, .size = .sm });
    }
}
