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
//! - 连线：points 是排好的折线（拐角圆角 6），没给时是两个节点之间的直线、两端落在节点的轮廓上（圆是框里的椭圆、菱形是四边中点连成的）；
//!   终点画箭头（9），线画到箭头的底边；线 1.5 强调边框色，选中时品牌色 2.5；tone 改线和文字的颜色，dashed 画虚线（6 4）；
//!   label 写在线走到一半的地方（xs、次要色、表面色底）。
//! - 节点的 shape（rect / pill / circle / diamond）：节点里的 DiagramNode 跟着画（经上下文 Frame），选中的描边跟着胶囊、圆的形状。
//! - 选择（selectable）：点节点或连线选中它，按住 Shift / Ctrl 再点加选或取消；点空白处、Esc 清空，Ctrl+A 全选。
//!   选中的节点外面一圈品牌色的描边。框选：drag_mode = select 时拖空白处（平移方式下按住 Shift 拖），
//!   selection_mode 定整个框住还是碰到就算，按住 Ctrl（select 时 Shift 也算）加进原来的选择；select 时滚轮平移、Ctrl + 滚轮缩放。
//!   触摸屏捏合缩放。
//! - 拖动（draggable）：拖节点（选中的一起拖），snap 吸附网格，guides 与别的节点的边、中线对齐时吸过去并画对齐线（屏幕 6px 内），
//!   拖到视口边上（32px 内）自动平移，Esc 取消；松开后 result.moved 给出新位置；聚焦的节点按方向键挪一步（8，有 snap 时一格；Shift 五步）。
//! - 键盘：节点按数组顺序用 Tab 聚焦，Enter / 空格选中。
//!
//! 和 vue-tsx-pro 的不同：节点和连线的标识是 u64（对面是字符串）；节点内容写在 next() 的作用域里（对面是渲染函数）；
//! 视口状态由调用方存（State，对面是 useDiagram 的控制器）；选择在 State 里。
//! - 小地图（`d.minimap(.{})`）：整张图的缩略和视口的框，按或拖把视口移过去。
//! - 连线（connectable）：悬停或选中的节点四条边上出现端口，从端口拖到另一个节点上松开得到 result.connected；选中的连线两端出现把手，
//!   拖到别的节点上得到 result.reconnected。有名字的端口（Node.ports）一直画在边上，从输出拖到输入。
//! - 路由（routing）：straight 直线、orthogonal 绕开节点的正交折线、bezier 曲线（不画箭头）；算法和 layoutLayers 在 diagram_route.zig。
//!
//! - 泳道（lanes）画在最底下；State 的 zoomIn / zoomOut / fitView / reveal 从画布外面操作视口。
//!
//! - 导出：State.exportPng 把整张图存成 PNG；可选择时连线也能 Tab 聚焦。
//!
//! 未做（记下）：按住空格拖动平移（内核没有按住的键）、SVG 导出、有名字的端口悬停提示名字、键盘聚焦到视口外的节点时自动平移。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const curve = @import("curve.zig");
const dot = @import("../base/status_dot.zig");
const route = @import("diagram_route.zig");

/// 分层自动排版（见 diagram_route.zig）
pub const layoutLayers = route.layoutLayers;
pub const LayerNode = route.LayerNode;
pub const LayerEdge = route.LayerEdge;
pub const LayerOptions = route.LayerOptions;
/// 正交路由、贝塞尔曲线、端口位置的纯函数（自己排版、把路由结果存成 Edge.points 时用）
pub const routing = route;

pub const Part = enum {
    /// 视口（能聚焦：方向键平移、+ / − 缩放）
    root,
    /// 随视口平移缩放的一层
    world,
    /// 泳道（画在连线和节点下面的虚线分区）、其中一条、左边的泳道名
    lanes,
    lane,
    lane_header,
    /// 一条连线（路径）
    edge,
    /// 连线终点的箭头
    edge_arrow,
    /// 连线上的文字
    edge_text,
    /// 节点框
    node,
    /// 框选时拖出的矩形
    marquee,
    /// 拖动时和别的节点对齐的线
    guide,
    /// 节点边上拖出连线的端口（connectable，悬停或选中的节点四条边的中点）
    port,
    /// 选中的连线两端的改接把手
    edge_end,
    /// 拖动中的连线预览
    link_preview,
    /// 小地图的浮动面板（点或拖把视口移过去）
    minimap,
    /// 小地图里的节点方块（一条路径）
    minimap_nodes,
    /// 小地图里当前视口的框
    minimap_viewport,
    /// 浮在最上面、不随视口动的一层（缩放按钮、图例）
    overlay,
    /// 缩放按钮的浮动面板
    controls,
    pub const component = "diagram";
};

pub const Look = struct {};

/// 拖动空白处做什么：pan 平移（滚轮缩放）；select 框选（滚轮平移、Shift 横向，按住 Ctrl 滚轮缩放）
pub const DragMode = enum { pan, select };
/// 框选算哪些：full 整个框住才算，partial 碰到就算
pub const SelectionMode = enum { full, partial };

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
    drag_mode: ?DragMode = null,
    selection_mode: ?SelectionMode = null,
    /// 拖动时与别的节点的边、中线对齐就吸过去并画对齐线，默认 true
    guides: ?bool = null,
    /// 对齐线吸附的距离（屏幕逻辑像素，不随缩放变），默认 6
    guide_tolerance: ?f32 = null,
    /// 能从节点的端口拖出连线（result.connected）；选中的连线两端可以拖去改接（result.reconnected）
    connectable: ?bool = null,
    /// 没给 points 的连线怎么画
    routing: ?Routing = null,
    /// 泳道（画在最底下、随视口平移缩放；适应画布时把整片泳道放进来）
    lanes: ?Lanes = null,
    /// 适应画布时还要放进来的范围（画布坐标 x、y、宽、高）
    extent: ?[4]f32 = null,
};

/// 一条泳道：名字（岗位、部门、系统）和高（画布坐标；不写用 Lanes.lane_size）
pub const Lane = struct { name: []const u8, size: ?f32 = null };

/// 一组横向泳道（同对面 DiagramLanes）：从 (x, y) 往下排，左边一栏是泳道名；节点的纵坐标落在哪条泳道里由使用方排
pub const Lanes = struct {
    lanes: []const Lane,
    /// 泳道的长度（含泳道名那一栏）
    width: f32,
    lane_size: f32 = 120,
    x: f32 = 0,
    y: f32 = 0,
    /// 泳道名那一栏的宽
    header: f32 = 88,

    /// 整片泳道占的范围（x、y、宽、高）
    pub fn extent(l: Lanes) [4]f32 {
        var h: f32 = 0;
        for (l.lanes) |lane| h += lane.size orelse l.lane_size;
        return .{ l.x, l.y, l.width, h };
    }
};

/// 没给 points 的连线的画法：straight 两个节点之间的直线；orthogonal 绕开节点的正交折线（同一条边上的几条线排开）；
/// bezier 从两端沿边（端口）的朝向伸出去的曲线（节点图，不画箭头）
pub const Routing = enum { straight, orthogonal, bezier };

pub const docs = .{
    .height_px = "视口的高（逻辑像素），默认 360",
    .fit_view = "第一次有尺寸时把全部内容放进视口（四周留 48px，不超过原大）；默认从原点、原大开始",
    .selectable = "点节点、连线选中（Shift / Ctrl 加选），点空白处、Esc 清空，Ctrl+A 全选；选择在 State 里",
    .draggable = "拖节点（选中的一起拖），聚焦的节点按方向键挪；松开后 result.moved 给出新位置",
    .snap = "拖动、方向键挪动时吸附到的网格（画布坐标）；不写不吸附，方向键一步 10",
    .min_scale = "最小缩放，默认 0.2",
    .max_scale = "最大缩放，默认 2",
    .edge_radius = "折线拐角的圆角半径（画布坐标），默认 6",
    .drag_mode = "拖动空白处：pan 平移（默认，滚轮缩放；可选择时按住 Shift 拖动是框选）；select 框选（滚轮平移、Shift 横向，Ctrl + 滚轮缩放）",
    .guides = "拖动时与别的节点的左、中、右（上、中、下）对齐就吸过去并画品牌色的虚线对齐线，默认 true",
    .connectable = "连线：悬停或选中的节点四条边上出现端口，从端口拖到另一个节点上松开得到 result.connected；选中的连线两端出现把手，拖到别的节点上得到 result.reconnected；节点的 link_target = false 时连不到它。Esc 取消",
    .lanes = "泳道：虚线框出的一组横向分区，左边一栏是泳道名，不着底色；画在连线和节点下面、随视口平移缩放，适应画布时整片放进来",
    .extent = "适应画布时还要放进来的范围（画布坐标 x、y、宽、高），和节点、连线的范围合在一起",
    .routing = "没给 points 的连线怎么画：straight 直线（默认，两端落在节点轮廓上）；orthogonal 绕开节点的正交折线，同一条边上的几条线排开，出、进的边可以用 Edge.from_side / to_side 指定；bezier 从两端沿边（端口）的朝向伸出去的曲线，不画箭头；拖动时相连的线实时重画",
    .guide_tolerance = "对齐线吸附的距离（屏幕逻辑像素，不随缩放变），默认 6",
    .selection_mode = "框选算哪些：full 整个框住才算（默认），partial 碰到就算；按住 Ctrl（select 时也可 Shift）框到的加进原来的选择",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

/// 缩放一档的倍数、适应内容时四周留的空白、方向键平移的距离、箭头长度（同对面 controller / pan-zoom / Diagram）
const step = 1.2;
const fit_padding = 48;
const key_pan = 40;
const arrow = 9;
/// 框选时滚轮一格平移多远、虚线连线的实线段和间隔（同对面 edgeDashed '6 4'）
const wheel_pan = 48;
/// 拖到离视口边多近开始自动平移、键盘挪动一步（同对面 EDGE_PAN、nudgeStep）
const edge_pan = 32;
const nudge_step = 8;
const edge_dash: [2]f32 = .{ 6, 4 };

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
        // 泳道：虚线、不着底色（同对面 diagramLanesRecipe）；外框对面用 outline 不占位置，这边整体往外挪 1px，泳道的坐标和 extent 一致
        .lanes = .{
            .layout = .{ .position = .absolute, .direction = .column },
            .look = .{ .radius = .{ .all = .md }, .border = .{ .width = .xs, .color = .border_strong, .dashed = .on } },
            .input = .{ .passthrough = .on },
            .raw = .{ .left_pct = 0, .top_pct = 0 },
        },
        .lane = .{
            .layout = .{ .direction = .row, .shrink = .off, .width = .fill },
            .look = .{ .border = .{ .width = .xs, .color = .border_strong, .dashed = .on, .sides = .bottom } },
            .input = .{ .passthrough = .on },
        },
        .lane_header = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off, .padding = .{ .x = .xs } },
            .look = .{ .foreground = .text_muted, .border = .{ .width = .xs, .color = .border_strong, .dashed = .on, .sides = .right } },
            .text = .{ .weight = .medium, .@"align" = .center },
            .input = .{ .passthrough = .on },
        },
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
        .marquee = .{
            .layout = .{ .position = .absolute },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
            .raw = .{ .left_pct = 0, .top_pct = 0 },
        },
        .overlay = .{ .layout = .{ .position = .absolute, .inset = .{ .all = .none } }, .input = .{ .passthrough = .on } },
        // 同对面 surfaceStyles.floating：表面色底、细边、圆角 md、阴影 sm；位置在 minimap() 里按 placement 补
        // 端口、改接把手：10px 的小圆，品牌色边、表面色底、十字光标，中心对在点上（同对面 port / edgeEnd）
        .port = .{
            .layout = .{ .position = .absolute },
            .look = .{ .background = .surface, .border = .{ .width = .xs, .color = .accent }, .radius = .{ .all = .full } },
            .input = .{ .cursor = .crosshair },
            .a11y = .{ .hidden = .on },
            .raw = .{ .width_px = 10, .height_px = 10, .translate_pct = .{ -50, -50 } },
        },
        .edge_end = .{
            .layout = .{ .position = .absolute },
            .look = .{ .background = .surface, .border = .{ .width = .xs, .color = .accent }, .radius = .{ .all = .full } },
            .input = .{ .cursor = .crosshair },
            .a11y = .{ .hidden = .on },
            .raw = .{ .left_pct = 0, .top_pct = 0, .width_px = 10, .height_px = 10, .translate_pct = .{ -50, -50 } },
        },
        .link_preview = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .minimap = .{
            .layout = .{ .position = .absolute, .overflow = .clip },
            .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md }, .shadow = .sm },
            .input = .{ .cursor = .pointer },
            .a11y = .{ .hidden = .on },
        },
        .minimap_nodes = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .raw = .{ .left_pct = 0, .top_pct = 0 } },
        .minimap_viewport = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .raw = .{ .left_pct = 0, .top_pct = 0 } },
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
    /// 形状：节点里的 DiagramNode 跟着画，没给折线的连线接在它的轮廓上
    shape: NodeShape = .rect,
    /// 拖连线时能连到它（对面是 canConnect 回调；这边写在节点数据上）
    link_target: bool = true,
    /// 有名字的端口（节点图）：一直画在节点的边上，连线写 from_port / to_port 接在端口上；connectable 时从输出端口拖到
    /// 别的节点的输入端口上连线。有端口的节点不出现四条边上的那种端口
    ports: []const Port = &.{},
};

