// 流程图（只看）：layoutLayers 按连线分列排版；开始、结束是圆，分支、汇合是菱形——shape 写在节点数据上，DiagramNode 跟着画，
// 连线接到形状的轮廓上。走过的节点与连线用 success，正在处理的 accent 加 active（实色边框与光晕），出错的 danger，还没走到的虚线边框；
// 退回的线不参与排版，从底边出、进底边，routing = orthogonal 绕开中间的节点画成红色虚线。不开 selectable、draggable 就是只看
const kit = @import("kit");
pub const source = @embedFile("process.zig");
const D = kit.diagram;

const Status = enum { done, current, failed, todo };
const Kind = enum { event, gateway, task };
const Step = struct { name: []const u8, kind: Kind, status: Status, note: ?[]const u8 = null };

const steps = [_]Step{
    .{ .name = "提交", .kind = .event, .status = .done },
    .{ .name = "部门经理审批", .kind = .task, .status = .done, .note = "王经理" },
    .{ .name = "并行", .kind = .gateway, .status = .done },
    .{ .name = "总经理审批", .kind = .task, .status = .current, .note = "李总" },
    .{ .name = "同步预算", .kind = .task, .status = .failed, .note = "预算接口超时" },
    .{ .name = "汇合", .kind = .gateway, .status = .todo },
    .{ .name = "财务付款", .kind = .task, .status = .todo, .note = "财务部" },
    .{ .name = "结束", .kind = .event, .status = .todo },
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

/// 按形状定大小（同对面 SHAPES）
fn sizeOf(k: Kind) struct { w: f32, h: f32, shape: D.NodeShape } {
    return switch (k) {
        .event => .{ .w = 52, .h = 52, .shape = .circle },
        .gateway => .{ .w = 56, .h = 56, .shape = .diamond },
        .task => .{ .w = 136, .h = 56, .shape = .rect },
    };
}

const layer_nodes = blk: {
    var out: [steps.len]D.LayerNode = undefined;
    for (steps, &out, 0..) |s, *n, i| n.* = .{ .id = i + 1, .width = sizeOf(s.kind).w, .height = sizeOf(s.kind).h };
    break :blk out;
};

// 前进的线：参与排版；退回的不参与，从底边出、进底边，绕开中间的节点
const edges = [_]D.Edge{
    .{ .id = 12, .from = 1, .to = 2, .tone = .success },
    .{ .id = 23, .from = 2, .to = 3, .tone = .success, .label = "同意" },
    .{ .id = 34, .from = 3, .to = 4, .tone = .success },
    .{ .id = 35, .from = 3, .to = 5, .tone = .success },
    .{ .id = 46, .from = 4, .to = 6 },
    .{ .id = 56, .from = 5, .to = 6 },
    .{ .id = 67, .from = 6, .to = 7 },
    .{ .id = 78, .from = 7, .to = 8 },
    .{ .id = 42, .from = 4, .to = 2, .tone = .danger, .dashed = true, .label = "退回", .from_side = .bottom, .to_side = .bottom },
};

const forward = blk: {
    var out: [edges.len - 1]D.LayerEdge = undefined;
    for (edges[0..out.len], &out) |e, *l| l.* = .{ .from = e.from, .to = e.to };
    break :blk out;
};

pub fn demo(g: *kit.Gui) void {
    const view = g.state(D.State, g.core.scopeId(0), .{});
    // 排版只看前进的线；节点数据带上形状与位置
    const placed = D.layoutLayers(g.core.arena(), &layer_nodes, &forward, .{ .roots = &.{1}, .column_gap = 176, .row_gap = 104 });
    var nodes: [steps.len]D.Node = undefined;
    inline for (steps, 0..) |s, i| {
        const size = comptime sizeOf(s.kind);
        const label = s.name ++ "，" ++ status_names[@intFromEnum(s.status)] ++ (if (s.note) |t| "，" ++ t else "");
        nodes[i] = .{ .id = i + 1, .x = placed[i][0], .y = placed[i][1], .width = size.w, .height = size.h, .shape = size.shape, .label = label };
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var d = g.diagram("采购申请的审批进度", &nodes, &edges, view, .{ .fit_view = true, .routing = .orthogonal, .height_px = 320 });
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
