// 节点图（材质、着色器、数据流）：节点上有名字的端口（ports，输入在左、输出在右，颜色按数据类型），连线接在端口上
// （from_port、to_port），routing = bezier 画成从端口水平伸出的曲线、没有箭头。从输出端口拖到输入端口连线，一个输入只接一条
// （新的替换旧的）。节点是 DiagramPortNode：标题栏下一行一个端口，layout 按同样的行高算出节点的高和端口的 at，
// 端口点对着行、不用量排版；“数值”节点的参数放在端口行下面（参数区里拖数值不拖节点）。拖动空白处平移、滚轮缩放。
// 和对面的不同：选中后按 Delete 删掉还没做（快捷键表在 Z12）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("node_graph.zig");
const D = kit.diagram;
const PN = kit.diagram_port_node;

/// 端口的数据类型和颜色（同对面 COLORS）
const float = 0x9AA0A6FF;
const color = 0xE8A33DFF;

const Kind = struct { title: []const u8, inputs: []const PN.PortRow = &.{}, outputs: []const PN.PortRow = &.{}, body: f32 = 0 };

const kinds = [_]Kind{
    .{ .title = "贴图", .outputs = &.{ .{ .name = "颜色", .color = color }, .{ .name = "透明度", .color = float } } },
    // 参数区的高：一个数值框
    .{ .title = "数值", .outputs = &.{.{ .name = "值", .color = float }}, .body = 40 },
    .{ .title = "乘", .inputs = &.{ .{ .name = "颜色", .color = color }, .{ .name = "系数", .color = float } }, .outputs = &.{.{ .name = "结果", .color = color }} },
    .{ .title = "材质输出", .inputs = &.{ .{ .name = "基础色", .color = color }, .{ .name = "粗糙度", .color = float } } },
};

/// 每种节点的高和端口（编译期按行算）、读屏名称（标题加端口名，同对面 getNodeLabel）
const shapes = blk: {
    var out: [kinds.len]struct { height: f32, ports: []const D.Port, label: []const u8 } = undefined;
    for (kinds, &out) |k, *o| {
        var buf: [k.outputs.len + k.inputs.len]D.Port = undefined;
        const lay = PN.layout(.{ .outputs = k.outputs, .inputs = k.inputs, .body = k.body }, &buf);
        const frozen = buf;
        var label: []const u8 = k.title;
        for (k.outputs ++ k.inputs) |p| label = label ++ " " ++ p.name;
        o.* = .{ .height = lay.height, .ports = &frozen, .label = label };
    }
    break :blk out;
};

fn card(id: u64, kind: usize, x: f32, y: f32) D.Node {
    return .{ .id = id, .x = x, .y = y, .width = 150, .height = shapes[kind].height, .ports = shapes[kind].ports, .label = shapes[kind].label };
}

/// 节点的 id 就是 kinds 的下标加一
const State = struct {
    view: D.State = .{},
    nodes: [4]D.Node = .{ card(1, 0, 0, 0), card(2, 1, 0, 130), card(3, 2, 220, 20), card(4, 3, 440, 40) },
    edges: [8]D.Edge = [4]D.Edge{
        .{ .id = 31, .from = 1, .from_port = "颜色", .to = 3, .to_port = "颜色" },
        .{ .id = 32, .from = 1, .from_port = "透明度", .to = 3, .to_port = "系数" },
        .{ .id = 41, .from = 3, .from_port = "结果", .to = 4, .to_port = "基础色" },
        .{ .id = 42, .from = 2, .from_port = "值", .to = 4, .to_port = "粗糙度" },
    } ++ @as([4]D.Edge, @splat(.{ .id = 0, .from = 0, .to = 0 })),
    edge_count: usize = 4,
    roughness: f64 = 0.4,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.view.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var d = g.diagram("材质节点图", &s.nodes, s.edges[0..s.edge_count], &s.view, .{ .fit_view = true, .routing = .bezier, .selectable = true, .draggable = true, .connectable = true, .height_px = 280 });
    defer d.end();
    while (d.next()) |n| {
        const k = kinds[s.nodes[n.index].id - 1];
        var pn = g.diagramPortNode(.{ .title = k.title, .outputs = k.outputs, .inputs = k.inputs });
        defer pn.end();
        if (k.body > 0) {
            pn.body();
            _ = g.numberField("粗糙度的值", &s.roughness, .{ .size = .xs, .min = 0, .max = 1, .step = 0.05 });
        }
    }
    d.controls(.{});
    for (d.result.moved) |mv| for (&s.nodes) |*n| if (n.id == mv.id) {
        n.x = mv.x;
        n.y = mv.y;
    };
    // 连线的 id 是“终点 × 10 + 输入端口”：同一个输入再连一条就替换旧的
    if (d.result.connected) |c| {
        const to = s.nodes[c.to - 1];
        const port = D.routing.findPort(to, c.to_port orelse return).?;
        const id = c.to * 10 + port + 1;
        const edge: D.Edge = .{ .id = id, .from = c.from, .from_port = c.from_port, .to = c.to, .to_port = c.to_port };
        const old = for (s.edges[0..s.edge_count]) |*e| {
            if (e.id == id) break e;
        } else null;
        if (old) |e| e.* = edge else if (s.edge_count < s.edges.len) {
            s.edges[s.edge_count] = edge;
            s.edge_count += 1;
        }
    }
}