/// 节点上的一个有名字的端口（同对面 DiagramPortItem）
pub const Port = struct {
    /// 同一个节点里不重复：连线的 from_port、to_port 写它
    name: []const u8,
    /// 输入还是输出：只能从输出连到输入
    direction: Direction,
    /// 在哪条边；默认输入在左、输出在右
    side: ?Side = null,
    /// 沿那条边的位置（0 到 1，从上往下、从左往右）；不写时同一条边上的端口均匀排开
    at: ?f32 = null,
    /// 端口点的颜色（sRGB 0xRRGGBBAA）：按数据类型区分；不写是品牌色
    color: ?u32 = null,
    pub const Direction = enum { in, out };
};

/// 节点的一条边
pub const Side = enum { top, right, bottom, left };
/// 连线的哪一端
pub const End = enum { from, to };
/// 从端口拖出、在另一个节点上松开的一条新连线（两端各在哪条边）
pub const Connection = struct {
    from: u64,
    to: u64,
    from_side: Side,
    to_side: Side,
    /// 从起点的哪个有名字的端口拖出来、松开在终点的哪个端口上（节点有 ports 时）
    from_port: ?[]const u8 = null,
    to_port: ?[]const u8 = null,
};
/// 把选中连线的一端拖到了另一个节点上
pub const Reconnection = struct { edge: u64, end: End, node: u64, side: Side };

/// 节点的形状（同对面 DiagramNodeShape）：rect 圆角矩形（任务、步骤）、pill 胶囊（开始、结束）、
/// circle 圆（节点框是正方形时是正圆：事件）、diamond 菱形（分支、网关）
pub const NodeShape = enum { rect, pill, circle, diamond };

/// 节点框里的上下文（next() 提供给节点内容）：DiagramNode 没写 shape 时用它的、菱形按宽留出两边
pub const Frame = struct { shape: NodeShape, width: f32, height: f32 };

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
    /// 虚线（退回、可选的路径）
    dashed: bool = false,
    /// 接在起点、终点的哪个有名字的端口（Node.ports 的 name）；写了时这一端接在端口上
    from_port: ?[]const u8 = null,
    to_port: ?[]const u8 = null,
    /// 正交路由时从起点的哪条边出去、从终点的哪条边进来；不写时按两端的相对位置选
    from_side: ?Side = null,
    to_side: ?Side = null,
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
    drag: ?struct { id: u64, start: Point, dx: f32 = 0, dy: f32 = 0, moved: bool = false, guides: [2]?Guide = .{ null, null } } = null,
    /// 正在拖的连线：不动的一端的节点和点、它是不是起点、是新连线还是改接，指针这一端现在在哪、落在哪个节点的哪条边上
    link: ?Link = null,
    /// 正在框选：按下点和当前点（视口里的逻辑像素）；加选时原来的选择记在 base_*
    marquee: ?struct { start: Point, cur: Point, moved: bool = false } = null,
    base_nodes: std.ArrayList(u64) = .empty,
    base_edges: std.ArrayList(u64) = .empty,
    /// 这一帧要适应内容（按钮、键盘 0）
    want_fit: bool = false,
    /// 上一帧世界层和各节点框的 id（按下、焦点按它对）
    world_id: u64 = 0,
    /// 上一帧小地图的 id 和它的画布→小地图换算（缩放、偏移，逻辑像素）：按在小地图上时把指针换回画布坐标
    minimap_id: u64 = 0,
    minimap_map: [3]f32 = .{ 1, 0, 0 },
    /// 小地图上上一次换算的指针位置（指针不动就不再移：视口动了小地图的范围会跟着变）
    minimap_pointer: [2]f32 = .{ 0, 0 },
    /// 上一帧因悬停显示的四个端口的 id：指针停在端口伸出节点框的那半边时也算悬停在这个节点上
    ports: [4]u64 = @splat(0),
    frames: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    /// 正交路由的结果（不动时、拖动中各一份）：节点和连线没变就不重算
    route_cache: [2]RouteCache = .{ .{}, .{} },
    /// 上一帧视口的大小（逻辑像素）和缩放范围：画布外的按钮缩放、定位时用
    view_size: [2]f32 = .{ 0, 0 },
    scale_range: [2]f32 = .{ 0.2, 2 },
    /// 这一帧要导出整张图（exportPng 给的文件名）
    export_stem: ?[]const u8 = null,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        for (&s.route_cache) |*c| c.deinit(gpa);
        s.nodes.deinit(gpa);
        s.edges.deinit(gpa);
        s.base_nodes.deinit(gpa);
        s.base_edges.deinit(gpa);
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

    // ─── 画布外面操作视口（同对面 useDiagram 的控制器）：工具栏的缩放按钮、“定位到” ───

    /// 以视口中心放大一档（1.2 倍，不超过 max_scale）
    pub fn zoomIn(s: *State) void {
        zoomBy(s, step, s.view_size, s.scale_range[0], s.scale_range[1]);
    }

    pub fn zoomOut(s: *State) void {
        zoomBy(s, 1.0 / step, s.view_size, s.scale_range[0], s.scale_range[1]);
    }

    pub fn canZoomIn(s: *const State) bool {
        return s.scale < s.scale_range[1] - 1e-4;
    }

    pub fn canZoomOut(s: *const State) bool {
        return s.scale > s.scale_range[0] + 1e-4;
    }

    /// 下一帧把全部内容放进视口
    pub fn fitView(s: *State) void {
        s.want_fit = true;
    }

    /// 把整张图（不只是视口里看得见的部分）导出成 PNG：下一次画画布时向宿主要“另存为”（文件名预填 stem.png）。
    /// 范围是内容（节点、连线、泳道、extent）四周留 24，每个画布单位两个像素（和视口的缩放无关），底色是画布的表面色（同对面 diagramToPng）。
    /// stem 要活到下一次画画布（常量或自己存着的）
    pub fn exportPng(s: *State, stem: []const u8) void {
        s.export_stem = stem;
    }

    /// 平移到矩形（画布坐标 x、y、宽、高）看得见、四周留 padding（就近：只挪到刚好露出来，缩放不变；同对面 reveal）
    pub fn reveal(s: *State, r: [4]f32, padding: f32) void {
        for (0..2) |axis| {
            const at = r[axis] * s.scale + if (axis == 0) s.x else s.y;
            const size = r[axis + 2] * s.scale;
            const room = s.view_size[axis];
            const shift = if (at < padding) padding - at else if (at + size > room - padding) @max(room - padding - (at + size), padding - at) else 0;
            if (axis == 0) s.x += shift else s.y += shift;
        }
    }

    /// 以视口里的 (ox, oy) 为中心缩放到 next（那一点下的内容不动；同对面 zoomAround）
    fn zoomAround(s: *State, next: f32, ox: f32, oy: f32) void {
        const ratio = next / s.scale;
        s.x = ox - (ox - s.x) * ratio;
        s.y = oy - (oy - s.y) * ratio;
        s.scale = next;
    }
};

pub const Link = struct {
    fixed: u64,
    anchor: Point,
    /// 不动的一端是起点（箭头在指针一端）
    source: bool,
    kind: union(enum) { connect: Side, reconnect: struct { edge: u64, end: End } },
    end: Point,
    target: u64 = 0,
    target_side: Side = .left,
    /// 从有名字的输出端口拖出来的（只能落在别的节点的输入端口上，预览是曲线）和落在的端口
    port: ?[]const u8 = null,
    target_port: ?[]const u8 = null,
};

