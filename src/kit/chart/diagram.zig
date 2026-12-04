//! 画布：在一块能平移、缩放的视口里摆放节点和连线。流程图、组织架构图、关系图都建在它上面。对照 vue-tsx-pro diagram/Diagram、
//! DiagramNode、DiagramControls、controller.ts、geometry.ts。
//!
//!   var d = g.diagram("组织架构", &nodes, &edges, &app.view, .{ .fit_view = true, .selectable = true });
//!   defer d.end();
//!   while (d.next()) |n| g.diagramNode(.{ .title = people[n.index].name, .description = people[n.index].title });   // 节点里的内容
//!   d.controls(.{});                                   // 左下角的缩小、比例、放大、适应画布
//!   for (d.result.moved) |mv| app.move(mv.id, mv.x, mv.y);   // 拖动松开后的新位置（位置由使用方存）
//!
//! 同对面：
//! - 视口：拖动空白处平移（光标是小手），滚轮以指针为中心缩放（一格 e^0.2 倍），0.2～2 倍；视口有焦点时方向键平移 40px、
//!   + / − 缩放一档（1.2 倍）、0 回到适应内容。fit_view 在第一次有尺寸时把内容放进视口（四周留 48px、不超过原大）。
//!   平移缩放用内核的子树变换（raw.zoom + translate_px）：节点里的内容、命中、读屏都跟着缩，文字按放大后的字号整形。
//! - 连线：points 是排好的折线（拐角圆角 6），没给时是两个节点之间的直线、两端落在节点的轮廓上；终点画箭头（9），
//!   线画到箭头的底边；线 1.5 强调边框色，选中时品牌色 2.5；tone 改线和文字的颜色；label 写在线走到一半的地方（xs、次要色、表面色底）。
//! - 选择（selectable）：点节点或连线选中它，按住 Shift / Ctrl 再点加选或取消；点空白处、Esc 清空，Ctrl+A 全选。
//!   选中的节点外面一圈品牌色的描边。
//! - 拖动（draggable）：拖节点（选中的一起拖），snap 吸附网格，松开后 result.moved 给出新位置；聚焦的节点按方向键挪一步（Shift 五步）。
//! - 键盘：节点按数组顺序用 Tab 聚焦，Enter / 空格选中。
//!
//! 和 vue-tsx-pro 的不同：节点和连线的标识是 u64（对面是字符串）；节点内容写在 next() 的作用域里（对面是渲染函数）；
//! 视口状态由调用方存（State，对面是 useDiagram 的控制器）；选择在 State 里。
//! 未做（记下）：框选、连线与改接（connectable）、正交和贝塞尔路由、有名字的端口、对齐线、拖到边上自动平移、小地图、泳道、
//! 形状（圆、菱形）、虚线的连线（内核路径还没有虚线）、导出。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const curve = @import("curve.zig");
const dot = @import("../base/status_dot.zig");

pub const Part = enum {
    /// 视口（能聚焦：方向键平移、+ / − 缩放）
    root,
    /// 随视口平移缩放的一层
    world,
    /// 一条连线（路径）
    edge,
    /// 连线终点的箭头
    edge_arrow,
    /// 连线上的文字
    edge_text,
    /// 节点框
    node,
    /// 浮在最上面、不随视口动的一层（缩放按钮、图例）
    overlay,
    /// 缩放按钮的浮动面板
    controls,
    pub const component = "diagram";
};

pub const Look = struct {};

pub const Own = struct {
    /// 视口的高（逻辑像素）
    height_px: ?f32 = null,
    fit_view: ?bool = null,
    selectable: ?bool = null,
    draggable: ?bool = null,
    /// 拖动、方向键挪动时吸附到的网格（画布坐标）；不写不吸附
    snap: ?f32 = null,
    min_scale: ?f32 = null,
    max_scale: ?f32 = null,
    /// 拐角的圆角半径（画布坐标）
    edge_radius: ?f32 = null,
};

pub const docs = .{
    .height_px = "视口的高（逻辑像素），默认 360",
    .fit_view = "第一次有尺寸时把全部内容放进视口（四周留 48px，不超过原大）；默认从原点、原大开始",
    .selectable = "点节点、连线选中（Shift / Ctrl 加选），点空白处、Esc 清空，Ctrl+A 全选；选择在 State 里",
    .draggable = "拖节点（选中的一起拖），聚焦的节点按方向键挪；松开后 result.moved 给出新位置",
    .snap = "拖动、方向键挪动时吸附到的网格（画布坐标）；不写不吸附，方向键一步 10",
    .min_scale = "最小缩放，默认 0.2",
    .max_scale = "最大缩放，默认 2",
    .edge_radius = "折线拐角的圆角半径（画布坐标），默认 6",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

/// 缩放一档的倍数、适应内容时四周留的空白、方向键平移的距离、箭头长度（同对面 controller / pan-zoom / Diagram）
const step = 1.2;
const fit_padding = 48;
const key_pan = 40;
const arrow = 9;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .width = .fill, .overflow = .clip },
            .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .lg } },
            .text = .{ .size = .sm },
            .input = .{ .focusable = .on, .cursor = .grab, .capture_wheel = .on },
            .states = .{ .focus = .{ .ring = .accent } },
            .a11y = .{ .role = .group },
        },
        .world = .{ .layout = .{ .position = .absolute }, .raw = .{ .left_pct = 0, .top_pct = 0, .width_px = 0, .height_px = 0 } },
        .edge = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .edge_arrow = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .edge_text = .{
            .layout = .{ .position = .absolute, .padding = .{ .x = .xs } },
            .look = .{ .foreground = .text_muted, .background = .surface, .radius = .{ .all = .sm } },
            .text = .{ .size = .xs, .line_height = .tight, .wrap = .off },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
            .raw = .{ .translate_pct = .{ -50, -50 } },
        },
        .node = .{
            .layout = .{ .position = .absolute, .direction = .column, .align_items = .stretch },
            .look = .{ .radius = .{ .all = .md } },
            .input = .{ .cursor = .unset },
            .states = .{ .focus = .{ .ring = .accent } },
        },
        .overlay = .{ .layout = .{ .position = .absolute, .inset = .{ .all = .none } }, .input = .{ .passthrough = .on } },
        .controls = .{
            .layout = .{ .position = .absolute, .inset = .{ .left = .sm, .bottom = .sm }, .padding = .{ .all = .xxs } },
            .look = .{ .background = .surface_raised, .border = .{ .width = .xxs, .color = .border_muted }, .radius = .{ .all = .md }, .shadow = .md },
            .input = .{ .cursor = .default },
        },
    },
};

