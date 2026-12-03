//! 文字（L1）：OpenType 字体解析（sfnt、cmap、glyf、度量、可变、彩色、字体库）；整形、分段换行、双向、字体回退见 docs/design/text.md（整形移植 harfrust，用户定）。
pub const sfnt = @import("font/sfnt.zig");
pub const Graphemes = @import("unicode/grapheme.zig").Graphemes;
/// Unicode 字符属性（类别、组合类、脚本、镜像、分解组合）
pub const unicode = @import("unicode/root.zig");
pub const Font = sfnt.Font;
pub const FontError = sfnt.Error;
pub const Metrics = @import("font/metrics.zig").Metrics;
pub const HMetrics = @import("font/metrics.zig").HMetrics;
pub const Cmap = @import("font/cmap.zig").Cmap;
pub const name = @import("font/name.zig");
/// 字形名（post 表、CFF 的 charset）
pub const GlyphNames = @import("font/glyph_names.zig").GlyphNames;
/// 文字整形（码点 → 字形和位置）
pub const shape = @import("shape/root.zig");
pub const Glyf = @import("font/glyf.zig").Glyf;
pub const GlyfInstance = @import("font/glyf.zig").Instance;
pub const variation = @import("font/variation.zig");
pub const color = @import("font/color.zig");
const library = @import("library.zig");
pub const Library = library.Library;
pub const Face = library.Face;
pub const FaceId = library.FaceId;
pub const ChainEntry = library.ChainEntry;
pub const Chain = library.Chain;
pub const Presentation = library.Presentation;
pub const default_ui_chain = library.default_ui_chain;
pub const UiWeight = library.UiWeight;
pub const uiWeight = library.uiWeight;
pub const uiChain = library.uiChain;
pub const uiItalicChain = library.uiItalicChain;
pub const default_mono_chain = library.default_mono_chain;
/// 分段：按双向层级、脚本、字体、显示样式切成能各自整形的段
pub const itemize = @import("itemize.zig");

test {
    _ = @import("unicode/grapheme.zig");
    _ = unicode;
    _ = sfnt;
    _ = @import("font/metrics.zig");
    _ = @import("font/cmap.zig");
    _ = name;
    _ = @import("font/glyph_names.zig");
    _ = shape;
    _ = @import("layout/common.zig");
    _ = @import("layout/sanitize.zig");
    _ = @import("layout/accel.zig");
    _ = @import("shapers/root.zig");
    _ = @import("font/glyf.zig");
    _ = library;
    _ = itemize;
    _ = variation;
    _ = color;
}