pub const Result = struct {
    /// 这一帧松开的新连线（connectable）
    connected: ?Connection = null,
    /// 这一帧松开的改接
    reconnected: ?Reconnection = null,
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
    /// 正在框选时矩形在视口里的位置（逻辑像素 x、y、宽、高）
    marquee: ?[4]f32 = null,
    /// 拖动中要画的对齐线（画布坐标）
    guides: [2]?Guide = .{ null, null },
    connectable: bool = false,
    /// 选中的连线两端的改接把手（画在节点上面）
    ends: []const EndHandle = &.{},
    /// 开着的节点框是 shown 里的哪一个
    frame_index: usize = 0,
    /// 这一帧因悬停显示的端口 id（end 时存进 State.ports）
    hover_ports: [4]u64 = @splat(0),
    result: Result = .{},

    /// 下一个节点：打开它的节点框（内容写在里面），没有了是 null
    pub fn next(d: *Diagram) ?NodeScope {
        d.closeFrame();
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
        // 拖着的连线落在这个节点上：品牌色描边
        if (d.state.link) |lk| if (lk.target == n.id) {
            div.look.ring = .accent;
        };
        // 选中、焦点的描边跟着形状（胶囊、圆）；菱形的描边是节点框
        if (n.shape == .pill or n.shape == .circle) div.look.radius = .{ .all = .full };
        // 拖着的节点稍淡（同对面 dragging 0.9）
        if (n.x != d.nodes[i].x or n.y != d.nodes[i].y) div.raw.opacity = 0.9;
        _ = g.core.key(n.id);
        d.frame = d.world.childWith(.node, "", &div);
        d.frame_index = i;
        g.provide(Frame, .{ .shape = n.shape, .width = n.width, .height = n.height });
        const fid = d.frame.?.id();
        d.state.frames.put(g.core.gpa, n.id, fid) catch @panic("OOM");
        return .{ .index = i, .node = n, .id = fid };
    }

    /// 浮在最上面的一层（不随视口动）：之后写的内容放在里面，直到 end
    pub fn overlay(d: *Diagram) void {
        if (d.overlay_el != null) return;
        d.closeFrame();
        d.index = d.shown.len;
        d.closeWorld();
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

    /// 小地图（同对面 DiagramMinimap）：整张图的缩略（节点画成强调边框色的小方块，胶囊、圆是全圆角）和当前视口的框（品牌色 1.5、底 6%），
    /// 按或拖小地图把视口的中心移到那里。只是指针用户的便利：键盘用视口的方向键，读屏不念它。范围把视口也算进去（拖到很远时框也看得见），
    /// 四周留 4%，等比放进小地图、居中
    pub fn minimap(d: *Diagram, o: MinimapOptions) void {
        d.overlay();
        const g = d.g;
        const s = d.state;
        const a = g.core.arena();
        const in = g.input();
        const px = g.core.media.scale;
        // 按下、拖动时（同对面的 pointerdown 和 move）：视口中心移到指针对应的画布点（按上一帧的换算）
        const moved = in.press_started or in.pointer[0] != s.minimap_pointer[0] or in.pointer[1] != s.minimap_pointer[1];
        if (s.minimap_id != 0 and in.pressed == s.minimap_id and moved) if (g.core.lastRect(s.minimap_id)) |r| {
            s.minimap_pointer = in.pointer;
            const k = s.minimap_map;
            const mx = (in.pointer[0] - r[0]) / px - 1;
            const my = (in.pointer[1] - r[1]) / px - 1;
            const wx = (mx - k[1]) / k[0];
            const wy = (my - k[2]) / k[0];
            s.x = d.view[0] / 2 - wx * s.scale;
            s.y = d.view[1] / 2 - wy * s.scale;
            g.core.wakeAt(in.time);
        };
        const w = o.width orelse 168;
        const h = o.height orelse 112;
        // 视口在画布坐标里的范围；范围 = 节点 + 视口，四周留长边的 4%
        const vis: [4]f32 = .{ -s.x / s.scale, -s.y / s.scale, d.view[0] / s.scale, d.view[1] / s.scale };
        var lo: Point = .{ vis[0], vis[1] };
        var hi: Point = .{ vis[0] + vis[2], vis[1] + vis[3] };
        for (d.shown) |n| {
            lo = .{ @min(lo[0], n.x), @min(lo[1], n.y) };
            hi = .{ @max(hi[0], n.x + n.width), @max(hi[1], n.y + n.height) };
        }
        const pad = @max(hi[0] - lo[0], hi[1] - lo[1]) * 0.04;
        const box: [4]f32 = .{ lo[0] - pad, lo[1] - pad, @max(hi[0] - lo[0] + pad * 2, 1), @max(hi[1] - lo[1] + pad * 2, 1) };
        // 等比放进 w × h、居中（同 preserveAspectRatio xMidYMid meet）
        const k = @min(w / box[2], h / box[3]);
        const ox = (w - box[2] * k) / 2 - box[0] * k;
        const oy = (h - box[3] * k) / 2 - box[1] * k;
        s.minimap_map = .{ k, ox, oy };
        var div: ui.KitDiv = .{ .raw = .{ .width_px = w + 2, .height_px = h + 2 } };
        div.layout.inset = switch (o.placement orelse .bottom_end) {
            .bottom_end => .{ .right = .sm, .bottom = .sm },
            .bottom_start => .{ .left = .sm, .bottom = .sm },
            .top_end => .{ .right = .sm, .top = .sm },
            .top_start => .{ .left = .sm, .top = .sm },
        };
        _ = g.core.key(0x313A);
        const panel = d.overlay_el.?.childWith(.minimap, "", &div);
        defer panel.close();
        s.minimap_id = panel.id();
        var cmds: std.ArrayList(ui.PathCmd) = .empty;
        for (d.shown) |n| {
            const round = n.shape == .pill or n.shape == .circle;
            const rx = @min(n.width, n.height) * (if (round) @as(f32, 0.5) else 0.12) * k;
            roundedRect(a, &cmds, .{ n.x * k + ox, n.y * k + oy, n.width * k, n.height * k }, rx);
        }
        const area: ui.KitDiv = .{ .raw = .{ .width_px = w, .height_px = h } };
        const nodes_shape = a.create(ui.Shape) catch @panic("OOM");
        nodes_shape.* = .{ .cmds = cmds.items, .fill = .{ .color = .border_strong } };
        _ = panel.shapeLeaf(.minimap_nodes, nodes_shape, &area);
        var frame_cmds: std.ArrayList(ui.PathCmd) = .empty;
        roundedRect(a, &frame_cmds, .{ vis[0] * k + ox, vis[1] * k + oy, vis[2] * k, vis[3] * k }, 0);
        const frame_shape = a.create(ui.Shape) catch @panic("OOM");
        frame_shape.* = .{ .cmds = frame_cmds.items, .fill = .{ .color = .accent, .opacity = 0.06 }, .stroke = .{ .width = 1.5, .paint = .{ .color = .accent } } };
        _ = panel.shapeLeaf(.minimap_viewport, frame_shape, &area);
    }

    /// 关上开着的节点框；可以连线时先在它的四条边上放端口（悬停、选中、拖的连线落在它上面时；画在内容上面），
    /// 按在端口上就开始拖一条新连线
    fn closeFrame(d: *Diagram) void {
        const f = d.frame orelse return;
        defer {
            f.close();
            d.frame = null;
        }
        const s = d.state;
        const n = d.shown[d.frame_index];
        const g = d.g;
        const in = g.input();
        if (n.ports.len > 0) return d.namedPorts(f, n);
        if (!d.connectable or s.drag != null) return;
        // 拖的连线落在它上面、从它的端口拖出去的连线还没松开时也显示（按着的端口要留着）
        const linked = if (s.link) |lk| lk.target == n.id or (lk.fixed == n.id and lk.kind == .connect) else false;
        // 端口有一半伸出节点框：上一帧指针停在它的端口上也算悬停（端口这时还没建，hoverWithin 看不到）
        const on_port = in.hover_deep != 0 and std.mem.findScalar(u64, &s.ports, in.hover_deep) != null;
        const hovered = f.hoverWithin() or on_port;
        if (!(hovered or s.nodeSelected(n.id) or linked)) return;
        var pids: [4]u64 = undefined;
        for (std.enums.values(Side)) |side| {
            const pct: [2]f32 = switch (side) {
                .top => .{ 50, 0 },
                .right => .{ 100, 50 },
                .bottom => .{ 50, 100 },
                .left => .{ 0, 50 },
            };
            _ = g.core.key(0x9027_0000 + @as(u64, @intFromEnum(side)));
            const pid = f.leafId(.port, "", &.{ .raw = .{ .left_pct = pct[0], .top_pct = pct[1] } });
            pids[@intFromEnum(side)] = pid;
            if (in.press_started and in.pressed == pid and s.link == null) {
                const a = sidePoint(n, side);
                s.link = .{ .fixed = n.id, .anchor = a, .source = true, .kind = .{ .connect = side }, .end = a };
            }
        }
        if (hovered) d.hover_ports = pids;
    }

    /// 有名字的端口：一直画在节点的边上（底色是端口的颜色或品牌色、表面色的边，同对面 named）；能连线时输出端口是十字光标，
    /// 按在上面开始拖一条只能落在输入端口上的线
    fn namedPorts(d: *Diagram, f: ui.El(Self), n: Node) void {
        const s = d.state;
        const in = d.g.input();
        for (n.ports, 0..) |p, k| {
            const at = route.portFraction(n, k) * 100;
            const pct: [2]f32 = switch (route.portSide(p)) {
                .left => .{ 0, at },
                .right => .{ 100, at },
                .top => .{ at, 0 },
                .bottom => .{ at, 100 },
            };
            const linkable = d.connectable and p.direction == .out;
            var div: ui.KitDiv = .{
                .look = .{ .background = .accent, .border = .{ .color = .surface } },
                .input = .{ .cursor = if (linkable) .crosshair else .default },
                .raw = .{ .left_pct = pct[0], .top_pct = pct[1] },
            };
            if (p.color) |c| div.raw.background_rgba = c;
            _ = d.g.core.key(0x9027_1000_0000 + @as(u64, k));
            const pid = f.leafId(.port, "", &div);
            if (linkable and in.press_started and in.pressed == pid and s.link == null) {
                const point = route.portPoint(n, k);
                const side = route.portSide(p);
                s.link = .{ .fixed = n.id, .anchor = point, .source = true, .kind = .{ .connect = side }, .end = point, .port = p.name, .target_side = opposite(side) };
            }
        }
    }

    pub fn end(d: *Diagram) void {
        d.closeFrame();
        d.state.ports = d.hover_ports;
        if (d.overlay_el) |o| o.close() else d.closeWorld();
        d.el.close();
    }

    /// 关上世界层；正在框选时把矩形画在它上面（视口坐标，不随缩放）
    fn closeWorld(d: *Diagram) void {
        const s = d.state;
        const in = d.g.input();
        // 选中的连线两端的改接把手（画在节点上面）：按下开始拖这一端，另一端不动
        for (d.ends, 0..) |h, k| {
            _ = d.g.core.key(0xEE0_0000 + @as(u64, k));
            const hid = d.world.leafId(.edge_end, "", &.{ .raw = .{ .translate_px = h.point } });
            if (in.press_started and in.pressed == hid and s.link == null)
                s.link = .{ .fixed = h.fixed, .anchor = h.anchor, .source = h.end == .to, .kind = .{ .reconnect = .{ .edge = h.edge, .end = h.end } }, .end = h.point };
        }
        // 拖着的连线：品牌色 2 的虚线（6 4），箭头在终点（同对面 preview）；从有名字的端口拖的是曲线、不画箭头
        if (s.link) |lk| {
            const a = d.g.core.arena();
            const curved = lk.port != null;
            const pts: []const Point = if (curved) blk: {
                const c = a.alloc(Point, 4) catch @panic("OOM");
                c[0..4].* = route.bezierRoute(lk.anchor, lk.kind.connect, lk.end, lk.target_side);
                break :blk c;
            } else blk: {
                const l = a.alloc(Point, 2) catch @panic("OOM");
                l[0] = if (lk.source) lk.anchor else lk.end;
                l[1] = if (lk.source) lk.end else lk.anchor;
                break :blk l;
            };
            const b = boundsOf(pts);
            const org: Point = .{ b[0] - arrow, b[1] - arrow };
            const box: ui.KitDiv = .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = org, .width_px = b[2] + arrow * 2, .height_px = b[3] + arrow * 2 } };
            const line = a.create(ui.Shape) catch @panic("OOM");
            const cmds = if (curved) cubicCmds(a, pts, org) else polylineCmds(a, trimEnd(a, pts, arrow * 0.7), 0, org);
            line.* = .{ .cmds = cmds, .stroke = .{ .width = 2, .paint = .{ .color = .accent }, .dash = .{ 6, 4 } } };
            _ = d.g.core.key(0x11C0);
            _ = d.world.shapeLeaf(.link_preview, line, &box);
            if (!curved) if (arrowCmds(a, pts, arrow, org)) |head_cmds| {
                const head = a.create(ui.Shape) catch @panic("OOM");
                head.* = .{ .cmds = head_cmds, .fill = .{ .color = .accent } };
                _ = d.g.core.key(0x11C1);
                _ = d.world.shapeLeaf(.link_preview, head, &box);
            };
        }
        // 对齐线画在节点上面（品牌色 1px、4 3 的虚线，同对面 guide）
        for (d.guides, 0..) |gl, k| if (gl) |l| {
            const a = d.g.core.arena();
            const x0 = @min(l[0], l[2]);
            const y0 = @min(l[1], l[3]);
            const cmds = a.alloc(ui.PathCmd, 2) catch @panic("OOM");
            cmds[0] = .{ .move = .{ l[0] - x0 + 1, l[1] - y0 + 1 } };
            cmds[1] = .{ .line = .{ l[2] - x0 + 1, l[3] - y0 + 1 } };
            const line = a.create(ui.Shape) catch @panic("OOM");
            line.* = .{ .cmds = cmds, .stroke = .{ .width = 1, .paint = .{ .color = .accent }, .dash = .{ 4, 3 } } };
            _ = d.g.core.key(0x6D1D_0000 + @as(u64, k));
            _ = d.world.shapeLeaf(.guide, line, &.{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = .{ x0 - 1, y0 - 1 }, .width_px = @abs(l[2] - l[0]) + 2, .height_px = @abs(l[3] - l[1]) + 2 } });
        };
        d.world.close();
        const r = d.marquee orelse return;
        _ = d.g.core.key(0x3A2C);
        // 品牌色 1px 边、品牌色 10% 的底（同对面 color-mix 10%），底下的节点看得见
        const box = d.g.core.arena().create(ui.Shape) catch @panic("OOM");
        box.* = .{ .cmds = &unit_rect, .units = .fraction, .fill = .{ .color = .accent, .opacity = 0.1 }, .stroke = .{ .width = 1, .paint = .{ .color = .accent } } };
        _ = d.el.shapeLeaf(.marquee, box, &.{ .raw = .{ .translate_px = .{ r[0], r[1] }, .width_px = @max(r[2], 1), .height_px = @max(r[3], 1) } });
    }
};

/// 选中连线一端的改接把手：哪条线、哪一端、画在哪；拖它时不动的是另一端（它的节点和点）
pub const EndHandle = struct { edge: u64, end: End, point: Point, anchor: Point, fixed: u64 };

