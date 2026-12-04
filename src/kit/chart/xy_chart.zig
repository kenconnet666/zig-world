//! 直角坐标图表：类目轴 + 数值轴，系列分种类画成柱（分组、堆叠、百分比堆叠，竖向或横向）、线、面积，可以混在一张图里（组合图）。
//! 对照 vue-tsx-pro charts/XYChart.tsx、BarChart.tsx、LineChart.tsx、AreaChart.tsx、ComboChart.tsx、marks.tsx、HistogramChart.tsx。
//!
//!   _ = g.lineChart("月度销售趋势", &months, &series, .{ .dots = .hollow });
//!   _ = g.areaChart("各渠道访问量", &months, &channels, .{ .stacked = .stacked, .unit = "万次" });
//!   _ = g.comboChart("销售与单量", &months, &.{ .{ .label = "销售额", .values = &sales }, .{ .label = "单量", .values = &n, .kind = .line } }, .{});
//!
//!   const months = [_][]const u8{ "项目 01", "项目 02", ... };
//!   const r = g.barChart("各项目销售额", &months, &.{
//!       .{ .label = "预期销售", .values = &planned },          // values: []const ?f64，和类目一一对应，null 是空值
//!       .{ .label = "实际销售", .values = &actual },
//!   }, .{ .unit = "万元" });
//!   if (r.clicked) |i| openLedger(i);                    // clickable 时点了一个类目（下钻）
//!   g.histogramChart("订单金额的分布", &amounts, .{ .unit = "单" });
//!
//! 同对面：
//! - 类目轴：每个类目一格、柱画在格子中间；刻度文字放不下时隔几个写一个；横向时类目在纵轴，名字太长截短（最多占宽的 30%）。
//! - 数值轴：默认从 0 起（有负数时含负数），两端扩到“好看”的刻度上，约 2～6 格（每格不少于 45px，横着的轴 90px）；
//!   value_min / value_max 指定的一端不扩；百分比堆叠时是 0～100%。数据跨过 0 时画一条零线。
//! - 柱：一组占一格的 70%（堆叠 60%）、最宽 96px（堆叠 48px），分组时柱间留一成柱宽；末端圆角（堆叠时只给最外一段）。
//! - 悬停一个类目：这一格铺一层浅底，提示框列出这一组的全部系列（百分比堆叠时带占比）。点图例隐藏 / 恢复系列。
//! - 目标线：数值轴上的虚线（横向图是竖线），标签后面带上数值，数值轴的范围会包含它；颜色默认危险色。
//! - 线、面积：只有线和面积时首尾的类目贴着两端（留 12px，上方 8px，点能完整显示）；有柱时线连在各格中间。空值处断开（堆叠的面积
//!   是 0 厚度、连续）。曲线有直线、单调平滑、阶梯（curve.zig）。面积默认重叠半透明（0.25），堆叠时 0.8，上沿描 2px 的线。
//!   堆叠时只有柱和面积叠起，线按各自的值。数据点：实心（描一圈表面色）或空心（表面色填充、系列色描边）。
//! - 悬停：有柱时铺整格浅底；只有线和面积时是一条虚线的十字线；线和面积在悬停的类目上画圆点（描一圈表面色）。
//! - 进场：线从头描到尾（500 ms），面积和点淡入（300 ms），只在系列第一次出现时播；减少动效时不播。
//! - 加载中是一排高低不一的骨架柱；没有数据时是“暂无数据”。
//!
//! 和 vue-tsx-pro 的不同：数据是类目数组加每个系列一组可空的数（对面是对象数组加字段名）；图形是普通节点和节点上挂的路径（对面是 SVG），
//! 每根柱、每条线带读屏名称（对面是隐藏的数据表）；柱的圆角是主题的圆角档（对面是 px）；三种画法是一个函数、
//! 系列带 kind（对面是几个组件）；数据点进场是淡入（对面是从 0 放大）。
//! 未做（记下）：散点、第二数值轴、标注与区间、缩放、柱从基线长出来的进场。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const frame = @import("frame.zig");
const scale = @import("scale.zig");
const number = @import("../input/number_field.zig");
const curve = @import("curve.zig");
const tween = @import("../motion/tween.zig");

pub const Part = enum {
    /// 绘图区里的画布（悬停、点击按它算）
    root,
    grid,
    tick,
    /// 零线（数值轴有负数时）
    baseline,
    /// 悬停的类目铺的一层浅底
    hover_band,
    bar,
    target_line,
    target_label,
    /// 区间（bands）的浅色带
    band,
    /// 事件竖线（annotations 里没有 series 的）
    event_line,
    /// 圈出系列值的空心圈（annotations 里有 series 的）
    mark,
    /// 区间、事件、圈出的值的文字
    annotation_label,
    /// 面积（一个系列一片，路径铺满画布）
    area,
    /// 线（折线、面积的上沿）
    line,
    /// 一个系列的数据点
    dot,
    /// 只有线和面积时悬停类目上的虚线
    crosshair,
    /// 悬停类目上各条线的圆点
    crosshair_dot,
    /// 散点图一个系列的点（悬停的那一行另画一层）
    point,
    /// 连续横轴的名字（散点图的 x_label）
    axis_title,
    pub const component = "xy_chart";
};

pub const Stacked = enum { none, stacked, percent };
pub const Orientation = enum { vertical, horizontal };
/// 系列的画法
pub const Kind = enum { bar, line, area };
pub const Curve = curve.Curve;
/// 线上的数据点
pub const Dots = enum { none, filled, hollow };
/// 系列画在哪条数值轴上
pub const Axis = enum { primary, secondary };
pub const Look = struct {};

/// 一个系列：和类目一一对应的一组数（null 是空值）
pub const Series = struct {
    label: []const u8,
    values: []const ?f64,
    /// 颜色；不写时按系列的顺序取色板（chart1～chart8）
    color: ?ui.Color = null,
    /// 任意颜色（0xRRGGBBAA），写了就盖过 color
    color_rgba: ?u32 = null,
    /// 画法；不写时按图表的 kind（组合图里线写 .line）
    kind: ?Kind = null,
    /// 数值轴：primary 左侧的主轴，secondary 右侧的第二数值轴（单位不同的量，不参与堆叠）
    axis: Axis = .primary,
};

/// 目标线：数值轴上的一条虚线
pub const Target = struct {
    value: f64,
    label: ?[]const u8 = null,
    color: ui.Color = .danger,
};

/// 标注：类目上发生的事（竖线），或圈出某个系列在这个类目上的值（同对面 ChartAnnotation）
pub const Annotation = struct {
    /// 标在哪个类目上（在 categories 里的位置）
    at: usize,
    label: []const u8,
    /// 圈出这个系列（在 series 里的位置）在这里的值；不写时是一条竖线（换供应商、调价生效这类事件）
    series: ?usize = null,
    /// 颜色；竖线默认次要色，圈默认是系列色
    color: ?ui.Color = null,
};

/// 区间在哪条轴上
pub const BandAxis = enum { category, value };

/// 区间：类目轴上的一段（试运行期、促销期），或数值轴上的一段（目标区间），画成很浅的底色（同对面 ChartBand）
pub const Band = struct {
    axis: BandAxis = .category,
    /// 起点、终点：类目轴是类目的位置（含两端的类目），数值轴是数值
    from: f64,
    to: f64,
    /// 文字：类目轴上的写在带的左下角，数值轴上的写在左上角
    label: ?[]const u8 = null,
    /// 颜色（画成它的 12%），默认次要色
    color: ui.Color = .text_muted,
};

pub const Own = struct {
    stacked: ?Stacked = null,
    orientation: ?Orientation = null,
    /// 柱末端的圆角
    radius: ?ui.Radius = null,
    unit: ?[]const u8 = null,
    format: ?number.Format = null,
    height_px: ?f32 = null,
    legend: ?bool = null,
    grid: ?bool = null,
    value_min: ?f64 = null,
    value_max: ?f64 = null,
    tooltip: ?bool = null,
    loading: ?bool = null,
    empty_text: ?[]const u8 = null,
    targets: ?[]const Target = null,
    annotations: ?[]const Annotation = null,
    bands: ?[]const Band = null,
    clickable: ?bool = null,
    /// 隐藏的系列（第 i 位是第 i 个系列）：调用方存着时可以记住或从外面控制；不写时组件自己记
    hidden: ?*u64 = null,
    /// 系列默认的画法
    kind: ?Kind = null,
    curve: ?Curve = null,
    dots: ?Dots = null,
    /// 线宽（逻辑像素）
    line_width: ?f32 = null,
    /// 面积的不透明度
    area_opacity: ?f32 = null,
    /// 第二数值轴的格式和单位
    secondary_format: ?number.Format = null,
    secondary_unit: ?[]const u8 = null,
    /// 缩放：绘图区下面一条区间滑块，选一段类目放大看
    zoom: ?bool = null,
    /// 缩放的区间 [起, 止]（类目的位置，含两端，null 是全部）：调用方存着时可以记住或从外面改；不写时组件自己记
    zoom_range: ?*?[2]u32 = null,
    /// 右上角的导出菜单：绘图区存 PNG、数据存 CSV（宿主弹另存为）
    exportable: ?bool = null,
    /// 导出的文件名（不含扩展名）；不写时用图表的名称
    export_name: ?[]const u8 = null,
};

pub const docs = .{
    .stacked = "堆叠：none 并排（默认）、stacked 同一类目的系列叠成一根、percent 按占比叠满 100%（数值轴是百分比，提示框带占比）",
    .orientation = "方向：vertical 竖向的柱（默认）、horizontal 横向的条（类目名较长、类目较多时）",
    .radius = "柱末端的圆角，默认 sm；堆叠时只给最外一段",
    .unit = "单位：显示在数值轴上方，提示框里的数值后面带上（百分比堆叠时轴上不写）",
    .format = "数值的格式（同 NumberField：小数位、千分位、百分数、换算）：数值轴、提示框共用",
    .height_px = "绘图区的高度（逻辑像素），默认 240",
    .legend = "图例：默认多于一个系列时显示；点图例隐藏、恢复系列",
    .grid = "数值轴的网格线，默认 true",
    .value_min = "数值轴的最小值；不写时按数据（默认从 0 起，有负数时取负数）",
    .value_max = "数值轴的最大值；不写时按数据、扩到好看的刻度上",
    .tooltip = "悬停时的提示框，默认 true",
    .loading = "加载中：绘图区显示一排高低不一的骨架柱并扫光",
    .empty_text = "没有数据时的说明，默认“暂无数据”",
    .targets = "目标线：数值轴上的虚线（横向图是竖线），标签后面带上数值；数值轴的范围会包含它",
    .annotations = "标注：类目上的事件是虚竖线加文字；写了 series 时圈出那个系列在这个类目上的值（空心圈、文字在上方；横向图只画竖线）",
    .bands = "区间：类目轴或数值轴上的一段，画成颜色 12% 的带（类目轴上盖住两端的类目）；数值轴的范围会包含它",
    .clickable = "点一个类目下钻（指针是手形），结果的 clicked 是它的位置；同样的去处页面上还要有链接或按钮",
    .hidden = "隐藏的系列（第 i 位是第 i 个系列）：调用方存着时可以记住或从外面控制",
    .kind = "系列默认的画法：bar 柱、line 线、area 面积；系列自己写了 kind 的按系列（组合图）。lineChart / areaChart 替你写好",
    .curve = "线和面积的形状：linear 折线（折线图、组合图默认）、monotone 平滑不越过数据点（面积图默认）、step 阶梯",
    .dots = "线上的数据点：none 不画（折线图默认，悬停时十字线标出）、filled 实心（组合图默认）、hollow 空心",
    .line_width = "线宽（逻辑像素），默认 2",
    .area_opacity = "面积的不透明度（0～1）；默认重叠时 0.25、堆叠时 0.8",
    .secondary_format = "第二数值轴（系列的 axis = .secondary）的格式：右侧（横向时上方）的刻度、提示框里这些系列的值；刻度和主轴对齐（同样多的格、同一组网格线）",
    .secondary_unit = "第二数值轴的单位：写在右上方，提示框里这些系列的值后面带上",
    .zoom = "缩放：绘图区下面放一条区间滑块（多于两个类目时），拖两端或聚焦后用方向键只看其中一段，“显示全部”恢复；标注、区间跟着平移，结果里的类目位置仍是全部数据里的",
    .exportable = "右上角放导出菜单：“导出图片（PNG）”把绘图区按屏幕的物理像素画成图片，“导出数据（CSV）”是类目和各系列的值（带 BOM）；宿主弹另存为、写文件",
    .export_name = "导出的文件名（不含扩展名），不写时用图表的名称",
    .zoom_range = "缩放的区间 [起, 止]：类目的位置，含两端，null 是全部；调用方存着时可以记住或从外面改",
};

