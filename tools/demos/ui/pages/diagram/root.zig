//! Diagram 画布页：章节顺序和示例内容同 vue-tsx-pro 文档站 /components/diagram（`zw ui diff diagram`）；
//! 编辑一节还没有撤销重做和导出。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        const col = site.wideColumn(g);
        defer col.end();
        site.example(g, "组织架构", "`nodes` 给出每个节点的位置与大小（画布坐标），`d.next()` 的作用域里写节点的内容，常用 `diagramNode`：`avatar` 放头像，`title`、`description` 写姓名与岗位，`tone` 标出总经理。`edges` 的 `points` 是排好的折线，拐角自动画成圆角、终点画箭头。`fit_view` 第一次有尺寸时把整张图放进视口（不超过原大）；`d.controls()` 是缩小、比例、放大、适应画布四个按钮。拖动空白处平移（光标是小手），滚轮以指针为中心缩放。", @import("org.zig"));
        site.example(g, "流程图：形状、状态、退回的线", "节点数据的 `shape` 定形状：`circle` 画开始、结束，`diamond` 画分支与汇合，里面的 `diagramNode` 跟着画，没给折线的连线接到形状的轮廓上。状态用色调：走过的 `success`，正在处理的 `accent` 加 `active`（实色边框与光晕），出错的 `danger`，还没走到的 `dashed`；读屏从节点的 `label` 听到名称与状态。节点的位置由 `layoutLayers` 按前进的连线分列排出来；`routing = .orthogonal` 的连线只走横竖、绕开节点。连线的 `tone` 改线与文字的颜色，`dashed` 画虚线，`label` 写在线走到一半的地方；退回的线不参与排版，`from_side`、`to_side` 都写 `.bottom`，从底边绕回去。不开 `selectable`、`draggable` 就是只看的图。", @import("process.zig"));
        site.example(g, "选择与框选", "`selectable` 让节点与连线可以点选，按住 Shift / Ctrl 点击加选或取消；`drag_mode = .select` 时拖动空白处框选（滚轮平移、Ctrl + 滚轮缩放），`selection_mode = .partial` 碰到框就算；点空白处、Esc 清空，Ctrl+A 全选。选择存在 `State` 的 `nodes`、`edges` 里，外面也能改（侧栏的“清空”）；变了的那一帧 `result.selection_changed` 为真。节点按类型换图标与色调。", @import("selection.zig"));
        site.example(g, "编辑：拖动、连线", "`draggable` 拖动节点（选中的一起拖），`snap` 吸附网格，与别的节点对齐时画对齐线（`guides`），拖到视口边上自动平移，Esc 取消；松开后 `result.moved` 给出新位置，位置由自己的状态保存。`connectable` 时悬停的节点四边出现端口，从端口拖到另一个节点上松开得到 `result.connected`；选中连线后拖两端的把手改接（`result.reconnected`）。`routing = .orthogonal` 的线绕开节点、同一条边上的几条线排开。`d.minimap(.{})` 是小地图（整张图的缩略和当前视口的框，按或拖它把视口移过去，只是指针用户的便利、读屏不念）。聚焦的节点按方向键挪一格，按住 Shift 一次五格。", @import("editor.zig"));
        site.example(g, "节点图：有名字的端口、贝塞尔曲线", "节点数据的 `ports` 是有名字的端口（输入在左、输出在右，`color` 按数据类型区分），一直画在节点的边上；连线写 `from_port`、`to_port` 接在端口上，`routing = .bezier` 画成从端口沿边的朝向伸出的曲线、没有箭头。`connectable` 时从输出端口拖到别的节点的输入端口上连线，`result.connected` 带两端的端口名；这里一个输入只接一条（新的替换旧的）。节点是 `diagramPortNode`：标题栏下一行一个端口，`diagram_port_node.layout` 按同样的行高算出节点的高和端口的位置（编译期也能算）；`pn.body()` 之后是参数区，在里面拖数值不拖节点。", @import("node_graph.zig"));
        site.example(g, "泳道与画布外的工具栏", "`lanes` 是虚线框出的一组横向泳道（左边一栏是泳道名、不着底色），画在连线和节点下面、随视口平移缩放，适应画布时整片放进来；节点落在哪条泳道由自己排。连线不给折线，`routing = .orthogonal` 自动走线，`from_side`、`to_side` 指定进出的边。画布外的按钮调 `State` 的 `zoomIn`、`zoomOut`、`fitView`（`canZoomIn`、`canZoomOut` 定按钮可不可用），“定位到”选一个节点就用 `reveal` 平移到看得见并选中它。", @import("lanes.zig"));
    }
    site.keyboard(g, "焦点在视口上时方向键平移、+ / − 缩放；可选择时 Tab 依次进到各个节点（按 nodes 的顺序）。", &.{
        .{ "Tab / Shift+Tab", "在视口、节点之间移动（可选择时）" },
        .{ "Enter / Space", "选中聚焦的节点；按住 Shift / Ctrl 时加选或取消" },
        .{ "Ctrl+A", "全选（可选择时）" },
        .{ "Esc", "清空选择" },
        .{ "← / → / ↑ / ↓", "视口有焦点时平移" },
        .{ "+ / -", "视口有焦点时放大、缩小" },
        .{ "0", "回到适应内容" },
        .{ "← / → / ↑ / ↓（节点上）", "挪动聚焦的节点，选中的一起挪；按住 Shift 一次五步（可拖动时）" },
        .{ "Esc（拖动中）", "取消这次拖动" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.diagram, "Diagram");
    site.propsTable(g, kit.diagram.Card, "DiagramNode");
    site.propsTable(g, kit.diagram_port_node, "DiagramPortNode");
}
