//! 矢量图标：描边路径的数据（lucide 的格式：画在 size × size 的画布上、圆头、圆角连接）和描边转填充。
//!
//! 描边转成闭合轮廓后和字形一样交给路径库（Slug，按非零环绕数填充），所以任意大小都清晰、只算一次。
//! 做法同 kurbo 的 stroke（C:\code\refs\kurbo\kurbo\src\stroke.rs）：每条子路径沿前进方向收集左右两侧的偏移点，
//! 外侧拐角补圆弧、内侧拐角经过路径上的点（这样内侧的重叠部分环绕数仍为正，非零规则下不会挖出洞），
//! 开口的两端补半圆头；闭合的子路径两侧各自闭合（一正一反，围出一个环）。
//! 和 kurbo 不同的地方（自己定的）：先把曲线按误差拍成折线再偏移，代码短得多；图标的线段短、拐角密，
//! 折线的段数和直接偏移曲线差不多。
const std = @import("std");
const math = @import("core").math;
const path = @import("path.zig");
const Vec2 = math.Vec2;

/// 路径命令（二次曲线和圆弧在生成数据时已经换成三次曲线）
pub const Cmd = union(enum) {
    move: Vec2,
    line: Vec2,
    cubic: [3]Vec2,
    close,
};

/// 一个矢量图标：命令画在 size × size 的画布上（lucide 是 24）
pub const Vector = struct {
    size: f32 = 24,
    cmds: []const Cmd,
};

/// 填充：把 cmds 原样写进 b（闭合的子路径围出的区域，非零环绕；浮层的箭头这类实心形状用）
pub fn fill(b: *path.Builder, cmds: []const Cmd) void {
    for (cmds) |c| switch (c) {
        .move => |p| b.moveTo(p[0], p[1]),
        .line => |p| b.lineTo(p[0], p[1]),
        .cubic => |k| b.cubicTo(k[0], k[1], k[2]),
        .close => b.close(),
    };
}

/// 描边：把 cmds 的每条子路径按线宽 width 转成闭合轮廓写进 b（坐标和 cmds 同单位）。
/// tolerance 是拍平曲线、逼近圆弧时允许的偏差（同单位；24 格的图标用 0.01～0.02）
pub fn stroke(b: *path.Builder, cmds: []const Cmd, width: f32, tolerance: f32) error{OutOfMemory}!void {
    return strokeTrimmed(b, cmds, width, tolerance, 1);
}

/// 同 stroke，但每条子路径只描从起点起按弧长的前 progress（0～1）：描线动画（一笔画出，同 SVG 的
/// pathLength = 1 + stroke-dashoffset）。闭合的子路径截断时当作开放折线（闭合段算在长度里）
pub fn strokeTrimmed(b: *path.Builder, cmds: []const Cmd, width: f32, tolerance: f32, progress: f32) error{OutOfMemory}!void {
    return strokeStyled(b, cmds, width, tolerance, progress, null);
}

/// 虚线：实线段长、间隔长（和 cmds 同单位，同 SVG 的 stroke-dasharray 两个数）
pub const Dash = [2]f32;

/// 同 strokeTrimmed，另可画成虚线：每条子路径从起点按弧长切成一段段实线（每段两端半圆头，同 SVG 的
/// stroke-linecap: round 加 stroke-dasharray）；先截 progress 再切
pub fn strokeStyled(b: *path.Builder, cmds: []const Cmd, width: f32, tolerance: f32, progress: f32, dash: ?Dash) error{OutOfMemory}!void {
    var points: std.ArrayList(Vec2) = .empty;
    defer points.deinit(b.gpa);
    var s: Stroker = .{ .b = b, .h = width / 2, .tol = tolerance };
    defer s.deinit();
    var closed = false;
    for (cmds) |c| switch (c) {
        .move => |p| {
            try strokePart(&s, &points, closed, progress, dash);
            points.clearRetainingCapacity();
            closed = false;
            try points.append(b.gpa, p);
        },
        .line => |p| try appendPoint(b.gpa, &points, p),
        .cubic => |q| {
            const p0 = if (points.items.len > 0) points.items[points.items.len - 1] else q[0];
            try flattenCubic(b.gpa, &points, p0, q[0], q[1], q[2], tolerance);
        },
        .close => {
            closed = true;
        },
    };
    try strokePart(&s, &points, closed, progress, dash);
    if (b.failed) return error.OutOfMemory;
}

