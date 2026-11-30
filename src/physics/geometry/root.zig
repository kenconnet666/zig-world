//! 几何（P1）：最近点、凸体支撑函数、GJK、EPA、射线求交、凸包构建、多边形裁剪、定向包围盒。
pub const closest_point = @import("closest_point.zig");
pub const convex_support = @import("convex_support.zig");
pub const ray = @import("ray.zig");
pub const gjk = @import("gjk.zig");
pub const Gjk = gjk.Gjk;
pub const epa = @import("epa.zig");
pub const Epa = epa.Epa;
pub const convex_hull = @import("convex_hull.zig");
pub const ConvexHullBuilder = convex_hull.ConvexHullBuilder;
pub const clip_poly = @import("clip_poly.zig");
pub const oriented_box = @import("oriented_box.zig");
pub const OrientedBox = oriented_box.OrientedBox;
pub const aabox4 = @import("aabox4.zig");
pub const Box4 = aabox4.Box4;
pub const indexify = @import("indexify.zig");

test {
    _ = convex_hull;
    _ = closest_point;
    _ = convex_support;
    _ = ray;
    _ = gjk;
    _ = epa;
    _ = clip_poly;
    _ = oriented_box;
    _ = aabox4;
    _ = indexify;
}
