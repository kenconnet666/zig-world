// 编辑：draggable 拖动节点（选中的一起拖），snap 吸附 20px 的网格，和别的节点对齐时画对齐线，拖到视口边上自动平移，Esc 取消；
// 松开后 result.moved 给出新位置，位置由自己的状态保存。右下角是小地图：按或拖它把视口移过去。
// 聚焦的节点按方向键挪一格（Shift 五格）。没给折线的连线跟着节点重画
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("editor.zig");
const D = kit.diagram;

const State = struct {
    view: D.State = .{},
    nodes: [4]D.Node = .{
        .{ .id = 1, .x = 0, .y = 80, .width = 140, .height = 52, .label = "采集" },
        .{ .id = 2, .x = 220, .y = 0, .width = 140, .height = 52, .label = "清洗" },
        .{ .id = 3, .x = 220, .y = 160, .width = 140, .height = 52, .label = "去重" },
        .{ .id = 4, .x = 440, .y = 80, .width = 140, .height = 52, .label = "入库" },
    },
    moves: u32 = 0,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.view.deinit(gpa);
    }
};

const edges = [_]D.Edge{
    .{ .id = 12, .from = 1, .to = 2 },
    .{ .id = 13, .from = 1, .to = 3 },
    .{ .id = 24, .from = 2, .to = 4 },
    .{ .id = 34, .from = 3, .to = 4 },
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var d = g.diagram("数据处理流程", &s.nodes, &edges, &s.view, .{ .fit_view = true, .selectable = true, .draggable = true, .snap = 20, .height_px = 300 });
        defer d.end();
        while (d.next()) |n| g.diagramNode(.{ .title = s.nodes[n.index].label, .tone = if (n.index == 0) .accent else .neutral });
        d.controls(.{});
        d.minimap(.{});
        for (d.result.moved) |mv| for (&s.nodes) |*n| if (n.id == mv.id) {
            n.x = mv.x;
            n.y = mv.y;
            s.moves += 1;
        };
    }
    _ = g.text(g.core.fmt("挪动了 {d} 次节点", .{s.moves}), .{ .tone = .muted, .size = .sm });
}