/// 描一条子路径的前 progress：整条时原样；否则按弧长截到那一点（最后一段线性插值）再当开放折线描；有 dash 时再切成虚线
fn strokePart(s: *Stroker, points: *std.ArrayList(Vec2), closed: bool, progress: f32, dash: ?Dash) !void {
    if (dash) |d| if (d[0] > 0 and d[1] > 0 and points.items.len >= 2) {
        if (progress <= 0) return;
        if (progress < 1) {
            try trimTo(s.b.gpa, points, closed, progress);
            return dashPart(s, points.items, false, d);
        }
        return dashPart(s, points.items, closed, d);
    };
    if (progress >= 1 or points.items.len < 2) return if (progress > 0) s.subpath(points.items, closed);
    if (progress <= 0) return;
    try trimTo(s.b.gpa, points, closed, progress);
    try s.subpath(points.items, false);
}

/// 按弧长截到前 progress（闭合的先把闭合段接上），结果是开放折线
fn trimTo(gpa: std.mem.Allocator, points: *std.ArrayList(Vec2), closed: bool, progress: f32) !void {
    if (closed) try points.append(gpa, points.items[0]);
    var total: f32 = 0;
    for (points.items[1..], points.items[0 .. points.items.len - 1]) |p, q| total += math.length(p - q);
    var left = total * progress;
    for (1..points.items.len) |i| {
        const seg = math.length(points.items[i] - points.items[i - 1]);
        if (seg >= left) {
            const k = if (seg > 0) left / seg else 0;
            points.items[i] = points.items[i - 1] + (points.items[i] - points.items[i - 1]) * @as(Vec2, @splat(k));
            points.shrinkRetainingCapacity(i + 1);
            break;
        }
        left -= seg;
    }
}

/// 把一条折线从起点按弧长切成实线段 d[0]、间隔 d[1]，每段实线当开放折线描（拐角留在段里）
fn dashPart(s: *Stroker, pts: []const Vec2, closed: bool, d: Dash) !void {
    const gpa = s.b.gpa;
    var piece: std.ArrayList(Vec2) = .empty;
    defer piece.deinit(gpa);
    var on = true;
    var left = d[0];
    try piece.append(gpa, pts[0]);
    const n = pts.len + @intFromBool(closed);
    for (1..n) |k| {
        const a = pts[k - 1];
        const b = pts[k % pts.len];
        const seg = math.length(b - a);
        var t: f32 = 0;
        while (seg - t > left) {
            t += left;
            const p = a + (b - a) * @as(Vec2, @splat(t / seg));
            if (on) {
                try appendPoint(gpa, &piece, p);
                if (piece.items.len >= 2) try s.subpath(piece.items, false);
            }
            piece.clearRetainingCapacity();
            on = !on;
            if (on) try piece.append(gpa, p);
            left = if (on) d[0] else d[1];
        }
        left -= seg - t;
        if (on) try appendPoint(gpa, &piece, b);
    }
    if (on and piece.items.len >= 2) try s.subpath(piece.items, false);
}

/// 加一个点（和上一个点重合就不加：零长度的段没有方向）
fn appendPoint(gpa: std.mem.Allocator, points: *std.ArrayList(Vec2), p: Vec2) !void {
    if (points.items.len > 0 and math.lengthSq(p - points.items[points.items.len - 1]) < 1e-12) return;
    try points.append(gpa, p);
}

