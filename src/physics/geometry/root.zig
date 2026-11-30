//! 几何（P1）：最近点、凸体支撑函数、GJK、EPA、射线求交、凸包构建。
pub const closest_point = @import("closest_point.zig");
pub const convex_support = @import("convex_support.zig");
pub const ray = @import("ray.zig");
pub const gjk = @import("gjk.zig");
pub const Gjk = gjk.Gjk;
pub const epa = @import("epa.zig");
pub const Epa = epa.Epa;
pub const convex_hull = @import("convex_hull.zig");
pub const ConvexHullBuilder = convex_hull.ConvexHullBuilder;

test {
    _ = convex_hull;
    _ = closest_point;
    _ = convex_support;
    _ = ray;
    _ = gjk;
    _ = epa;
}