/// 节点一条边的中点
fn sidePoint(n: Node, side: Side) Point {
    return route.sidePoint(route.rectOf(n), side);
}

/// 离点最近的一条边
fn nearestSide(n: Node, p: Point) Side {
    return route.nearestSide(route.rectOf(n), p);
}

fn opposite(side: Side) Side {
    return switch (side) {
        .top => .bottom,
        .right => .left,
        .bottom => .top,
        .left => .right,
    };
}

/// 一条连线这一帧的画法：折线，或贝塞尔曲线的四个点（curve）；两端的节点缺了时没有点
const Route = struct {
    points: []const Point = &.{},
    curve: bool = false,

    /// 点连线、框选、范围用的折线（曲线取样成 24 段）
    fn polyline(r: Route, a: std.mem.Allocator) []const Point {
        return if (r.curve) route.bezierSample(a, r.points, 24) else r.points;
    }

    /// 连线文字的位置：走到一半
    fn middle(r: Route) Point {
        return if (r.curve) route.bezierAt(r.points, 0.5) else midpoint(r.points);
    }
};

/// 正交路由的缓存：节点位置、形状和连线的指纹没变就用上次的结果（每条线一次 A*，不每帧都算）
const RouteCache = struct {
    key: u64 = 0,
    points: std.ArrayList(Point) = .empty,
    /// 每条连线在 points 里的起点和点数（0 是没有路由）
    spans: std.ArrayList([2]u32) = .empty,

    fn deinit(c: *RouteCache, gpa: std.mem.Allocator) void {
        c.points.deinit(gpa);
        c.spans.deinit(gpa);
    }

    /// 和 edges 一一对应的正交折线（拷在帧 arena 里）
    fn get(c: *RouteCache, g: *Gui, nodes: []const Node, edges: []const Edge) []const ?[]const Point {
        const a = g.core.arena();
        const key = routeKey(nodes, edges);
        if (key != c.key or c.spans.items.len != edges.len) {
            const routed = route.routeEdges(a, nodes, edges, .{});
            c.points.clearRetainingCapacity();
            c.spans.clearRetainingCapacity();
            for (routed) |r| {
                const pts = r orelse &.{};
                c.spans.append(g.core.gpa, .{ @intCast(c.points.items.len), @intCast(pts.len) }) catch @panic("OOM");
                c.points.appendSlice(g.core.gpa, pts) catch @panic("OOM");
            }
            c.key = key;
        }
        const out = a.alloc(?[]const Point, edges.len) catch @panic("OOM");
        for (c.spans.items, out) |sp, *o| o.* = if (sp[1] == 0) null else a.dupe(Point, c.points.items[sp[0] .. sp[0] + sp[1]]) catch @panic("OOM");
        return out;
    }
};

/// 路由用到的节点和连线字段的指纹
fn routeKey(nodes: []const Node, edges: []const Edge) u64 {
    var h = std.hash.Wyhash.init(0x5EED);
    for (nodes) |n| {
        for ([_]f32{ n.x, n.y, n.width, n.height }) |v| h.update(std.mem.asBytes(&v));
        h.update(std.mem.asBytes(&n.id));
        h.update(&.{@intFromEnum(n.shape)});
    }
    for (edges) |e| {
        for ([_]u64{ e.id, e.from, e.to, e.points.len }) |v| h.update(std.mem.asBytes(&v));
        const side = struct {
            fn f(s: ?Side) u8 {
                return if (s) |v| @intFromEnum(v) else 0xFF;
            }
        }.f;
        h.update(&.{ side(e.from_side), side(e.to_side), @intFromBool(e.from_port != null), @intFromBool(e.to_port != null) });
    }
    return h.final();
}

/// 每条连线这一帧的画法（和 edges 一一对应）。nodes 是这一帧画在哪，base 是数据里的位置：给了 points 的线两端的节点在拖时
/// 跟着平移端点；没给的按 routing 画（cache 是正交路由用的那份缓存）
fn routeAll(g: *Gui, mode: Routing, cache: *RouteCache, nodes: []const Node, base: []const Node, edges: []const Edge) []const Route {
    const a = g.core.arena();
    const ortho = if (mode == .orthogonal) cache.get(g, nodes, edges) else null;
    const out = a.alloc(Route, edges.len) catch @panic("OOM");
    for (edges, out, 0..) |e, *r, i| {
        r.* = .{};
        const f = nodeById(nodes, e.from) orelse continue;
        const t = nodeById(nodes, e.to) orelse continue;
        if (e.points.len >= 2) {
            r.points = shifted(a, e, f, t, nodeById(base, e.from) orelse f, nodeById(base, e.to) orelse t);
            continue;
        }
        r.* = between(a, mode, e, f, t, if (ortho) |o| o[i] else null);
    }
    return out;
}

/// 没给 points 的一条连线（同对面 routeBetween）：写了端口的一端接在端口上（正交路由不管端口，按两端画直线），
/// 否则是路由的结果或两个节点之间的直线；bezier 从两端沿边（端口）的朝向伸出去
fn between(a: std.mem.Allocator, mode: Routing, e: Edge, f: Node, t: Node, routed: ?[]const Point) Route {
    const fp = if (e.from_port) |name| route.findPort(f, name) else null;
    const tp = if (e.to_port) |name| route.findPort(t, name) else null;
    const line = routed orelse straight(a, f, t);
    const start = if (fp) |k| route.portPoint(f, k) else line[0];
    const end = if (tp) |k| route.portPoint(t, k) else line[line.len - 1];
    if (mode == .bezier) {
        const fs = if (fp) |k| route.portSide(f.ports[k]) else nearestSide(f, start);
        const ts = if (tp) |k| route.portSide(t.ports[k]) else nearestSide(t, end);
        const pts = a.alloc(Point, 4) catch @panic("OOM");
        pts[0..4].* = route.bezierRoute(start, fs, end, ts);
        return .{ .points = pts, .curve = true };
    }
    if (fp == null and tp == null) return .{ .points = line };
    const pts = a.alloc(Point, 2) catch @panic("OOM");
    pts[0..2].* = .{ start, end };
    return .{ .points = pts };
}

/// 拖到视口边上：自动平移（离边 32px 内，越近越快，指针不动也继续）；拖节点、拖连线共用
fn edgePan(g: *Gui, s: *State, view: [2]f32, lp: Point) void {
    const near = struct {
        fn f(dist_px: f32) f32 {
            return if (dist_px < edge_pan) @ceil((edge_pan - dist_px) / 3) else 0;
        }
    }.f;
    const sx = near(lp[0]) - near(view[0] - lp[0]);
    const sy = near(lp[1]) - near(view[1] - lp[1]);
    if (sx == 0 and sy == 0) return;
    s.x += sx;
    s.y += sy;
    g.core.wakeAt(g.input().time + 1.0 / 60.0);
}

/// 小地图放在画布的哪个角（默认右下）
pub const MinimapPlacement = enum { bottom_end, bottom_start, top_end, top_start };

pub const MinimapOptions = struct {
    placement: ?MinimapPlacement = null,
    /// 宽、高（逻辑像素），默认 168 × 112
    width: ?f32 = null,
    height: ?f32 = null,
};

/// 圆角矩形的路径（x、y、宽、高，圆角半径 r；四分之一圆用三次曲线逼近）
fn roundedRect(a: std.mem.Allocator, out: *std.ArrayList(ui.PathCmd), b: [4]f32, radius: f32) void {
    const r = @min(radius, @min(b[2], b[3]) / 2);
    const c = r * 0.5523;
    const x0 = b[0];
    const y0 = b[1];
    const x1 = b[0] + b[2];
    const y1 = b[1] + b[3];
    const cmds = [_]ui.PathCmd{
        .{ .move = .{ x0 + r, y0 } },
        .{ .line = .{ x1 - r, y0 } },
        .{ .cubic = .{ .{ x1 - r + c, y0 }, .{ x1, y0 + r - c }, .{ x1, y0 + r } } },
        .{ .line = .{ x1, y1 - r } },
        .{ .cubic = .{ .{ x1, y1 - r + c }, .{ x1 - r + c, y1 }, .{ x1 - r, y1 } } },
        .{ .line = .{ x0 + r, y1 } },
        .{ .cubic = .{ .{ x0 + r - c, y1 }, .{ x0, y1 - r + c }, .{ x0, y1 - r } } },
        .{ .line = .{ x0, y0 + r } },
        .{ .cubic = .{ .{ x0, y0 + r - c }, .{ x0 + r - c, y0 }, .{ x0 + r, y0 } } },
        .close,
    };
    out.appendSlice(a, &cmds) catch @panic("OOM");
}

/// next() 给的一个节点：在 nodes 里的位置、这一帧画在哪、节点框的 id
pub const NodeScope = struct { index: usize, node: Node, id: u64 };

fn zoomBy(s: *State, k: f32, view: [2]f32, lo: f32, hi: f32) void {
    s.zoomAround(std.math.clamp(s.scale * k, lo, hi), view[0] / 2, view[1] / 2);
}

/// 内容的范围（画布坐标）：全部节点和连线的点
/// 节点和连线占的范围（画布坐标 x、y、宽、高）；曲线按控制点算（包住整条曲线）
fn extentOf(nodes: []const Node, routes: []const Route) ?[4]f32 {
    var lo: Point = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: Point = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (nodes) |n| {
        lo = .{ @min(lo[0], n.x), @min(lo[1], n.y) };
        hi = .{ @max(hi[0], n.x + n.width), @max(hi[1], n.y + n.height) };
    }
    for (routes) |r| for (r.points) |p| {
        lo = .{ @min(lo[0], p[0]), @min(lo[1], p[1]) };
        hi = .{ @max(hi[0], p[0]), @max(hi[1], p[1]) };
    };
    if (lo[0] > hi[0]) return null;
    return .{ lo[0], lo[1], hi[0] - lo[0], hi[1] - lo[1] };
}