pub const Props = ui.PropsOf(@This());

/// 刻度文字与绘图区的距离
const tick_gap: f32 = 8;
/// 骨架柱的高度（百分比）：高低错落，看起来像一组数据
const skeleton_heights = [_]f32{ 55, 80, 40, 70, 90, 50, 65 };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .width = .fill, .height = .fill }, .input = .{ .cursor = .default } },
        .grid = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .border_muted }, .a11y = .{ .hidden = .on } },
        .tick = .{ .layout = .{ .position = .absolute }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
        .baseline = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .border }, .a11y = .{ .hidden = .on } },
        .hover_band = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .fill }, .a11y = .{ .hidden = .on } },
        .bar = .{ .layout = .{ .position = .absolute }, .a11y = .{ .role = .image } },
        .target_line = .{ .layout = .{ .position = .absolute }, .look = .{ .border = .{ .width = .xs, .sides = .top, .dashed = .on } }, .a11y = .{ .hidden = .on } },
        // 目标线、事件、圈出的值的文字描一圈表面色（同对面 chartSvgStyles.halo：stroke 3、圆角），压在线上也看得清
        .target_label = .{ .layout = .{ .position = .absolute }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on }, .raw = .{ .text_halo_px = 3 } },
        .band = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .event_line = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .mark = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .annotation_label = .{ .layout = .{ .position = .absolute }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .area = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .role = .image } },
        .line = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .role = .image } },
        .dot = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .crosshair = .{ .layout = .{ .position = .absolute }, .look = .{ .border = .{ .width = .xxs, .color = .border_strong, .dashed = .on } }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .crosshair_dot = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .point = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .role = .image } },
        .axis_title = .{ .layout = .{ .position = .absolute }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs, .wrap = .off, .line_height = .tight }, .a11y = .{ .hidden = .on } },
    },
};

const Self = @This();

/// 跨帧：组件自己记的隐藏系列、缩放区间，缩放滑块的值
const State = struct { hidden: u64 = 0, zoom: ?[2]u32 = null, zoom_slider: [2]f32 = .{ 0, 0 } };

pub const Result = struct {
    /// clickable 时这一帧点了的类目
    clicked: ?usize = null,
    /// 指针所在的类目
    hovered: ?usize = null,
};

/// 绝对定位的矩形（相对画布左上角的逻辑像素）
fn place(x: f32, y: f32, w: f32, h: f32) ui.KitDiv {
    return .{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = .{ x, y }, .width_px = @max(0, w), .height_px = @max(0, h) } };
}

fn bit(i: usize) u64 {
    return @as(u64, 1) << @intCast(@min(i, 63));
}

/// 柱状图（xyChart 的柱）
pub fn barChart(g: *Gui, label: []const u8, categories: []const []const u8, series: []const Series, o: Props) Result {
    return xyChart(g, label, categories, series, o);
}

/// 折线图：每个系列一条线（默认折线、不画数据点）
pub fn lineChart(g: *Gui, label: []const u8, categories: []const []const u8, series: []const Series, o: Props) Result {
    var p = o;
    if (p.kind == null) p.kind = .line;
    return xyChart(g, label, categories, series, p);
}

/// 面积图：每个系列一片面积（默认平滑曲线、重叠半透明；stacked 时依次叠起）
pub fn areaChart(g: *Gui, label: []const u8, categories: []const []const u8, series: []const Series, o: Props) Result {
    var p = o;
    if (p.kind == null) p.kind = .area;
    if (p.curve == null) p.curve = .monotone;
    return xyChart(g, label, categories, series, p);
}

/// 组合图：同一组类目上既有柱又有线（系列默认是柱，线写 `.kind = .line`）；线上默认画实心的数据点
pub fn comboChart(g: *Gui, label: []const u8, categories: []const []const u8, series: []const Series, o: Props) Result {
    var p = o;
    if (p.dots == null) p.dots = .filled;
    return xyChart(g, label, categories, series, p);
}

