//! 节点图的节点（材质、着色器、数据流、逻辑编排）：标题栏，下面一行一个端口——输出在右、输入在左，名字对着画布画的端口点；
//! 端口行下面可以放这个节点的参数。对照 vue-tsx-pro diagram/DiagramPortNode。
//!
//!   var ports: [4]kit.diagram.Port = undefined;
//!   const lay = kit.diagram_port_node.layout(.{ .outputs = &outs, .inputs = &ins, .body = 40 }, &ports);
//!   const node: kit.diagram.Node = .{ .id = 1, .x = 0, .y = 0, .width = 150, .height = lay.height, .ports = lay.ports };
//!   ...
//!   while (d.next()) |n| {
//!       var pn = g.diagramPortNode(.{ .title = "混合", .outputs = &outs, .inputs = &ins });
//!       defer pn.end();
//!       pn.body();                          // 之后写的是参数区（数值框、开关）
//!       _ = g.numberField("系数", &v, .{ .size = .xs });
//!   }
//!
//! 端口的位置按行算（`layout`，不量排版结果）：节点的高和每个端口的 at 交给画布的节点数据，卡片里的行和端口点对得上。
//! 外观同对面：色调的底色和边框（同 DiagramNode）、圆角 md、阴影 sm；标题栏半粗、下边一条淡边线；行不换行、放不下省略，
//! 输出行靠右。行只给眼睛看（读屏藏起来，端口的名字由节点的 label 念）。参数区是自己的命中目标：在里面按下不拖节点。
//!
//! 和 vue-tsx-pro 的不同：参数区用 `pn.body()` 开（对面是 children）；端口的标识是 name。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const dot = @import("../base/status_dot.zig");
const diagram = @import("diagram.zig");

pub const Part = enum {
    root,
    /// 标题栏
    header,
    /// 一行端口（名字）
    row,
    /// 端口行下面的参数区
    body,
    pub const component = "diagram_port_node";
};

/// 节点上的一个端口（一行）
pub const PortRow = struct {
    /// 端口的名字（连线的 from_port、to_port）
    name: []const u8,
    /// 行里显示的字；不写用 name
    label: ?[]const u8 = null,
    /// 端口点的颜色（sRGB 0xRRGGBBAA）：按数据类型区分
    color: ?u32 = null,
};

/// 默认的标题栏、端口行的高（画布坐标）
const header_default = 24;
const row_default = 20;

pub const LayoutOptions = struct {
    /// 输出端口，排在前面（右边）
    outputs: []const PortRow = &.{},
    /// 输入端口，排在输出后面（左边）
    inputs: []const PortRow = &.{},
    header: f32 = header_default,
    row: f32 = row_default,
    /// 端口行下面参数区的高；0 是没有参数区
    body: f32 = 0,
    /// 节点的边框宽：行从边框里面排起
    border: f32 = 1,
};

pub const Layout = struct { height: f32, ports: []diagram.Port };

/// 按行算节点的高和端口（输出在右、输入在左，at 对准各自那一行的中间），端口写进 out（长度至少是输出加输入的个数；
/// 编译期也能算）。diagramPortNode 用同样的数画行
pub fn layout(o: LayoutOptions, out: []diagram.Port) Layout {
    const count = o.outputs.len + o.inputs.len;
    const height = o.header + @as(f32, @floatFromInt(count)) * o.row + o.body + 2 * o.border;
    for (o.outputs, 0..) |p, i| out[i] = port(o, p, .out, i, height);
    for (o.inputs, 0..) |p, i| out[o.outputs.len + i] = port(o, p, .in, o.outputs.len + i, height);
    return .{ .height = height, .ports = out[0..count] };
}

fn port(o: LayoutOptions, p: PortRow, direction: diagram.Port.Direction, index: usize, height: f32) diagram.Port {
    return .{ .name = p.name, .direction = direction, .at = (o.border + o.header + (@as(f32, @floatFromInt(index)) + 0.5) * o.row) / height, .color = p.color };
}

pub const Look = struct { tone: dot.Tone = .neutral };

pub const Own = struct {
    title: ?[]const u8 = null,
    outputs: ?[]const PortRow = null,
    inputs: ?[]const PortRow = null,
    tone: ?dot.Tone = null,
    header_px: ?f32 = null,
    row_px: ?f32 = null,
};