const Self = @This();

pub const Point = [2]f32;

/// 画布上的一个节点：位置与大小（画布坐标）
pub const Node = struct {
    /// 标识：连线的 from / to、选择、节点的 key 都用它
    id: u64,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    /// 读屏念的名字
    label: []const u8 = "",
};

/// 画布上的一条连线
pub const Edge = struct {
    id: u64,
    from: u64,
    to: u64,
    /// 折线经过的点（画布坐标，含两端）；不给时是两个节点之间的直线
    points: []const Point = &.{},
    /// 线上的文字
    label: ?[]const u8 = null,
    /// 线和文字的颜色；不写是强调边框色
    tone: ?dot.Tone = null,
};

/// 拖动松开后一个节点的新位置
pub const Move = struct { id: u64, x: f32, y: f32 };

/// 跨帧：视口的平移（逻辑像素）和缩放、选中的节点和连线、正在进行的平移或拖动。由调用方存（要记住视口、从外面改选择）
pub const State = struct {
    x: f32 = 0,
    y: f32 = 0,
    scale: f32 = 1,
    /// 按 fit_view 适应过一次（之后不再自动适应）
    fitted: bool = false,
    nodes: std.ArrayList(u64) = .empty,
    edges: std.ArrayList(u64) = .empty,
    pan: ?struct { px: f32, py: f32, x: f32, y: f32, moved: bool = false } = null,
    drag: ?struct { id: u64, start: Point, dx: f32 = 0, dy: f32 = 0, moved: bool = false } = null,
    /// 这一帧要适应内容（按钮、键盘 0）
    want_fit: bool = false,
    /// 上一帧世界层和各节点框的 id（按下、焦点按它对）
    world_id: u64 = 0,
    frames: std.AutoHashMapUnmanaged(u64, u64) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.nodes.deinit(gpa);
        s.edges.deinit(gpa);
        s.frames.deinit(gpa);
    }

    fn frameOf(s: *const State, node: u64) u64 {
        return s.frames.get(node) orelse 0;
    }

    pub fn nodeSelected(s: *const State, id: u64) bool {
        return std.mem.findScalar(u64, s.nodes.items, id) != null;
    }

    pub fn edgeSelected(s: *const State, id: u64) bool {
        return std.mem.findScalar(u64, s.edges.items, id) != null;
    }

    pub fn clearSelection(s: *State) void {
        s.nodes.clearRetainingCapacity();
        s.edges.clearRetainingCapacity();
    }

    /// 以视口里的 (ox, oy) 为中心缩放到 next（那一点下的内容不动；同对面 zoomAround）
    fn zoomAround(s: *State, next: f32, ox: f32, oy: f32) void {
        const ratio = next / s.scale;
        s.x = ox - (ox - s.x) * ratio;
        s.y = oy - (oy - s.y) * ratio;
        s.scale = next;
    }
};

pub const Result = struct {
    /// 拖动松开（或方向键挪动）后节点的新位置（帧 arena 里）
    moved: []const Move = &.{},
    /// 选择变了
    selection_changed: bool = false,
};