/// 三次曲线拍成折线：段数按 Wang 公式（二阶差分的上界）定，偏差不超过 tol
fn flattenCubic(gpa: std.mem.Allocator, points: *std.ArrayList(Vec2), p0: Vec2, p1: Vec2, p2: Vec2, p3: Vec2, tol: f32) !void {
    const two: Vec2 = @splat(2);
    const dd = @max(math.length(p0 - p1 * two + p2), math.length(p1 - p2 * two + p3));
    const n: usize = @intFromFloat(std.math.clamp(@ceil(@sqrt(0.75 * dd / @max(tol, 1e-6))), 1, 100));
    for (1..n + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
        const u = 1 - t;
        const p = p0 * @as(Vec2, @splat(u * u * u)) + p1 * @as(Vec2, @splat(3 * u * u * t)) + p2 * @as(Vec2, @splat(3 * u * t * t)) + p3 * @as(Vec2, @splat(t * t * t));
        try appendPoint(gpa, points, p);
    }
}

const Stroker = struct {
    b: *path.Builder,
    /// 半线宽
    h: f32,
    tol: f32,
    /// 右侧的点（按前进方向收集，最后倒着接回去）
    back: std.ArrayList(Vec2) = .empty,

    fn deinit(s: *Stroker) void {
        s.back.deinit(s.b.gpa);
    }

    /// 方向 d 的左法线（逆时针转 90°）
    fn normal(d: Vec2) Vec2 {
        return .{ -d[1], d[0] };
    }

    fn subpath(s: *Stroker, pts_in: []const Vec2, closed_in: bool) !void {
        if (pts_in.len == 0) return;
        var pts = pts_in;
        // 闭合子路径的终点和起点重合时去掉终点（闭合段由 close 补）
        if (closed_in and pts.len > 2 and math.lengthSq(pts[pts.len - 1] - pts[0]) < 1e-12) pts = pts[0 .. pts.len - 1];
        // 只有一个点：圆头的线长度为 0 时画成一个圆点（lucide 用 "h.01" 画点，也走这里）
        if (pts.len == 1) return s.dot(pts[0]);
        const closed = closed_in and pts.len > 2;
        const n = pts.len;
        const segs = if (closed) n else n - 1;
        const b = s.b;
        s.back.clearRetainingCapacity();
        const dir = struct {
            fn at(p: []const Vec2, i: usize) Vec2 {
                return math.normalize(p[(i + 1) % p.len] - p[i]);
            }
        }.at;
        const hv: Vec2 = @splat(s.h);
        // 左侧（前进方向的左法线一侧）直接写进路径，右侧先存起来
        for (0..segs) |i| {
            const p = pts[i];
            const d = dir(pts, i);
            const nl = normal(d) * hv;
            if (i == 0 and !closed) {
                b.moveTo(p[0] + nl[0], p[1] + nl[1]);
                try s.back.append(b.gpa, p - nl);
            } else {
                const dp = dir(pts, (i + segs - 1) % segs);
                const np = normal(dp) * hv;
                if (i == 0) b.moveTo(p[0] + np[0], p[1] + np[1]);
                try s.join(p, np, nl, dp, d);
            }
            const q = pts[(i + 1) % n];
            b.lineTo(q[0] + nl[0], q[1] + nl[1]);
            try s.back.append(b.gpa, q - nl);
        }
        if (closed) {
            // 起点的拐角在第一段处理过了（左侧从拐角前的偏移开始，最后一段正好回到那里）：两侧各自闭合，左侧正向、右侧反向
            b.close();
            const back = s.back.items;
            b.moveTo(back[back.len - 1][0], back[back.len - 1][1]);
            var k = back.len;
            while (k > 0) {
                k -= 1;
                b.lineTo(back[k][0], back[k][1]);
            }
            b.close();
            return;
        }
        // 终点的圆头：左侧 → 前方 → 右侧
        const end = pts[n - 1];
        const de = dir(pts, n - 2);
        s.arc(end, normal(de), -normal(de), de);
        const back = s.back.items;
        var k = back.len;
        while (k > 0) {
            k -= 1;
            b.lineTo(back[k][0], back[k][1]);
        }
        // 起点的圆头：右侧 → 后方 → 左侧
        const d0 = dir(pts, 0);
        s.arc(pts[0], -normal(d0), normal(d0), -d0);
        b.close();
    }

    /// 拐角 p：从上一段的偏移 (p + a) 到这一段的偏移 (p + c)。
    /// 左侧是外侧（往右拐）时补圆弧；左侧是内侧时经过 p 再到新偏移（kurbo 的内侧连接）。右侧同理，点存进 back
    fn join(s: *Stroker, p: Vec2, a: Vec2, c: Vec2, dp: Vec2, d: Vec2) !void {
        const b = s.b;
        const cross = dp[0] * d[1] - dp[1] * d[0];
        if (@abs(cross) < 1e-6 and math.dot(dp, d) > 0) {
            // 几乎直行：两侧直接连上
            b.lineTo(p[0] + c[0], p[1] + c[1]);
            try s.back.append(b.gpa, p - c);
            return;
        }
        const un = 1 / s.h;
        if (cross < 0) {
            // 往左法线的反方向拐：左侧是外侧
            s.arcBetween(p, a * @as(Vec2, @splat(un)), c * @as(Vec2, @splat(un)));
            try s.back.append(b.gpa, p);
            try s.back.append(b.gpa, p - c);
        } else {
            b.lineTo(p[0], p[1]);
            b.lineTo(p[0] + c[0], p[1] + c[1]);
            // 右侧是外侧：圆弧的点按前进方向存（之后倒着接）
            try s.arcPoints(p, -a * @as(Vec2, @splat(un)), -c * @as(Vec2, @splat(un)));
        }
    }

    /// 从方向 from 经过 via 到 to 的半圆（圆头）：两段四分之一圆
    fn arc(s: *Stroker, center: Vec2, from: Vec2, to: Vec2, via: Vec2) void {
        s.arcBetween(center, from, via);
        s.arcBetween(center, via, to);
    }

    /// 以 center 为圆心、半径 h，从单位方向 dir0 转到 dir1（走小于 180° 的那边），用二次曲线逼近写进路径
    fn arcBetween(s: *Stroker, center: Vec2, dir0: Vec2, dir1: Vec2) void {
        const b = s.b;
        const sweep = std.math.atan2(dir0[0] * dir1[1] - dir0[1] * dir1[0], math.dot(dir0, dir1));
        const n = arcSegments(sweep, s.h, s.tol);
        const a0 = std.math.atan2(dir0[1], dir0[0]);
        const step = sweep / @as(f32, @floatFromInt(n));
        // 每段的控制点在两端切线的交点：半径 / cos(半角)
        const r_ctrl = s.h / @cos(step / 2);
        for (0..n) |i| {
            const t0 = a0 + step * @as(f32, @floatFromInt(i));
            const t1 = t0 + step;
            const tm = (t0 + t1) / 2;
            b.quadTo(center[0] + @cos(tm) * r_ctrl, center[1] + @sin(tm) * r_ctrl, center[0] + @cos(t1) * s.h, center[1] + @sin(t1) * s.h);
        }
    }

    /// 同 arcBetween，但只把圆弧上的点（不含起点）存进 back（右侧之后倒着接成折线；段数按误差取，够平滑）
    fn arcPoints(s: *Stroker, center: Vec2, dir0: Vec2, dir1: Vec2) !void {
        const sweep = std.math.atan2(dir0[0] * dir1[1] - dir0[1] * dir1[0], math.dot(dir0, dir1));
        // 折线逼近圆弧的偏差 h(1 - cos(θ/2))：比二次曲线大，段数按折线的误差算
        const max_step = 2 * std.math.acos(std.math.clamp(1 - s.tol / s.h, -1, 1));
        const n: usize = @intFromFloat(std.math.clamp(@ceil(@abs(sweep) / @max(max_step, 1e-3)), 1, 64));
        const a0 = std.math.atan2(dir0[1], dir0[0]);
        const step = sweep / @as(f32, @floatFromInt(n));
        for (1..n + 1) |i| {
            const t = a0 + step * @as(f32, @floatFromInt(i));
            try s.back.append(s.b.gpa, .{ center[0] + @cos(t) * s.h, center[1] + @sin(t) * s.h });
        }
    }

    /// 圆点（长度为 0 的线的圆头）
    fn dot(s: *Stroker, p: Vec2) void {
        const b = s.b;
        b.moveTo(p[0] + s.h, p[1]);
        s.arc(p, .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 });
        s.arc(p, .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 });
        b.close();
    }
};