/// 直角坐标图表：系列按 kind 画成柱、线或面积
pub fn xyChart(g: *Gui, label: []const u8, all_categories: []const []const u8, all_series: []const Series, o: Props) Result {
    var m = g.resolve(@This(), o);
    const a = g.core.arena();
    var result: Result = .{};
    const horizontal = (m.orientation orelse .vertical) == .horizontal;
    const stacked = m.stacked orelse .none;
    const percent = stacked == .percent;
    const height = m.height_px orelse 240;
    const default_kind = m.kind orelse .bar;
    // 有柱时每个类目占一格（线连在格子中间）；只有线和面积时首尾的类目贴着两端
    var band = false;
    var dual = false;
    for (all_series) |sr| {
        band = band or (sr.kind orelse default_kind) == .bar;
        dual = dual or sr.axis == .secondary;
    }

    // 图例与隐藏的系列（状态按标签记：外层的 id 要先知道）
    const s = g.state(State, g.core.scopeId(std.hash.Wyhash.hash(0x8C1A, label)), .{});
    const hidden = m.hidden orelse &s.hidden;

    // 缩放：只画选中的一段类目（含两端），标注和类目轴上的区间跟着平移；区间整段在数据外面时当作没缩放（同对面 range）
    const zoomable = (m.zoom orelse false) and all_categories.len > 2;
    const zoom_range = m.zoom_range orelse &s.zoom;
    var offset: usize = 0;
    var categories = all_categories;
    var series = all_series;
    if (zoomable) if (zoom_range.*) |r| if (r[0] < all_categories.len) {
        const lo: usize = r[0];
        const hi: usize = @max(lo, @min(r[1], all_categories.len - 1));
        offset = lo;
        categories = all_categories[lo .. hi + 1];
        const sliced = a.alloc(Series, all_series.len) catch @panic("OOM");
        for (all_series, sliced) |sr, *out| {
            out.* = sr;
            out.values = if (sr.values.len > lo) sr.values[lo..@min(hi + 1, sr.values.len)] else &.{};
        }
        series = sliced;
        if (m.annotations) |list| {
            var kept: std.ArrayList(Annotation) = .empty;
            for (list) |an| if (an.at >= lo and an.at <= hi) {
                var moved = an;
                moved.at -= lo;
                kept.append(a, moved) catch @panic("OOM");
            };
            m.annotations = kept.items;
        }
        if (m.bands) |list| {
            var kept: std.ArrayList(Band) = .empty;
            const flo: f64 = @floatFromInt(lo);
            const fhi: f64 = @floatFromInt(hi);
            for (list) |b| {
                var moved = b;
                if (b.axis == .category) {
                    const b0 = @min(b.from, b.to);
                    const b1 = @max(b.from, b.to);
                    if (b1 < flo or b0 > fhi) continue;
                    moved.from = @max(b0, flo) - flo;
                    moved.to = @min(b1, fhi) - flo;
                }
                kept.append(a, moved) catch @panic("OOM");
            }
            m.bands = kept.items;
        }
    };
    const paints = a.alloc(frame.Paint, series.len) catch @panic("OOM");
    const legend = a.alloc(frame.LegendItem, series.len) catch @panic("OOM");
    for (series, paints, legend, 0..) |sr, *p, *l, i| {
        p.* = frame.Paint.resolve(sr.color, sr.color_rgba, i);
        l.* = .{ .label = sr.label, .paint = p.* };
    }
    var f = frame.open(g, label, .{
        .unit = if (percent) null else m.unit,
        .unit_end = if (dual) m.secondary_unit else null,
        .legend = if (m.legend orelse (series.len > 1)) legend else &.{},
        .hidden = hidden,
        .height_px = height,
        .loading = m.loading orelse false,
        .empty = categories.len == 0,
        .empty_text = m.empty_text,
        .exportable = m.exportable orelse false,
    }, .{});
    // 导出：数据是全部类目（不管缩放），图片在画布打开后请宿主截
    const file_name = m.export_name orelse if (label.len > 0) label else g.t(.chart_export_name);
    if (f.export_action == .data) g.core.requestSave(.{ .stem = file_name, .extension = "csv", .content = .{ .bytes = dataCsv(g, all_categories, all_series, m) } });
    defer f.end();
    if (f.state == .loading) {
        skeleton(g);
        return result;
    }
    if (f.state != .plot) return result;

    _ = g.core.key(0xC4A7);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    if (m.clickable orelse false) el.patchRoot(&.{ .input = .{ .cursor = .pointer } });
    if (f.export_action == .image) g.core.requestSave(.{ .stem = file_name, .extension = "png", .content = .{ .capture = .{ .node = el.id() } } });
    const tip: ?Tip = draw: {
    const px = g.core.media.scale;
    // 宽度按上一帧的画布（第一帧还不知道宽：不画，排完版再画一帧）
    const rect = g.core.lastRect(el.id()) orelse {
        g.core.wakeAt(g.input().time);
        break :draw null;
    };
    const width = rect[2] / px;

    // ─── 显示中的系列与每个类目上画的值（百分比堆叠时是占比） ───
    var shown: std.ArrayList(usize) = .empty;
    for (series, 0..) |_, i| if (hidden.* & bit(i) == 0) shown.append(a, i) catch @panic("OOM");
    const n = categories.len;
    const kinds = a.alloc(Kind, shown.items.len) catch @panic("OOM");
    // 叠起来的系列：柱和面积（组合图里线按各自的值）
    const stacking = a.alloc(bool, shown.items.len) catch @panic("OOM");
    const second = a.alloc(bool, shown.items.len) catch @panic("OOM");
    for (shown.items, kinds, stacking, second) |i, *k, *st, *sec| {
        k.* = series[i].kind orelse default_kind;
        sec.* = series[i].axis == .secondary;
        st.* = stacked != .none and k.* != .line and !sec.*;
    }
    const totals = a.alloc(f64, n) catch @panic("OOM");
    for (totals, 0..) |*t, r| {
        t.* = 0;
        for (shown.items, 0..) |i, sk| if (stacking[sk] or (stacked == .none and !second[sk])) if (valueAt(series[i], r)) |v| {
            t.* += @max(v, 0);
        };
    }
    const drawn = a.alloc([]const ?f64, shown.items.len) catch @panic("OOM");
    for (shown.items, drawn, stacking) |i, *d, st| {
        const vs = a.alloc(?f64, n) catch @panic("OOM");
        for (vs, 0..) |*v, r| {
            v.* = valueAt(series[i], r);
            if (percent and st) if (v.*) |x| {
                v.* = if (totals[r] == 0) null else x / totals[r];
            };
        }
        d.* = vs;
    }
    // 堆叠：只叠 stacking 的系列，stack_of[sk] 是它在 stacks 里的位置
    const stack_of = a.alloc(?usize, shown.items.len) catch @panic("OOM");
    var members: std.ArrayList([]const ?f64) = .empty;
    for (drawn, stacking, stack_of) |vs, st, *at| {
        at.* = if (st) members.items.len else null;
        if (st) members.append(a, vs) catch @panic("OOM");
    }
    const stacks = scale.stack(a, members.items) catch @panic("OOM");

    // ─── 数值轴的范围与刻度 ───
    const value_len: f32 = if (horizontal) width else height;
    const count = scale.tickCount(value_len, horizontal);
    var domain: [2]f64 = undefined;
    var ticks: []f64 = &.{};
    var aligned: ?scale.Aligned = null;
    if (percent) {
        domain = .{ 0, 1 };
    } else {
        var low: f64 = 0;
        var high: f64 = 0;
        var any = false;
        // 第二数值轴上的系列另外取范围
        var s_low: f64 = 0;
        var s_high: f64 = 0;
        var any_second = false;
        // 叠起来的按正负各自的总和，其余按各自的值
        for (0..n) |r| {
            var pos: f64 = 0;
            var neg: f64 = 0;
            for (drawn, stacking, second) |vs, st, sec| if (vs[r]) |v| {
                if (sec) {
                    s_low = @min(s_low, v);
                    s_high = @max(s_high, v);
                    any_second = true;
                    continue;
                }
                if (st) {
                    if (v >= 0) pos += v else neg += v;
                } else {
                    low = @min(low, v);
                    high = @max(high, v);
                }
                any = true;
            };
            low = @min(low, neg);
            high = @max(high, pos);
        }
        for (m.targets orelse &.{}) |t| {
            low = @min(low, t.value);
            high = @max(high, t.value);
            any = true;
        }
        for (m.bands orelse &.{}) |b| if (b.axis == .value) {
            low = @min(low, @min(b.from, b.to));
            high = @max(high, @max(b.from, b.to));
            any = true;
        };
        if (any_second) {
            // 两条轴对齐（同对面：主轴约 5 格，value_min / max 算作要包含的值）；第二轴的值换算到主轴坐标里画
            if (m.value_min) |v| low = @min(low, v);
            if (m.value_max) |v| high = @max(high, v);
            const x = scale.alignedTicks(a, .{ low, high }, .{ s_low, s_high }, 5) catch @panic("OOM");
            aligned = x;
            domain = x.primary;
            ticks = x.primary_ticks;
            for (drawn, second) |vs, sec| if (sec) for (@constCast(vs)) |*v| {
                if (v.*) |raw| v.* = x.toPrimary(raw);
            };
        } else {
            if (!any) high = 1;
            if (low == high) {
                low -= 1;
                high += 1;
            }
            const nice = scale.niceDomain(.{ m.value_min orelse low, m.value_max orelse high }, count);
            domain = .{ m.value_min orelse nice[0], m.value_max orelse nice[1] };
        }
    }
    if (aligned == null) ticks = scale.linearTicks(a, domain[0], domain[1], count) catch @panic("OOM");
    const s_fmt = withUnit(m.secondary_format orelse .{}, m.secondary_unit);
    var s_tick_fmt = s_fmt;
    s_tick_fmt.unit = null;
    const second_labels = a.alloc([]const u8, if (aligned) |x| x.secondary_ticks.len else 0) catch @panic("OOM");
    if (aligned) |x| for (x.secondary_ticks, second_labels) |t, *l| {
        l.* = number.display(a, t, s_tick_fmt);
    };
    const fmt = m.format orelse number.Format{};
    var tick_fmt = fmt;
    tick_fmt.unit = null;
    if (percent) tick_fmt = .{ .percent = true, .decimals = 0 };
    const value_labels = a.alloc([]const u8, ticks.len) catch @panic("OOM");
    for (ticks, value_labels) |t, *l| l.* = number.display(a, t, tick_fmt);

    // ─── 边距：放得下刻度文字（文字宽度按估算，同对面） ───
    const tp = frame.text_px;
    var widest_value: f32 = 0;
    for (value_labels) |l| widest_value = @max(widest_value, frame.textWidth(l, tp));
    var widest_category: f32 = 0;
    for (categories) |c| widest_category = @max(widest_category, frame.textWidth(c, tp));
    var margin: [4]f32 = if (horizontal) .{
        4, // 上
        @max(8, if (value_labels.len > 0) frame.textWidth(value_labels[value_labels.len - 1], tp) / 2 else 0), // 右
        tp + tick_gap + 2, // 下
        @min(widest_category, width * 0.3) + tick_gap, // 左
    } else .{ 8, 8, tp + tick_gap + 2, widest_value + tick_gap };
    // 第二数值轴的刻度：竖向时在右侧；横向时数值轴是横的，在上方（主轴在下方，自己定的：对面横向时也放右侧，和横着的数值轴对不上）
    if (second_labels.len > 0) {
        if (horizontal) {
            margin[0] = tp + tick_gap + 2;
            margin[1] = @max(margin[1], frame.textWidth(second_labels[second_labels.len - 1], tp) / 2);
        } else {
            var widest: f32 = 0;
            for (second_labels) |l| widest = @max(widest, frame.textWidth(l, tp));
            margin[1] = widest + tick_gap;
        }
    }
    // 只有线和面积时两端的点不贴着绘图区边缘（上、右、下、左），横轴两端的文字居中在端点上、别伸出去
    const pad: [4]f32 = if (band) .{ 0, 0, 0, 0 } else .{ 8, 12, 0, 12 };
    if (!horizontal and !band and n > 0) {
        margin[3] = @max(margin[3], frame.textWidth(categories[0], tp) / 2 - pad[3]);
        margin[1] = @max(margin[1], frame.textWidth(categories[n - 1], tp) / 2 - pad[1]);
    }
    const plot = .{ .x = margin[3], .y = margin[0], .w = @max(0, width - margin[3] - margin[1]), .h = @max(0, height - margin[0] - margin[2]) };

    // 类目轴：有柱时每个类目一格，只有线和面积时首尾贴着两端；数值轴：竖向时 0 在下沿
    const c_start: f32 = if (horizontal) plot.y + pad[0] else plot.x + pad[3];
    const c_end: f32 = if (horizontal) plot.y + plot.h - pad[2] else plot.x + plot.w - pad[1];
    const cats: Categories = .{ .start = c_start, .end = c_end, .n = n, .band = band };
    const step = cats.step();
    const Scale = struct {
        d: [2]f64,
        r: [2]f32,
        fn at(sc: @This(), v: f64) f32 {
            const span = sc.d[1] - sc.d[0];
            if (span == 0) return (sc.r[0] + sc.r[1]) / 2;
            return sc.r[0] + @as(f32, @floatCast((v - sc.d[0]) / span)) * (sc.r[1] - sc.r[0]);
        }
    };
    const vs: Scale = if (horizontal) .{ .d = domain, .r = .{ plot.x + pad[3], plot.x + plot.w - pad[1] } } else .{ .d = domain, .r = .{ plot.y + plot.h - pad[2], plot.y + pad[0] } };

    // ─── 悬停与点击：指针所在的类目（按上一帧的画布位置） ───
    const in = g.input();
    var hover: ?usize = null;
    var pointer: [2]f32 = .{ 0, 0 };
    if (in.hovered == el.id() and n > 0) {
        pointer = .{ (in.pointer[0] - rect[0]) / px, (in.pointer[1] - rect[1]) / px };
        const inside = pointer[0] >= plot.x - 4 and pointer[0] <= plot.x + plot.w + 4 and pointer[1] >= plot.y - 4 and pointer[1] <= plot.y + plot.h + 4;
        if (inside) {
            const along = if (horizontal) pointer[1] else pointer[0];
            const last: f32 = @floatFromInt(n - 1);
            if (band) {
                const k = @floor((along - c_start) / @max(step, 1));
                hover = @intFromFloat(std.math.clamp(k, 0, last));
            } else {
                // 最近的类目，离得太远（超过一格）不算
                const k: usize = if (n > 1) @intFromFloat(std.math.clamp(@round((along - c_start) / @max(step, 1)), 0, last)) else 0;
                if (@abs(cats.at(k) - along) <= @max(step, 8)) hover = k;
            }
        }
    }
    result.hovered = hover;
    if (in.clicked != 0 and in.clicked == el.id()) result.clicked = hover;

    // ─── 数值轴：网格线与刻度文字 ───
    for (ticks, value_labels, 0..) |t, l, k| {
        const p = @round(vs.at(t));
        _ = g.core.key(0x9D1D_0000 + @as(u64, k));
        if (m.grid orelse true) el.leafWith(.grid, "", &(if (horizontal) place(p, plot.y, 1, plot.h) else place(plot.x, p, plot.w, 1)));
        _ = g.core.key(0x71C0_0000 + @as(u64, k));
        var d: ui.KitDiv = undefined;
        if (horizontal) {
            d = place(p, plot.y + plot.h + tick_gap, 0, 0);
            d.raw.width_px = null;
            d.raw.height_px = null;
            d.raw.translate_pct = .{ -50, 0 };
        } else {
            d = place(0, p, plot.x - tick_gap, 0);
            d.raw.height_px = null;
            d.raw.translate_pct = .{ 0, -50 };
            d.text.@"align" = .end;
        }
        el.leafWith(.tick, l, &d);
    }
    // 第二数值轴：刻度文字在绘图区右侧（横向时在上方），和主轴落在同一组网格线上
    if (aligned) |x| for (x.primary_ticks, second_labels, 0..) |t, l, k| {
        const p = @round(vs.at(t));
        var d = if (horizontal) place(p, plot.y - tick_gap, 0, 0) else place(plot.x + plot.w + tick_gap, p, 0, 0);
        d.raw.width_px = null;
        d.raw.height_px = null;
        d.raw.translate_pct = if (horizontal) .{ -50, -100 } else .{ 0, -50 };
        _ = g.core.key(0x5EC0_0000 + @as(u64, k));
        el.leafWith(.tick, l, &d);
    };
    // 类目刻度：放不下时隔几个写一个（横着排时按文字宽度，竖着排时按行高）
    const every: usize = @max(1, @as(usize, @intFromFloat(@ceil((if (horizontal) tp + 4 else widest_category + 12) / @max(step, 1)))));
    for (categories, 0..) |c, i| {
        if (i % every != 0) continue;
        const cpos = cats.at(i);
        _ = g.core.key(0xCA7_0000 + @as(u64, i));
        var d: ui.KitDiv = undefined;
        if (horizontal) {
            d = place(0, cpos, plot.x - tick_gap, 0);
            d.raw.height_px = null;
            d.raw.translate_pct = .{ 0, -50 };
            d.text.@"align" = .end;
            el.leafWith(.tick, frame.truncate(a, c, width * 0.3, tp), &d);
        } else {
            d = place(cpos, plot.y + plot.h + tick_gap, 0, 0);
            d.raw.width_px = null;
            d.raw.height_px = null;
            d.raw.translate_pct = .{ -50, 0 };
            el.leafWith(.tick, c, &d);
        }
    }
    // 零线：数值轴跨过 0 时
    if (domain[0] < 0 and domain[1] > 0) {
        const z = @round(vs.at(0));
        _ = g.core.key(0xB45E);
        el.leafWith(.baseline, "", &(if (horizontal) place(z, plot.y, 1, plot.h) else place(plot.x, z, plot.w, 1)));
    }
    // 悬停的类目铺一层浅底（有柱时）
    if (hover) |hi| if (band) {
        const cpos = cats.at(hi);
        const half = @max(step / 2, 1);
        _ = g.core.key(0x40BA);
        el.leafWith(.hover_band, "", &(if (horizontal) place(plot.x, cpos - half, plot.w, half * 2) else place(cpos - half, plot.y, half * 2, plot.h)));
    };

    // ─── 区间：浅色的带（类目轴上的往外各扩半格、盖住两端的类目），文字在左下角（类目轴）或左上角（数值轴） ───
    for (m.bands orelse &.{}, 0..) |b, k| {
        const on_cat = b.axis == .category;
        var from: f32 = undefined;
        var to: f32 = undefined;
        if (on_cat) {
            if (n == 0) continue;
            const last: f64 = @floatFromInt(n - 1);
            const ia: usize = @intFromFloat(std.math.clamp(@min(b.from, b.to), 0, last));
            const ib: usize = @intFromFloat(std.math.clamp(@max(b.from, b.to), 0, last));
            const half = step / 2;
            from = cats.at(ia) - half;
            to = cats.at(ib) + half;
        } else {
            from = @min(vs.at(b.from), vs.at(b.to));
            to = @max(vs.at(b.from), vs.at(b.to));
        }
        // 沿着横向的带：竖向图的类目轴、横向图的数值轴
        const along_x = on_cat != horizontal;
        const lo_edge = if (along_x) plot.x else plot.y;
        const hi_edge = if (along_x) plot.x + plot.w else plot.y + plot.h;
        from = @max(from, lo_edge);
        to = @min(to, hi_edge);
        if (to <= from) continue;
        const box: [4]f32 = if (along_x) .{ from, plot.y, to - from, plot.h } else .{ plot.x, from, plot.w, to - from };
        const fill = a.create(ui.Shape) catch @panic("OOM");
        fill.* = .{ .cmds = &unit_rect, .units = .fraction, .fill = .{ .color = b.color, .opacity = 0.12 } };
        _ = g.core.key(0xBA2D_0000 + @as(u64, k));
        _ = el.shapeLeaf(.band, fill, &place(box[0], box[1], box[2], box[3]));
        if (b.label) |text| {
            const bottom = on_cat and !horizontal;
            var lab = place(box[0] + 6, if (bottom) box[1] + box[3] - 6 else box[1] + 6, 0, 0);
            lab.raw.width_px = null;
            lab.raw.height_px = null;
            if (bottom) lab.raw.translate_pct = .{ 0, -100 };
            _ = g.core.key(0xBA2E_0000 + @as(u64, k));
            el.leafWith(.annotation_label, text, &lab);
        }
    }

    // ─── 柱：一组占一格的 70%（堆叠 60%）、最宽 96（堆叠 48）；分组时柱间留一成柱宽 ───
    var bar_count: usize = 0;
    for (kinds) |k| bar_count += @intFromBool(k == .bar);
    const k_shown: f32 = @floatFromInt(bar_count);
    const group_w = @min(step * (if (stacked != .none) @as(f32, 0.6) else 0.7), if (stacked != .none) @as(f32, 48) else 96);
    const bar_w = if (stacked != .none) group_w else group_w / (k_shown + (k_shown - 1) * 0.1);
    const radius = m.radius orelse .sm;
    const lo_d: f64 = @min(domain[0], domain[1]);
    const hi_d: f64 = @max(domain[0], domain[1]);
    // 进场：柱从自己靠基线的一端长出来（300 ms 标准缓动，同对面 growUp / growDown / growRight / growLeft）；按系列记，隐藏后再显示的系列重新长一次
    const grown = a.alloc(f32, shown.items.len) catch @panic("OOM");
    for (shown.items, grown, 0..) |si, *gk, sk| gk.* = if (kinds[sk] != .bar) 1 else @floatCast(tween.step(g, g.state(tween.State, g.core.scopeId(std.hash.Wyhash.hash(0xBA25, series[si].label)), .{}), 1, .{ .duration = tween.reveal_s, .from = 0 }));
    for (0..n) |r| {
        const group_start = cats.at(r) - group_w / 2;
        var bk: usize = 0;
        for (shown.items, 0..) |si, sk| {
            if (kinds[sk] != .bar) continue;
            defer bk += 1;
            const v = drawn[sk][r] orelse continue;
            if (v == 0) continue;
            const seg: scale.Segment = if (stack_of[sk]) |at| stacks[at][r] else .{ .low = @min(0, v), .high = @max(0, v), .value = v };
            const negative = seg.high <= 0 and seg.low < 0;
            // 夹到数值轴的范围内：轴不从 0 起时从 0 起画的柱不冲出绘图区
            const p0 = vs.at(std.math.clamp(seg.low, lo_d, hi_d));
            var p1 = vs.at(std.math.clamp(seg.high, lo_d, hi_d));
            // 长出来的邨分：正的从 low 一端、负的从 high 一端往外长
            var base = p0;
            if (negative) {
                base = p1;
                p1 = p0;
            }
            p1 = base + (p1 - base) * grown[sk];
            const start = if (stacked != .none) group_start else group_start + @as(f32, @floatFromInt(bk)) * bar_w * 1.1;
            var d = if (horizontal) place(@min(base, p1), start, @abs(p1 - base), bar_w) else place(start, @min(base, p1), bar_w, @abs(p1 - base));
            const fill = paints[si].fill();
            d.look.background = fill.look.background;
            d.raw.background_rgba = fill.raw.background_rgba;
            // 末端圆角：堆叠时只给每一摩最外面的一段（正负各一）
            if (stacked == .none or outermost(drawn, kinds, r, negative) == sk) {
                if (horizontal) {
                    if (negative) {
                        d.look.radius.top_left = radius;
                        d.look.radius.bottom_left = radius;
                    } else {
                        d.look.radius.top_right = radius;
                        d.look.radius.bottom_right = radius;
                    }
                } else if (negative) d.look.radius.bottom = radius else d.look.radius.top = radius;
            }
            const value_text = number.display(a, valueAt(series[si], r).?, if (second[sk]) s_fmt else withUnit(fmt, m.unit));
            d.a11y.label = g.core.fmt("{s} {s} {s}", .{ categories[r], series[si].label, value_text });
            _ = g.core.key(0xBA2_0000_0000 + @as(u64, r) * 64 + si);
            el.leafWith(.bar, "", &d);
        }
    }

    // ─── 面积、线、数据点：路径节点铺满画布，坐标是画布里的逻辑像素 ───
    const line_curve = m.curve orelse .linear;
    const floor_v: f64 = @min(@max(0, domain[0]), domain[1]);
    const whole = place(0, 0, width, height);
    const Pt = curve.Point;
    const pt = struct {
        fn at(hz: bool, c: f32, v: f32) Pt {
            return if (hz) .{ v, c } else .{ c, v };
        }
    }.at;
    for (shown.items, 0..) |si, sk| {
        const kind = kinds[sk];
        if (kind == .bar) continue;
        var top_cmds: std.ArrayList(ui.PathCmd) = .empty;
        var area_cmds: std.ArrayList(ui.PathCmd) = .empty;
        var tops: std.ArrayList(Pt) = .empty;
        var bottoms: std.ArrayList(Pt) = .empty;
        // 堆叠的面积：空值是 0 厚度（一整片连续）；其余在空值处断开成几段，面积的下沿是 0（或数值轴的下端）
        for (0..n + 1) |r| {
            const point: ?[2]f64 = if (r == n) null else if (kind == .area and stack_of[sk] != null) blk: {
                const seg = stacks[stack_of[sk].?][r];
                break :blk .{ seg.low, seg.high };
            } else if (drawn[sk][r]) |v| .{ floor_v, v } else null;
            if (point) |p| {
                tops.append(a, pt(horizontal, cats.at(r), vs.at(p[1]))) catch @panic("OOM");
                bottoms.append(a, pt(horizontal, cats.at(r), vs.at(p[0]))) catch @panic("OOM");
                continue;
            }
            if (tops.items.len == 0) continue;
            curve.line(a, &top_cmds, tops.items, line_curve, false) catch @panic("OOM");
            if (kind == .area) curve.area(a, &area_cmds, tops.items, bottoms.items, line_curve) catch @panic("OOM");
            tops = .empty;
            bottoms = .empty;
        }
        if (top_cmds.items.len == 0) continue;
        // 进场：线从头描到尾（xl 500 ms），面积和点淡入（lg 300 ms）；状态按系列名记，只在第一次出现时播
        const key = std.hash.Wyhash.hash(0x11E5, series[si].label);
        const drawn_in: f32 = @floatCast(tween.step(g, g.state(tween.State, g.core.scopeId(key), .{}), 1, .{ .duration = 0.5, .from = 0 }));
        const faded: f32 = @floatCast(tween.step(g, g.state(tween.State, g.core.scopeId(key +% 1), .{}), 1, .{ .duration = tween.reveal_s, .from = 0 }));
        const paint = paints[si];
        // 读屏：系列名加各类目的值（“实际销售：一月 438.4万元，二月 …”）
        var words: std.ArrayList(u8) = .empty;
        words.appendSlice(a, series[si].label) catch @panic("OOM");
        var first = true;
        for (0..n) |r| if (valueAt(series[si], r)) |v| {
            words.appendSlice(a, if (first) "：" else "，") catch @panic("OOM");
            first = false;
            words.appendSlice(a, g.core.fmt("{s} {s}", .{ categories[r], number.display(a, v, if (second[sk]) s_fmt else withUnit(fmt, m.unit)) })) catch @panic("OOM");
        };
        var line_d = whole;
        if (kind == .area) {
            const opacity = m.area_opacity orelse (if (stacked != .none) @as(f32, 0.8) else 0.25);
            const shape = a.create(ui.Shape) catch @panic("OOM");
            shape.* = .{ .cmds = area_cmds.items, .fill = paint.shape(opacity * faded) };
            var d = whole;
            d.a11y.label = words.items;
            _ = g.core.key(0xA2EA_0000 + @as(u64, si));
            _ = el.shapeLeaf(.area, shape, &d);
            line_d.a11y.hidden = .on;
        } else line_d.a11y.label = words.items;
        const line_shape = a.create(ui.Shape) catch @panic("OOM");
        line_shape.* = .{ .cmds = top_cmds.items, .stroke = .{ .width = if (kind == .area) 2 else m.line_width orelse 2, .paint = paint.shape(1), .progress = drawn_in } };
        _ = g.core.key(0x11E_0000 + @as(u64, si));
        _ = el.shapeLeaf(.line, line_shape, &line_d);
        // 数据点（只给线）：实心描一圈表面色，空心是表面色填充、系列色描边
        const dots = m.dots orelse .none;
        if (kind == .line and dots != .none) {
            var dot_cmds: std.ArrayList(ui.PathCmd) = .empty;
            const dot_r: f32 = if (dots == .hollow) 3.5 else 4;
            for (0..n) |r| if (drawn[sk][r]) |v| curve.circle(a, &dot_cmds, pt(horizontal, cats.at(r), vs.at(v)), dot_r) catch @panic("OOM");
            const shape = a.create(ui.Shape) catch @panic("OOM");
            const surface: ui.Shape.Paint = .{ .color = .surface, .opacity = faded };
            shape.* = if (dots == .hollow)
                .{ .cmds = dot_cmds.items, .fill = surface, .stroke = .{ .width = 2, .paint = paint.shape(faded) } }
            else
                .{ .cmds = dot_cmds.items, .fill = paint.shape(faded), .stroke = .{ .width = 1.5, .paint = surface } };
            _ = g.core.key(0xD07_0000 + @as(u64, si));
            _ = el.shapeLeaf(.dot, shape, &whole);
        }
    }

    // ─── 目标线：虚线加标签（“年度指标 1,200”） ───
    for (m.targets orelse &.{}, 0..) |t, k| {
        const at = @round(vs.at(t.value));
        _ = g.core.key(0x7A2_0000 + @as(u64, k));
        var line = if (horizontal) place(at, plot.y, 0, plot.h) else place(plot.x, at, plot.w, 0);
        line.look.border = .{ .color = t.color, .sides = if (horizontal) .left else .top };
        el.leafWith(.target_line, "", &line);
        const text = number.display(a, t.value, withUnit(fmt, m.unit));
        const words = if (t.label) |l| g.core.fmt("{s} {s}", .{ l, text }) else text;
        var lab = if (horizontal) place(at + 4, plot.y + 4, 0, 0) else place(plot.x + 4, at - 5, 0, 0);
        lab.raw.width_px = null;
        lab.raw.height_px = null;
        if (!horizontal) lab.raw.translate_pct = .{ 0, -100 };
        lab.look.foreground = t.color;
        _ = g.core.key(0x7A3_0000 + @as(u64, k));
        el.leafWith(.target_label, words, &lab);
    }

    // ─── 事件：类目上一条虚竖线（1px、3 3），文字在线的右上（横向图是横线、文字在右端上方） ───
    for (m.annotations orelse &.{}, 0..) |an, k| {
        if (an.series != null or an.at >= n) continue;
        const p = @round(cats.at(an.at));
        const color = an.color orelse .text_muted;
        const line = a.create(ui.Shape) catch @panic("OOM");
        const len = if (horizontal) plot.w else plot.h;
        const cmds = a.alloc(ui.PathCmd, 2) catch @panic("OOM");
        cmds[0] = .{ .move = if (horizontal) .{ 0, 1 } else .{ 1, 0 } };
        cmds[1] = .{ .line = if (horizontal) .{ len, 1 } else .{ 1, len } };
        line.* = .{ .cmds = cmds, .stroke = .{ .width = 1, .paint = .{ .color = color }, .dash = .{ 3, 3 } } };
        _ = g.core.key(0xE7E0_0000 + @as(u64, k));
        _ = el.shapeLeaf(.event_line, line, &(if (horizontal) place(plot.x, p - 1, plot.w, 2) else place(p - 1, plot.y, 2, plot.h)));
        var lab = if (horizontal) place(plot.x + plot.w - 4, p - 4, 0, 0) else place(p + 4, plot.y + 4, 0, 0);
        lab.raw.width_px = null;
        lab.raw.height_px = null;
        if (horizontal) lab.raw.translate_pct = .{ -100, -100 };
        if (an.color) |c| lab.look.foreground = c;
        lab.raw.text_halo_px = 3;
        _ = g.core.key(0xE7E1_0000 + @as(u64, k));
        el.leafWith(.annotation_label, an.label, &lab);
    }
    // ─── 圈出的值：空心圈（半径 8、线宽 2、默认系列色），文字在上方居中，靠近绘图区两端时对齐圈的外沿（横向图不画） ───
    if (!horizontal) for (m.annotations orelse &.{}, 0..) |an, k| {
        const si = an.series orelse continue;
        if (an.at >= n) continue;
        const sk = std.mem.findScalar(usize, shown.items, si) orelse continue;
        const v = drawn[sk][an.at] orelse continue;
        const top = if (stack_of[sk]) |st| (if (v < 0) stacks[st][an.at].low else stacks[st][an.at].high) else v;
        const x = cats.at(an.at);
        const y = vs.at(top);
        var ring_cmds: std.ArrayList(ui.PathCmd) = .empty;
        curve.circle(a, &ring_cmds, .{ 10, 10 }, 8) catch @panic("OOM");
        const ring = a.create(ui.Shape) catch @panic("OOM");
        ring.* = .{ .cmds = ring_cmds.items, .stroke = .{ .width = 2, .paint = if (an.color) |c| .{ .color = c } else paints[si].shape(1) } };
        _ = g.core.key(0x3A2C_0000 + @as(u64, k));
        _ = el.shapeLeaf(.mark, ring, &place(x - 10, y - 10, 20, 20));
        const half = frame.textWidth(an.label, tp) / 2;
        const Anchor = enum { start, middle, end };
        const anchor: Anchor = if (x + half > plot.x + plot.w) .end else if (x - half < plot.x) .start else .middle;
        var lab = place(switch (anchor) {
            .end => x + 8,
            .start => x - 8,
            .middle => x,
        }, y - 14, 0, 0);
        lab.raw.width_px = null;
        lab.raw.height_px = null;
        lab.raw.translate_pct = .{ switch (anchor) {
            .end => -100,
            .start => 0,
            .middle => -50,
        }, -100 };
        lab.look.foreground = .text;
        lab.raw.text_halo_px = 3;
        _ = g.core.key(0x3A2D_0000 + @as(u64, k));
        el.leafWith(.annotation_label, an.label, &lab);
    };

    // ─── 十字线：只有线和面积时一条虚线；线和面积在这个类目上画圆点（描一圈表面色） ───
    if (hover) |hi| {
        const cpos = @round(cats.at(hi));
        if (!band) {
            var d = if (horizontal) place(plot.x, cpos, plot.w, 0) else place(cpos, plot.y, 0, plot.h);
            d.look.border.sides = if (horizontal) .top else .left;
            _ = g.core.key(0xC2055);
            el.leafWith(.crosshair, "", &d);
        }
        for (shown.items, 0..) |si, sk| {
            if (kinds[sk] == .bar) continue;
            const v = drawn[sk][hi] orelse continue;
            const at = if (kinds[sk] == .area) if (stack_of[sk]) |k| stacks[k][hi].high else v else v;
            var dot_cmds: std.ArrayList(ui.PathCmd) = .empty;
            curve.circle(a, &dot_cmds, pt(horizontal, cats.at(hi), vs.at(at)), 4.5) catch @panic("OOM");
            const shape = a.create(ui.Shape) catch @panic("OOM");
            shape.* = .{ .cmds = dot_cmds.items, .fill = paints[si].shape(1), .stroke = .{ .width = 2, .paint = .{ .color = .surface } } };
            _ = g.core.key(0xC20D_0000 + @as(u64, si));
            _ = el.shapeLeaf(.crosshair_dot, shape, &whole);
        }
    }

    // ─── 提示框：类目和这一组的各系列 ───
    if (hover) |hi| if (m.tooltip orelse true) {
        const rows = a.alloc(frame.TipRow, shown.items.len) catch @panic("OOM");
        for (shown.items, rows) |si, *row| {
            const raw = valueAt(series[si], hi);
            var text: []const u8 = if (raw) |v| number.display(a, v, if (series[si].axis == .secondary) s_fmt else withUnit(fmt, m.unit)) else "—";
            if (percent) if (raw) |v| if (totals[hi] > 0) {
                text = g.core.fmt("{s}（{s}）", .{ text, number.display(a, v / totals[hi], .{ .percent = true, .decimals = 1 }) });
            };
            row.* = .{ .label = series[si].label, .paint = paints[si], .value = text };
        }
        const cpos = cats.at(hi);
        break :draw Tip{ .x = if (horizontal) pointer[0] else cpos, .y = if (horizontal) cpos else pointer[1], .width = width, .title = categories[hi], .rows = rows };
    };
    break :draw null;
    };
    el.close();
    // 提示框放在绘图区里、画布的后面（盖在图形上）
    if (tip) |t| f.tooltip(t.x, t.y, t.width, t.title, t.rows);
    if (zoomable) zoomBar(g, &f, all_categories, zoom_range, s);
    // 类目的位置换回全部数据里的
    if (result.hovered) |*i| i.* += offset;
    if (result.clicked) |*i| i.* += offset;
    return result;
}

