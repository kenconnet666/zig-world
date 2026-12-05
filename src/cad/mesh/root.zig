//! 网格化：约束 Delaunay（cdt）、曲面 / 壳的三角化（tessellate）。
pub const cdt = @import("cdt.zig");
pub const Cdt = cdt.Cdt;
pub const analyze = @import("analyze.zig");
pub const tessellate = @import("tessellate.zig");
pub const FaceMesh = tessellate.FaceMesh;
pub const ShellMesh = tessellate.ShellMesh;
pub const tessellateShell = tessellate.tessellateShell;
pub const tessellateSolid = tessellate.tessellateSolid;
pub const weld = tessellate.weld;

test {
    _ = cdt;
    _ = analyze;
    _ = tessellate;
}
