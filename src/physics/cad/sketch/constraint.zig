//! 草图的实体和约束。实体只引用参数的下标（点 = 两个连续参数 x、y；圆的半径一个参数），
//! 约束的残差用对偶数写一遍（core.math.dual），值和雅可比的一行一起得到。
//!
//! 约束种类参考 SolveSpace / FreeCAD planegcs 的常用集合（只读算法，没有拷代码）：
//! 重合、固定、水平 / 竖直（线或两点）、距离（点点、点线）、点在线上 / 圆上、平行、垂直、相等长度 / 半径、
//! 相切（线圆、圆圆）、长度、半径、角度、中点、对称。带符号的量（点线距离、相切的侧）在建约束时按当前位置定，
//! 之后不会因为求解翻到另一边。
const std = @import("std");
const dual = @import("core").math.dual;
/// 一个约束最多牵涉的参数个数（两条线 = 4 个点 = 8 个坐标）
pub const max_vars = 8;
pub const D = dual.Dual(max_vars);
const V2 = dual.V2(D);

pub const PointId = enum(u32) { _ };
pub const LineId = enum(u32) { _ };
pub const CircleId = enum(u32) { _ };
pub const ArcId = enum(u32) { _ };

/// 点：参数 x 在 param、y 在 param + 1
pub const Point = struct { param: u32 };
pub const Line = struct { a: PointId, b: PointId };
/// 圆：圆心和半径参数
pub const Circle = struct { center: PointId, radius: u32 };
/// 圆弧：圆心、起点、终点（逆时针），半径是圆心到起点的距离；终点到圆心的距离由一个内部约束保持相等
pub const Arc = struct { center: PointId, start: PointId, end: PointId };

/// 样条：控制点是草图点（Sketch.spline_points[first .. first + count]），三次、两端夹紧的均匀 B 样条（控制点少于 4 个时降次），
/// 经过首尾两个控制点：端点和别的线重合就是约束控制点，样条本身不带约束
pub const SplineId = enum(u32) { _ };
pub const Spline = struct { first: u32, count: u32 };

/// 有圆心和半径的东西（圆或圆弧）
pub const Round = union(enum) { circle: CircleId, arc: ArcId };

pub const Constraint = union(enum) {
    coincident: [2]PointId,
    fixed: struct { p: PointId, at: [2]f64 },
    horizontal: LineId,
    vertical: LineId,
    horizontal_points: [2]PointId,
    vertical_points: [2]PointId,
    distance: struct { a: PointId, b: PointId, value: f64 },
    /// 带符号：在线的左侧为正（建时按当前位置定号）
    distance_point_line: struct { p: PointId, l: LineId, value: f64 },
    point_on_line: struct { p: PointId, l: LineId },
    point_on_round: struct { p: PointId, r: Round },
    parallel: [2]LineId,
    perpendicular: [2]LineId,
    equal_length: [2]LineId,
    equal_radius: [2]Round,
    /// side：圆心在线左侧为 +1、右侧 -1
    tangent_line: struct { l: LineId, r: Round, side: f64 },
    /// inner：内切（半径差）还是外切（半径和）
    tangent_rounds: struct { a: Round, b: Round, inner: bool },
    length: struct { l: LineId, value: f64 },
    radius: struct { r: Round, value: f64 },
    /// 从 a 的方向逆时针转到 b 的方向的角（弧度）
    angle: struct { a: LineId, b: LineId, value: f64 },
    midpoint: struct { p: PointId, l: LineId },
    /// a、b 关于线 l 对称
    symmetric: struct { a: PointId, b: PointId, l: LineId },
    /// 圆弧的终点在圆上（加圆弧时自动加，不给用户看）
    arc_end: ArcId,

    /// 残差个数
    pub fn rows(c: Constraint) usize {
        return switch (c) {
            .coincident, .fixed, .midpoint, .symmetric => 2,
            else => 1,
        };
    }

    pub const docs = .{
        .coincident = "两点重合",
        .fixed = "点固定在给定位置",
        .horizontal = "线水平",
        .vertical = "线竖直",
        .distance = "两点距离",
        .distance_point_line = "点到线的距离（带符号）",
        .point_on_line = "点在线（的延长线）上",
        .point_on_round = "点在圆 / 圆弧上",
        .parallel = "两线平行",
        .perpendicular = "两线垂直",
        .equal_length = "两线等长",
        .equal_radius = "等半径",
        .tangent_line = "线和圆相切",
        .tangent_rounds = "两圆相切",
        .length = "线长",
        .radius = "半径",
        .angle = "两线夹角",
        .midpoint = "点在线段中点",
        .symmetric = "两点关于线对称",
    };
};