const Tip = struct { x: f32, y: f32, width: f32, title: []const u8, rows: []const frame.TipRow };

/// 导出的数据（同对面图表的数据表）：表头是“类目”和各系列（有单位时“名字（单位）”），每行一个类目，值按系列的格式、不带单位，空值是“—”
fn dataCsv(g: *Gui, categories: []const []const u8, series: []const Series, m: Props) []const u8 {
    const a = g.core.arena();
    const header = a.alloc([]const u8, series.len + 1) catch @panic("OOM");
    header[0] = g.t(.chart_category);
    for (series, header[1..]) |sr, *h| {
        const unit = if (sr.axis == .secondary) m.secondary_unit else m.unit;
        h.* = if (unit) |u| g.core.fmt("{s}（{s}）", .{ sr.label, u }) else sr.label;
    }
    const rows = a.alloc([]const []const u8, categories.len) catch @panic("OOM");
    for (categories, rows, 0..) |c, *row, r| {
        const cells = a.alloc([]const u8, series.len + 1) catch @panic("OOM");
        cells[0] = c;
        for (series, cells[1..]) |sr, *cell| {
            var f = (if (sr.axis == .secondary) m.secondary_format else m.format) orelse number.Format{};
            f.unit = null;
            cell.* = if (valueAt(sr, r)) |v| number.display(a, v, f) else "—";
        }
        row.* = cells;
    }
    return kit.csv.write(a, header, rows) catch @panic("OOM");
}