/// 二次曲线逼近一段圆弧：每段 θ 的偏差约 r·θ⁴/1100 量级，按 tol 取段数（每段不超过 45°）
fn arcSegments(sweep: f32, r: f32, tol: f32) usize {
    const max_step = @min(std.math.pi / 4.0, std.math.pow(f32, 1100 * @max(tol, 1e-6) / @max(r, 1e-6), 0.25));
    return @intFromFloat(std.math.clamp(@ceil(@abs(sweep) / max_step), 1, 32));
}

// ───────────── 测试 ─────────────

/// 测试用：按非零环绕数判断点在不在轮廓里（二次曲线拍成折线算）
fn inside(curves: []const path.Curve, p: Vec2) bool {
    var winding: i32 = 0;
    for (curves) |c| {
        var prev = c[0];
        for (1..17) |i| {
            const t = @as(f32, @floatFromInt(i)) / 16;
            const u = 1 - t;
            const q = c[0] * @as(Vec2, @splat(u * u)) + c[1] * @as(Vec2, @splat(2 * u * t)) + c[2] * @as(Vec2, @splat(t * t));
            if ((prev[1] <= p[1]) != (q[1] <= p[1])) {
                const x = prev[0] + (p[1] - prev[1]) / (q[1] - prev[1]) * (q[0] - prev[0]);
                if (x > p[0]) winding += if (q[1] > prev[1]) 1 else -1;
            }
            prev = q;
        }
    }
    return winding != 0;
}

