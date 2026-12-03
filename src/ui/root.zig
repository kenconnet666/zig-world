//! 界面内核（L3）：节点树、属性合并、排版、命中测试、焦点、滚动、浮层、动画、读屏树。不知道有哪些组件（组件库在 kit）。
//! 见 docs/plan.md Z6。
pub const layout = @import("layout/root.zig");
const tokens = @import("style/tokens.zig");
const props = @import("style/props.zig");
const recipe = @import("style/recipe.zig");
const meta = @import("style/meta.zig");
const core = @import("core.zig");
const values = @import("style/values.zig");
const overrides = @import("style/overrides.zig");
const arrange_mod = @import("arrange.zig");
const paint_mod = @import("paint.zig");
const interact = @import("interact.zig");
const simple_text = @import("simple_text.zig");
const shaped_text = @import("shaped_text.zig");
const motion = @import("motion.zig");
const headless = @import("headless.zig");
pub const a11y = @import("a11y.zig");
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
pub const Weight = tokens.Weight;
pub const Family = tokens.Family;
pub const Color = tokens.Color;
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
pub const Vector = @import("gfx2d").Vector;
/// 位图（CPU 侧的像素 + 稳定的 key）：节点的 `bitmap`、`El.bitmapLeaf` 用，宿主的 BitmapCache 画时上传
pub const Bitmap = @import("gfx2d").Bitmap;
pub const ImageFit = @import("gfx2d").ImageFit;
/// 2D 画布（CPU 侧只记录图元）：测试里给 Harness 的 paint 用（要上一帧画出来的字符位置时）
pub const Canvas = @import("gfx2d").Canvas;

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
pub const Core = core.Core;
pub const El = core.El;
pub const Scope = core.Scope;
pub const Node = core.Node;
/// 节点没有父节点（是根）时 `parent` 的值
pub const no_parent = core.no_parent;
pub const Input = core.Input;
pub const FileInput = core.FileInput;
pub const windowChrome = @import("window_chrome.zig").collect;
pub const fileDropTarget = interact.fileDropTarget;
pub const hasFileReceiver = interact.hasFileReceiver;
pub const Response = core.Response;
/// 快捷键（大写字母或数字 + Ctrl / Shift / Alt）：`core.hotkey(.{ .key = 'K', .ctrl = true })`
pub const Hotkey = core.Hotkey;
pub const ProviderScope = core.ProviderScope;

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
pub const radiiOf = paint_mod.radiiOf;
pub const hitTest = interact.hitTest;
pub const Interaction = interact.Interaction;
pub const focusable = interact.focusable;
/// 缓动曲线（组件自己按时间算位置的动画用：不确定进度的色块）
pub const ease = motion.ease;
pub const ownsArrows = interact.ownsArrows;
pub const SimpleText = simple_text.SimpleText;
/// 整形的文字后端（分段、整形、UAX #14 换行、双向、彩色表情）
pub const ShapedText = shaped_text.ShapedText;

// 无头测试
pub const Harness = headless.Harness;
pub const HarnessKey = headless.Key;
pub const Query = headless.Query;
pub const FixedText = headless.FixedText;

test {
    _ = layout;
    _ = props;
    _ = core;
    _ = values;
    _ = overrides;
    _ = arrange_mod;
    _ = paint_mod;
    _ = interact;
    _ = simple_text;
    _ = shaped_text;
    _ = motion;
    _ = headless;
    _ = a11y;
    _ = scrollbar;
    _ = @import("line_break.zig");
    _ = @import("inline_flow.zig");
    _ = floating;
    _ = text_edit;
}