/// 缩放的滑块（绘图区下面，同对面 zoomBar）：两端是类目、读屏念类目名；缩小过时旁边有“显示全部”；拖到整段时当作没缩放
fn zoomBar(g: *Gui, f: *frame.Frame, categories: []const []const u8, range: *?[2]u32, s: *State) void {
    f.footer();
    const last: u32 = @intCast(categories.len - 1);
    const cur: [2]u32 = if (range.*) |r| .{ @min(r[0], last), @min(@max(r[0], r[1]), last) } else .{ 0, last };
    s.zoom_slider = .{ @floatFromInt(cur[0]), @floatFromInt(cur[1]) };
    _ = g.core.key(0x2008);
    const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .md, .padding = .{ .x = .sm } } });
    defer row.end();
    const r = g.slider(g.t(.chart_zoom), &s.zoom_slider, .{ .min = 0, .max = @floatFromInt(last), .step = 1, .size = .sm, .value_texts = .{ categories[cur[0]], categories[cur[1]] }, .layout = .{ .grow = .on, .min_width = .none } });
    if (r.changed) {
        const lo: u32 = @intFromFloat(@round(s.zoom_slider[0]));
        const hi: u32 = @intFromFloat(@round(s.zoom_slider[1]));
        range.* = if (lo == 0 and hi == last) null else .{ lo, hi };
        g.core.wakeAt(g.input().time);
    }
    if (range.* != null and g.button(g.t(.chart_zoom_reset), .{ .variant = .link, .size = .sm }).clicked) range.* = null;
}

/// 单位直接接在数后面（同对面的 suffix：“438.4万元”）
fn withUnit(fmt: number.Format, unit: ?[]const u8) number.Format {
    var f = fmt;
    if (unit) |u| f.unit = u;
    return f;
}

fn valueAt(sr: Series, r: usize) ?f64 {
    if (r >= sr.values.len) return null;
    const v = sr.values[r] orelse return null;
    return if (std.math.isFinite(v)) v else null;
}

/// 区间的矩形（按比例铺满）
const unit_rect = [_]ui.PathCmd{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 1, 0 } }, .{ .line = .{ 1, 1 } }, .{ .line = .{ 0, 1 } }, .close };

/// 类目轴：有柱（band）时每个类目一格、画在格子中间；只有线和面积时首尾贴着两端（只有一个类目时在中间）
const Categories = struct {
    start: f32,
    end: f32,
    n: usize,
    band: bool,

    fn step(c: Categories) f32 {
        const len = c.end - c.start;
        if (c.band) return len / @as(f32, @floatFromInt(@max(c.n, 1)));
        return if (c.n > 1) len / @as(f32, @floatFromInt(c.n - 1)) else len;
    }

    fn at(c: Categories, i: usize) f32 {
        const k: f32 = @floatFromInt(i);
        if (c.band) return c.start + c.step() * (k + 0.5);
        return if (c.n > 1) c.start + c.step() * k else (c.start + c.end) / 2;
    }
};

/// 一摩里最外面的一段（正或负那一边）：只看柱
fn outermost(drawn: []const []const ?f64, kinds: []const Kind, r: usize, negative: bool) ?usize {
    var k = drawn.len;
    while (k > 0) {
        k -= 1;
        if (kinds[k] != .bar) continue;
        if (drawn[k][r]) |v| if (v != 0 and (v < 0) == negative) return k;
    }
    return null;
}

/// 加载中：一排高低不一的骨架柱
fn skeleton(g: *Gui) void {
    _ = g.core.key(0x5E1E);
    const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .end, .justify = .around, .gap = .md, .width = .fill, .height = .fill }, .a11y = .{ .hidden = .on } });
    defer row.end();
    for (skeleton_heights, 0..) |h, k| {
        _ = g.core.key(0x5E10 + @as(u64, k));
        g.skeleton(.{ .layout = .{ .grow = .on }, .look = .{ .radius = .{ .all = .sm } }, .raw = .{ .height_pct = h, .grow = 1, .width_px = 1 } });
    }
}

/// 直方图：一组数分成等宽的几档，每档一根柱子，高度是落在这一档里的个数（同对面 HistogramChart：它就是一张柱状图）。
/// 档数默认按 Sturges 规则；bins 改档数、bin_width 直接给档宽；类目是“下界–上界”，两端按 range_format 写
pub const HistogramOptions = struct {
    bins: ?usize = null,
    bin_width: ?f64 = null,
    range_format: number.Format = .{ .decimals = 0 },
    /// 柱子的名字（提示框里写的），默认“个数”
    label: ?[]const u8 = null,
    color: ?ui.Color = null,
};

pub fn histogramChart(g: *Gui, label: []const u8, values: []const f64, h: HistogramOptions, o: Props) Result {
    const a = g.core.arena();
    const bins = scale.histogramBins(a, values, h.bins, h.bin_width) catch @panic("OOM");
    const cats = a.alloc([]const u8, bins.len) catch @panic("OOM");
    const counts = a.alloc(?f64, bins.len) catch @panic("OOM");
    for (bins, cats, counts) |b, *c, *v| {
        c.* = g.core.fmt("{s}–{s}", .{ number.display(a, b.from, h.range_format), number.display(a, b.to, h.range_format) });
        v.* = @floatFromInt(b.count);
    }
    var p = o;
    if (p.legend == null) p.legend = false;
    return xyChart(g, label, cats, &.{.{ .label = h.label orelse g.t(.chart_count), .values = counts, .color = h.color }}, p);
}

/// 散点图的数据：每一行一个名字、一个横坐标；系列的 values 是各行的纵坐标（null 时这一行在这个系列上不画点）
pub const Scatter = struct {
    /// 各行的名字（提示框标题、读屏）
    names: []const []const u8,
    /// 各行的横坐标
    xs: []const ?f64,
    /// 横轴的名字：显示在横轴下方，提示框里也用
    x_label: ?[]const u8 = null,
    x_format: number.Format = .{},
    /// 气泡图：各行的大小（直径在 6～32px 之间，面积按它缩放）
    sizes: ?[]const f64 = null,
    /// 点的直径（逻辑像素）
    point_size: f32 = 9,
};

/// 气泡的直径范围（同对面 BUBBLE_RANGE）
const bubble_range = [2]f32{ 6, 32 };
/// 离指针多远以内算悬停在点上（同对面 POINT_REACH）
const point_reach: f32 = 24;