/// 打开着的画布：`while (d.next()) |n|` 写各节点的内容，`d.controls(.{})` 放缩放按钮，`defer d.end()`
pub const Diagram = struct {
    g: *Gui,
    el: ui.El(Self),
    world: ui.El(Self),
    state: *State,
    nodes: []const Node,
    /// 拖动中每个节点这一帧画在哪（拖着的加上位移）
    shown: []const Node,
    selectable: bool,
    draggable: bool,
    index: usize = 0,
    frame: ?ui.El(Self) = null,
    overlay_el: ?ui.El(Self) = null,
    min_scale: f32,
    max_scale: f32,
    view: [2]f32,
    result: Result = .{},

    /// 下一个节点：打开它的节点框（内容写在里面），没有了是 null
    pub fn next(d: *Diagram) ?NodeScope {
        if (d.frame) |f| f.close();
        d.frame = null;
        if (d.index >= d.shown.len) return null;
        const i = d.index;
        d.index += 1;
        const n = d.shown[i];
        const g = d.g;
        var div: ui.KitDiv = .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = .{ n.x, n.y }, .width_px = n.width, .height_px = n.height } };
        div.a11y.label = n.label;
        if (d.selectable) {
            div.input.focusable = .on;
            div.a11y.role = .button;
            div.a11y.selected = if (d.state.nodeSelected(n.id)) .yes else .no;
        }
        if (d.draggable) div.input.cursor = if (d.state.drag != null) .grabbing else .grab else if (d.selectable) div.input.cursor = .pointer;
        if (d.state.nodeSelected(n.id)) div.look.ring = .accent;
        _ = g.core.key(n.id);
        d.frame = d.world.childWith(.node, "", &div);
        const fid = d.frame.?.id();
        d.state.frames.put(g.core.gpa, n.id, fid) catch @panic("OOM");
        return .{ .index = i, .node = n, .id = fid };
    }

    /// 浮在最上面的一层（不随视口动）：之后写的内容放在里面，直到 end
    pub fn overlay(d: *Diagram) void {
        if (d.overlay_el != null) return;
        if (d.frame) |f| f.close();
        d.frame = null;
        d.index = d.shown.len;
        d.world.close();
        _ = d.g.core.key(0x0E2A);
        d.overlay_el = d.el.child(.overlay, "");
    }

    /// 缩放按钮（左下角的浮动面板：缩小、比例、放大、适应画布；同对面 DiagramControls）
    pub fn controls(d: *Diagram, o: kit.zoom_controls.Props) void {
        d.overlay();
        const g = d.g;
        const panel = d.overlay_el.?.child(.controls, "");
        defer panel.close();
        var p = o;
        if (p.fit == null) p.fit = true;
        if (p.reset == null) p.reset = true;
        if (p.fit_icon == null) p.fit_icon = &kit.lucide.scan;
        if (p.labels == null) p.labels = .{ .fit = g.t(.diagram_fit) };
        if (p.can_zoom_in == null) p.can_zoom_in = d.state.scale < d.max_scale - 1e-4;
        if (p.can_zoom_out == null) p.can_zoom_out = d.state.scale > d.min_scale + 1e-4;
        const s = d.state;
        if (g.zoomControls(s.scale, p)) |act| switch (act) {
            .zoom_in => zoomBy(s, step, d.view, d.min_scale, d.max_scale),
            .zoom_out => zoomBy(s, 1.0 / step, d.view, d.min_scale, d.max_scale),
            .reset => zoomBy(s, 1 / s.scale, d.view, d.min_scale, d.max_scale),
            .fit => s.want_fit = true,
        };
        if (s.want_fit) g.core.wakeAt(g.input().time);
    }

    pub fn end(d: *Diagram) void {
        if (d.frame) |f| f.close();
        d.frame = null;
        if (d.overlay_el) |o| o.close() else d.world.close();
        d.el.close();
    }
};

/// next() 给的一个节点：在 nodes 里的位置、这一帧画在哪、节点框的 id
pub const NodeScope = struct { index: usize, node: Node, id: u64 };

fn zoomBy(s: *State, k: f32, view: [2]f32, lo: f32, hi: f32) void {
    s.zoomAround(std.math.clamp(s.scale * k, lo, hi), view[0] / 2, view[1] / 2);
}

/// 内容的范围（画布坐标）：全部节点和连线的点
fn extentOf(nodes: []const Node, edges: []const Edge) ?[4]f32 {
    var lo: Point = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: Point = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (nodes) |n| {
        lo = .{ @min(lo[0], n.x), @min(lo[1], n.y) };
        hi = .{ @max(hi[0], n.x + n.width), @max(hi[1], n.y + n.height) };
    }
    for (edges) |e| for (e.points) |p| {
        lo = .{ @min(lo[0], p[0]), @min(lo[1], p[1]) };
        hi = .{ @max(hi[0], p[0]), @max(hi[1], p[1]) };
    };
    if (lo[0] > hi[0]) return null;
    return .{ lo[0], lo[1], hi[0] - lo[0], hi[1] - lo[1] };
}

/// 把内容放进视口并居中（同对面 fitTransform：不超过原大，再限制在 min～max）
fn fit(s: *State, view: [2]f32, ext: [4]f32, lo: f32, hi: f32) void {
    const fits = struct {
        fn f(room: f32, size: f32) f32 {
            return if (size > 0 and room > 0) room / size else 1;
        }
    }.f;
    const k = std.math.clamp(@min(fits(view[0] - fit_padding * 2, ext[2]), fits(view[1] - fit_padding * 2, ext[3]), 1), lo, hi);
    s.scale = k;
    s.x = (view[0] - ext[2] * k) / 2 - ext[0] * k;
    s.y = (view[1] - ext[3] * k) / 2 - ext[1] * k;
}

fn nodeById(nodes: []const Node, id: u64) ?Node {
    for (nodes) |n| if (n.id == id) return n;
    return null;
}

/// 从节点中心朝 toward 的射线和节点轮廓（矩形）的交点（同对面 borderPoint）
fn borderPoint(n: Node, toward: Point) Point {
    const c: Point = .{ n.x + n.width / 2, n.y + n.height / 2 };
    const dx = toward[0] - c[0];
    const dy = toward[1] - c[1];
    if (dx == 0 and dy == 0) return c;
    const k = 1 / @max(@abs(dx) / (n.width / 2), @abs(dy) / (n.height / 2));
    return .{ c[0] + dx * k, c[1] + dy * k };
}

