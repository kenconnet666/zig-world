//! 物理测试的小工具（对应 Jolt 测试里的 CHECK_APPROX_EQUAL）。
const std = @import("std");
const math = @import("math");

/// 两个向量的距离 ≤ tolerance（Jolt 的 IsApproxEqual：`IsClose(rhs, Square(tolerance))`）。
/// 类型以 `actual` 为准，期望值可以写 `.{ 1, 2, 3 }`（`@splat` 不行：anytype 没有结果类型）。
pub fn expectClose(expected: anytype, actual: anytype, tolerance: math.Scalar(@TypeOf(actual))) !void {
    const e: @TypeOf(actual) = expected;
    if (math.isClose(e, actual, tolerance * tolerance)) return;
    std.debug.print("expected {any}, found {any} (tolerance {d})\n", .{ e, actual, tolerance });
    return error.TestExpectedApproxEq;
}