/// 散点图：横轴、纵轴都是数值，每一行在每个系列上画一个点；sizes 给了时点的大小随它变（气泡图）。对照 vue-tsx-pro charts/ScatterChart.tsx。
/// 同对面：纵轴不强制从 0 起（按数据取）；绘图区四周留半个最大气泡的边（18px，下方 8px）；点描一圈表面色、填充 85%，
/// 悬停离指针最近的点（24px 以内），那一行的点描粗、实色，提示框列出这一行的名称、横轴的值与各系列的值。
/// 图例、单位、加载与空状态、目标线、value_min / max 同其他图表。
pub fn scatterChart(g: *Gui, label: []const u8, series: []const Series, data: Scatter, o: Props) Result {
    const m = g.resolve(@This(), o);
    const a = g.core.arena();
    var result: Result = .{};
    const height = m.height_px orelse 240;
    const s = g.state(State, g.core.scopeId(std.hash.Wyhash.hash(0x5CA7, label)), .{});
    const hidden = m.hidden orelse &s.hidden;
    const paints = a.alloc(frame.Paint, series.len) catch @panic("OOM");
    const legend = a.alloc(frame.LegendItem, series.len) catch @panic("OOM");
    for (series, paints, legend, 0..) |sr, *p, *l, i| {
        p.* = frame.Paint.resolve(sr.color, sr.color_rgba, i);
        l.* = .{ .label = sr.label, .paint = p.* };
    }
    const n = data.names.len;
    const f = frame.open(g, label, .{
        .unit = m.unit,
        .legend = if (m.legend orelse (series.len > 1)) legend else &.{},
        .hidden = hidden,
        .height_px = height,
        .loading = m.loading orelse false,
        .empty = n == 0,
        .empty_text = m.empty_text,
    }, .{});
    defer f.end();
    if (f.state == .loading) {
        skeleton(g);
        return result;
    }
    if (f.state != .plot) return result;

    _ = g.core.key(0x5CA7);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    const tip: ?Tip = draw: {
    const px = g.core.media.scale;
    const rect = g.core.lastRect(el.id()) orelse {
        g.core.wakeAt(g.input().time);
        break :draw null;
    };
    const width = rect[2] / px;
    var shown: std.ArrayList(usize) = .empty;
    for (series, 0..) |_, i| if (hidden.* & bit(i) == 0) shown.append(a, i) catch @panic("OOM");
    const xOf = struct {
        fn get(d: Scatter, r: usize) ?f64 {
            if (r >= d.xs.len) return null;
            const v = d.xs[r] orelse return null;
            return if (std.math.isFinite(v)) v else null;
        }
    }.get;

    // ─── 两条数值轴：纵轴按数据取（不从 0 起），横轴按横坐标取，都扩到好看的刻度 ───
    var low: f64 = std.math.inf(f64);
    var high: f64 = -std.math.inf(f64);
    for (shown.items) |i| for (0..n) |r| if (valueAt(series[i], r)) |v| {
        low = @min(low, v);
        high = @max(high, v);
    };
    for (m.targets orelse &.{}) |t| {
        low = @min(low, t.value);
        high = @max(high, t.value);
    }
    if (low > high) {
        low = 0;
        high = 1;
    }
    if (low == high) {
        low -= 1;
        high += 1;
    }
    const count = scale.tickCount(height, false);
    const nice = scale.niceDomain(.{ m.value_min orelse low, m.value_max orelse high }, count);
    const domain: [2]f64 = .{ m.value_min orelse nice[0], m.value_max orelse nice[1] };
    const ticks = scale.linearTicks(a, domain[0], domain[1], count) catch @panic("OOM");
    var x_low: f64 = std.math.inf(f64);
    var x_high: f64 = -std.math.inf(f64);
    for (0..n) |r| if (xOf(data, r)) |x| {
        x_low = @min(x_low, x);
        x_high = @max(x_high, x);
    };
    if (x_low > x_high) {
        x_low = 0;
        x_high = 1;
    }
    const x_count = scale.tickCount(width, true);
    const x_domain = scale.niceDomain(.{ x_low, x_high }, x_count);
    const x_ticks = scale.linearTicks(a, x_domain[0], x_domain[1], x_count) catch @panic("OOM");
    const fmt = m.format orelse number.Format{};
    var tick_fmt = fmt;
    tick_fmt.unit = null;
    var x_fmt = data.x_format;
    x_fmt.unit = null;
    const value_labels = a.alloc([]const u8, ticks.len) catch @panic("OOM");
    for (ticks, value_labels) |t, *l| l.* = number.display(a, t, tick_fmt);
    const x_labels = a.alloc([]const u8, x_ticks.len) catch @panic("OOM");
    for (x_ticks, x_labels) |t, *l| l.* = number.display(a, t, x_fmt);

    // ─── 边距与绘图区：四周留半个最大气泡的边，横轴两端的文字不伸出去 ───
    const tp = frame.text_px;
    var widest_value: f32 = 0;
    for (value_labels) |l| widest_value = @max(widest_value, frame.textWidth(l, tp));
    const pad = [4]f32{ 18, 18, 8, 18 };
    var margin = [4]f32{ 8, 8, tp + tick_gap + 2 + (if (data.x_label != null) tp + 8 else 0), widest_value + tick_gap };
    if (x_labels.len > 0) {
        margin[3] = @max(margin[3], frame.textWidth(x_labels[0], tp) / 2 - pad[3]);
        margin[1] = @max(margin[1], frame.textWidth(x_labels[x_labels.len - 1], tp) / 2 - pad[1]);
    }
    const plot = .{ .x = margin[3], .y = margin[0], .w = @max(0, width - margin[3] - margin[1]), .h = @max(0, height - margin[0] - margin[2]) };
    const Lin = struct {
        d: [2]f64,
        r: [2]f32,
        fn at(sc: @This(), v: f64) f32 {
            const span = sc.d[1] - sc.d[0];
            if (span == 0) return (sc.r[0] + sc.r[1]) / 2;
            return sc.r[0] + @as(f32, @floatCast((v - sc.d[0]) / span)) * (sc.r[1] - sc.r[0]);
        }
    };
    const xs: Lin = .{ .d = x_domain, .r = .{ plot.x + pad[3], plot.x + plot.w - pad[1] } };
    const vs: Lin = .{ .d = domain, .r = .{ plot.y + plot.h - pad[2], plot.y + pad[0] } };

    // 点的半径：固定直径，或按 sizes 让面积成比例
    var size_lo: f64 = std.math.inf(f64);
    var size_hi: f64 = -std.math.inf(f64);
    if (data.sizes) |sz| for (sz) |v| {
        size_lo = @min(size_lo, v);
        size_hi = @max(size_hi, v);
    };
    const radius = struct {
        fn get(d: Scatter, r: usize, lo: f64, hi: f64) f32 {
            const sz = d.sizes orelse return d.point_size / 2;
            const v = if (r < sz.len) sz[r] else 0;
            const ratio: f32 = if (hi == lo) 1 else @floatCast(@sqrt(@max(0, (v - lo) / (hi - lo))));
            return (bubble_range[0] + ratio * (bubble_range[1] - bubble_range[0])) / 2;
        }
    }.get;

    // ─── 悬停：离指针最近的点（24px 以内） ───
    const in = g.input();
    var hover: ?usize = null;
    var hover_at: [2]f32 = .{ 0, 0 };
    if (in.hovered == el.id()) {
        const p: [2]f32 = .{ (in.pointer[0] - rect[0]) / px, (in.pointer[1] - rect[1]) / px };
        if (p[0] >= plot.x - 4 and p[0] <= plot.x + plot.w + 4 and p[1] >= plot.y - 4 and p[1] <= plot.y + plot.h + 4) {
            var best = point_reach;
            for (0..n) |r| {
                const x = xOf(data, r) orelse continue;
                for (shown.items) |i| {
                    const v = valueAt(series[i], r) orelse continue;
                    const q: [2]f32 = .{ xs.at(x), vs.at(v) };
                    const d = std.math.hypot(q[0] - p[0], q[1] - p[1]);
                    if (d < best) {
                        best = d;
                        hover = r;
                        hover_at = q;
                    }
                }
            }
        }
    }
    result.hovered = hover;
    if (in.clicked != 0 and in.clicked == el.id()) result.clicked = hover;

    // ─── 刻度：纵轴的网格线和文字、横轴的文字、横轴的名字 ───
    for (ticks, value_labels, 0..) |t, l, k| {
        const p = @round(vs.at(t));
        _ = g.core.key(0x9D1D_0000 + @as(u64, k));
        if (m.grid orelse true) el.leafWith(.grid, "", &place(plot.x, p, plot.w, 1));
        _ = g.core.key(0x71C0_0000 + @as(u64, k));
        var d = place(0, p, plot.x - tick_gap, 0);
        d.raw.height_px = null;
        d.raw.translate_pct = .{ 0, -50 };
        d.text.@"align" = .end;
        el.leafWith(.tick, l, &d);
    }
    for (x_ticks, x_labels, 0..) |t, l, k| {
        // 连续的横轴也有竖的网格线（同对面）
        _ = g.core.key(0x9D1E_0000 + @as(u64, k));
        if (m.grid orelse true) el.leafWith(.grid, "", &place(@round(xs.at(t)), plot.y, 1, plot.h));
        _ = g.core.key(0x7C1C_0000 + @as(u64, k));
        var d = place(xs.at(t), plot.y + plot.h + tick_gap, 0, 0);
        d.raw.width_px = null;
        d.raw.height_px = null;
        d.raw.translate_pct = .{ -50, 0 };
        el.leafWith(.tick, l, &d);
    }
    if (data.x_label) |xl| {
        var d = place(plot.x + plot.w / 2, height - 2, 0, 0);
        d.raw.width_px = null;
        d.raw.height_px = null;
        d.raw.translate_pct = .{ -50, -100 };
        _ = g.core.key(0xA715_717E);
        el.leafWith(.axis_title, xl, &d);
    }
    for (m.targets orelse &.{}, 0..) |t, k| {
        const at = @round(vs.at(t.value));
        _ = g.core.key(0x7A2_0000 + @as(u64, k));
        var line = place(plot.x, at, plot.w, 0);
        line.look.border = .{ .color = t.color, .sides = .top };
        el.leafWith(.target_line, "", &line);
    }

    // ─── 点：一个系列一个路径节点（描一圈表面色、填充 85%）；悬停的那一行另画一层（实色、描边 2.5） ───
    const whole = place(0, 0, width, height);
    for (shown.items) |i| {
        var cmds: std.ArrayList(ui.PathCmd) = .empty;
        var active: std.ArrayList(ui.PathCmd) = .empty;
        var words: std.ArrayList(u8) = .empty;
        words.appendSlice(a, series[i].label) catch @panic("OOM");
        var first = true;
        for (0..n) |r| {
            const x = xOf(data, r) orelse continue;
            const v = valueAt(series[i], r) orelse continue;
            const c: curve.Point = .{ xs.at(x), vs.at(v) };
            const rad = radius(data, r, size_lo, size_hi);
            curve.circle(a, &cmds, c, rad) catch @panic("OOM");
            if (hover == r) curve.circle(a, &active, c, rad) catch @panic("OOM");
            words.appendSlice(a, if (first) "：" else "，") catch @panic("OOM");
            first = false;
            words.appendSlice(a, g.core.fmt("{s} {s}, {s}", .{ if (r < data.names.len) data.names[r] else "", number.display(a, x, data.x_format), number.display(a, v, withUnit(fmt, m.unit)) })) catch @panic("OOM");
        }
        if (cmds.items.len == 0) continue;
        const surface: ui.Shape.Paint = .{ .color = .surface };
        const shape = a.create(ui.Shape) catch @panic("OOM");
        shape.* = .{ .cmds = cmds.items, .fill = paints[i].shape(0.85), .stroke = .{ .width = 1, .paint = surface } };
        var d = whole;
        d.a11y.label = words.items;
        _ = g.core.key(0x5C0_0000 + @as(u64, i));
        _ = el.shapeLeaf(.point, shape, &d);
        if (active.items.len > 0) {
            const hot = a.create(ui.Shape) catch @panic("OOM");
            hot.* = .{ .cmds = active.items, .fill = paints[i].shape(1), .stroke = .{ .width = 2.5, .paint = surface } };
            var hd = whole;
            hd.a11y.hidden = .on;
            _ = g.core.key(0x5C1_0000 + @as(u64, i));
            _ = el.shapeLeaf(.point, hot, &hd);
        }
    }

    // ─── 提示框：这一行的名称、横轴的值、各系列的值 ───
    if (hover) |hi| if (m.tooltip orelse true) {
        const rows = a.alloc(frame.TipRow, shown.items.len + 1) catch @panic("OOM");
        rows[0] = .{ .label = data.x_label orelse "x", .paint = null, .value = number.display(a, xOf(data, hi).?, data.x_format) };
        for (shown.items, rows[1..]) |i, *row| {
            const v = valueAt(series[i], hi);
            row.* = .{ .label = series[i].label, .paint = paints[i], .value = if (v) |x| number.display(a, x, withUnit(fmt, m.unit)) else "—" };
        }
        break :draw Tip{ .x = hover_at[0], .y = hover_at[1], .width = width, .title = if (hi < data.names.len) data.names[hi] else "", .rows = rows };
    };
    break :draw null;
    };
    el.close();
    if (tip) |t| f.tooltip(t.x, t.y, t.width, t.title, t.rows);
    return result;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const projects = [_][]const u8{ "项目 01", "项目 02", "项目 03", "项目 04", "项目 05", "项目 06" };
const planned = [_]?f64{ 272, 280, 246, 252, 157.5, 160 };
const actual = [_]?f64{ 438.4, 438.4, 257.4, 214.56, 210, 211 };

const TestData = struct {
    o: Props = .{ .unit = "万元" },
    last: Result = .{},
    fn build(g: *Gui, d: *@This()) void {
        d.last = g.barChart("各项目销售额", &projects, &.{ .{ .label = "预期销售", .values = &planned }, .{ .label = "实际销售", .values = &actual } }, d.o);
    }
};

test "柱状图：导出菜单请宿主存 CSV（类目、带单位的系列名、不带单位的值）和绘图区的截图" {
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .o = .{ .unit = "万元", .exportable = true } };
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    try h.click(.{ .component = "button", .part = "root", .text = "导出" });
    try h.click(.{ .component = "menu", .part = "item", .text = "导出数据（CSV）" });
    const reqs = g.core.saveRequests();
    try testing.expectEqual(@as(usize, 1), reqs.len);
    try testing.expectEqualStrings("各项目销售额", reqs[0].stem);
    try testing.expectEqualStrings("csv", reqs[0].extension);
    try testing.expect(std.mem.startsWith(u8, reqs[0].content.bytes, "\u{FEFF}类目,预期销售（万元）,实际销售（万元）\r\n项目 01,272,438.4\r\n"));
    try h.click(.{ .component = "button", .part = "root", .text = "导出" });
    try h.click(.{ .component = "menu", .part = "item", .text = "导出图片（PNG）" });
    const shot = g.core.saveRequests();
    try testing.expectEqual(@as(usize, 1), shot.len);
    try testing.expectEqualStrings("png", shot[0].extension);
    try testing.expectEqual((try h.get(.{ .component = "xy_chart", .part = "root" })).id(), shot[0].content.capture.node);
}

