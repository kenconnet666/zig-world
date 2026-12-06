//! 折线曲线：参数 t ∈ [0, n-1]，第 i 段是 t ∈ [i, i+1] 的线性插值。布尔时两个面的网格求交得到的交线先是折线，
//! 用它当两曲面交线的引导曲线，最后再拟合成 B 样条。
//!
//! 移植自 truck 94a2088 truck-polymesh/src/polyline_curve.rs（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base.zig");
const algo = @import("algo.zig");
const mulS = base.mulS;

pub fn Polyline(comptime P: type) type {
    return struct {
        const Self = @This();
        pub const Point = P;
        points: std.ArrayList(P) = .empty,

        pub fn fromSlice(gpa: Allocator, pts: []const P) Allocator.Error!Self {
            std.debug.assert(pts.len >= 2);
            var l: std.ArrayList(P) = .empty;
            try l.appendSlice(gpa, pts);
            return .{ .points = l };
        }
        pub fn deinit(p: *Self, gpa: Allocator) void {
            p.points.deinit(gpa);
        }
        pub fn clone(p: *const Self, gpa: Allocator) Allocator.Error!Self {
            return fromSlice(gpa, p.points.items);
        }

        /// t 所在的段和段内参数（超出范围时按第一 / 最后一段外推）
        fn segment(p: *const Self, t: f64) struct { usize, f64 } {
            const last = p.points.items.len - 2;
            const i: usize = if (t <= 0) 0 else @min(@as(usize, @intFromFloat(t)), last);
            return .{ i, t - @as(f64, @floatFromInt(i)) };
        }

        pub fn subs(p: *const Self, t: f64) P {
            const i, const s = p.segment(t);
            const a = p.points.items[i];
            return a + mulS(p.points.items[i + 1] - a, s);
        }
        pub fn der(p: *const Self, t: f64) P {
            const i, _ = p.segment(t);
            return p.points.items[i + 1] - p.points.items[i];
        }
        pub fn der2(_: *const Self, _: f64) P {
            return base.zero(P);
        }
        pub fn derN(p: *const Self, n: usize, t: f64) P {
            return switch (n) {
                0 => p.subs(t),
                1 => p.der(t),
                else => base.zero(P),
            };
        }
        pub fn range(p: *const Self) base.Range {
            return .{ 0, @floatFromInt(p.points.items.len - 1) };
        }

        pub fn invert(p: *Self) void {
            std.mem.reverse(P, p.points.items);
        }

        /// 在 t 处切开：自己留前一段，返回后一段（两段的参数都从 0 重新数）
        pub fn cut(p: *Self, gpa: Allocator, t: f64) Allocator.Error!Self {
            const i, const s = p.segment(t);
            var later: std.ArrayList(P) = .empty;
            errdefer later.deinit(gpa);
            if (s < base.tolerance) {
                try later.appendSlice(gpa, p.points.items[i..]);
                p.points.shrinkRetainingCapacity(i + 1);
            } else if (1 - s < base.tolerance) {
                try later.appendSlice(gpa, p.points.items[i + 1 ..]);
                p.points.shrinkRetainingCapacity(i + 2);
            } else {
                const mid = p.subs(t);
                try later.append(gpa, mid);
                try later.appendSlice(gpa, p.points.items[i + 1 ..]);
                p.points.shrinkRetainingCapacity(i + 1);
                try p.points.append(gpa, mid);
            }
            return .{ .points = later };
        }

        /// 点到第 i 段的最近参数（段内 [0, 1]）和距离平方
        fn nearestOnSegment(p: *const Self, i: usize, point: P) struct { f64, f64 } {
            const a = p.points.items[i];
            const d = p.points.items[i + 1] - a;
            const dd = @reduce(.Add, d * d);
            const s = if (dd == 0) 0 else std.math.clamp(@reduce(.Add, (point - a) * d) / dd, 0, 1);
            return .{ s, base.dist2(a + mulS(d, s), point) };
        }

        /// 离 point 最近的参数（按段穷举，提示和次数不用）
        pub fn searchNearestParameter(p: *const Self, point: P, _: algo.Hint1, _: usize) ?f64 {
            var best: f64 = 0;
            var best_d = std.math.inf(f64);
            for (0..p.points.items.len - 1) |i| {
                const s, const d = p.nearestOnSegment(i, point);
                if (d < best_d) {
                    best_d = d;
                    best = @as(f64, @floatFromInt(i)) + s;
                }
            }
            return best;
        }

        /// 点在折线上（容差内）时的参数；有提示时先看提示所在的段
        pub fn searchParameter(p: *const Self, point: P, hint: algo.Hint1, _: usize) ?f64 {
            if (hint == .parameter) {
                const i, _ = p.segment(hint.parameter);
                const s, const d = p.nearestOnSegment(i, point);
                if (d < base.tolerance2) return @as(f64, @floatFromInt(i)) + s;
            }
            for (0..p.points.items.len - 1) |i| {
                const s, const d = p.nearestOnSegment(i, point);
                if (d < base.tolerance2) return @as(f64, @floatFromInt(i)) + s;
            }
            return null;
        }

        /// 细分就是范围里的折点（弦高为 0）
        pub fn parameterDivision(p: *const Self, gpa: Allocator, r: [2]f64, _: f64) Allocator.Error!algo.Division(P) {
            var d: algo.Division(P) = .{};
            errdefer d.deinit(gpa);
            try d.params.append(gpa, r[0]);
            var k = @floor(r[0]) + 1;
            while (k < r[1] - base.tolerance) : (k += 1) {
                if (k > r[0] + base.tolerance) try d.params.append(gpa, k);
            }
            try d.params.append(gpa, r[1]);
            for (d.params.items) |t| try d.points.append(gpa, p.subs(t));
            return d;
        }

        pub fn transformControlPoints(p: *Self, ctx: anytype) void {
            for (p.points.items) |*q| q.* = ctx.map(q.*);
        }
    };
}

const testing = std.testing;
const Vec3 = @Vector(3, f64);

test "折线：求值、切开、搜参数、细分" {
    const gpa = testing.allocator;
    var p = try Polyline(Vec3).fromSlice(gpa, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 } });
    defer p.deinit(gpa);
    try testing.expect(base.near(p.subs(1.5), Vec3{ 1, 0.5, 0 }));
    try testing.expect(base.near(p.der(0.5), Vec3{ 1, 0, 0 }));
    try testing.expectApproxEqAbs(@as(f64, 1.25), p.searchParameter(.{ 1, 0.25, 0 }, .none, 0).?, 1e-12);
    try testing.expect(p.searchParameter(.{ 0.5, 0.5, 0 }, .none, 0) == null);
    try testing.expectApproxEqAbs(@as(f64, 0.5), p.searchNearestParameter(.{ 0.5, -3, 0 }, .none, 0).?, 1e-12);
    var d = try p.parameterDivision(gpa, .{ 0.5, 2 }, 0.1);
    defer d.deinit(gpa);
    try testing.expectEqualSlices(f64, &.{ 0.5, 1, 2 }, d.params.items);
    var later = try p.cut(gpa, 1.5);
    defer later.deinit(gpa);
    try testing.expectEqual(@as(usize, 3), p.points.items.len);
    try testing.expectEqual(@as(usize, 2), later.points.items.len);
    try testing.expect(base.near(base.back(&p), base.front(&later)));
}