/// 两个范围合在一起（x、y、宽、高）
fn unionRect(a: ?[4]f32, b: [4]f32) [4]f32 {
    const r = a orelse return b;
    const x = @min(r[0], b[0]);
    const y = @min(r[1], b[1]);
    return .{ x, y, @max(r[0] + r[2], b[0] + b[2]) - x, @max(r[1] + r[3], b[1] + b[3]) - y };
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

/// 从节点中心朝 toward 的射线和节点轮廓的交点（同对面 borderPoint）：矩形和胶囊按节点框，圆是框里的椭圆，
/// 菱形是四边中点连成的菱形
fn borderPoint(n: Node, toward: Point) Point {
    const c: Point = .{ n.x + n.width / 2, n.y + n.height / 2 };
    const dx = toward[0] - c[0];
    const dy = toward[1] - c[1];
    if (dx == 0 and dy == 0) return c;
    // 方向上走 1 时在两个半轴上各占的比例
    const rx = @abs(dx) / (n.width / 2);
    const ry = @abs(dy) / (n.height / 2);
    const k = switch (n.shape) {
        .circle => 1 / std.math.hypot(rx, ry),
        .diamond => 1 / (rx + ry),
        .rect, .pill => 1 / @max(rx, ry),
    };
    return .{ c[0] + dx * k, c[1] + dy * k };
}

/// 一条对齐线：两端的画布坐标 x1、y1、x2、y2
pub const Guide = [4]f32;

/// 拖动中的矩形（x、y、宽、高）向别的节点对齐（同对面 alignToGuides）：左、中、右任一条竖线与别人的左、中、右相差不到 tol 时吸过去，
/// 横向同理；每个方向取差得最少的一条，线从两个矩形里靠外的一端画到另一端
fn alignToGuides(r: [4]f32, others: []const Node, tol: f32) struct { x: f32, y: f32, guides: [2]?Guide } {
    const Found = struct { diff: f32, at: f32, other: Node };
    var best: [2]?Found = .{ null, null };
    for (0..2) |axis| {
        const start = r[axis];
        const size = r[axis + 2];
        const own = [3]f32{ start, start + size / 2, start + size };
        for (others) |o| {
            const os: f32 = if (axis == 0) o.x else o.y;
            const osz: f32 = if (axis == 0) o.width else o.height;
            const theirs = [3]f32{ os, os + osz / 2, os + osz };
            for (own) |mine| for (theirs) |line| {
                const diff = line - mine;
                if (@abs(diff) <= tol and (best[axis] == null or @abs(diff) < @abs(best[axis].?.diff))) best[axis] = .{ .diff = diff, .at = line, .other = o };
            };
        }
    }
    const x = r[0] + if (best[0]) |b| b.diff else 0;
    const y = r[1] + if (best[1]) |b| b.diff else 0;
    var guides: [2]?Guide = .{ null, null };
    if (best[0]) |b| guides[0] = .{ b.at, @min(y, b.other.y), b.at, @max(y + r[3], b.other.y + b.other.height) };
    if (best[1]) |b| guides[1] = .{ @min(x, b.other.x), b.at, @max(x + r[2], b.other.x + b.other.width), b.at };
    return .{ .x = x, .y = y, .guides = guides };
}

/// 框选：area 盖住 r（partial 时碰到就算，否则整个包住）；矩形都是 x、y、宽、高
fn covers(area: [4]f32, r: [4]f32, partial: bool) bool {
    if (partial) return area[0] < r[0] + r[2] and r[0] < area[0] + area[2] and area[1] < r[1] + r[3] and r[1] < area[1] + area[3];
    return r[0] >= area[0] and r[1] >= area[1] and r[0] + r[2] <= area[0] + area[2] and r[1] + r[3] <= area[1] + area[3];
}

/// 一组点的包围盒（x、y、宽、高）
fn boundsOf(points: []const Point) [4]f32 {
    var lo = points[0];
    var hi = points[0];
    for (points[1..]) |p| {
        lo = .{ @min(lo[0], p[0]), @min(lo[1], p[1]) };
        hi = .{ @max(hi[0], p[0]), @max(hi[1], p[1]) };
    }
    return .{ lo[0], lo[1], hi[0] - lo[0], hi[1] - lo[1] };
}

/// 点在空白处（没拖动）：点在连线上（7px 内）选中它，否则清空选择；additive 时加选或取消、不清空
fn clickBackground(g: *Gui, s: *State, edges: []const Edge, routes: []const Route, w: Point, additive: bool, r: *Result) void {
    const a = g.core.arena();
    var hit: ?u64 = null;
    var best: f32 = 7 / s.scale;
    for (edges, routes) |e, rt| {
        if (rt.points.len < 2) continue;
        const d = distanceToPolyline(w, rt.polyline(a));
        if (d < best) {
            best = d;
            hit = e.id;
        }
    }
    if (hit) |eid| {
        if (!additive) s.clearSelection();
        if (std.mem.findScalar(u64, s.edges.items, eid)) |k| {
            if (additive) _ = s.edges.orderedRemove(k);
        } else s.edges.append(g.core.gpa, eid) catch @panic("OOM");
        r.selection_changed = true;
    } else if (!additive and (s.nodes.items.len > 0 or s.edges.items.len > 0)) {
        s.clearSelection();
        r.selection_changed = true;
    }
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

/// 给了 points 的连线：两端的节点正在拖时两端的点跟着各自的节点，中间的点按起点的位移
fn shifted(a: std.mem.Allocator, e: Edge, from: Node, to: Node, from0: Node, to0: Node) []const Point {
    const dfx = from.x - from0.x;
    const dfy = from.y - from0.y;
    const dtx = to.x - to0.x;
    const dty = to.y - to0.y;
    if (dfx == 0 and dfy == 0 and dtx == 0 and dty == 0) return e.points;
    const out = a.alloc(Point, e.points.len) catch @panic("OOM");
    for (e.points, out, 0..) |p, *q, k| q.* = if (k == e.points.len - 1) .{ p[0] + dtx, p[1] + dty } else .{ p[0] + dfx, p[1] + dfy };
    return out;
}

/// 两个节点之间的直线：两端落在节点的轮廓上（没有路由时的默认画法）
fn straight(a: std.mem.Allocator, from: Node, to: Node) []const Point {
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

/// 贝塞尔曲线（四个点）的路径命令，坐标减去 origin
fn cubicCmds(a: std.mem.Allocator, p: []const Point, origin: Point) []const ui.PathCmd {
    const o: @Vector(2, f32) = origin;
    const out = a.alloc(ui.PathCmd, 2) catch @panic("OOM");
    out[0] = .{ .move = @as(@Vector(2, f32), p[0]) - o };
    out[1] = .{ .cubic = .{ @as(@Vector(2, f32), p[1]) - o, @as(@Vector(2, f32), p[2]) - o, @as(@Vector(2, f32), p[3]) - o } };
    return out;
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
    // 视口内边距盒的左上角（物理像素，按上一帧的视口；边框 1px）。不用世界层的位置：它带着上一帧的平移，自动平移时会漂
    const origin: ?[2]f32 = if (rect) |r| .{ r[0] + px, r[1] + px } else null;
    // 指针 → 视口里的逻辑像素（toWorld 再换成画布坐标）
    const local: ?Point = if (origin) |org| .{ (in.pointer[0] - org[0]) / px, (in.pointer[1] - org[1]) / px } else null;
    const toWorld = struct {
        fn f(st: *const State, p: Point) Point {
            return .{ (p[0] - st.x) / st.scale, (p[1] - st.y) / st.scale };
        }
    }.f;
    var result: Result = .{};
    if (view[0] > 0) s.view_size = view;
    s.scale_range = .{ lo, hi };
    const mode = m.routing orelse .straight;
    // 不动时每条连线的画法（点连线、框选、适应内容用；拖动中画的是下面按这一帧位置重算的）
    const resting = routeAll(g, mode, &s.route_cache[0], nodes, nodes, edges);

    // ─── 适应内容：fit_view 第一次有尺寸时、按钮和键盘 0 ───
    var ext = extentOf(nodes, resting);
    if (m.extent) |e| ext = unionRect(ext, e);
    if (m.lanes) |ln| ext = unionRect(ext, ln.extent());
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

    const drag_mode = m.drag_mode orelse .pan;
    // ─── 滚轮：平移方式时以指针为中心缩放；框选方式时平移（Shift 横向），按住 Ctrl 才缩放 ───
    if (in.wheel_target == id and in.scroll != 0) if (local) |p| {
        if (drag_mode == .select and !in.ctrl) {
            if (in.shift) s.x -= in.scroll * wheel_pan else s.y -= in.scroll * wheel_pan;
        } else s.zoomAround(std.math.clamp(s.scale * @exp(-0.2 * in.scroll), lo, hi), p[0], p[1]);
    };
    // 触摸屏捏合：以两指中点为中心缩放
    if (in.pinch) |pinch| if (pinch.target == id) if (origin) |org| {
        s.zoomAround(std.math.clamp(s.scale * pinch.factor, lo, hi), (pinch.point[0] - org[0]) / px, (pinch.point[1] - org[1]) / px);
    };

    // ─── 按在空白处：框选（select 方式或按着 Shift）或平移；按在节点上是拖节点（见下） ───
    if (in.press_started and in.pressed == id) {
        if (selectable and (drag_mode == .select or in.shift)) {
            if (local) |lp| {
                s.marquee = .{ .start = lp, .cur = lp };
                s.base_nodes.clearRetainingCapacity();
                s.base_edges.clearRetainingCapacity();
                // 加选：框到的加进原来的选择（同对面 Ctrl，select 方式时 Shift 也算）
                if (in.ctrl or (drag_mode == .select and in.shift)) {
                    s.base_nodes.appendSlice(g.core.gpa, s.nodes.items) catch @panic("OOM");
                    s.base_edges.appendSlice(g.core.gpa, s.edges.items) catch @panic("OOM");
                }
            }
        } else s.pan = .{ .px = in.pointer[0], .py = in.pointer[1], .x = s.x, .y = s.y };
    }
    var marquee_rect: ?[4]f32 = null;
    if (s.marquee) |*mq| {
        if (in.pressed == 0) {
            if (!mq.moved) if (local) |lp| clickBackground(g, s, edges, resting, toWorld(s, lp), in.shift or in.ctrl, &result);
            s.marquee = null;
        } else if (local) |lp| {
            mq.cur = lp;
            if (@abs(lp[0] - mq.start[0]) + @abs(lp[1] - mq.start[1]) > 3) mq.moved = true;
            if (mq.moved) {
                marquee_rect = .{ @min(mq.start[0], lp[0]), @min(mq.start[1], lp[1]), @abs(lp[0] - mq.start[0]), @abs(lp[1] - mq.start[1]) };
                const w0 = toWorld(s, mq.start);
                const w1 = toWorld(s, lp);
                const area: [4]f32 = .{ @min(w0[0], w1[0]), @min(w0[1], w1[1]), @abs(w1[0] - w0[0]), @abs(w1[1] - w0[1]) };
                const partial = (m.selection_mode orelse .full) == .partial;
                var next_nodes: std.ArrayList(u64) = .empty;
                var next_edges: std.ArrayList(u64) = .empty;
                next_nodes.appendSlice(a, s.base_nodes.items) catch @panic("OOM");
                next_edges.appendSlice(a, s.base_edges.items) catch @panic("OOM");
                for (nodes) |n| if (covers(area, .{ n.x, n.y, n.width, n.height }, partial) and std.mem.findScalar(u64, next_nodes.items, n.id) == null)
                    next_nodes.append(a, n.id) catch @panic("OOM");
                for (edges, resting) |e, rt| {
                    if (rt.points.len < 2) continue;
                    if (covers(area, boundsOf(rt.polyline(a)), partial) and std.mem.findScalar(u64, next_edges.items, e.id) == null)
                        next_edges.append(a, e.id) catch @panic("OOM");
                }
                // 框到的没变时不动
                if (!std.mem.eql(u64, next_nodes.items, s.nodes.items) or !std.mem.eql(u64, next_edges.items, s.edges.items)) {
                    s.clearSelection();
                    s.nodes.appendSlice(g.core.gpa, next_nodes.items) catch @panic("OOM");
                    s.edges.appendSlice(g.core.gpa, next_edges.items) catch @panic("OOM");
                    result.selection_changed = true;
                }
            }
        }
    }
    if (s.pan) |*p| {
        if (in.pressed == 0) {
            // 没拖动的是点击：点在连线上选中它，点在空白处清空选择
            if (!p.moved and selectable) if (local) |lp| clickBackground(g, s, edges, resting, toWorld(s, lp), in.shift or in.ctrl, &result);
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
            // 拖动中的 Esc 是取消拖动（见下），不清空选择
            const dragging = (if (s.drag) |dg| dg.moved else false) or s.link != null;
            if (!dragging and (s.nodes.items.len > 0 or s.edges.items.len > 0)) if (g.core.takeEscape(id)) {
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
                const unit: f32 = (snap orelse nudge_step) * @as(f32, if (in.shift) 5 else 1);
                const dx = @as(f32, @floatFromInt(in.arrow[0])) * unit;
                const dy = @as(f32, @floatFromInt(in.arrow[1])) * unit;
                for (nodes) |q| if (q.id == n.id or (s.nodeSelected(n.id) and s.nodeSelected(q.id))) {
                    moved.append(a, .{ .id = q.id, .x = snapTo(q.x + dx, snap), .y = snapTo(q.y + dy, snap) }) catch @panic("OOM");
                };
            }
        }
    }
    // Esc：取消这次拖动（节点回到原处）
    if (s.drag) |dg| if (dg.moved and g.core.takeEscape(id)) {
        s.drag = null;
    };
    if (s.drag) |*dg| {
        const movingNode = struct {
            fn f(st: *const State, primary: u64, q: u64) bool {
                return q == primary or (st.nodeSelected(primary) and st.nodeSelected(q));
            }
        }.f;
        if (in.pressed == 0) {
            if (dg.moved) {
                for (nodes) |q| if (movingNode(s, dg.id, q.id)) {
                    moved.append(a, .{ .id = q.id, .x = q.x + dg.dx, .y = q.y + dg.dy }) catch @panic("OOM");
                };
            } else if (selectable) selectNode(g, s, dg.id, in.shift or in.ctrl, &result);
            s.drag = null;
        } else if (local) |lp| {
            const w = toWorld(s, lp);
            const dx = w[0] - dg.start[0];
            const dy = w[1] - dg.start[1];
            if (@abs(dx) * s.scale + @abs(dy) * s.scale > 3) dg.moved = true;
            if (dg.moved) if (nodeById(nodes, dg.id)) |n0| {
                // 按住的节点：先吸附网格，再和别的（不在动的）节点对齐；一起拖的按同样的位移
                var x = snapTo(n0.x + dx, snap);
                var y = snapTo(n0.y + dy, snap);
                dg.guides = .{ null, null };
                if (m.guides orelse true) {
                    var others: std.ArrayList(Node) = .empty;
                    for (nodes) |q| if (!movingNode(s, dg.id, q.id)) others.append(a, q) catch @panic("OOM");
                    const aligned = alignToGuides(.{ x, y, n0.width, n0.height }, others.items, (m.guide_tolerance orelse 6) / s.scale);
                    x = aligned.x;
                    y = aligned.y;
                    dg.guides = aligned.guides;
                }
                dg.dx = x - n0.x;
                dg.dy = y - n0.y;
                // 拖到视口边上自动平移（下一帧节点按新的画布坐标跟上指针）
                edgePan(g, s, view, lp);
            };
        }
    }
    // ─── 拖着的连线：指针下能连的节点取离指针最近的边；松开在它上面报 connected / reconnected，Esc 取消 ───
    if (s.link != null and g.core.takeEscape(id)) s.link = null;
    if (s.link) |*lk| {
        if (in.pressed == 0) {
            if (lk.target != 0) switch (lk.kind) {
                .connect => |side| result.connected = .{ .from = lk.fixed, .to = lk.target, .from_side = side, .to_side = lk.target_side, .from_port = lk.port, .to_port = lk.target_port },
                .reconnect => |rc| result.reconnected = .{ .edge = rc.edge, .end = rc.end, .node = lk.target, .side = lk.target_side },
            };
            s.link = null;
        } else if (local) |lp| {
            const w = toWorld(s, lp);
            lk.target = 0;
            lk.end = w;
            var k = nodes.len;
            // 从有名字的端口拖的：只落在别的节点的输入端口上（指针离端口 8px 内，点击区域比画出来的大）
            if (lk.port) |_| {
                lk.target_port = null;
                if (lk.kind == .connect) lk.target_side = opposite(lk.kind.connect);
                const reach = 8 / s.scale;
                for (nodes) |n| {
                    if (n.id == lk.fixed or !n.link_target) continue;
                    for (n.ports, 0..) |p, pk| if (p.direction == .in) {
                        const pp = route.portPoint(n, pk);
                        if (dist(pp, w) > reach) continue;
                        lk.target = n.id;
                        lk.target_port = p.name;
                        lk.target_side = route.portSide(p);
                        lk.end = pp;
                    };
                }
                k = 0;
            }
            while (k > 0) {
                k -= 1;
                const n = nodes[k];
                if (w[0] < n.x or w[0] > n.x + n.width or w[1] < n.y or w[1] > n.y + n.height) continue;
                if (n.id != lk.fixed and n.link_target) {
                    lk.target = n.id;
                    lk.target_side = nearestSide(n, w);
                    lk.end = sidePoint(n, lk.target_side);
                }
                break;
            }
            edgePan(g, s, view, lp);
        }
    }
    result.moved = moved.items;

    // 这一帧画在哪：拖着的（和一起选中的）加上位移、吸附
    const shown = a.alloc(Node, nodes.len) catch @panic("OOM");
    for (nodes, shown) |n, *v| {
        v.* = n;
        if (s.drag) |dg| if (dg.moved and (n.id == dg.id or (s.nodeSelected(dg.id) and s.nodeSelected(n.id)))) {
            v.x = n.x + dg.dx;
            v.y = n.y + dg.dy;
        };
    }
    if (s.pan != null) el.patchRoot(&.{ .input = .{ .cursor = .grabbing } }) else if (drag_mode == .select) el.patchRoot(&.{ .input = .{ .cursor = .default } });

    // ─── 世界层：平移是 translate_px、缩放是内核的子树缩放 ───
    _ = g.core.key(0x3071D);
    const world = el.childWith(.world, "", &.{ .raw = .{ .translate_px = .{ s.x, s.y }, .zoom = s.scale } });
    s.world_id = world.id();
    s.frames.clearRetainingCapacity();
    // 泳道在最底下：一条一行，左边是泳道名；最后一条没有底边线（同对面 :last-child）
    if (m.lanes) |ln| {
        const le = ln.extent();
        _ = g.core.key(0x1A4E5);
        const box = world.childWith(.lanes, "", &.{ .raw = .{ .translate_px = .{ le[0] - 1, le[1] - 1 }, .width_px = le[2] + 2, .height_px = le[3] + 2 } });
        for (ln.lanes, 0..) |lane, k| {
            _ = g.core.key(0x1A4E_0000 + @as(u64, k));
            var row_div: ui.KitDiv = .{ .raw = .{ .height_px = lane.size orelse ln.lane_size } };
            if (k + 1 == ln.lanes.len) row_div.look.border.width = .none;
            const row = box.childWith(.lane, "", &row_div);
            row.leafWith(.lane_header, lane.name, &.{ .raw = .{ .width_px = ln.header } });
            row.close();
        }
        box.close();
    }
    // 连线：一条一个路径节点（铺在内容范围上），箭头另一个，文字在线走到一半的地方
    const dragging = if (s.drag) |dg| dg.moved else false;
    const routes = if (dragging) routeAll(g, mode, &s.route_cache[1], shown, nodes, edges) else resting;
    const e_ext = extentOf(shown, routes) orelse .{ 0, 0, 1, 1 };
    const org: Point = .{ e_ext[0], e_ext[1] };
    const cover: ui.KitDiv = .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = .{ e_ext[0], e_ext[1] }, .width_px = @max(1, e_ext[2]), .height_px = @max(1, e_ext[3]) } };
    const radius = m.edge_radius orelse 6;
    const connectable = m.connectable orelse false;
    var ends: std.ArrayList(EndHandle) = .empty;
    for (edges, routes) |e, rt| {
        const pts = rt.points;
        if (pts.len < 2) continue;
        const selected = s.edgeSelected(e.id);
        if (connectable and selected and s.drag == null and s.link == null) {
            ends.append(a, .{ .edge = e.id, .end = .to, .point = pts[pts.len - 1], .anchor = pts[0], .fixed = e.from }) catch @panic("OOM");
            ends.append(a, .{ .edge = e.id, .end = .from, .point = pts[0], .anchor = pts[pts.len - 1], .fixed = e.to }) catch @panic("OOM");
        }
        const line = a.create(ui.Shape) catch @panic("OOM");
        // 曲线不画箭头（节点图的方向由端口看出来，同对面）
        const cmds = if (rt.curve) cubicCmds(a, pts, org) else polylineCmds(a, trimEnd(a, pts, arrow * 0.7), radius, org);
        // 可选择时连线也能用 Tab 聚焦（同对面 role=button）：读屏念“甲 到 乙：文字”和选中状态；点击仍按几何算（路径不接指针）
        var edge_div = cover;
        if (selectable) {
            edge_div.input.focusable = .on;
            edge_div.a11y = .{ .hidden = .off, .role = .button, .label = edgeLabel(g, e, nodes), .selected = if (selected) .yes else .no };
        }
        _ = g.core.key(0xED6E_0000_0000 + (e.id & 0xFFFF_FFFF));
        const eid = world.shapeLeaf(.edge, line, &edge_div);
        // 键盘聚焦的连线画成选中的样子（品牌色 2.5，同对面 _focusVisible）；Enter / 空格选中，按住 Shift / Ctrl 加选或取消
        const focused = selectable and in.focused == eid and in.focus_visible;
        if (selectable and in.clicked == eid and in.click_count == 0) selectEdge(g, s, e.id, in.shift or in.ctrl, &result);
        const lit = selected or focused;
        const color = edgeColor(e, lit);
        line.* = .{ .cmds = cmds, .stroke = .{ .width = if (lit) 2.5 else 1.5, .paint = .{ .color = color }, .dash = if (e.dashed) edge_dash else null } };
        if (!rt.curve) if (arrowCmds(a, pts, arrow, org)) |head_cmds| {
            const head = a.create(ui.Shape) catch @panic("OOM");
            head.* = .{ .cmds = head_cmds, .fill = .{ .color = color } };
            _ = g.core.key(0xA220_0000_0000 + (e.id & 0xFFFF_FFFF));
            _ = world.shapeLeaf(.edge_arrow, head, &cover);
        };
        if (e.label) |text| {
            const mid = rt.middle();
            var d: ui.KitDiv = .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = mid } };
            if (e.tone) |tn| d.look.foreground = if (lit) .accent else tn.fill();
            _ = g.core.key(0x7E47_0000_0000 + (e.id & 0xFFFF_FFFF));
            world.leafWith(.edge_text, text, &d);
        }
    }
    // 导出整张图：画世界层这棵子树（不受视口裁剪），范围换成相对世界层盒子的物理像素
    if (s.export_stem) |stem| if (ext) |e| {
        s.export_stem = null;
        const pad = 24;
        const k = s.scale * px;
        g.core.requestSave(.{ .stem = stem, .extension = "png", .content = .{ .capture = .{
            .node = world.id(),
            .region = .{ (e[0] - pad) * k, (e[1] - pad) * k, (e[2] + pad * 2) * k, (e[3] + pad * 2) * k },
            .scale = 2 / k,
        } } });
    };
    return .{ .g = g, .el = el, .world = world, .state = s, .nodes = nodes, .shown = shown, .selectable = selectable, .draggable = draggable, .min_scale = lo, .max_scale = hi, .view = view, .marquee = marquee_rect, .guides = if (s.drag) |dg| dg.guides else .{ null, null }, .connectable = connectable, .ends = ends.items, .result = result };
}