test "描边：直线是带圆头的胶囊" {
    const t = std.testing;
    var b: path.Builder = .init(t.allocator, 0.01);
    defer b.deinit();
    try stroke(&b, &.{ .{ .move = .{ 2, 5 } }, .{ .line = .{ 10, 5 } } }, 2, 0.01);
    const c = try b.finish();
    try t.expect(inside(c, .{ 6, 5 }));
    try t.expect(inside(c, .{ 6, 5.9 }));
    try t.expect(!inside(c, .{ 6, 6.1 }));
    // 圆头：端点外 0.9 在里面，1.1 在外面；角上（端点外斜 45° 距离 1.1）在外面
    try t.expect(inside(c, .{ 1.1, 5 }));
    try t.expect(!inside(c, .{ 0.9, 5 }));
    try t.expect(!inside(c, .{ 10 + 0.8, 5 + 0.8 }));
    try t.expect(inside(c, .{ 10 + 0.6, 5 + 0.6 }));
}

test "虚线：按弧长切成实线段和间隔，过拐角接着数；闭合的闭合段也切" {
    const t = std.testing;
    // 往右 10、再往下 10，实 4 空 2：实 [0,4] [6,10]（到拐角）[12,16] [18,20]；线宽 0.4（半圆头 0.2）
    const cmds = [_]Cmd{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 10, 0 } }, .{ .line = .{ 10, 10 } } };
    var b: path.Builder = .init(t.allocator, 0.01);
    defer b.deinit();
    try strokeStyled(&b, &cmds, 0.4, 0.01, 1, .{ 4, 2 });
    const c = try b.finish();
    try t.expect(inside(c, .{ 2, 0 }));
    try t.expect(!inside(c, .{ 5, 0 }));
    try t.expect(inside(c, .{ 8, 0 }));
    try t.expect(inside(c, .{ 10, 0.1 })); // 拐角在第二段里
    try t.expect(!inside(c, .{ 10, 1 }));
    try t.expect(inside(c, .{ 10, 4 }));
    try t.expect(!inside(c, .{ 10, 7 }));
    try t.expect(inside(c, .{ 10, 9 }));
    // 闭合的方框（周长 40，实 6 空 4）：回到起点的闭合段上也有实线 [30,36]、间隔 [36,40]
    var b2: path.Builder = .init(t.allocator, 0.01);
    defer b2.deinit();
    try strokeStyled(&b2, &.{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 10, 0 } }, .{ .line = .{ 10, 10 } }, .{ .line = .{ 0, 10 } }, .close }, 0.4, 0.01, 1, .{ 6, 4 });
    const c2 = try b2.finish();
    try t.expect(inside(c2, .{ 0, 7 }));
    try t.expect(!inside(c2, .{ 0, 2 }));
}