fn dist(a: Point, b: Point) f32 {
    return std.math.hypot(b[0] - a[0], b[1] - a[1]);
}

/// 从 from 朝 to 走 length 的点
fn towards(from: Point, to: Point, length: f32) Point {
    const total = dist(from, to);
    if (total == 0) return from;
    return .{ from[0] + (to[0] - from[0]) * length / total, from[1] + (to[1] - from[1]) * length / total };
}

/// 折线走到一半长度的点（连线文字放这里）
fn midpoint(points: []const Point) Point {
    if (points.len == 0) return .{ 0, 0 };
    var total: f32 = 0;
    for (points[1..], 0..) |p, i| total += dist(points[i], p);
    var remaining = total / 2;
    for (points[1..], 0..) |p, i| {
        const seg = dist(points[i], p);
        if (remaining <= seg) return towards(points[i], p, remaining);
        remaining -= seg;
    }
    return points[points.len - 1];
}

/// 点到折线的距离（点连线用）
fn distanceToPolyline(p: Point, points: []const Point) f32 {
    var best = std.math.inf(f32);
    for (points[1..], 0..) |b, i| {
        const a = points[i];
        const ab: Point = .{ b[0] - a[0], b[1] - a[1] };
        const len2 = ab[0] * ab[0] + ab[1] * ab[1];
        const t = if (len2 == 0) 0 else std.math.clamp(((p[0] - a[0]) * ab[0] + (p[1] - a[1]) * ab[1]) / len2, 0, 1);
        best = @min(best, dist(p, .{ a[0] + ab[0] * t, a[1] + ab[1] * t }));
    }
    return best;
}

/// 一条连线的折线：给了 points 就用它（两端的节点正在拖时跟着平移端点），否则是两个节点之间的直线
fn route(a: std.mem.Allocator, e: Edge, from: Node, to: Node, from0: Node, to0: Node) []const Point {
    if (e.points.len >= 2) {
        const dfx = from.x - from0.x;
        const dfy = from.y - from0.y;
        const dtx = to.x - to0.x;
        const dty = to.y - to0.y;
        if (dfx == 0 and dfy == 0 and dtx == 0 and dty == 0) return e.points;
        // 拖动中：两端的点跟着各自的节点，中间的点按起点的位移
        const out = a.alloc(Point, e.points.len) catch @panic("OOM");
        for (e.points, out, 0..) |p, *q, k| q.* = if (k == e.points.len - 1) .{ p[0] + dtx, p[1] + dty } else .{ p[0] + dfx, p[1] + dfy };
        return out;
    }
    const out = a.alloc(Point, 2) catch @panic("OOM");
    out[0] = borderPoint(from, .{ to.x + to.width / 2, to.y + to.height / 2 });
    out[1] = borderPoint(to, .{ from.x + from.width / 2, from.y + from.height / 2 });
    return out;
}

/// 折线的路径命令（拐角是半径 radius 的圆角，不超过相邻两段各自的一半；同对面 polylinePath），坐标减去 origin
fn polylineCmds(a: std.mem.Allocator, points: []const Point, radius: f32, origin: Point) []const ui.PathCmd {
    var out: std.ArrayList(ui.PathCmd) = .empty;
    const o: @Vector(2, f32) = origin;
    out.append(a, .{ .move = @as(@Vector(2, f32), points[0]) - o }) catch @panic("OOM");
    for (points[1..], 1..) |p, i| {
        const pv: @Vector(2, f32) = p;
        if (i + 1 >= points.len or radius <= 0) {
            out.append(a, .{ .line = pv - o }) catch @panic("OOM");
            continue;
        }
        const prev = points[i - 1];
        const nxt = points[i + 1];
        const r = @min(radius, dist(prev, p) / 2, dist(p, nxt) / 2);
        const before: @Vector(2, f32) = towards(p, prev, r);
        const after: @Vector(2, f32) = towards(p, nxt, r);
        // 二次贝塞尔升成三次：控制点各取 2/3
        out.append(a, .{ .line = before - o }) catch @panic("OOM");
        out.append(a, .{ .cubic = .{ before + (pv - before) * @as(@Vector(2, f32), @splat(2.0 / 3.0)) - o, after + (pv - after) * @as(@Vector(2, f32), @splat(2.0 / 3.0)) - o, after - o } }) catch @panic("OOM");
    }
    return out.items;
}

/// 终点的箭头：尖端在终点、沿最后一段的方向，底边宽是长的一半的两倍（同对面 arrowHead）
fn arrowCmds(a: std.mem.Allocator, points: []const Point, size: f32, origin: Point) ?[]const ui.PathCmd {
    const tip = points[points.len - 1];
    var k = points.len - 1;
    const from = while (k > 0) {
        k -= 1;
        if (points[k][0] != tip[0] or points[k][1] != tip[1]) break points[k];
    } else return null;
    const angle = std.math.atan2(tip[1] - from[1], tip[0] - from[0]);
    const back: Point = .{ tip[0] - @cos(angle) * size, tip[1] - @sin(angle) * size };
    const half = size * 0.5;
    const o: @Vector(2, f32) = origin;
    const out = a.alloc(ui.PathCmd, 4) catch @panic("OOM");
    out[0] = .{ .move = @as(@Vector(2, f32), tip) - o };
    out[1] = .{ .line = @as(@Vector(2, f32), .{ back[0] + @sin(angle) * half, back[1] - @cos(angle) * half }) - o };
    out[2] = .{ .line = @as(@Vector(2, f32), .{ back[0] - @sin(angle) * half, back[1] + @cos(angle) * half }) - o };
    out[3] = .close;
    return out;
}

