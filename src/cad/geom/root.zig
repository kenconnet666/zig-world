//! 曲线曲面：容差和导数（base）、节点向量（knot）、B 样条 / NURBS、解析几何、搜参数和细分。
pub const base = @import("base.zig");
pub const knot = @import("knot.zig");
pub const KnotVec = knot.KnotVec;
pub const algo = @import("algo.zig");
pub const bspline_curve = @import("bspline_curve.zig");
pub const BSplineCurve = bspline_curve.BSplineCurve;
pub const bspline_surface = @import("bspline_surface.zig");
pub const BSplineSurface = bspline_surface.BSplineSurface;
pub const nurbs = @import("nurbs.zig");
pub const NurbsCurve = nurbs.NurbsCurve;
pub const NurbsSurface = nurbs.NurbsSurface;
pub const specified = @import("specified.zig");
pub const Line = specified.Line;
pub const UnitCircle = specified.UnitCircle;
pub const Plane = specified.Plane;
pub const Sphere = specified.Sphere;
pub const Torus = specified.Torus;
pub const polyline = @import("polyline.zig");
pub const Polyline = polyline.Polyline;
pub const processor = @import("processor.zig");
pub const Processor = processor.Processor;
pub const Trimmed = processor.Trimmed;
pub const swept = @import("swept.zig");
pub const Revolved = swept.Revolved;
pub const Extruded = swept.Extruded;
pub const Homotopy = swept.Homotopy;
pub const surface_curve = @import("surface_curve.zig");
pub const PCurve = surface_curve.PCurve;
pub const IntersectionCurve = surface_curve.IntersectionCurve;
pub const fillet_surface = @import("fillet_surface.zig");
pub const geometry = @import("geometry.zig");
/// 建模用的曲线 / 曲面联合
pub const Curve = geometry.Curve;
pub const Surface = geometry.Surface;
pub const Error = knot.Error;
pub const tolerance = base.tolerance;
pub const near = base.near;
pub const near2 = base.near2;

test {
    _ = base;
    _ = knot;
    _ = algo;
    _ = bspline_curve;
    _ = bspline_surface;
    _ = nurbs;
    _ = specified;
    _ = polyline;
    _ = processor;
    _ = swept;
    _ = surface_curve;
    _ = fillet_surface;
    _ = geometry;
}