/// 连线的读屏名称：“甲 到 乙”，有文字时加上“：文字”（同对面文档站的 getEdgeLabel）
fn edgeLabel(g: *Gui, e: Edge, nodes: []const Node) []const u8 {
    const from = if (nodeById(nodes, e.from)) |n| n.label else "";
    const to = if (nodeById(nodes, e.to)) |n| n.label else "";
    return if (e.label) |t| g.core.fmt("{s} 到 {s}：{s}", .{ from, to, t }) else g.core.fmt("{s} 到 {s}", .{ from, to });
}

/// 选中一条连线（键盘）：additive 时加选或取消
fn selectEdge(g: *Gui, s: *State, id: u64, additive: bool, r: *Result) void {
    if (!additive) s.clearSelection();
    if (std.mem.findScalar(u64, s.edges.items, id)) |k| {
        if (additive) _ = s.edges.orderedRemove(k);
    } else s.edges.append(g.core.gpa, id) catch @panic("OOM");
    r.selection_changed = true;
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

test "画布：拖动时和别的节点对齐就吸过去并画对齐线，Esc 取消拖动；拖到视口边上自动平移" {
    const D = struct {
        nodes: [2]Node = .{ .{ .id = 1, .x = 0, .y = 0, .width = 100, .height = 40, .label = "甲" }, .{ .id = 2, .x = 200, .y = 100, .width = 100, .height = 40, .label = "乙" } },
        view: State = .{},
        moved: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("对齐", &d.nodes, &.{}, &d.view, .{ .draggable = true, .height_px = 300 });
            defer dg.end();
            while (dg.next()) |n| g.diagramNode(.{ .title = d.nodes[n.index].label });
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
    const b = (try h.get(.{ .component = "diagram", .part = "node", .nth = 1 })).center();
    // 乙往上拖 97：顶边离甲的顶边 3（小于 6），吸到 0，画一条横的对齐线
    h.pointer.x, h.pointer.y = b;
    h.pointer.down = true;
    try h.frame();
    h.pointer.y -= 97;
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "diagram", .part = "guide" }));
    const a_box = (try h.get(.{ .component = "diagram", .part = "node", .nth = 0 })).box;
    const b_box = (try h.get(.{ .component = "diagram", .part = "node", .nth = 1 })).box;
    try testing.expectApproxEqAbs(a_box.y, b_box.y, 0.5);
    // Esc：取消，松开后位置不变、没有 moved
    try h.press(.escape);
    h.pointer.down = false;
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(u32, 0), d.moved);
    try testing.expectEqual(@as(f32, 100), d.nodes[1].y);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "diagram", .part = "guide" }));
    // 拖到右边上（离边 5px）：视口往左平移，指针不动也继续
    const root = try h.get(.{ .component = "diagram", .part = "root" });
    const right = root.box.x + root.box.w - 6;
    h.pointer.x, h.pointer.y = b;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x = right;
    try h.frame();
    const x1 = d.view.x;
    for (0..5) |_| try h.frame();
    try testing.expect(d.view.x < x1 - 20);
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(u32, 1), d.moved);
    try testing.expect(d.nodes[1].x > 200);
}