pub const docs = .{
    .title = "标题",
    .outputs = "输出端口（右边，一行一个）；要和 layout 的一致",
    .inputs = "输入端口（左边，一行一个）；要和 layout 的一致",
    .tone = "色调：底色与边框（同 DiagramNode），默认 neutral",
    .header_px = "标题栏的高（画布坐标），默认 24；要和 layout 的一致",
    .row_px = "一行端口的高（画布坐标），默认 20；要和 layout 的一致",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .overflow = .clip },
            .look = .{ .radius = .{ .all = .md }, .shadow = .sm, .border = .{ .width = .xs } },
            .text = .{ .line_height = .tight },
            .input = .{ .passthrough = .on },
        },
        .header = .{
            .layout = .{ .direction = .row, .align_items = .center, .shrink = .off, .padding = .{ .x = .sm } },
            .look = .{ .border = .{ .width = .xs, .color = .border_muted, .sides = .bottom } },
            .text = .{ .weight = .semibold, .wrap = .off, .truncate = .on },
        },
        .row = .{
            .layout = .{ .direction = .row, .align_items = .center, .shrink = .off, .padding = .{ .x = .sm } },
            .text = .{ .wrap = .off, .truncate = .on },
            .a11y = .{ .hidden = .on },
        },
        // 参数区自己接指针（光标是默认）：在里面按下、拖数值不拖节点（同对面 stopPropagation）
        .body = .{
            .layout = .{ .direction = .column, .gap = .xxs, .padding = .{ .all = .xs }, .min_height = .none },
            .input = .{ .cursor = .default },
        },
    },
};

const Self = @This();

/// 开着的节点：`pn.body()` 之后写参数，`defer pn.end()`
pub const PortNode = struct {
    el: ui.El(Self),
    body_el: ?ui.El(Self) = null,
    g: *Gui,

    pub fn body(pn: *PortNode) void {
        _ = pn.g.core.key(0xB0D7);
        pn.body_el = pn.el.child(.body, "");
    }

    pub fn end(pn: PortNode) void {
        if (pn.body_el) |b| b.close();
        pn.el.close();
    }
};

pub fn diagramPortNode(g: *Gui, o: Props) PortNode {
    const m = g.resolve(@This(), o);
    const look: Look = .{ .tone = m.tone orelse .neutral };
    const el = g.open(@This(), m.title orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    const c = diagram.toneColors(look.tone);
    el.patchRoot(&.{ .look = .{ .background = c.bg, .border = .{ .color = c.border } } });
    _ = g.core.key(0x4EAD);
    el.leafWith(.header, m.title orelse "", &.{ .raw = .{ .height_px = m.header_px orelse header_default } });
    const row: ui.KitDiv = .{ .raw = .{ .height_px = m.row_px orelse row_default } };
    for (m.outputs orelse &.{}, 0..) |p, i| {
        _ = g.core.key(0x0E7_0000 + @as(u64, i));
        var d = row;
        d.layout.justify = .end;
        el.leafWith(.row, p.label orelse p.name, &d);
    }
    for (m.inputs orelse &.{}, 0..) |p, i| {
        _ = g.core.key(0x1A7_0000 + @as(u64, i));
        el.leafWith(.row, p.label orelse p.name, &row);
    }
    return .{ .el = el, .g = g };
}

test "节点图节点：layout 按行算高和端口的 at，卡片的行和画布的端口点对齐；输出行靠右" {
    const outs = [_]PortRow{.{ .name = "结果", .color = 0xE8A33DFF }};
    const ins = [_]PortRow{ .{ .name = "颜色" }, .{ .name = "系数" } };
    var buf: [3]diagram.Port = undefined;
    const lay = layout(.{ .outputs = &outs, .inputs = &ins, .body = 40 }, &buf);
    // 24 + 3 × 20 + 40 + 2
    try std.testing.expectEqual(@as(f32, 126), lay.height);
    try std.testing.expectEqual(diagram.Port.Direction.out, lay.ports[0].direction);
    try std.testing.expectApproxEqAbs(@as(f32, 35.0 / 126.0), lay.ports[0].at.?, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 75.0 / 126.0), lay.ports[2].at.?, 1e-6);
    const D = struct {
        nodes: [1]diagram.Node,
        view: diagram.State = .{},
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("节点图", &d.nodes, &.{}, &d.view, .{ .height_px = 300 });
            defer dg.end();
            while (dg.next()) |_| {
                var pn = g.diagramPortNode(.{ .title = "乘", .outputs = &outs, .inputs = &ins });
                defer pn.end();
                pn.body();
                _ = g.text("参数", .{});
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .nodes = .{.{ .id = 1, .x = 0, .y = 0, .width = 150, .height = lay.height, .ports = lay.ports }} };
    defer d.view.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    const rows = try h.all(.{ .component = "diagram_port_node", .part = "row" });
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    // 第三行（输入“系数”）的竖直中心对着左边第二个端口点
    const row_center = rows[2].box.y + rows[2].box.h / 2;
    const ports = try h.all(.{ .component = "diagram", .part = "port" });
    try std.testing.expectEqual(@as(usize, 3), ports.len);
    try std.testing.expectApproxEqAbs(row_center, ports[2].box.y + ports[2].box.h / 2, 1);
    try std.testing.expect(rows[0].node.props.layout.justify == .end);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "diagram_port_node", .part = "body" }));
}
