//! 目标：刚体上的一个点（或整个姿态）跟着一条随时间的轨迹走（逆运动学）。等于连到一个移动的地面坐标系上的球关节 / 固定关节，
//! 解位置时和关节一起解：腿的自由度多于目标时取最小范数，少于时取最小二乘（够不着就尽量近）。步态生成的就是骨盆和各脚的目标。
//! 轨迹是关键帧：位置按 Catmull-Rom 插值（过每个关键帧、速度连续），转动按球面插值。
const std = @import("std");
const pose = @import("pose.zig");
const joint = @import("joint.zig");
const Vec3 = pose.Vec3;
const Quat = pose.Quat;

pub const Key = struct {
    t: f64,
    p: [3]f64,
    q: Quat = pose.identity,
};

/// 关键帧的轨迹（按时间排好；早于第一帧取第一帧，晚于最后一帧取最后一帧）
pub const Path = struct {
    keys: []const Key,

    fn segment(path: Path, t: f64) struct { i: usize, u: f64 } {
        const k = path.keys;
        if (k.len < 2 or t <= k[0].t) return .{ .i = 0, .u = 0 };
        if (t >= k[k.len - 1].t) return .{ .i = k.len - 2, .u = 1 };
        var i: usize = 0;
        while (i + 1 < k.len and k[i + 1].t <= t) i += 1;
        const dt = k[i + 1].t - k[i].t;
        return .{ .i = i, .u = if (dt > 0) (t - k[i].t) / dt else 0 };
    }

    pub fn position(path: Path, t: f64) Vec3 {
        const k = path.keys;
        if (k.len == 0) return .{ 0, 0, 0 };
        if (k.len == 1) return k[0].p;
        const s = path.segment(t);
        const p1: Vec3 = k[s.i].p;
        const p2: Vec3 = k[s.i + 1].p;
        // Catmull-Rom：两头用自己补
        const p0: Vec3 = if (s.i > 0) k[s.i - 1].p else p1;
        const p3: Vec3 = if (s.i + 2 < k.len) k[s.i + 2].p else p2;
        const u = s.u;
        const uu = u * u;
        const uuu = uu * u;
        const sp = pose.splat;
        return sp(0.5) * (p1 * sp(2) + (p2 - p0) * sp(u) + (p0 * sp(2) - p1 * sp(5) + p2 * sp(4) - p3) * sp(uu) + (p1 * sp(3) - p0 - p2 * sp(3) + p3) * sp(uuu));
    }

    pub fn rotation(path: Path, t: f64) Quat {
        const k = path.keys;
        if (k.len == 0) return pose.identity;
        if (k.len == 1) return k[0].q;
        const s = path.segment(t);
        return slerp(k[s.i].q, k[s.i + 1].q, s.u);
    }
};

fn slerp(a: Quat, b0: Quat, u: f64) Quat {
    var b = b0;
    var d = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
    if (d < 0) {
        b = .{ -b[0], -b[1], -b[2], -b[3] };
        d = -d;
    }
    if (d > 0.9995) return pose.normalize(.{ a[0] + (b[0] - a[0]) * u, a[1] + (b[1] - a[1]) * u, a[2] + (b[2] - a[2]) * u, a[3] + (b[3] - a[3]) * u });
    const th = std.math.acos(d);
    const s0 = @sin((1 - u) * th) / @sin(th);
    const s1 = @sin(u * th) / @sin(th);
    return .{ a[0] * s0 + b[0] * s1, a[1] * s0 + b[1] * s1, a[2] * s0 + b[2] * s1, a[3] * s0 + b[3] * s1 };
}

pub const Target = struct {
    name: []const u8 = "",
    body: u32,
    /// 刚体上的点和坐标系（相对质心、本体系）
    frame: joint.Frame = .{},
    /// point：点到轨迹的位置（3 行）；pose：坐标系到轨迹的位置和转动（6 行）
    kind: enum { point, pose } = .point,
    path: Path,
    /// 优先级：0 和关节一起必须满足（够不着时和其它 0 级的一起最小二乘）；数越大越次要，只在更重要的行的零空间里尽量满足（priority.zig）
    priority: u8 = 0,

    pub fn rows(t: Target) usize {
        return if (t.kind == .point) 3 else 6;
    }

    /// 时刻 t 轨迹给的世界坐标系（当成地面那边的配合坐标系）
    pub fn worldFrame(tg: Target, t: f64) joint.Frame {
        return .{ .origin = tg.path.position(t), .rotation = tg.path.rotation(t) };
    }
};

test "轨迹：过每个关键帧、中间平滑；转动按球面插值" {
    const tt = std.testing;
    const keys = [_]Key{
        .{ .t = 0, .p = .{ 0, 0, 0 } },
        .{ .t = 1, .p = .{ 1, 0, 0 }, .q = pose.axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0) },
        .{ .t = 2, .p = .{ 2, 1, 0 } },
    };
    const path: Path = .{ .keys = &keys };
    try tt.expectApproxEqAbs(@as(f64, 1), path.position(1)[0], 1e-12);
    try tt.expectApproxEqAbs(@as(f64, 2), path.position(5)[0], 1e-12);
    const mid = path.position(0.5);
    try tt.expect(mid[0] > 0.4 and mid[0] < 0.6);
    const q = path.rotation(0.5);
    const x = pose.rotate(q, .{ 1, 0, 0 });
    // 转了 45°
    try tt.expectApproxEqAbs(@sqrt(0.5), x[1], 1e-9);
}
