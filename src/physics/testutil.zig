//! 物理测试共用的小工具（对应 Jolt 测试里的 CHECK_APPROX_EQUAL）。
const std = @import("std");
const math = @import("core").math;

/// 两个向量的距离 ≤ tolerance（Jolt 的 IsApproxEqual：`IsClose(rhs, Square(tolerance))`）。
/// 类型以 `actual` 为准，期望值可以写 `.{ 1, 2, 3 }`（`@splat` 不行：anytype 没有结果类型）。
pub fn expectClose(expected: anytype, actual: anytype, tolerance: math.Scalar(@TypeOf(actual))) !void {
    const e: @TypeOf(actual) = expected;
    if (math.isClose(e, actual, tolerance * tolerance)) return;
    std.debug.print("expected {any}, found {any} (tolerance {d})\n", .{ e, actual, tolerance });
    return error.TestExpectedApproxEq;
}

/// 两个向量每个分量差不超过 tol（math.approxEq）
pub fn expectVec(expected: math.Vec3, actual: math.Vec3, tol: f32) !void {
    if (math.approxEq(expected, actual, tol)) return;
    std.debug.print("expected {any}, got {any}\n", .{ expected, actual });
    return error.TestExpectedApproxEq;
}