/// 去掉终点处箭头占的一段（线画到箭头的底边，不从箭尖下面露出来）
fn trimEnd(a: std.mem.Allocator, points: []const Point, length: f32) []const Point {
    if (points.len < 2 or length <= 0) return points;
    const tip = points[points.len - 1];
    const before = points[points.len - 2];
    if (dist(before, tip) <= length) return points;
    const out = a.dupe(Point, points) catch @panic("OOM");
    out[out.len - 1] = towards(tip, before, length);
    return out;
}

/// 连线的颜色：选中是品牌色，有色调是它，否则强调边框色
fn edgeColor(e: Edge, selected: bool) ui.Color {
    if (selected) return .accent;
    return if (e.tone) |t| t.fill() else .border_strong;
}

pub fn diagram(g: *Gui, label: []const u8, nodes: []const Node, edges: []const Edge, s: *State, o: Props) Diagram {
    const m = g.resolve(@This(), o);
    const a = g.core.arena();
    const in = g.input();
    const selectable = m.selectable orelse false;
    const draggable = m.draggable orelse false;
    const lo = m.min_scale orelse 0.2;
    const hi = m.max_scale orelse 2;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .label = label }, .raw = .{ .height_px = m.height_px orelse 360 } });
    const id = el.id();
    const px = g.core.media.scale;
    const rect = g.core.lastRect(id);
    // 视口的内边距盒（逻辑像素）：世界层从它的左上角开始
    const view: [2]f32 = if (rect) |r| .{ r[2] / px - 2, r[3] / px - 2 } else .{ 0, 0 };
    const origin: ?[2]f32 = if (s.world_id != 0) (if (g.core.lastRect(s.world_id)) |r| .{ r[0], r[1] } else null) else null;
    // 指针 → 视口里的逻辑像素、画布坐标
    const local: ?Point = if (origin) |org| .{ (in.pointer[0] - org[0]) / px + s.x, (in.pointer[1] - org[1]) / px + s.y } else null;
    const toWorld = struct {
        fn f(st: *const State, p: Point) Point {
            return .{ (p[0] - st.x) / st.scale, (p[1] - st.y) / st.scale };
        }
    }.f;
    var result: Result = .{};

    // ─── 适应内容：fit_view 第一次有尺寸时、按钮和键盘 0 ───
    const ext = extentOf(nodes, edges);
    if (view[0] > 0) if (ext) |e| {
        if ((m.fit_view orelse false) and !s.fitted) {
            fit(s, view, e, lo, hi);
            s.fitted = true;
        }
        if (s.want_fit) {
            fit(s, view, e, lo, hi);
            s.want_fit = false;
        }
    };
    if (rect == null) g.core.wakeAt(in.time);

    // ─── 滚轮：以指针为中心缩放 ───
    if (in.wheel_target == id and in.scroll != 0) if (local) |p| {
        s.zoomAround(std.math.clamp(s.scale * @exp(-0.2 * in.scroll), lo, hi), p[0], p[1]);
    };

    // ─── 按下：在节点上是拖节点，在空白处是平移 ───
    if (in.press_started and in.pressed == id) s.pan = .{ .px = in.pointer[0], .py = in.pointer[1], .x = s.x, .y = s.y };
    if (s.pan) |*p| {
        if (in.pressed == 0) {
            // 没拖动的是点击：点在连线上选中它，点在空白处清空选择
            if (!p.moved and selectable) if (local) |lp| {
                const w = toWorld(s, lp);
                var hit: ?u64 = null;
                var best: f32 = 7 / s.scale;
                for (edges) |e| {
                    const f = nodeById(nodes, e.from) orelse continue;
                    const t = nodeById(nodes, e.to) orelse continue;
                    const d = distanceToPolyline(w, route(a, e, f, t, f, t));
                    if (d < best) {
                        best = d;
                        hit = e.id;
                    }
                }
                const additive = in.shift or in.ctrl;
                if (hit) |eid| {
                    if (!additive) s.clearSelection();
                    if (std.mem.findScalar(u64, s.edges.items, eid)) |k| {
                        if (additive) _ = s.edges.orderedRemove(k);
                    } else s.edges.append(g.core.gpa, eid) catch @panic("OOM");
                    result.selection_changed = true;
                } else if (!additive and (s.nodes.items.len > 0 or s.edges.items.len > 0)) {
                    s.clearSelection();
                    result.selection_changed = true;
                }
            };
            s.pan = null;
        } else {
            const dx = (in.pointer[0] - p.px) / px;
            const dy = (in.pointer[1] - p.py) / px;
            if (@abs(dx) + @abs(dy) > 3) p.moved = true;
            if (p.moved) {
                s.x = p.x + dx;
                s.y = p.y + dy;
            }
        }
    }

    // ─── 键盘（视口有焦点）：方向键平移、+ / − 缩放、0 适应内容 ───
    if (in.focused == id) {
        s.x -= @as(f32, @floatFromInt(in.arrow[0])) * key_pan;
        s.y -= @as(f32, @floatFromInt(in.arrow[1])) * key_pan;
        for (in.typed) |ch| switch (ch) {
            '+', '=' => zoomBy(s, step, view, lo, hi),
            '-', '_' => zoomBy(s, 1.0 / step, view, lo, hi),
            '0' => s.want_fit = true,
            else => {},
        };
        if (s.want_fit) g.core.wakeAt(in.time);
    }
    if (selectable) {
        // Ctrl+A 全选；Esc 清空（焦点在画布里时）
        const inside = in.focused == id or for (nodes) |n| {
            if (in.focused != 0 and in.focused == s.frameOf(n.id)) break true;
        } else false;
        if (inside) {
            for (in.edits) |e| if (e.key == .select_all) {
                s.clearSelection();
                for (nodes) |n| s.nodes.append(g.core.gpa, n.id) catch @panic("OOM");
                for (edges) |e2| s.edges.append(g.core.gpa, e2.id) catch @panic("OOM");
                result.selection_changed = true;
            };
            if (s.nodes.items.len > 0 or s.edges.items.len > 0) if (g.core.takeEscape(id)) {
                s.clearSelection();
                result.selection_changed = true;
            };
        }
    }

    // ─── 节点：点选、拖动、键盘 ───
    var moved: std.ArrayList(Move) = .empty;
    const snap = m.snap;
    const snapTo = struct {
        fn f(v: f32, grid: ?f32) f32 {
            const sz = grid orelse return v;
            return if (sz > 0) @round(v / sz) * sz else v;
        }
    }.f;
    for (nodes) |n| {
        const fid = s.frameOf(n.id);
        if (in.press_started and in.pressed == fid and in.pressed != 0) {
            if (draggable) if (local) |lp| {
                s.drag = .{ .id = n.id, .start = toWorld(s, lp) };
            };
            if (!draggable and selectable) selectNode(g, s, n.id, in.shift or in.ctrl, &result);
        }
        // 聚焦的节点：Enter / 空格选中，方向键挪（可拖动时，选中的一起挪）
        if (in.focused == fid and fid != 0) {
            if (selectable and in.clicked == fid and in.click_count == 0) selectNode(g, s, n.id, in.shift or in.ctrl, &result);
            if (draggable and (in.arrow[0] != 0 or in.arrow[1] != 0)) {
                const unit: f32 = (snap orelse 10) * @as(f32, if (in.shift) 5 else 1);
                const dx = @as(f32, @floatFromInt(in.arrow[0])) * unit;
                const dy = @as(f32, @floatFromInt(in.arrow[1])) * unit;
                for (nodes) |q| if (q.id == n.id or (s.nodeSelected(n.id) and s.nodeSelected(q.id))) {
                    moved.append(a, .{ .id = q.id, .x = snapTo(q.x + dx, snap), .y = snapTo(q.y + dy, snap) }) catch @panic("OOM");
                };
            }
        }
    }
    if (s.drag) |*dg| {
        if (in.pressed == 0) {
            if (dg.moved) {
                for (nodes) |q| if (q.id == dg.id or (s.nodeSelected(dg.id) and s.nodeSelected(q.id))) {
                    moved.append(a, .{ .id = q.id, .x = snapTo(q.x + dg.dx, snap), .y = snapTo(q.y + dg.dy, snap) }) catch @panic("OOM");
                };
            } else if (selectable) selectNode(g, s, dg.id, in.shift or in.ctrl, &result);
            s.drag = null;
        } else if (local) |lp| {
            const w = toWorld(s, lp);
            const dx = w[0] - dg.start[0];
            const dy = w[1] - dg.start[1];
            if (@abs(dx) * s.scale + @abs(dy) * s.scale > 3) dg.moved = true;
            if (dg.moved) {
                dg.dx = dx;
                dg.dy = dy;
            }
        }
    }
    result.moved = moved.items;

    // 这一帧画在哪：拖着的（和一起选中的）加上位移、吸附
    const shown = a.alloc(Node, nodes.len) catch @panic("OOM");
    for (nodes, shown) |n, *v| {
        v.* = n;
        if (s.drag) |dg| if (dg.moved and (n.id == dg.id or (s.nodeSelected(dg.id) and s.nodeSelected(n.id)))) {
            v.x = snapTo(n.x + dg.dx, snap);
            v.y = snapTo(n.y + dg.dy, snap);
        };
    }
    if (s.pan != null) el.patchRoot(&.{ .input = .{ .cursor = .grabbing } });

    // ─── 世界层：平移是 translate_px、缩放是内核的子树缩放 ───
    _ = g.core.key(0x3071D);
    const world = el.childWith(.world, "", &.{ .raw = .{ .translate_px = .{ s.x, s.y }, .zoom = s.scale } });
    s.world_id = world.id();
    s.frames.clearRetainingCapacity();
    // 连线：一条一个路径节点（铺在内容范围上），箭头另一个，文字在线走到一半的地方
    const e_ext = extentOf(shown, edges) orelse .{ 0, 0, 1, 1 };
    const org: Point = .{ e_ext[0], e_ext[1] };
    const cover: ui.KitDiv = .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = .{ e_ext[0], e_ext[1] }, .width_px = @max(1, e_ext[2]), .height_px = @max(1, e_ext[3]) } };
    const radius = m.edge_radius orelse 6;
    for (edges) |e| {
        const f0 = nodeById(nodes, e.from) orelse continue;
        const t0 = nodeById(nodes, e.to) orelse continue;
        const f = nodeById(shown, e.from).?;
        const t = nodeById(shown, e.to).?;
        const pts = route(a, e, f, t, f0, t0);
        if (pts.len < 2) continue;
        const selected = s.edgeSelected(e.id);
        const color = edgeColor(e, selected);
        const line = a.create(ui.Shape) catch @panic("OOM");
        line.* = .{ .cmds = polylineCmds(a, trimEnd(a, pts, arrow * 0.7), radius, org), .stroke = .{ .width = if (selected) 2.5 else 1.5, .paint = .{ .color = color } } };
        _ = g.core.key(0xED6E_0000_0000 + (e.id & 0xFFFF_FFFF));
        _ = world.shapeLeaf(.edge, line, &cover);
        if (arrowCmds(a, pts, arrow, org)) |cmds| {
            const head = a.create(ui.Shape) catch @panic("OOM");
            head.* = .{ .cmds = cmds, .fill = .{ .color = color } };
            _ = g.core.key(0xA220_0000_0000 + (e.id & 0xFFFF_FFFF));
            _ = world.shapeLeaf(.edge_arrow, head, &cover);
        }
        if (e.label) |text| {
            const mid = midpoint(pts);
            var d: ui.KitDiv = .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = mid } };
            if (e.tone) |tn| d.look.foreground = if (selected) .accent else tn.fill();
            _ = g.core.key(0x7E47_0000_0000 + (e.id & 0xFFFF_FFFF));
            world.leafWith(.edge_text, text, &d);
        }
    }
    return .{ .g = g, .el = el, .world = world, .state = s, .nodes = nodes, .shown = shown, .selectable = selectable, .draggable = draggable, .min_scale = lo, .max_scale = hi, .view = view, .result = result };
}

