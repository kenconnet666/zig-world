//! 文字（L1）：OpenType 字体解析（`font/`）；整形、分段换行、双向、字体回退见 docs/design/text.md（整形的来源待用户定）。
pub const sfnt = @import("font/sfnt.zig");
pub const Font = sfnt.Font;
pub const FontError = sfnt.Error;
pub const Metrics = @import("font/metrics.zig").Metrics;
pub const HMetrics = @import("font/metrics.zig").HMetrics;
pub const Cmap = @import("font/cmap.zig").Cmap;
pub const name = @import("font/name.zig");
pub const Glyf = @import("font/glyf.zig").Glyf;

test {
    _ = sfnt;
    _ = @import("font/metrics.zig");
    _ = @import("font/cmap.zig");
    _ = name;
    _ = @import("font/glyf.zig");
}