test "折线图：缩放只画选中的一段类目（标注跟着平移、悬停的位置是全部数据里的），滑块念类目名，“显示全部”恢复" {
    const Z = struct {
        range: ?[2]u32 = .{ 3, 5 },
        last: Result = .{},
        const cats = [_][]const u8{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月" };
        const counts = [_]?f64{ 10, 12, 14, 16, 18, 20, 22, 24 };
        fn build(g: *Gui, d: *@This()) void {
            d.last = g.lineChart("订单", &cats, &.{.{ .label = "订单", .values = &counts }}, .{ .zoom = true, .zoom_range = &d.range, .annotations = &.{ .{ .at = 4, .label = "调价" }, .{ .at = 0, .label = "开业" } } });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Z = .{};
    var h = ui.Harness(Gui, *Z).init(&g, &d, Z.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    // 只有 4～6 月三个类目；5 月的标注还在，1 月的不在范围里
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "4月" });
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "6月" });
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "xy_chart", .part = "tick", .text = "7月" }));
    _ = try h.get(.{ .component = "xy_chart", .part = "annotation_label", .text = "调价" });
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "xy_chart", .part = "annotation_label", .text = "开业" }));
    // 滑块两端念类目名
    const thumbs = try h.all(.{ .component = "slider", .part = "thumb" });
    try testing.expectEqualStrings("4月", thumbs[0].node.props.a11y.value_text.?);
    try testing.expectEqualStrings("6月", thumbs[1].node.props.a11y.value_text.?);
    // 悬停最右边的类目：结果是全部数据里的第 5 个
    const tick6 = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "6月" });
    const root = try h.get(.{ .component = "xy_chart", .part = "root" });
    h.pointer.x, h.pointer.y = .{ tick6.center()[0], root.box.y + 60 };
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(?usize, 5), d.last.hovered);
    // “显示全部”：区间清空，八个月都在，按钮不再显示
    try h.click(.{ .component = "button", .part = "root", .text = "显示全部" });
    for (0..2) |_| try h.frame();
    try testing.expect(d.range == null);
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "8月" });
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "button", .part = "root", .text = "显示全部" }));
    // 键盘：聚焦低端的滑块按 →，区间变成 [1, 7]
    try h.click(.{ .component = "slider", .part = "thumb", .nth = 0 });
    try h.press(.right);
    try h.frame();
    try testing.expectEqual([2]u32{ 1, 7 }, d.range.?);
}

test "柱状图：区间浅色带盖住两端的类目、数值轴的区间扩大范围；事件是类目上的虚竖线；圈出的值在柱顶、文字在上方" {
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .o = .{
        .bands = &.{ .{ .from = 1, .to = 2, .label = "试运行" }, .{ .axis = .value, .from = 500, .to = 600, .label = "目标区间" } },
        .annotations = &.{ .{ .at = 3, .label = "换供应商" }, .{ .at = 0, .series = 1, .label = "最高" } },
    } };
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    try h.advance(0.35); // 柱长完（进场 300 ms）
    // 数值轴包含 600（本来到 500）
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "600" });
    const bands = try h.all(.{ .component = "xy_chart", .part = "band" });
    try testing.expectEqual(@as(usize, 2), bands.len);
    // 类目 1～2 的带从项目 02 的格子左边到项目 03 的格子右边：两格宽，盖住这两个类目的柱
    const bars = try h.all(.{ .component = "xy_chart", .part = "bar" });
    try testing.expect(bands[0].box.x < bars[2].box.x and bands[0].box.x + bands[0].box.w > bars[5].box.x + bars[5].box.w);
    _ = try h.get(.{ .component = "xy_chart", .part = "annotation_label", .text = "试运行" });
    // 事件竖线在项目 04 的中间
    const ev = try h.get(.{ .component = "xy_chart", .part = "event_line" });
    try testing.expectApproxEqAbs((bars[6].box.x + bars[7].box.x + bars[7].box.w) / 2, ev.box.x + ev.box.w / 2, 1.5);
    // 圈出实际销售在项目 01 的值：圈心在这一类目的中间、柱顶的高度，文字在圈上方
    const mark = try h.get(.{ .component = "xy_chart", .part = "mark" });
    try testing.expectApproxEqAbs(bars[1].box.y, mark.box.y + mark.box.h / 2, 1);
    const top = try h.get(.{ .component = "xy_chart", .part = "annotation_label", .text = "最高" });
    try testing.expect(top.box.y + top.box.h <= mark.box.y + 6);
}

test "柱状图：数值轴从 0 起、扩到好看的刻度，分组的柱并排、高度按数值；悬停类目出浅底和提示框；点图例隐藏系列" {
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{};
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    try h.advance(0.35); // 柱长完（进场 300 ms）
    // 进场：刚出现时柱从底边长起（重新开一个图表看前几帧）
    {
        var g2 = kit.testGui();
        defer g2.deinit();
        var d2: TestData = .{};
        var h2 = ui.Harness(Gui, *TestData).init(&g2, &d2, TestData.build, .{ .width = 640, .height = 400 });
        try h2.frame();
        try h2.frame();
        try h2.advance(0.1);
        const early = (try h2.all(.{ .component = "xy_chart", .part = "bar" }))[1];
        const final = (try h.all(.{ .component = "xy_chart", .part = "bar" }))[1];
        try testing.expect(early.box.h > 0 and early.box.h < final.box.h);
        try testing.expectApproxEqAbs(final.box.y + final.box.h, early.box.y + early.box.h, 0.6);
    }
    // 刻度 0、100、…、500（高 240 → 约 5 格）
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "500" });
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "项目 06" });
    const bars = try h.all(.{ .component = "xy_chart", .part = "bar" });
    try testing.expectEqual(@as(usize, 12), bars.len);
    // 项目 01：预期 272、实际 438.4，同一底边、高度之比同数值之比，并排留一成柱宽
    try testing.expectApproxEqAbs(bars[0].box.y + bars[0].box.h, bars[1].box.y + bars[1].box.h, 0.6);
    try testing.expectApproxEqAbs(@as(f32, 438.4 / 272.0), bars[1].box.h / bars[0].box.h, 0.02);
    try testing.expectApproxEqAbs(bars[0].box.w * 1.1, bars[1].box.x - bars[0].box.x, 0.6);
    try testing.expectEqualStrings("项目 01 实际销售 438.4万元", bars[1].node.props.a11y.label.?);
    try testing.expectEqual(ui.Color.chart2, bars[1].node.props.look.background);
    // 悬停项目 03
    h.pointer.x, h.pointer.y = .{ bars[4].box.x + 2, bars[4].box.y + bars[4].box.h - 5 };
    const bar2_x = bars[2].box.x; // h.all 的结果在帧 arena 里，过了几帧就不能再读
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(?usize, 2), d.last.hovered);
    _ = try h.get(.{ .component = "xy_chart", .part = "hover_band" });
    _ = try h.get(.{ .component = "chart", .part = "tooltip_title", .text = "项目 03" });
    _ = try h.get(.{ .component = "chart", .part = "tooltip_value", .text = "257.4万元" });
    // 换到项目 02：提示框从原来的位置滑过去（120 ms）
    const tip0 = (try h.get(.{ .component = "chart", .part = "tooltip" })).box.x;
    h.pointer.x = bar2_x + 2;
    try h.frame();
    try h.advance(0.04);
    const tip1 = (try h.get(.{ .component = "chart", .part = "tooltip" })).box.x;
    try h.advance(0.2);
    const tip2 = (try h.get(.{ .component = "chart", .part = "tooltip" })).box.x;
    try testing.expect(tip2 < tip1 and tip1 < tip0);
    _ = try h.get(.{ .component = "chart", .part = "tooltip_title", .text = "项目 02" });
    // 移出绘图区：提示框保留上一次的内容淡出，120 ms 后没有
    h.pointer.x, h.pointer.y = .{ 630, 395 };
    try h.frame();
    try h.advance(0.06);
    const fading = try h.get(.{ .component = "chart", .part = "tooltip" });
    try testing.expect(fading.node.props.raw.opacity.? > 0 and fading.node.props.raw.opacity.? < 1);
    _ = try h.get(.{ .component = "chart", .part = "tooltip_title", .text = "项目 02" });
    try h.advance(0.1);
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "chart", .part = "tooltip" }));
    // 点图例“预期销售”：只剩 6 根
    try h.click(.{ .component = "chart", .part = "legend_item", .text = "预期销售" });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 6), h.count(.{ .component = "xy_chart", .part = "bar" }));
}

test "柱状图：堆叠只给最外一段圆角、百分比堆叠的轴是 0～100%；横向的条从左往右；目标线纳入范围；空状态和直方图" {
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .o = .{ .unit = "万元", .stacked = .stacked } };
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    try h.advance(0.35); // 柱长完（进场 300 ms）
    const bars = try h.all(.{ .component = "xy_chart", .part = "bar" });
    // 同一类目叠成一根：第二段在第一段上面、同宽；只有上面一段有圆角
    try testing.expectApproxEqAbs(bars[0].box.y, bars[1].box.y + bars[1].box.h, 0.6);
    try testing.expectEqual(bars[0].box.x, bars[1].box.x);
    try testing.expectEqual(ui.Radius.unset, bars[0].node.props.look.radius.top);
    try testing.expectEqual(ui.Radius.sm, bars[1].node.props.look.radius.top);
    d.o.stacked = .percent;
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "100%" });
    // 横向 + 目标线 600：轴到 600
    d.o = .{ .orientation = .horizontal, .targets = &.{.{ .value = 600, .label = "年度指标" }} };
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "600" });
    _ = try h.get(.{ .component = "xy_chart", .part = "target_label", .text = "年度指标 600" });
    const hb = try h.all(.{ .component = "xy_chart", .part = "bar" });
    try testing.expect(hb[0].box.w > hb[0].box.h);
}