fn selectNode(g: *Gui, s: *State, id: u64, additive: bool, r: *Result) void {
    if (!additive) {
        if (s.nodes.items.len == 1 and s.nodes.items[0] == id and s.edges.items.len == 0) return;
        s.clearSelection();
    }
    if (std.mem.findScalar(u64, s.nodes.items, id)) |k| {
        if (additive) _ = s.nodes.orderedRemove(k);
    } else s.nodes.append(g.core.gpa, id) catch @panic("OOM");
    r.selection_changed = true;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "画布：适应内容、节点和连线；滚轮以指针为中心缩放（节点跟着缩）；点选、拖动给出新位置；拖空白处平移" {
    const D = struct {
        nodes: [2]Node = .{ .{ .id = 1, .x = 0, .y = 0, .width = 100, .height = 40, .label = "申请" }, .{ .id = 2, .x = 200, .y = 100, .width = 100, .height = 40, .label = "审批" } },
        edges: [1]Edge = .{.{ .id = 10, .from = 1, .to = 2, .label = "提交" }},
        view: State = .{},
        moved: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("流程", &d.nodes, &d.edges, &d.view, .{ .fit_view = true, .selectable = true, .draggable = true, .height_px = 300 });
            defer dg.end();
            while (dg.next()) |n| g.diagramNode(.{ .title = d.nodes[n.index].label });
            dg.controls(.{});
            for (dg.result.moved) |mv| for (&d.nodes) |*n| if (n.id == mv.id) {
                n.x = mv.x;
                n.y = mv.y;
                d.moved += 1;
            };
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.view.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..3) |_| try h.frame();
    // 内容 300×140 放得下：原大、居中
    try testing.expectEqual(@as(f32, 1), d.view.scale);
    const frames = try h.all(.{ .component = "diagram", .part = "node" });
    try testing.expectEqual(@as(usize, 2), frames.len);
    const root = try h.get(.{ .component = "diagram", .part = "root" });
    try testing.expectApproxEqAbs(root.box.x + root.box.w / 2, (frames[0].box.x + frames[1].box.x + frames[1].box.w) / 2, 1);
    try testing.expectEqual(@as(f32, 100), frames[0].box.w);
    _ = try h.get(.{ .component = "diagram", .part = "edge_text", .text = "提交" });
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "diagram", .part = "edge_arrow" }));
    // 滚轮放大（向上一格）：节点跟着变大，指针下的点不动
    const c0 = frames[0].center();
    h.pointer.x, h.pointer.y = c0;
    h.pointer.scroll = -1;
    for (0..2) |_| try h.frame();
    try testing.expect(d.view.scale > 1.2);
    const a1 = try h.get(.{ .component = "diagram", .part = "node", .nth = 0 });
    try testing.expectApproxEqAbs(100 * d.view.scale, a1.box.w, 0.5);
    try testing.expectApproxEqAbs(c0[0], a1.center()[0], 0.5);
    // 点节点：选中（外面一圈品牌色）
    try h.click(.{ .component = "diagram", .part = "node", .nth = 0 });
    try h.frame();
    try testing.expect(d.view.nodeSelected(1));
    // 拖第二个节点：松开后位置按画布坐标改（屏幕上拖 30px 是 30 / 缩放）
    const b = (try h.get(.{ .component = "diagram", .part = "node", .nth = 1 })).center();
    h.pointer.x, h.pointer.y = b;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += 30;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(u32, 1), d.moved);
    try testing.expectApproxEqAbs(200 + 30 / d.view.scale, d.nodes[1].x, 0.5);
    // 拖空白处：平移
    const x0 = d.view.x;
    h.pointer.x, h.pointer.y = .{ root.box.x + root.box.w - 20, root.box.y + 20 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += 50;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try testing.expectApproxEqAbs(x0 + 50, d.view.x, 0.5);
    // 适应画布按钮：回到原大、居中
    try h.click(.{ .component = "button", .part = "root", .text = "适应画布" });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(f32, 1), d.view.scale);
}