/// 求值用的上下文：实体表和当前参数
pub const Eval = struct {
    points: []const Point,
    lines: []const Line,
    circles: []const Circle,
    arcs: []const Arc,
    x: []const f64,
    /// 局部变量 → 全局参数下标
    vars: [max_vars]u32 = undefined,
    n: usize = 0,

    /// 参数 i 作为局部变量（同一个参数出现两次用同一个局部变量）
    fn v(e: *Eval, i: u32) D {
        for (e.vars[0..e.n], 0..) |g, k| if (g == i) return D.variable(e.x[i], k);
        std.debug.assert(e.n < max_vars);
        e.vars[e.n] = i;
        e.n += 1;
        return D.variable(e.x[i], e.n - 1);
    }
    fn p(e: *Eval, id: PointId) V2 {
        const k = e.points[@intFromEnum(id)].param;
        return .{ .x = e.v(k), .y = e.v(k + 1) };
    }
    fn line(e: *Eval, id: LineId) [2]V2 {
        const l = e.lines[@intFromEnum(id)];
        return .{ e.p(l.a), e.p(l.b) };
    }
    fn round(e: *Eval, r: Round) struct { c: V2, r: D } {
        switch (r) {
            .circle => |id| {
                const ci = e.circles[@intFromEnum(id)];
                return .{ .c = e.p(ci.center), .r = e.v(ci.radius) };
            },
            .arc => |id| {
                const a = e.arcs[@intFromEnum(id)];
                const c = e.p(a.center);
                return .{ .c = c, .r = e.p(a.start).sub(c).length() };
            },
        }
    }

    /// 约束的残差（1 或 2 个），并把用到的参数记在 vars[0..n]
    pub fn residuals(e: *Eval, c: Constraint, out: *[2]D) void {
        e.n = 0;
        switch (c) {
            .coincident => |q| {
                const d = e.p(q[0]).sub(e.p(q[1]));
                out.* = .{ d.x, d.y };
            },
            .fixed => |f| {
                const a = e.p(f.p);
                out.* = .{ a.x.subC(f.at[0]), a.y.subC(f.at[1]) };
            },
            .horizontal => |l| {
                const s = e.line(l);
                out[0] = s[1].y.sub(s[0].y);
            },
            .vertical => |l| {
                const s = e.line(l);
                out[0] = s[1].x.sub(s[0].x);
            },
            .horizontal_points => |q| out[0] = e.p(q[1]).y.sub(e.p(q[0]).y),
            .vertical_points => |q| out[0] = e.p(q[1]).x.sub(e.p(q[0]).x),
            .distance => |d| out[0] = e.p(d.b).sub(e.p(d.a)).length().subC(d.value),
            .distance_point_line => |d| out[0] = signedDistance(e.p(d.p), e.line(d.l)).subC(d.value),
            .point_on_line => |q| out[0] = signedDistance(e.p(q.p), e.line(q.l)),
            .point_on_round => |q| {
                const pt = e.p(q.p);
                const r = e.round(q.r);
                out[0] = pt.sub(r.c).length().sub(r.r);
            },
            .parallel => |q| {
                const a = e.line(q[0]);
                const b = e.line(q[1]);
                const da = a[1].sub(a[0]);
                const db = b[1].sub(b[0]);
                out[0] = da.cross(db).div(da.length().mul(db.length()));
            },
            .perpendicular => |q| {
                const a = e.line(q[0]);
                const b = e.line(q[1]);
                const da = a[1].sub(a[0]);
                const db = b[1].sub(b[0]);
                out[0] = da.dot(db).div(da.length().mul(db.length()));
            },
            .equal_length => |q| {
                const a = e.line(q[0]);
                const b = e.line(q[1]);
                out[0] = a[1].sub(a[0]).length().sub(b[1].sub(b[0]).length());
            },
            .equal_radius => |q| out[0] = e.round(q[0]).r.sub(e.round(q[1]).r),
            .tangent_line => |t| {
                const s = e.line(t.l);
                const r = e.round(t.r);
                out[0] = signedDistance(r.c, s).sub(r.r.scale(t.side));
            },
            .tangent_rounds => |t| {
                const a = e.round(t.a);
                const b = e.round(t.b);
                const d = b.c.sub(a.c).length();
                // 内切：圆心距 = |ra - rb|（不区分哪个在里面）；外切：= ra + rb
                const dr = a.r.sub(b.r);
                out[0] = if (t.inner) d.sub(dr.mul(dr).sqrt()) else d.sub(a.r.add(b.r));
            },
            .length => |l| {
                const s = e.line(l.l);
                out[0] = s[1].sub(s[0]).length().subC(l.value);
            },
            .radius => |r| out[0] = e.round(r.r).r.subC(r.value),
            .angle => |a| {
                const la = e.line(a.a);
                const lb = e.line(a.b);
                const da = la[1].sub(la[0]);
                const db = lb[1].sub(lb[0]);
                // sin(θ_b - θ_a - value) = 0 写成 (da × db) cos v - (da · db) sin v，再除以长度（不跳 2π）
                const cv = @cos(a.value);
                const sv = @sin(a.value);
                out[0] = da.cross(db).scale(cv).sub(da.dot(db).scale(sv)).div(da.length().mul(db.length()));
            },
            .midpoint => |m| {
                const s = e.line(m.l);
                const mid = s[0].add(s[1]).scale(0.5);
                const d = e.p(m.p).sub(mid);
                out.* = .{ d.x, d.y };
            },
            .symmetric => |s| {
                const l = e.line(s.l);
                const a = e.p(s.a);
                const b = e.p(s.b);
                const mid = a.add(b).scale(0.5);
                const dir = l[1].sub(l[0]);
                out.* = .{ signedDistance(mid, l), b.sub(a).dot(dir).div(dir.length()) };
            },
            .arc_end => |id| {
                const a = e.arcs[@intFromEnum(id)];
                const ctr = e.p(a.center);
                out[0] = e.p(a.end).sub(ctr).length().sub(e.p(a.start).sub(ctr).length());
            },
        }
    }
};

/// 点到有向线的带符号距离（左侧为正）
fn signedDistance(pt: V2, l: [2]V2) D {
    const d = l[1].sub(l[0]);
    return d.cross(pt.sub(l[0])).div(d.length());
}
