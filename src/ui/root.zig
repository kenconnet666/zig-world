//! 界面包（L3）：界面内核——节点树、属性合并、排版、命中测试、焦点、滚动、浮层、动画、读屏树，
//! 和它用的二维画布及 Vulkan 渲染（`gfx2d/`，`ui.gfx2d`；用户 2026-12-02 定和界面合成一个包）。
//! 不知道有哪些组件（组件库在 kit）。见 docs/plan.md Z6。
/// 二维画布（CPU 侧记录图元）和它的 Vulkan 渲染
pub const gfx2d = @import("gfx2d/root.zig");
pub const layout = @import("layout/root.zig");
const tokens = @import("style/tokens.zig");
const props = @import("style/props.zig");
const recipe = @import("style/recipe.zig");
const meta = @import("style/meta.zig");
const node_tree = @import("node_tree.zig");
const values = @import("style/values.zig");
const overrides = @import("style/overrides.zig");
const arrange_mod = @import("frame/arrange.zig");
const paint_mod = @import("frame/paint.zig");
const interact = @import("frame/interact.zig");
const shaped_text = @import("shaped_text.zig");
const motion = @import("frame/motion.zig");
const headless = @import("headless.zig");
pub const a11y = @import("frame/a11y.zig");
/// 滚动容器的浮层滚动条（几何、显隐、拖动）
pub const scrollbar = @import("scrollbar.zig");

// 取值（档位 / token，0 号成员 unset 是没写）
pub const Space = tokens.Space;
pub const Size = tokens.Size;
pub const Radius = tokens.Radius;
pub const Direction = tokens.Direction;
pub const Align = tokens.Align;
pub const Switch = tokens.Switch;
pub const TextSize = tokens.TextSize;
pub const TextAlign = tokens.TextAlign;
pub const WrapStyle = tokens.WrapStyle;
pub const Weight = tokens.Weight;
pub const Family = tokens.Family;
pub const Color = tokens.Color;
/// 缓动曲线（standard / enter / exit）：组件自己按时间算过渡时配 `ease` 用
pub const Easing = tokens.Easing;
pub const Role = tokens.Role;
pub const Cursor = tokens.Cursor;
pub const Tri = tokens.Tri;
pub const Stroke = tokens.Stroke;
pub const Sides = tokens.Sides;
pub const Level = tokens.Level;
pub const Count = tokens.Count;
pub const Span = tokens.Span;
pub const Flow = tokens.Flow;
pub const Tracks = tokens.Tracks;
pub const Placement = tokens.Placement;
pub const Layer = tokens.Layer;
/// 浮层贴锚点定位的纯函数（自己画贴着东西的浮层、测试看箭头的一侧时用）
pub const floating = @import("floating.zig");
/// 单行文字的编辑（光标、选区、编辑键）：输入框组件用
pub const text_edit = @import("text_edit.zig");
pub const Border = props.Border;
pub const Opacity = tokens.Opacity;
/// 矢量图标的数据（描边路径）：节点的 `vector`、`El.vectorLeaf` 用
pub const Vector = gfx2d.Vector;
/// 位图（CPU 侧的像素 + 稳定的 key）：节点的 `bitmap`、`El.bitmapLeaf` 用，宿主的 BitmapCache 画时上传
pub const Bitmap = gfx2d.Bitmap;
pub const ImageFit = gfx2d.ImageFit;
/// 2D 画布（CPU 侧只记录图元）：测试里给 Harness 的 paint 用（要上一帧画出来的字符位置时）
pub const Canvas = gfx2d.Canvas;

// 属性模型
pub const Div = props.Div;
pub const KitDiv = props.KitDiv;
pub const Look = props.Look;
pub const Raw = props.Raw;
pub const ArrowNav = tokens.ArrowNav;
pub const Decoration = tokens.Decoration;
pub const TabStop = tokens.TabStop;
pub const Flags = props.Flags;
pub const Omit = props.Omit;
pub const Extend = props.Extend;
pub const apply = props.apply;
pub const isEmpty = props.isEmpty;