test "描线进度：按弧长只描前一段，折线过了拐角接着画；0 什么都不画" {
    const t = std.testing;
    // 先往右 10、再往下 10：总长 20
    const cmds = [_]Cmd{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 10, 0 } }, .{ .line = .{ 10, 10 } } };
    {
        var b: path.Builder = .init(t.allocator, 0.01);
        defer b.deinit();
        try strokeTrimmed(&b, &cmds, 2, 0.01, 0.25);
        const c = try b.finish();
        try t.expect(inside(c, .{ 4, 0 }));
        try t.expect(!inside(c, .{ 7, 0 }));
        try t.expect(!inside(c, .{ 10, 5 }));
    }
    {
        var b: path.Builder = .init(t.allocator, 0.01);
        defer b.deinit();
        try strokeTrimmed(&b, &cmds, 2, 0.01, 0.75);
        const c = try b.finish();
        try t.expect(inside(c, .{ 7, 0 }));
        try t.expect(inside(c, .{ 10, 4 }));
        try t.expect(!inside(c, .{ 10, 7 }));
    }
    var b: path.Builder = .init(t.allocator, 0.01);
    defer b.deinit();
    try strokeTrimmed(&b, &cmds, 2, 0.01, 0);
    try t.expectEqual(@as(usize, 0), (try b.finish()).len);
}

test "描边：折线的外侧拐角是圆角，内侧重叠处不挖洞" {
    const t = std.testing;
    var b: path.Builder = .init(t.allocator, 0.01);
    defer b.deinit();
    // 先往右、再往下的直角（y 向下）：外侧在右上
    try stroke(&b, &.{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 10, 0 } }, .{ .line = .{ 10, 10 } } }, 2, 0.01);
    const c = try b.finish();
    try t.expect(inside(c, .{ 10.6, -0.6 })); // 圆角里
    try t.expect(!inside(c, .{ 10.8, -0.8 })); // 方角才有的部分
    try t.expect(inside(c, .{ 9.5, 0.5 })); // 内侧重叠
    try t.expect(inside(c, .{ 10, 5 }));
}

test "描边：闭合的圆是一个环，中间是空的；单点画成圆点" {
    const t = std.testing;
    var b: path.Builder = .init(t.allocator, 0.01);
    defer b.deinit();
    const k = 8 * 0.5522848;
    try stroke(&b, &.{
        .{ .move = .{ 20, 12 } },
        .{ .cubic = .{ .{ 20, 12 + k }, .{ 12 + k, 20 }, .{ 12, 20 } } },
        .{ .cubic = .{ .{ 12 - k, 20 }, .{ 4, 12 + k }, .{ 4, 12 } } },
        .{ .cubic = .{ .{ 4, 12 - k }, .{ 12 - k, 4 }, .{ 12, 4 } } },
        .{ .cubic = .{ .{ 12 + k, 4 }, .{ 20, 12 - k }, .{ 20, 12 } } },
        .close,
    }, 2, 0.01);
    const c = try b.finish();
    try t.expect(!inside(c, .{ 12, 12 }));
    try t.expect(inside(c, .{ 20, 12 }));
    try t.expect(inside(c, .{ 12, 4.8 }));
    try t.expect(!inside(c, .{ 12, 2.8 }));
    try t.expect(!inside(c, .{ 12, 9.2 }));
    b.reset();
    try stroke(&b, &.{ .{ .move = .{ 5, 5 } }, .{ .line = .{ 5, 5 } } }, 2, 0.01);
    const d = try b.finish();
    try t.expect(inside(d, .{ 5.9, 5 }));
    try t.expect(!inside(d, .{ 6.1, 5 }));
}
