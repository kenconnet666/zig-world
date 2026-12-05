//! 网格化：约束 Delaunay（cdt）、曲面 / 壳的三角化（tessellate）。
pub const cdt = @import("cdt.zig");
pub const Cdt = cdt.Cdt;

test {
    _ = cdt;
}