const months = [_][]const u8{ "一月", "二月", "三月", "四月", "五月" };
const visits = [_]?f64{ 120, 200, null, 180, 260 };
const orders = [_]?f64{ 80, 90, 100, 120, 110 };

const ChartData = struct {
    which: enum { line, area, combo } = .line,
    o: Props = .{},
    fn build(g: *Gui, d: *@This()) void {
        const s = [_]Series{ .{ .label = "访问量", .values = &visits }, .{ .label = "订单", .values = &orders, .kind = if (d.which == .combo) .line else null, .axis = if (d.which == .combo) .secondary else .primary } };
        _ = switch (d.which) {
            .line => g.lineChart("趋势", &months, &s, d.o),
            .area => g.areaChart("趋势", &months, &s, d.o),
            .combo => g.comboChart("趋势", &months, &s, d.o),
        };
    }
};

/// 路径里 move 的个数（几段）和第一个点
fn pathInfo(s: *const ui.Shape) struct { moves: usize, first: [2]f32 } {
    var moves: usize = 0;
    for (s.cmds) |c| moves += @intFromBool(c == .move);
    return .{ .moves = moves, .first = s.cmds[0].move };
}

test "折线图：首尾类目贴着两端（留 12px）、空值处断开；线从头描到尾；悬停出虚线十字线和各线的圆点、没有浅底；读屏念系列的值" {
    var g = kit.testGui();
    defer g.deinit();
    var d: ChartData = .{ .o = .{ .dots = .hollow } };
    var h = ui.Harness(Gui, *ChartData).init(&g, &d, ChartData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    const lines = try h.all(.{ .component = "xy_chart", .part = "line" });
    try testing.expectEqual(@as(usize, 2), lines.len);
    // 访问量三月是空值：两段；订单一段
    try testing.expectEqual(@as(usize, 2), pathInfo(lines[0].node.shape.?).moves);
    try testing.expectEqual(@as(usize, 1), pathInfo(lines[1].node.shape.?).moves);
    try testing.expect(lines[0].node.shape.?.stroke.?.progress < 1);
    try testing.expectEqualStrings("访问量：一月 120，二月 200，四月 180，五月 260", lines[0].node.props.a11y.label.?);
    // 第一个点在绘图区左沿右边 12px：竖的网格线从绘图区左沿起
    const grid = (try h.all(.{ .component = "xy_chart", .part = "grid" }))[0];
    const canvas = try h.get(.{ .component = "xy_chart", .part = "root" });
    try testing.expectApproxEqAbs(grid.box.x - canvas.box.x + 12, pathInfo(lines[1].node.shape.?).first[0], 0.5);
    // 空心的数据点：表面色填充、系列色描边
    const dots = try h.all(.{ .component = "xy_chart", .part = "dot" });
    try testing.expectEqual(@as(usize, 2), dots.len);
    try testing.expectEqual(ui.Color.surface, dots[0].node.shape.?.fill.?.color);
    // 0.5 秒后描完
    try h.advance(0.6);
    try h.frame();
    try testing.expectEqual(@as(f32, 1), (try h.all(.{ .component = "xy_chart", .part = "line" }))[0].node.shape.?.stroke.?.progress);
    // 悬停二月
    const x2 = canvas.box.x + pathInfo(lines[1].node.shape.?).first[0] + (grid.box.w - 24) / 4;
    h.pointer.x, h.pointer.y = .{ x2 + 3, canvas.box.y + 100 };
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "xy_chart", .part = "crosshair" });
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "xy_chart", .part = "crosshair_dot" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "xy_chart", .part = "hover_band" }));
    _ = try h.get(.{ .component = "chart", .part = "tooltip_title", .text = "二月" });
}

test "面积图：重叠时半透明、下沿是 0；堆叠时第二层的上沿是两者之和、空值不断开；百分比堆叠的轴是 0～100%" {
    var g = kit.testGui();
    defer g.deinit();
    var d: ChartData = .{ .which = .area };
    var h = ui.Harness(Gui, *ChartData).init(&g, &d, ChartData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    try h.advance(0.6);
    try h.frame();
    var areas = try h.all(.{ .component = "xy_chart", .part = "area" });
    try testing.expectEqual(@as(usize, 2), areas.len);
    try testing.expectEqual(@as(f32, 0.25), areas[0].node.shape.?.fill.?.opacity);
    try testing.expectEqual(@as(usize, 2), pathInfo(areas[0].node.shape.?).moves);
    // 上沿的线不单独念（面积念）
    try testing.expectEqual(ui.Switch.on, (try h.all(.{ .component = "xy_chart", .part = "line" }))[0].node.props.a11y.hidden);
    d.o = .{ .stacked = .stacked };
    for (0..2) |_| try h.frame();
    areas = try h.all(.{ .component = "xy_chart", .part = "area" });
    try testing.expectEqual(@as(f32, 0.8), areas[0].node.shape.?.fill.?.opacity);
    try testing.expectEqual(@as(usize, 1), pathInfo(areas[0].node.shape.?).moves);
    // 一月：120 + 80 = 200，数值轴扩到 500；第二层的第一个点比第一层高 80 的距离
    const p0 = pathInfo(areas[0].node.shape.?).first;
    const p1 = pathInfo(areas[1].node.shape.?).first;
    const zero = (try h.get(.{ .component = "xy_chart", .part = "tick", .text = "0" }));
    const canvas = try h.get(.{ .component = "xy_chart", .part = "root" });
    const base = zero.box.y + zero.box.h / 2 - canvas.box.y;
    try testing.expectApproxEqAbs((base - p0[1]) * 200.0 / 120.0, base - p1[1], 1);
    d.o = .{ .stacked = .percent };
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "100%" });
}

test "组合图：柱在格子里、线连在各格中间并带实心点；第二数值轴的刻度在右侧、和主轴对齐；悬停铺浅底、只给线画圆点" {
    var g = kit.testGui();
    defer g.deinit();
    var d: ChartData = .{ .which = .combo, .o = .{ .unit = "次", .secondary_unit = "单" } };
    var h = ui.Harness(Gui, *ChartData).init(&g, &d, ChartData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    const bars = try h.all(.{ .component = "xy_chart", .part = "bar" });
    try testing.expectEqual(@as(usize, 4), bars.len);
    const line = try h.get(.{ .component = "xy_chart", .part = "line" });
    const canvas = try h.get(.{ .component = "xy_chart", .part = "root" });
    // 线的第一个点在第一根柱的中间（只有一个柱系列：柱居中在格子里）
    try testing.expectApproxEqAbs(bars[0].box.x + bars[0].box.w / 2 - canvas.box.x, pathInfo(line.node.shape.?).first[0], 0.5);
    const dot = try h.get(.{ .component = "xy_chart", .part = "dot" });
    try testing.expectEqual(ui.Color.surface, dot.node.shape.?.stroke.?.paint.color);
    // 主轴 0～300（每格 50，6 格），第二轴同样 6 格：0～120（每格 20）；第二轴的 120 和主轴的 300 同高、在绘图区右边
    const grid = (try h.all(.{ .component = "xy_chart", .part = "grid" }))[0];
    const top_left = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "300" });
    const top_right = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "120" });
    try testing.expectApproxEqAbs(top_left.box.y, top_right.box.y, 0.5);
    try testing.expect(top_right.box.x >= grid.box.x + grid.box.w);
    _ = try h.get(.{ .component = "chart", .part = "unit_end", .text = "单" });
    h.pointer.x, h.pointer.y = .{ bars[1].box.x + 2, bars[1].box.y + bars[1].box.h - 5 };
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "xy_chart", .part = "hover_band" });
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "xy_chart", .part = "crosshair_dot" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "xy_chart", .part = "crosshair" }));
}

test "组合图横向：第二数值轴的刻度在绘图区上方、和下方的主轴刻度落在同一条网格线上" {
    var g = kit.testGui();
    defer g.deinit();
    var d: ChartData = .{ .which = .combo, .o = .{ .unit = "次", .secondary_unit = "单", .orientation = .horizontal } };
    var h = ui.Harness(Gui, *ChartData).init(&g, &d, ChartData.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    const grids = try h.all(.{ .component = "xy_chart", .part = "grid" });
    const top_grid = grids[grids.len - 1];
    const primary = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "300" });
    const second = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "120" });
    // 主轴的 300 在下方、第二轴的 120 在上方，都居中在最右一条网格线上
    try testing.expectApproxEqAbs(primary.box.x + primary.box.w / 2, second.box.x + second.box.w / 2, 0.5);
    try testing.expect(second.box.y + second.box.h <= top_grid.box.y + 0.5);
    try testing.expect(primary.box.y >= top_grid.box.y + top_grid.box.h - 0.5);
}

test "散点图：纵轴按数据取不从 0 起、横轴是数值带名字；气泡按大小缩放；悬停最近的点出提示框和描粗的一层" {
    const D = struct {
        last: Result = .{},
        fn build(g: *Gui, d: *@This()) void {
            const names = [_][]const u8{ "北京", "成都", "苏州" };
            d.last = g.scatterChart("人均 GDP 与通勤", &.{.{ .label = "通勤", .values = &.{ 47, 38, 30 } }}, .{ .names = &names, .xs = &.{ 20, 10.4, 18.6 }, .x_label = "人均 GDP", .sizes = &.{ 1, 2, 9 } }, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 640, .height = 400 });
    for (0..3) |_| try h.frame();
    // 纵轴 30～47 扩到 30～50（不含 0），横轴 10～20
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "xy_chart", .part = "tick", .text = "0" }));
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "50" });
    _ = try h.get(.{ .component = "xy_chart", .part = "axis_title", .text = "人均 GDP" });
    const pts = try h.get(.{ .component = "xy_chart", .part = "point" });
    // 三个圆；大小 9 的是最大的气泡（直径 32）
    const cmds = pts.node.shape.?.cmds;
    try testing.expectEqual(@as(usize, 18), cmds.len);
    try testing.expectApproxEqAbs(@as(f32, 32), cmds[12].move[0] - cmds[14].cubic[2][0], 0.01);
    try testing.expectEqualStrings("通勤：北京 20, 47，成都 10.4, 38，苏州 18.6, 30", pts.node.props.a11y.label.?);
    // 悬停成都的点
    const canvas = try h.get(.{ .component = "xy_chart", .part = "root" });
    const cx = cmds[6].move[0] - radiusOfTest(cmds, 6);
    h.pointer.x, h.pointer.y = .{ canvas.box.x + cx + 2, canvas.box.y + cmds[6].move[1] + 1 };
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(?usize, 1), d.last.hovered);
    _ = try h.get(.{ .component = "chart", .part = "tooltip_title", .text = "成都" });
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "xy_chart", .part = "point" }));
}

/// 测试用：cmds[i] 是圆的 move（最右点），半径是它和第二段终点（最左点）的距离的一半
fn radiusOfTest(cmds: []const ui.PathCmd, i: usize) f32 {
    return (cmds[i].move[0] - cmds[i + 2].cubic[2][0]) / 2;
}

test "柱状图：没有数据时是空状态；直方图按 Sturges 分档、类目是“下界–上界”、没有图例" {
    const D = struct {
        fn build(g: *Gui, _: void) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill } });
            defer col.end();
            _ = g.barChart("空", &.{}, &.{.{ .label = "x", .values = &.{} }}, .{});
            _ = g.histogramChart("分布", &.{ 0, 12, 25, 37, 50, 62, 75, 87, 100 }, .{}, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, D.build, .{ .width = 640, .height = 800 });
    for (0..3) |_| try h.frame();
    _ = try h.get(.{ .component = "empty", .text = "暂无数据" });
    _ = try h.get(.{ .component = "xy_chart", .part = "tick", .text = "0–20" });
    try testing.expectEqual(@as(usize, 5), h.count(.{ .component = "xy_chart", .part = "bar" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "chart", .part = "legend_item" }));
}
