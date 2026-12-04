// 流程图（只看）：开始、结束是圆，分支、汇合是菱形——shape 写在节点数据上，DiagramNode 跟着画，连线接到形状的轮廓上。
// 走过的节点与连线用 success，正在处理的 accent 加 active（实色边框与光晕），出错的 danger，还没走到的虚线边框；
// 退回的线给了折线、从上面绕回去，画成红色虚线。不开 selectable、draggable 就是只看
const kit = @import("kit");
pub const source = @embedFile("process.zig");
const D = kit.diagram;

const Status = enum { done, current, failed, todo };
const Kind = enum { event, gateway, task };
const Step = struct { name: []const u8, kind: Kind, status: Status, note: ?[]const u8 = null, col: f32, row: f32 = 0 };

const steps = [_]Step{
    .{ .name = "提交", .kind = .event, .status = .done, .col = 0 },
    .{ .name = "部门经理审批", .kind = .task, .status = .done, .note = "王经理", .col = 1 },
    .{ .name = "并行", .kind = .gateway, .status = .done, .col = 2 },
    .{ .name = "总经理审批", .kind = .task, .status = .current, .note = "李总", .col = 3, .row = -1 },
    .{ .name = "同步预算", .kind = .task, .status = .failed, .note = "预算接口超时", .col = 3, .row = 1 },
    .{ .name = "汇合", .kind = .gateway, .status = .todo, .col = 4 },
    .{ .name = "财务付款", .kind = .task, .status = .todo, .note = "财务部", .col = 5 },
    .{ .name = "结束", .kind = .event, .status = .todo, .col = 6 },
};

const status_names = [_][]const u8{ "已走过", "正在处理", "出错", "还没走到" };

fn toneOf(s: Status) kit.status_dot.Tone {
    return switch (s) {
        .done => .success,
        .current => .accent,
        .failed => .danger,
        .todo => .neutral,
    };
}

/// 列间距 176、两行中心相距 104（同对面 layoutLayers 的 columnGap / rowGap），按形状定大小
const nodes = blk: {
    var out: [steps.len]D.Node = undefined;
    for (steps, &out, 0..) |s, *n, i| {
        const size: [2]f32, const shape: D.NodeShape = switch (s.kind) {
            .event => .{ .{ 52, 52 }, .circle },
            .gateway => .{ .{ 56, 56 }, .diamond },
            .task => .{ .{ 136, 56 }, .rect },
        };
        const label = s.name ++ "，" ++ status_names[@intFromEnum(s.status)] ++ (if (s.note) |t| "，" ++ t else "");
        n.* = .{ .id = i + 1, .x = s.col * 176 - size[0] / 2, .y = s.row * 52 - size[1] / 2, .width = size[0], .height = size[1], .shape = shape, .label = label };
    }
    break :blk out;
};

// 退回：从总经理审批的顶边出去，绕到部门经理审批的顶边
const back = [_]D.Point{ .{ 528, -80 }, .{ 528, -112 }, .{ 176, -112 }, .{ 176, -28 } };

const edges = [_]D.Edge{
    .{ .id = 12, .from = 1, .to = 2, .tone = .success },
    .{ .id = 23, .from = 2, .to = 3, .tone = .success, .label = "同意" },
    .{ .id = 34, .from = 3, .to = 4, .tone = .success },
    .{ .id = 35, .from = 3, .to = 5, .tone = .success },
    .{ .id = 46, .from = 4, .to = 6 },
    .{ .id = 56, .from = 5, .to = 6 },
    .{ .id = 67, .from = 6, .to = 7 },
    .{ .id = 78, .from = 7, .to = 8 },
    .{ .id = 42, .from = 4, .to = 2, .points = &back, .tone = .danger, .dashed = true, .label = "退回" },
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
            g.diagramNode(.{ .title = if (s.kind == .gateway) "+" else s.name, .description = s.note, .tone = toneOf(s.status), .active = s.status == .current, .dashed = s.status == .todo });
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