// 配方和组件参数
pub const Recipe = recipe.Recipe;
pub const Partial = recipe.Partial;
pub const lookOf = recipe.lookOf;
pub const axisTable = recipe.axisTable;
pub const PartDivs = recipe.PartDivs;
pub const PropsOf = meta.PropsOf;
pub const ThemeOf = meta.ThemeOf;
pub const PatchOf = meta.PatchOf;
pub const Lang = meta.Lang;
pub const Collator = @import("platform").Collator;
pub const propsDoc = meta.propsDoc;

// 内核
pub const Core = node_tree.Core;
pub const El = node_tree.El;
pub const Scope = node_tree.Scope;
pub const Node = node_tree.Node;
/// 节点没有父节点（是根）时 `parent` 的值
pub const no_parent = node_tree.no_parent;
pub const Input = node_tree.Input;
pub const FileInput = node_tree.FileInput;
pub const SaveRequest = node_tree.SaveRequest;
pub const Capture = node_tree.Capture;
/// 宿主登记进 bindless 的贴图（视口）：raw.texture
pub const HostTexture = @import("style/props.zig").HostTexture;
pub const windowChrome = @import("window_chrome.zig").collect;
pub const fileDropTarget = interact.fileDropTarget;
pub const hasFileReceiver = interact.hasFileReceiver;
pub const Response = node_tree.Response;
/// 文字节点上的光标、选区和分段颜色（`Node.edit`）：输入组件、代码编辑器用
pub const EditMark = node_tree.EditMark;
pub const TextMark = node_tree.TextMark;
/// 节点上的声明式路径（图表的折线和面积、曲线、连线）：`El.shapeLeaf`
pub const Shape = node_tree.Shape;
pub const PathCmd = gfx2d.vector.Cmd;
pub const ColorRun = node_tree.ColorRun;
/// 快捷键（大写字母或数字 + Ctrl / Shift / Alt）：`core.hotkey(.{ .key = 'K', .ctrl = true })`
pub const Hotkey = node_tree.Hotkey;
pub const ProviderScope = node_tree.ProviderScope;

// token 取值和排版
pub const Rgba = values.Rgba;
pub const Palette = values.Palette;
pub const light_palette = values.light_palette;
pub const dark_palette = values.dark_palette;
pub const Scheme = values.Scheme;
pub const Metrics = values.Metrics;
pub const ShadowLayer = values.ShadowLayer;
pub const TokenOverrides = overrides.TokenOverrides;
pub const Hex = overrides.Hex;
pub const TextBackend = arrange_mod.TextBackend;
pub const LineMetrics = arrange_mod.LineMetrics;
pub const Box = arrange_mod.Box;
pub const Arranged = arrange_mod.Arranged;
pub const arrange = arrange_mod.arrange;
pub const PaintOptions = paint_mod.PaintOptions;
pub const paint = paint_mod.paint;
pub const paintSubtree = paint_mod.paintSubtree;
pub const radiiOf = paint_mod.radiiOf;
pub const hitTest = interact.hitTest;
pub const Interaction = interact.Interaction;
pub const focusable = interact.focusable;
/// 缓动曲线（组件自己按时间算位置的动画用：不确定进度的色块）
pub const ease = motion.ease;
pub const ownsArrows = interact.ownsArrows;
/// 整形的文字后端（分段、整形、UAX #14 换行、双向、彩色表情）
pub const ShapedText = shaped_text.ShapedText;

// 无头测试
pub const Harness = headless.Harness;
pub const HarnessKey = headless.Key;
pub const Query = headless.Query;
pub const FixedText = headless.FixedText;

test {
    _ = gfx2d;
    _ = layout;
    _ = props;
    _ = node_tree;
    _ = values;
    _ = overrides;
    _ = arrange_mod;
    _ = paint_mod;
    _ = interact;
    _ = shaped_text;
    _ = motion;
    _ = headless;
    _ = a11y;
    _ = scrollbar;
    _ = @import("inline_flow.zig");
    _ = floating;
    _ = text_edit;
}