test "画布：小地图在右下角、读屏不念，节点和视口框都在里面；按小地图把视口的中心移到那里" {
    const D = struct {
        nodes: [2]Node = .{ .{ .id = 1, .x = 0, .y = 0, .width = 100, .height = 40, .label = "甲" }, .{ .id = 2, .x = 1600, .y = 900, .width = 100, .height = 40, .shape = .pill, .label = "乙" } },
        view: State = .{},
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("小地图", &d.nodes, &.{}, &d.view, .{ .height_px = 300 });
            defer dg.end();
            while (dg.next()) |n| g.diagramNode(.{ .title = d.nodes[n.index].label });
            dg.minimap(.{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.view.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..3) |_| try h.frame();
    const root = try h.get(.{ .component = "diagram", .part = "root" });
    const mini = try h.get(.{ .component = "diagram", .part = "minimap" });
    try testing.expectApproxEqAbs(@as(f32, 170), mini.box.w, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 114), mini.box.h, 0.5);
    try testing.expectApproxEqAbs(root.box.x + root.box.w - 1 - 7, mini.box.x + mini.box.w, 1);
    try testing.expect(mini.node.props.a11y.hidden == .on);
    // 节点和视口框都画在小地图里（两个节点一条路径）
    _ = try h.get(.{ .component = "diagram", .part = "minimap_nodes" });
    _ = try h.get(.{ .component = "diagram", .part = "minimap_viewport" });
    // 按小地图的中心：视口的中心移到对应的画布点
    const k = d.view.minimap_map;
    // 小地图内容区（去掉 1px 边框）的中心是 (84, 56)
    const target: Point = .{ (84 - k[1]) / k[0], (56 - k[2]) / k[0] };
    h.pointer.x, h.pointer.y = mini.center();
    h.pointer.down = true;
    try h.frame();
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    const view_w = root.box.w - 2;
    const view_h = root.box.h - 2;
    try testing.expectApproxEqAbs(target[0], (view_w / 2 - d.view.x) / d.view.scale, 2);
    try testing.expectApproxEqAbs(target[1], (view_h / 2 - d.view.y) / d.view.scale, 2);
}

test "画布：可以连线时悬停的节点出现四个端口，从端口拖到另一个节点上松开得到新连线；选中的连线拖一端得到改接" {
    const D = struct {
        nodes: [3]Node = .{
            .{ .id = 1, .x = 0, .y = 0, .width = 100, .height = 40, .label = "甲" },
            .{ .id = 2, .x = 300, .y = 0, .width = 100, .height = 40, .label = "乙" },
            .{ .id = 3, .x = 300, .y = 160, .width = 100, .height = 40, .label = "丙" },
        },
        edges: [1]Edge = .{.{ .id = 10, .from = 1, .to = 2 }},
        view: State = .{},
        connected: ?Connection = null,
        reconnected: ?Reconnection = null,
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("连线", &d.nodes, &d.edges, &d.view, .{ .connectable = true, .selectable = true, .height_px = 300 });
            defer dg.end();
            while (dg.next()) |n| g.diagramNode(.{ .title = d.nodes[n.index].label });
            if (dg.result.connected) |c| d.connected = c;
            if (dg.result.reconnected) |r| d.reconnected = r;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.view.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    // 没悬停：没有端口；悬停甲：四个
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "diagram", .part = "port" }));
    const a = try h.get(.{ .component = "diagram", .part = "node", .nth = 0 });
    h.pointer.x, h.pointer.y = a.center();
    for (0..2) |_| try h.frame();
    const ports = try h.all(.{ .component = "diagram", .part = "port" });
    try testing.expectEqual(@as(usize, 4), ports.len);
    // 从右边的端口拖到丙的上边附近松开：新连线 甲(右) → 丙(上)
    const right = ports[1].center();
    const c = (try h.get(.{ .component = "diagram", .part = "node", .nth = 2 })).box;
    h.pointer.x, h.pointer.y = right;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x, h.pointer.y = .{ c.x + c.w / 2, c.y + 4 };
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "diagram", .part = "link_preview" }));
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(Connection{ .from = 1, .to = 3, .from_side = .right, .to_side = .top }, d.connected.?);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "diagram", .part = "link_preview" }));
    // 点选甲 → 乙 的连线：两端出现改接把手；把终点拖到丙上：改接到丙
    const root = try h.get(.{ .component = "diagram", .part = "root" });
    const ox = root.box.x + 1 + d.view.x;
    const oy = root.box.y + 1 + d.view.y;
    h.pointer.x, h.pointer.y = .{ ox + 200, oy + 20 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try h.frame();
    try testing.expect(d.view.edgeSelected(10));
    const handles = try h.all(.{ .component = "diagram", .part = "edge_end" });
    try testing.expectEqual(@as(usize, 2), handles.len);
    h.pointer.x, h.pointer.y = handles[0].center();
    h.pointer.down = true;
    try h.frame();
    h.pointer.x, h.pointer.y = .{ c.x + 4, c.y + c.h / 2 };
    try h.frame();
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(Reconnection{ .edge = 10, .end = .to, .node = 3, .side = .left }, d.reconnected.?);
}

test "画布：有名字的端口一直画在边上，bezier 连线接在端口上、不画箭头；从输出端口拖到输入端口上松开得到带端口的连线；orthogonal 绕开节点" {
    const out_ports = [_]Port{.{ .name = "颜色", .direction = .out, .color = 0xE8A33DFF }};
    const in_ports = [_]Port{ .{ .name = "基础色", .direction = .in }, .{ .name = "粗糙度", .direction = .in } };
    const D = struct {
        nodes: [3]Node = .{
            .{ .id = 1, .x = 0, .y = 0, .width = 100, .height = 60, .ports = &out_ports },
            .{ .id = 2, .x = 300, .y = 0, .width = 100, .height = 60, .ports = &in_ports },
            .{ .id = 3, .x = 300, .y = 200, .width = 100, .height = 60, .ports = &in_ports },
        },
        edges: [1]Edge = .{.{ .id = 10, .from = 1, .to = 2, .from_port = "颜色", .to_port = "基础色" }},
        view: State = .{},
        mode: Routing = .bezier,
        connected: ?Connection = null,
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("节点图", &d.nodes, &d.edges, &d.view, .{ .connectable = true, .routing = d.mode, .height_px = 300 });
            defer dg.end();
            while (dg.next()) |_| {}
            if (dg.result.connected) |c| d.connected = c;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.view.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    // 端口不用悬停就在：1 + 2 + 2；输出端口的颜色
    try testing.expectEqual(@as(usize, 5), h.count(.{ .component = "diagram", .part = "port" }));
    const out = try h.get(.{ .component = "diagram", .part = "port", .nth = 0 });
    try testing.expectEqual(@as(?u32, 0xE8A33DFF), out.node.props.raw.background_rgba);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "diagram", .part = "edge_arrow" }));
    // 曲线：一次 move 加一段 cubic
    const edge = try h.get(.{ .component = "diagram", .part = "edge" });
    try testing.expectEqual(@as(usize, 2), edge.node.shape.?.cmds.len);
    // 从输出端口拖到丙的“粗糙度”端口上（丙左边 2/3 高处）
    const from = out.center();
    const third = (try h.get(.{ .component = "diagram", .part = "node", .nth = 2 })).box;
    h.pointer.x, h.pointer.y = from;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x, h.pointer.y = .{ third.x + 3, third.y + third.h * 2 / 3 + 2 };
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "diagram", .part = "link_preview" }));
    h.pointer.down = false;
    try h.frame();
    const c = d.connected.?;
    try testing.expectEqual(@as(u64, 3), c.to);
    try testing.expectEqualStrings("颜色", c.from_port.?);
    try testing.expectEqualStrings("粗糙度", c.to_port.?);
    try testing.expectEqual(Side.left, c.to_side);
    // 正交：甲 → 丙（不接端口）绕开乙、只走横竖
    d.mode = .orthogonal;
    d.edges[0] = .{ .id = 10, .from = 1, .to = 3 };
    try h.frame();
    try h.frame();
    const routed = try h.get(.{ .component = "diagram", .part = "edge" });
    for (routed.node.shape.?.cmds) |cmd| switch (cmd) {
        .move, .line, .cubic => {},
        else => return error.TestUnexpectedResult,
    };
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "diagram", .part = "edge_arrow" }));
}

test "画布：泳道画在最底下，一条一行、左边是泳道名，最后一条没有底边线；适应画布时整片泳道放进来" {
    const lanes = [_]Lane{ .{ .name = "申请人" }, .{ .name = "部门经理" }, .{ .name = "财务", .size = 140 } };
    const D = struct {
        nodes: [1]Node = .{.{ .id = 1, .x = 128, .y = 24, .width = 128, .height = 48 }},
        view: State = .{},
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("报销", &d.nodes, &.{}, &d.view, .{ .fit_view = true, .height_px = 400, .lanes = .{ .lanes = &lanes, .width = 900, .lane_size = 96, .header = 80 } });
            defer dg.end();
            while (dg.next()) |_| {}
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.view.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 1000, .height = 500 });
    for (0..3) |_| try h.frame();
    // 整片 900 × 332 放进 998 × 398 的视口（四周 48，不超过原大）：受高限制
    try testing.expectApproxEqAbs(@as(f32, (398.0 - 96.0) / 332.0), d.view.scale, 1e-3);
    const rows = try h.all(.{ .component = "diagram", .part = "lane" });
    try testing.expectEqual(@as(usize, 3), rows.len);
    try testing.expectApproxEqAbs(96 * d.view.scale, rows[0].box.h, 0.5);
    try testing.expectApproxEqAbs(140 * d.view.scale, rows[2].box.h, 0.5);
    try testing.expect(rows[2].node.props.look.border.width == .none);
    const head = try h.get(.{ .component = "diagram", .part = "lane_header", .text = "部门经理" });
    try testing.expectApproxEqAbs(80 * d.view.scale, head.box.w, 0.5);
    // 泳道在节点下面（先建），按在泳道上是按在空白处
    try testing.expect(rows[0].node.props.input.passthrough == .on);
}