// ───────────── 标准节点 ─────────────

/// 画布的标准节点：填满节点框的卡片（同对面 DiagramNode）。标题中等字重、说明 xs 次要色；色调改底色和边框；
/// align = start 时内容靠起始边（名片式，前面是头像或图标）；active 是正在进行（边框用色调的实色、外面一圈光晕）。
pub const Card = struct {
    pub const Part = enum {
        root,
        start,
        body,
        title,
        description,
        pub const component = "diagram_node";
    };
    pub const Align = enum { center, start };
    pub const Look = struct { @"align": Align = .center };
    pub const Own = struct {
        title: ?[]const u8 = null,
        description: ?[]const u8 = null,
        tone: ?dot.Tone = null,
        @"align": ?Align = null,
        /// 起始边的头像（名字，取首字）
        avatar: ?[]const u8 = null,
        /// 起始边的图标（颜色跟着色调）
        icon: ?*const ui.Vector = null,
        active: ?bool = null,
        /// 虚线边框：草稿、停用、还没走到的
        dashed: ?bool = null,
    };
    pub const docs = .{
        .title = "标题：节点的名字",
        .description = "标题下的说明（次要文字）：岗位、类型、处理人",
        .tone = "色调：底色、边框与起始边图标的颜色，默认 neutral",
        .@"align" = "内容的对齐：center 居中（流程步骤，默认），start 靠起始边（名片式）",
        .avatar = "起始边的头像（名字）",
        .icon = "起始边的图标，颜色跟着色调",
        .active = "正在进行：边框用色调的实色、外面一圈光晕（流程的当前步骤）",
        .dashed = "虚线边框：草稿、停用、还没走到的",
    };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(Card.Part, Card.Look) = .{
        .base = .{
            .root = .{
                .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .gap = .sm, .padding = .{ .x = .sm }, .grow = .on, .min_width = .none, .overflow = .clip },
                .look = .{ .radius = .{ .all = .md }, .shadow = .sm, .border = .{ .width = .xs } },
                .text = .{ .line_height = .tight },
                .input = .{ .passthrough = .on },
            },
            .start = .{ .layout = .{ .shrink = .off } },
            .body = .{ .layout = .{ .direction = .column, .gap = .xxs, .min_width = .none }, .text = .{ .@"align" = .center } },
            .title = .{ .text = .{ .weight = .medium } },
            .description = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs } },
        },
        .variants = .{ .@"align" = .{
            .center = .{},
            .start = .{ .root = .{ .layout = .{ .justify = .start } }, .body = .{ .text = .{ .@"align" = .start } } },
        } },
    };
};

