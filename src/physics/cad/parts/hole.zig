//! 孔（给体的 subtract 用的刀具形状）：直孔、沉头孔、沉头（锥）孔，盲孔底部带 118° 的钻尖。
//! 一条两头在轴上的轮廓转一圈（profile.solidOfRevolution）；轮廓从孔口往外多伸出一点（直径的 10%），
//! 和零件表面不共面（布尔里共面重合的边界还不支持）。
//! 尺寸可以按螺钉给：`forScrew` 按 ISO 273 中等配合的通孔（1.1 d，取整到 0.5）和内六角圆柱头螺钉（ISO 4762）
//! 的沉头（直径≈ 1.5 d + 1、深 = d，常见设计手册的取法）。
//! 螺纹孔（`forThread`）按简化画法只造底孔：孔径是攻丝底孔 d − P（ISO 261 粗牙螺距），孔口 90° 倒角到大径，
//! 盲孔的钻深比螺纹长 3 个螺距（螺纹收尾，常见手册的取法）；螺纹的大径记在 thread 里（出图、明细表用）。
const std = @import("std");
const profile = @import("profile.zig");
const Vec3 = @Vector(3, f64);
const Model = @import("../model/sweep.zig").Model;
const Solid = @import("../model/sweep.zig").Solid;

pub const Hole = struct {
    /// 孔口中心（在零件表面上）、钻进去的方向
    center: Vec3 = .{ 0, 0, 0 },
    axis: Vec3 = .{ 0, 0, -1 },
    /// 孔径、深度（到圆柱部分的底，不含钻尖）；through 是通孔（不带钻尖，深度写大一点穿透零件）
    diameter: f64,
    depth: f64,
    through: bool = false,
    /// 沉头：直径和深度（0 是没有）
    counterbore_diameter: f64 = 0,
    counterbore_depth: f64 = 0,
    /// 锥形沉头：孔口处的直径（0 是没有，锥角 90°）
    countersink_diameter: f64 = 0,
    /// 螺纹孔的公称直径（只记下来，形状是底孔；0 是光孔）
    thread: f64 = 0,

    /// 螺纹孔（简化画法）：公称直径 d、螺纹长 length；底孔 d − P，孔口 90° 倒角到 d，盲孔钻深 length + 3P
    pub fn forThread(center: Vec3, axis: Vec3, d: f64, length: f64, through: bool) Hole {
        const p = coarsePitch(d);
        return .{ .center = center, .axis = axis, .diameter = d - p, .depth = if (through) length else length + 3 * p, .through = through, .countersink_diameter = d, .thread = d };
    }

    /// 螺钉用的孔：通孔 1.1 d（取整到 0.5）；counterbore 时加内六角圆柱头的沉头
    pub fn forScrew(center: Vec3, axis: Vec3, d: f64, depth: f64, counterbore: bool) Hole {
        var h: Hole = .{ .center = center, .axis = axis, .diameter = @ceil(1.1 * d * 2) / 2, .depth = depth, .through = true };
        if (counterbore) {
            h.counterbore_diameter = @ceil((1.5 * d + 1) * 2) / 2;
            h.counterbore_depth = d;
        }
        return h;
    }
};

/// ISO 261 粗牙螺距（M1.6～M36）；不在表里的取不大于它的最大一档
pub fn coarsePitch(d: f64) f64 {
    const table = [_][2]f64{
        .{ 1.6, 0.35 }, .{ 2, 0.4 },   .{ 2.5, 0.45 }, .{ 3, 0.5 },  .{ 4, 0.7 },  .{ 5, 0.8 },  .{ 6, 1 },
        .{ 8, 1.25 },   .{ 10, 1.5 },  .{ 12, 1.75 },  .{ 14, 2 },   .{ 16, 2 },   .{ 18, 2.5 }, .{ 20, 2.5 },
        .{ 22, 2.5 },   .{ 24, 3 },    .{ 27, 3 },     .{ 30, 3.5 }, .{ 33, 3.5 }, .{ 36, 4 },
    };
    var p = table[0][1];
    for (table) |e| if (e[0] <= d + 1e-9) {
        p = e[1];
    };
    return p;
}

pub const Error = profile.Error || error{BadHole};