test "画布：exportPng 要存整张图（内容四周留 24、每个画布单位两个像素，和视口的缩放无关）；画布外的缩放、定位" {
    const D = struct {
        nodes: [2]Node = .{ .{ .id = 1, .x = 0, .y = 0, .width = 100, .height = 40 }, .{ .id = 2, .x = 900, .y = 400, .width = 100, .height = 40 } },
        view: State = .{},
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("导出", &d.nodes, &.{}, &d.view, .{ .height_px = 300 });
            defer dg.end();
            while (dg.next()) |_| {}
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.view.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    d.view.zoomOut();
    try testing.expectApproxEqAbs(@as(f32, 1.0 / 1.2), d.view.scale, 1e-4);
    d.view.exportPng("流程");
    try h.frame();
    const reqs = g.core.saveRequests();
    try testing.expectEqual(@as(usize, 1), reqs.len);
    try testing.expectEqualStrings("流程", reqs[0].stem);
    const cap = reqs[0].content.capture;
    const k = d.view.scale * g.core.media.scale;
    // 内容 1000 × 440，四周 24：输出 2096 × 976 像素
    try testing.expectApproxEqAbs(@as(f32, 1048), cap.region.?[2] / k, 1e-2);
    try testing.expectApproxEqAbs(@as(f32, 2096), cap.region.?[2] * cap.scale, 1e-2);
    try testing.expectApproxEqAbs(@as(f32, -24), cap.region.?[0] / k, 1e-3);
    try testing.expect(d.view.export_stem == null);
    // 定位到右下的节点：平移到刚好露出来（右下留 48）
    d.view.reveal(.{ 900, 400, 100, 40 }, 48);
    try testing.expectApproxEqAbs(d.view.view_size[0] - 48, (900 + 100) * d.view.scale + d.view.x, 1e-3);
    try testing.expectApproxEqAbs(d.view.view_size[1] - 48, (400 + 40) * d.view.scale + d.view.y, 1e-3);
}

test "画布：可选择时连线能用 Tab 聚焦（读屏名称“甲 到 乙：文字”），聚焦时画成品牌色 2.5，Enter 选中" {
    const D = struct {
        nodes: [2]Node = .{ .{ .id = 1, .x = 0, .y = 0, .width = 100, .height = 40, .label = "甲" }, .{ .id = 2, .x = 300, .y = 0, .width = 100, .height = 40, .label = "乙" } },
        edges: [1]Edge = .{.{ .id = 10, .from = 1, .to = 2, .label = "同意" }},
        view: State = .{},
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("连线焦点", &d.nodes, &d.edges, &d.view, .{ .selectable = true, .height_px = 300 });
            defer dg.end();
            while (dg.next()) |_| {}
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.view.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    const edge = try h.get(.{ .component = "diagram", .part = "edge" });
    try testing.expectEqualStrings("甲 到 乙：同意", edge.node.props.a11y.label.?);
    // 视口 → 连线（连线建在节点前面，同对面 svg 在节点前面）
    try h.press(.tab);
    try h.press(.tab);
    try h.frame();
    const focused = try h.get(.{ .component = "diagram", .part = "edge" });
    try testing.expectEqual(focused.id(), g.core.input.focused);
    try testing.expectEqual(@as(f32, 2.5), focused.node.shape.?.stroke.?.width);
    try h.press(.enter);
    try h.frame();
    try testing.expect(d.view.edgeSelected(10));
}

test "画布：圆、菱形的连线端点落在轮廓上" {
    const sq: Node = .{ .id = 1, .x = 0, .y = 0, .width = 40, .height = 40 };
    var c = sq;
    c.shape = .circle;
    var dm = sq;
    dm.shape = .diamond;
    // 朝右下 45°：矩形到角、圆在半径 20 处、菱形在边的中点
    try testing.expectEqual(Point{ 40, 40 }, borderPoint(sq, .{ 100, 100 }));
    try testing.expectApproxEqAbs(@as(f32, 20.0 + 20.0 / std.math.sqrt2), borderPoint(c, .{ 100, 100 })[0], 1e-4);
    try testing.expectEqual(Point{ 30, 30 }, borderPoint(dm, .{ 100, 100 }));
}

test "画布：框选（select 方式拖空白处，整个框住才算），点空白处清空；菱形节点画轮廓路径；虚线连线" {
    const D = struct {
        nodes: [3]Node = .{
            .{ .id = 1, .x = 40, .y = 40, .width = 40, .height = 40, .shape = .circle, .label = "开始" },
            .{ .id = 2, .x = 160, .y = 40, .width = 60, .height = 40, .shape = .diamond, .label = "分支" },
            .{ .id = 3, .x = 300, .y = 40, .width = 100, .height = 40, .label = "处理" },
        },
        edges: [2]Edge = .{ .{ .id = 10, .from = 1, .to = 2 }, .{ .id = 11, .from = 2, .to = 3, .dashed = true } },
        view: State = .{},
        fn build(g: *Gui, d: *@This()) void {
            var dg = g.diagram("流程", &d.nodes, &d.edges, &d.view, .{ .selectable = true, .drag_mode = .select, .height_px = 300 });
            defer dg.end();
            while (dg.next()) |n| g.diagramNode(.{ .title = d.nodes[n.index].label });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.view.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    // 菱形的 DiagramNode 画轮廓路径（形状取自节点数据）；第二条连线是虚线
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "diagram_node", .part = "outline" }));
    // 轮廓和节点框重合（连线接在框的四边中点，轮廓偏了就接不上）
    const outline = try h.get(.{ .component = "diagram_node", .part = "outline" });
    const diamond = try h.get(.{ .component = "diagram", .part = "node", .nth = 1 });
    try testing.expectApproxEqAbs(diamond.box.x, outline.box.x, 0.5);
    try testing.expectApproxEqAbs(diamond.box.w, outline.box.w, 0.5);
    const lines = try h.all(.{ .component = "diagram", .part = "edge" });
    try testing.expect(lines[0].node.shape.?.stroke.?.dash == null);
    try testing.expect(lines[1].node.shape.?.stroke.?.dash != null);
    // 从左下的空白处拖到右上：框住前两个节点和它们之间的线；到第三个节点的线只框到一部分不算
    const root = try h.get(.{ .component = "diagram", .part = "root" });
    h.pointer.x, h.pointer.y = .{ root.box.x + 10, root.box.y + 120 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.x, h.pointer.y = .{ root.box.x + 260, root.box.y + 10 };
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "diagram", .part = "marquee" }));
    try testing.expectEqualSlices(u64, &.{ 1, 2 }, d.view.nodes.items);
    try testing.expectEqualSlices(u64, &.{10}, d.view.edges.items);
    h.pointer.down = false;
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "diagram", .part = "marquee" }));
    try testing.expectEqual(@as(usize, 2), d.view.nodes.items.len);
    // 点空白处：清空
    h.pointer.x, h.pointer.y = .{ root.box.x + 300, root.box.y + 250 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(usize, 0), d.view.nodes.items.len);
}

// ───────────── 标准节点 ─────────────

/// 画布的标准节点：填满节点框的卡片（同对面 DiagramNode）。标题中等字重、说明 xs 次要色；色调改底色和边框；
/// align = start 时内容靠起始边（名片式，前面是头像或图标）；active 是正在进行（边框用色调的实色、外面一圈光晕）。
pub const Card = struct {
    pub const Part = enum {
        root,
        /// 菱形的轮廓（底色和边框，节点框本身透明）
        outline,
        start,
        body,
        title,
        description,
        pub const component = "diagram_node";
    };
    pub const Align = enum { center, start };
    pub const Look = struct { @"align": Align = .center, shape: NodeShape = .rect };
    pub const Own = struct {
        title: ?[]const u8 = null,
        /// 形状；不写时取画布里这个节点的 shape（都没有是 rect）
        shape: ?NodeShape = null,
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
        .shape = "形状：rect 圆角矩形、pill 胶囊、circle 圆、diamond 菱形；不写时取画布里节点数据的 shape",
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
            .outline = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on }, .raw = .{ .left_pct = 0, .top_pct = 0 } },
            .start = .{ .layout = .{ .shrink = .off } },
            .body = .{ .layout = .{ .direction = .column, .gap = .xxs, .min_width = .none }, .text = .{ .@"align" = .center } },
            .title = .{ .text = .{ .weight = .medium } },
            .description = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs } },
        },
        .variants = .{
            .@"align" = .{
                .center = .{},
                .start = .{ .root = .{ .layout = .{ .justify = .start } }, .body = .{ .text = .{ .@"align" = .start } } },
            },
            // 胶囊、圆是全圆角（同对面 _full / 50%）；菱形的节点框透明、没有边框和阴影，内容只占中间一半宽（两边在 diagramNode 里按宽留）
            .shape = .{
                .rect = .{},
                .pill = .{ .root = .{ .layout = .{ .padding = .{ .x = .md } }, .look = .{ .radius = .{ .all = .full } } } },
                .circle = .{ .root = .{ .layout = .{ .padding = .{ .x = .xs } }, .look = .{ .radius = .{ .all = .full } } } },
                .diamond = .{ .root = .{ .layout = .{ .overflow = .visible }, .look = .{ .shadow = .none, .border = .{ .width = .none } } } },
            },
        },
    };
};

/// 框选的矩形（按比例铺满）
const unit_rect = [_]ui.PathCmd{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 1, 0 } }, .{ .line = .{ 1, 1 } }, .{ .line = .{ 0, 1 } }, .close };

/// 菱形：四边中点连成（按节点框的比例）
const diamond_cmds = [_]ui.PathCmd{ .{ .move = .{ 0.5, 0 } }, .{ .line = .{ 1, 0.5 } }, .{ .line = .{ 0.5, 1 } }, .{ .line = .{ 0, 0.5 } }, .close };

/// 色调的底色和边框（同对面 diagramNodeToneStyles）、起始边图标的颜色
pub fn toneColors(t: dot.Tone) struct { bg: ui.Color, border: ui.Color, icon: ui.Color } {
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
    const frame = g.core.inject(Frame);
    var look = ui.lookOf(Card.Look, m);
    look.shape = m.shape orelse if (frame) |f| f.shape else .rect;
    const el = g.open(Card, m.title orelse "", &m, g.recipeParts(@TypeOf(Card.recipe), &Card.recipe, look));
    defer el.close();
    const tone = m.tone orelse .neutral;
    const c = toneColors(tone);
    const active = m.active orelse false;
    const dashed = m.dashed orelse false;
    const edge_color: ui.Color = if (active) tone.fill() else c.border;
    if (look.shape == .diamond) {
        // 菱形：节点框透明，轮廓画在底下的路径上（同对面的 SVG polygon，线宽 1、正在进行 2、虚线 5 4）；内容左右各留 1/4 宽
        const w = if (frame) |f| f.width else 0;
        const h = if (frame) |f| f.height else 0;
        el.patchRoot(&.{ .raw = .{ .padding_px = .{ 0, w / 4, 0, w / 4 } } });
        // 绝对定位的 left / top 按内边距盒算（同 CSS）：轮廓和节点框重合，不用再扣掉左边留的 1/4
        const outline_box: ui.KitDiv = .{ .raw = .{ .width_px = w, .height_px = h } };
        // 正在进行：跟着轮廓的光晕（对面是 drop-shadow(0 0 3px 色调 60%)；这边用两层半透明的宽描边叠出向外变淡的一圈，自己定的）
        if (active) for ([_][2]f32{ .{ 8, 0.14 }, .{ 5, 0.26 } }, 0..) |layer, k| {
            const glow = g.core.arena().create(ui.Shape) catch @panic("OOM");
            glow.* = .{ .cmds = &diamond_cmds, .units = .fraction, .stroke = .{ .width = layer[0], .paint = .{ .color = tone.fill(), .opacity = layer[1] } } };
            _ = g.core.key(0x6E0_0000 + @as(u64, k));
            _ = el.shapeLeaf(.outline, glow, &outline_box);
        };
        const outline = g.core.arena().create(ui.Shape) catch @panic("OOM");
        outline.* = .{
            .cmds = &diamond_cmds,
            .units = .fraction,
            .fill = .{ .color = c.bg },
            .stroke = .{ .width = if (active) 2 else 1, .paint = .{ .color = edge_color }, .dash = if (dashed) .{ 5, 4 } else null },
        };
        _ = g.core.key(0x6E0_00FF);
        _ = el.shapeLeaf(.outline, outline, &outline_box);
    } else {
        var d: ui.KitDiv = .{ .look = .{ .background = c.bg, .border = .{ .color = edge_color, .dashed = if (dashed) .on else .unset } } };
        // 正在进行：边框加粗一档、外面一圈 4px 色调 24% 的光晕（同对面 box-shadow: 0 0 0 4px color-mix 24%）
        if (active) {
            d.look.border.width = .sm;
            d.look.halo = tone.fill();
            d.raw.halo_px = 4;
            d.raw.halo_opacity = 0.24;
        }
        // 虚线边框不要阴影（同对面）
        if (dashed) d.look.shadow = .none;
        el.patchRoot(&d);
    }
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
