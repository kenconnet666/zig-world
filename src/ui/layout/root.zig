//! 排版（弹性盒和网格，移植自 Taffy 0.16，见各文件开头）。界面内核把节点的 layout 分组换算成 `Style`，
//! 实现树接口（tree.zig 开头），调 `computeRootLayout` 再 `roundLayout`。
/// 全部类型（对齐、方向等枚举也在里面）
pub const types = @import("types.zig");
pub const Style = types.Style;
pub const Size = types.Size;
pub const Rect = types.Rect;
pub const Point = types.Point;
pub const Dimension = types.Dimension;
pub const LengthPercentage = types.LengthPercentage;
pub const LengthPercentageAuto = types.LengthPercentageAuto;
pub const AvailableSpace = types.AvailableSpace;
pub const LayoutInput = types.LayoutInput;
pub const LayoutOutput = types.LayoutOutput;
pub const Layout = types.Layout;
const tree = @import("tree.zig");
pub const Cache = tree.Cache;
pub const computeCachedLayout = tree.computeCachedLayout;
pub const computeHiddenLayout = tree.computeHiddenLayout;
pub const computeLeaf = tree.computeLeaf;
pub const computeRootLayout = tree.computeRootLayout;
pub const roundLayout = tree.roundLayout;
pub const NodeId = tree.NodeId;
pub const Error = tree.Error;

test {
    _ = types;
    _ = tree;
    _ = @import("flex.zig");
    _ = @import("alignment.zig");
    _ = @import("absolute.zig");
    _ = @import("grid/root.zig");
    _ = @import("grid/types.zig");
    _ = @import("grid/placement.zig");
    _ = @import("grid/track_sizing.zig");
    _ = @import("grid/alignment.zig");
    _ = @import("tests.zig");
}
