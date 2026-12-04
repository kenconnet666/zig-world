// 泳道与画布外的工具栏：lanes 是虚线框出的横向泳道（画布坐标，随视口平移缩放，适应画布时整片放进来）。连线不给折线，
// routing = orthogonal 自动走线，from_side、to_side 指定进出的边。开始、结束是胶囊形的 DiagramNode，退回的连线 tone = danger、
// dashed 画成红色虚线。画布外的按钮用 State 的 zoomIn / zoomOut / fitView，“定位到”选一个节点就 reveal 平移过去并选中它
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("lanes.zig");
const D = kit.diagram;
const L = kit.lucide;

const lane = 96;
const header = 80;
const column = 200;
const width = 900;

const lanes = [_]D.Lane{ .{ .name = "申请人" }, .{ .name = "部门经理" }, .{ .name = "财务" } };

const Step = struct { name: []const u8, lane: f32, column: f32, round: bool = false };

// 每一步往下一条泳道、往右一列：交接的线从底边出、进左边，退回的线从顶边出、进右边，围成一个环
const steps = [_]Step{
    .{ .name = "提交申请", .lane = 0, .column = 0, .round = true },
    .{ .name = "部门审批", .lane = 1, .column = 1 },
    .{ .name = "财务复核", .lane = 2, .column = 2 },
    .{ .name = "付款", .lane = 2, .column = 3, .round = true },
};

/// 第几条泳道、第几列：节点在泳道里垂直居中
const nodes = blk: {
    var out: [steps.len]D.Node = undefined;
    for (steps, &out, 0..) |s, *n, i| n.* = .{ .id = i + 1, .x = header + 48 + s.column * column, .y = s.lane * lane + (lane - 48) / 2, .width = 128, .height = 48, .label = s.name, .shape = if (s.round) .pill else .rect };
    break :blk out;
};

const edges = [_]D.Edge{
    .{ .id = 12, .from = 1, .to = 2, .from_side = .bottom, .to_side = .left },
    .{ .id = 23, .from = 2, .to = 3, .label = "同意", .from_side = .bottom, .to_side = .left },
    .{ .id = 32, .from = 3, .to = 2, .label = "退回", .tone = .danger, .dashed = true, .from_side = .top, .to_side = .right },
    .{ .id = 34, .from = 3, .to = 4 },
};

const options = blk: {
    var out: [steps.len]kit.ListOption(u64) = undefined;
    for (steps, &out, 0..) |s, *o, i| o.* = .{ .value = i + 1, .label = s.name };
    break :blk out;
};

const State = struct {
    view: D.State = .{},
    locate: ?u64 = null,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.view.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .align_items = .center, .wrap = .on } });
        defer row.end();
        {
            const tb = g.toolbar("画布", .{});
            defer tb.end();
            if (g.iconButton("缩小", &L.zoom_out, .{ .disabled = !s.view.canZoomOut() }).clicked) s.view.zoomOut();
            if (g.iconButton("放大", &L.zoom_in, .{ .disabled = !s.view.canZoomIn() }).clicked) s.view.zoomIn();
            if (g.iconButton("适应画布", &L.maximize_2, .{}).clicked) s.view.fitView();
        }
        // 定位到一个节点：平移到看得见，并选中它；下拉框显示选中的第一个节点
        s.locate = if (s.view.nodes.items.len > 0) s.view.nodes.items[0] else null;
        const shown = s.locate;
        _ = g.select("定位到节点", &s.locate, &options, .{ .placeholder = "定位到…", .size = .sm });
        if (s.locate != shown) if (s.locate) |id| {
            const n = nodes[id - 1];
            s.view.reveal(.{ n.x, n.y, n.width, n.height }, 48);
            s.view.clearSelection();
            s.view.nodes.append(g.core.gpa, id) catch @panic("OOM");
        };
    }
    var d = g.diagram("报销流程", &nodes, &edges, &s.view, .{ .fit_view = true, .routing = .orthogonal, .selectable = true, .max_scale = 1.5, .height_px = 24 * 16, .lanes = .{ .lanes = &lanes, .width = width, .lane_size = lane, .header = header } });
    defer d.end();
    while (d.next()) |n| g.diagramNode(.{ .title = steps[n.index].name });
}
