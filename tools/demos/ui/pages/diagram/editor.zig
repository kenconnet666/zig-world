// 编辑：draggable 拖动节点（选中的一起拖），snap 吸附 20px 的网格，和别的节点对齐时画对齐线，拖到视口边上自动平移，Esc 取消；
// 松开后 result.moved 给出新位置，位置由自己的状态保存。routing = orthogonal 的线绕开节点、同一条边上的几条线排开，拖动时跟着重画。右下角是小地图：按或拖它把视口移过去。
// 聚焦的节点按方向键挪一格（Shift 五格）。上面的按钮把整张图导出成 PNG（State.exportPng）。没给折线的连线跟着节点重画。
// connectable：悬停的节点四边出现端口，从端口拖到另一个节点上松开，result.connected 给出新连线；
// 选中一条连线后两端出现改接把手，拖到别的节点上松开，result.reconnected 给出改接。连线也由自己的状态保存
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
    edges: [16]D.Edge = [4]D.Edge{
        .{ .id = 12, .from = 1, .to = 2 },
        .{ .id = 13, .from = 1, .to = 3 },
        .{ .id = 24, .from = 2, .to = 4 },
        .{ .id = 34, .from = 3, .to = 4 },
    } ++ @as([12]D.Edge, @splat(.{ .id = 0, .from = 0, .to = 0 })),
    edge_count: usize = 4,
    next_edge: u64 = 100,
    moves: u32 = 0,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.view.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    // 把整张图（不只是视口里的）导出成 PNG：宿主弹另存为
    if (g.button("导出 PNG", .{ .size = .sm, .variant = .soft, .icon = &kit.lucide.download }).clicked) s.view.exportPng("流程");
    {
        var d = g.diagram("数据处理流程", &s.nodes, s.edges[0..s.edge_count], &s.view, .{ .fit_view = true, .selectable = true, .draggable = true, .connectable = true, .routing = .orthogonal, .snap = 20, .height_px = 300 });
        defer d.end();
        while (d.next()) |n| g.diagramNode(.{ .title = s.nodes[n.index].label, .tone = if (n.index == 0) .accent else .neutral });
        d.controls(.{});
        d.minimap(.{});
        for (d.result.moved) |mv| for (&s.nodes) |*n| if (n.id == mv.id) {
            n.x = mv.x;
            n.y = mv.y;
            s.moves += 1;
        };
        if (d.result.connected) |c| if (s.edge_count < s.edges.len) {
            s.edges[s.edge_count] = .{ .id = s.next_edge, .from = c.from, .to = c.to };
            s.edge_count += 1;
            s.next_edge += 1;
        };
        if (d.result.reconnected) |r| for (s.edges[0..s.edge_count]) |*e| if (e.id == r.edge) switch (r.end) {
            .from => e.from = r.node,
            .to => e.to = r.node,
        };
    }
    _ = g.text(g.core.fmt("挪动了 {d} 次节点，{d} 条连线", .{ s.moves, s.edge_count }), .{ .tone = .muted, .size = .sm });
}