/// 孔的刀具实体
pub fn hole(m: *Model, h: Hole) Error!Solid {
    const r = h.diameter / 2;
    if (!(r > 0) or !(h.depth > 0)) return error.BadHole;
    if (h.counterbore_diameter > 0 and !(h.counterbore_diameter > h.diameter and h.counterbore_depth > 0 and h.counterbore_depth < h.depth)) return error.BadHole;
    if (h.countersink_diameter > 0 and !(h.countersink_diameter > h.diameter)) return error.BadHole;
    const f = profile.Frame.init(h.center, h.axis);
    // 孔口外伸出一点，不和表面共面
    const out = -0.1 * h.diameter;
    var segs: std.ArrayList(profile.Seg) = .empty;
    defer segs.deinit(m.gpa);
    const gpa = m.gpa;
    if (h.counterbore_diameter > 0) {
        const rc = h.counterbore_diameter / 2;
        try segs.appendSlice(gpa, &.{ .{ .to = f.rz(rc, out) }, .{ .to = f.rz(rc, h.counterbore_depth) }, .{ .to = f.rz(r, h.counterbore_depth) } });
    } else if (h.countersink_diameter > 0) {
        // 90° 锥：半径每深 1 缩 1；伸出去的那段顺着锥面再大一点
        const rs = h.countersink_diameter / 2;
        try segs.appendSlice(gpa, &.{ .{ .to = f.rz(rs - out, out) }, .{ .to = f.rz(r, rs - r) } });
    } else {
        try segs.append(gpa, .{ .to = f.rz(r, out) });
    }
    try segs.append(gpa, .{ .to = f.rz(r, h.depth) });
    // 盲孔的钻尖：顶角 118°（锥高 = r / tan 59°）
    const tip = if (h.through) 0 else r / @tan(std.math.degreesToRadians(59.0));
    try segs.append(gpa, .{ .to = f.rz(0, h.depth + tip) });
    var w = try profile.wire(m, f.rz(0, out), segs.items);
    defer w.deinit(gpa);
    return profile.solidOfRevolution(m, f, w.items);
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");

test "孔：盲孔（带钻尖）、沉头孔、锥形沉头孔的刀具体积按分段算得上；M8 螺钉的孔是 9 / 沉头 13" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const pi = std.math.pi;
    // 盲孔 ø6 深 10：孔口外 0.6 + 圆柱 10 + 钻尖锥
    var a = try hole(&m, .{ .center = .{ 5, 5, 20 }, .diameter = 6, .depth = 10 });
    defer a.deinit(testing.allocator);
    const tip = 3.0 / @tan(std.math.degreesToRadians(59.0));
    const va = (try mesh.tessellate.solidVolume(&m, &a, 0.005)).?;
    try testing.expectApproxEqRel(pi * 9 * 10.6 + pi * 9 * tip / 3.0, va, 2e-3);
    // M8 沉头：孔 9、沉头 13 深 8，通孔深 20
    const hc = Hole.forScrew(.{ 0, 0, 0 }, .{ 0, 0, -1 }, 8, 20, true);
    try testing.expectApproxEqAbs(@as(f64, 9), hc.diameter, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 13), hc.counterbore_diameter, 1e-12);
    var b = try hole(&m, hc);
    defer b.deinit(testing.allocator);
    const vb = (try mesh.tessellate.solidVolume(&m, &b, 0.005)).?;
    try testing.expectApproxEqRel(pi * 6.5 * 6.5 * (8 + 0.9) + pi * 4.5 * 4.5 * 12, vb, 2e-3);
    // 锥形沉头：孔 6、口 12（锥深 3），通孔深 10，孔口外伸出 0.6（半径到 6.6）
    var c = try hole(&m, .{ .diameter = 6, .depth = 10, .through = true, .countersink_diameter = 12 });
    defer c.deinit(testing.allocator);
    const vc = (try mesh.tessellate.solidVolume(&m, &c, 0.005)).?;
    const cone = pi * 3.6 / 3.0 * (6.6 * 6.6 + 6.6 * 3 + 9);
    try testing.expectApproxEqRel(cone + pi * 9 * 7, vc, 2e-3);
    try testing.expectError(error.BadHole, hole(&m, .{ .diameter = 6, .depth = 10, .counterbore_diameter = 4, .counterbore_depth = 2 }));
}

test "螺纹孔：M8 的底孔 6.75、孔口倒角到 8、盲孔钻深多 3 个螺距；M10 螺距 1.5，表外的 M7 取 M6 的 1" {
    const h = Hole.forThread(.{ 0, 0, 0 }, .{ 0, 0, -1 }, 8, 12, false);
    try testing.expectApproxEqAbs(@as(f64, 6.75), h.diameter, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 8), h.countersink_diameter, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 12 + 3 * 1.25), h.depth, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1.5), coarsePitch(10), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1), coarsePitch(7), 1e-12);
    var m = Model.init(testing.allocator);
    defer m.deinit();
    var s = try hole(&m, h);
    defer s.deinit(testing.allocator);
    try testing.expect((try mesh.tessellate.solidVolume(&m, &s, 0.01)).? > 0);
}