/// 色调的底色和边框（同对面 diagramNodeToneStyles）、起始边图标的颜色
fn toneColors(t: dot.Tone) struct { bg: ui.Color, border: ui.Color, icon: ui.Color } {
    return switch (t) {
        .neutral => .{ .bg = .surface_raised, .border = .border_strong, .icon = .text_muted },
        .accent => .{ .bg = .accent_soft, .border = .accent_border, .icon = .accent_text },
        .info => .{ .bg = .info_soft, .border = .info_border, .icon = .info_text },
        .success => .{ .bg = .success_soft, .border = .success_border, .icon = .success_text },
        .warning => .{ .bg = .warning_soft, .border = .warning_border, .icon = .warning_text },
        .danger => .{ .bg = .danger_soft, .border = .danger_border, .icon = .danger_text },
    };
}

pub fn diagramNode(g: *Gui, o: Card.Props) void {
    const m = g.resolve(Card, o);
    const el = g.open(Card, m.title orelse "", &m, g.recipeParts(@TypeOf(Card.recipe), &Card.recipe, ui.lookOf(Card.Look, m)));
    defer el.close();
    const tone = m.tone orelse .neutral;
    const c = toneColors(tone);
    var d: ui.KitDiv = .{ .look = .{ .background = c.bg, .border = .{ .color = if (m.active orelse false) tone.fill() else c.border, .dashed = if (m.dashed orelse false) .on else .unset } } };
    if (m.active orelse false) d.look.halo = tone.fill();
    el.patchRoot(&d);
    if (m.avatar) |name| {
        const st = el.child(.start, "");
        defer st.close();
        _ = g.avatar(name, .{ .size = .sm });
    } else if (m.icon) |v| {
        const st = el.childWith(.start, "", &.{ .look = .{ .foreground = c.icon } });
        defer st.close();
        g.icon(v, .{});
    }
    const body = el.child(.body, "");
    defer body.close();
    if (m.title) |t| body.leaf(.title, t);
    if (m.description) |t| body.leaf(.description, t);
}
