//! 曲线曲面：容差和导数（base）、节点向量（knot）、B 样条 / NURBS、解析几何、搜参数和细分。
pub const base = @import("base.zig");
pub const knot = @import("knot.zig");
pub const KnotVec = knot.KnotVec;
pub const Error = knot.Error;
pub const tolerance = base.tolerance;
pub const near = base.near;
pub const near2 = base.near2;

test {
    _ = base;
    _ = knot;
}
