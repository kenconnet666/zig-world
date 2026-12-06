//! 圆柱螺旋压缩 / 拉伸弹簧：圆截面的钢丝沿螺旋线扫掠（builder.screwSweep），按中径 D、丝径 d、节距 p、圈数 n 造。
//! 截面垂直于螺旋线的切向（钢丝是真的圆）；两头不并紧、不磨平（自己定的：装配和仿真里弹簧的作用是作用器，
//! 这里只管外形和质量）。刚度按 k = G d⁴ / (8 D³ n)（钢 G = 79.3 GPa），给作用器填参数用。
const std = @import("std");
const math = @import("core").math;
const profile = @import("profile.zig");
const builder = @import("../model/builder.zig");
const primitive = @import("../model/primitive.zig");
const sweep = @import("../model/sweep.zig");
const base = @import("../geom/root.zig").base;
const Vec3 = @Vector(3, f64);
const Model = sweep.Model;
const Solid = sweep.Solid;

pub const Spring = struct {
    /// 弹簧底端的中心、轴向（单位向量）
    center: Vec3 = .{ 0, 0, 0 },
    axis: Vec3 = .{ 0, 0, 1 },
    /// 中径 D（钢丝中心线的直径）、丝径 d、节距 p（每圈沿轴走多少）、圈数 n（可以是小数）
    mean_diameter: f64,
    wire: f64,
    pitch: f64,
    turns: f64,
    /// 左旋
    left_hand: bool = false,

    /// 自由长度（底端到顶端，含丝径）
    pub fn freeLength(s: Spring) f64 {
        return s.pitch * s.turns + s.wire;
    }

    /// 刚度（N/mm）：k = G d⁴ / (8 D³ n)，G 按 MPa（钢 79300）
    pub fn stiffness(s: Spring, shear_modulus: f64) f64 {
        return shear_modulus * std.math.pow(f64, s.wire, 4) / (8 * std.math.pow(f64, s.mean_diameter, 3) * s.turns);
    }

    /// 钢丝的长度（螺旋线弧长）
    pub fn wireLength(s: Spring) f64 {
        return s.turns * std.math.hypot(std.math.pi * s.mean_diameter, s.pitch);
    }
};

pub fn spring(m: *Model, s: Spring) (profile.Error || error{BadSpring})!Solid {
    if (!(s.mean_diameter > s.wire) or !(s.wire > 0) or !(s.pitch > s.wire) or !(s.turns > 0)) return error.BadSpring;
    const f = profile.Frame.init(s.center, s.axis);
    const r = s.mean_diameter / 2;
    const sign: f64 = if (s.left_hand) -1 else 1;
    // 钢丝从 x 轴上起，切向 = 绕轴转的方向 × 周长 + 轴向 × 节距；截面是垂直于切向的圆
    const start = f.rz(r, s.wire / 2);
    const tangent = math.normalize(base.mulS(f.y, sign * std.math.tau * r) + base.mulS(f.z, s.pitch));
    // 截面圆上的起点取径向（x 和切向本来就垂直）
    var ring = try primitive.circle(m, start + base.mulS(f.x, s.wire / 2), start, tangent, 2);
    defer ring.deinit(m.gpa);
    const face = try profile.facing(m, try builder.attachPlane(m, &.{ring.items}), tangent);
    return builder.screwSweep(m, face, s.center, f.z, sign * std.math.tau * s.turns, s.pitch * s.turns);
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");

test "弹簧：中径 20、丝径 2、节距 6、圈数 2 的实体几何一致、网格封闭，体积 = 截面积 × 钢丝长（Pappus）；左旋一样大；参数不对报错" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const s: Spring = .{ .mean_diameter = 20, .wire = 2, .pitch = 6, .turns = 2 };
    var solid = try spring(&m, s);
    defer solid.deinit(testing.allocator);
    try testing.expect(try builder.shellIsGeometricConsistent(&m, solid.shells.items[0].items));
    const vol = (try mesh.tessellate.solidVolume(&m, &solid, 0.002)) orelse return error.TestUnexpectedResult;
    const want = std.math.pi * 1.0 * s.wireLength();
    try testing.expectApproxEqRel(want, vol, 2e-3);
    var left = try spring(&m, .{ .mean_diameter = 20, .wire = 2, .pitch = 6, .turns = 1, .left_hand = true });
    defer left.deinit(testing.allocator);
    const lv = (try mesh.tessellate.solidVolume(&m, &left, 0.002)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(want / 2, lv, 2e-3);
    // k = 79300 × 16 / (8 × 8000 × 2) = 9.9125 N/mm
    try testing.expectApproxEqRel(@as(f64, 9.9125), s.stiffness(79300), 1e-9);
    try testing.expectError(error.BadSpring, spring(&m, .{ .mean_diameter = 20, .wire = 2, .pitch = 1.5, .turns = 3 }));
}

test "螺旋扫掠：点连成的曲线贴着真螺旋线（每圈 32 个样点），终点正好是变换后的点" {
    const gpa = testing.allocator;
    const s = sweep.Screw.init(.{ 0, 0, 0 }, .{ 0, 0, 1 }, 3 * std.math.tau, 18, 32);
    var c = try s.connectPoints(gpa, .{ 10, 0, 0 }, .{ 10, 0, 18 });
    defer c.deinit(gpa);
    var worst: f64 = 0;
    for (0..601) |i| {
        const f = @as(f64, @floatFromInt(i)) / 600;
        const p = c.bspline.subs(f);
        // 真螺旋线上同一高度的点到轴的距离是 10、转角 = 高度 / 6 × 2π
        const ang = p[2] / 6 * std.math.tau;
        worst = @max(worst, math.length(p - Vec3{ 10 * @cos(ang), 10 * @sin(ang), p[2] }));
    }
    // 实测 4.9e-5（半径的 5e-6）
    try testing.expect(worst < 1e-4);
    try testing.expect(base.near(c.bspline.subs(1), Vec3{ 10, 0, 18 }));
}
