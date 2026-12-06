//! 深沟球轴承（内径 d、外径 D、宽 B，同 ISO 15 的标注）：内圈、外圈和一圈钢球，一个多块的实体。
//! 内部尺寸没有标准，按常见比例估（自己定的，对照 6204：d 20 / D 47 / B 14 的球径 7.94）：
//! 球径 Dw = min(0.3 (D - d), 0.6 B)，节圆半径 rp = (d + D) / 4；两个圈的挡边在 rp ∓ 0.3 Dw，
//! 沟道是半径 0.52 Dw、和球同心的圆弧（沟曲率比 0.52 是深沟球轴承的典型值），所以钢球和两个圈处处留 0.02 Dw 的间隙、互不相交；
//! 球数按球间距不小于 1.35 Dw（保持架的位置，保持架本身不造）。
const std = @import("std");
const primitive = @import("../model/primitive.zig");
const profile = @import("profile.zig");
const base = @import("../geom/root.zig").base;
const Vec3 = @Vector(3, f64);
const Model = @import("../model/sweep.zig").Model;
const Solid = @import("../model/sweep.zig").Solid;

pub const Bearing = struct {
    /// 一侧端面的中心、轴向（轴承从端面沿它宽 B）
    center: Vec3 = .{ 0, 0, 0 },
    axis: Vec3 = .{ 0, 0, 1 },
    /// 内径 d、外径 D、宽 B
    bore: f64,
    outer: f64,
    width: f64,

    pub fn ballDiameter(b: Bearing) f64 {
        return @min(0.3 * (b.outer - b.bore), 0.6 * b.width);
    }
    pub fn pitchRadius(b: Bearing) f64 {
        return (b.bore + b.outer) / 4;
    }
    pub fn balls(b: Bearing) usize {
        const n: usize = @intFromFloat(@floor(std.math.tau * b.pitchRadius() / (1.35 * b.ballDiameter())));
        return @max(3, n);
    }
};

/// 深沟球轴承：两个圈是带沟道的矩形截面绕轴一圈，钢球均匀分在节圆上
pub fn ballBearing(m: *Model, b: Bearing) (profile.Error || error{BadBearing})!Solid {
    if (!(b.bore > 0) or !(b.outer > b.bore) or !(b.width > 0)) return error.BadBearing;
    const gpa = m.gpa;
    const f = profile.Frame.init(b.center, b.axis);
    const dw = b.ballDiameter();
    const rp = b.pitchRadius();
    const gr = 0.52 * dw;
    const inset = 0.3 * dw;
    const mid = b.width / 2;
    // 沟道弧和挡边的交点离中线的轴向距离
    const a = @sqrt(gr * gr - inset * inset);
    const ri = rp - inset;
    const ro = rp + inset;
    var parts: std.ArrayList(Solid) = .empty;
    defer {
        for (parts.items) |*p| p.deinit(gpa);
        parts.deinit(gpa);
    }
    // 内圈：内孔 → 挡边 → 沟道（凹进去）→ 挡边
    {
        var w = try profile.wire(m, f.rz(b.bore / 2, 0), &.{
            .{ .to = f.rz(ri, 0) },
            .{ .to = f.rz(ri, mid - a) },
            .{ .to = f.rz(ri, mid + a), .via = f.rz(rp - gr, mid) },
            .{ .to = f.rz(ri, b.width) },
            .{ .to = f.rz(b.bore / 2, b.width) },
            .{ .to = f.rz(b.bore / 2, 0) },
        });
        defer w.deinit(gpa);
        try parts.append(gpa, try profile.ring(m, f, w.items));
    }
    // 外圈
    {
        var w = try profile.wire(m, f.rz(ro, 0), &.{
            .{ .to = f.rz(b.outer / 2, 0) },
            .{ .to = f.rz(b.outer / 2, b.width) },
            .{ .to = f.rz(ro, b.width) },
            .{ .to = f.rz(ro, mid + a) },
            .{ .to = f.rz(ro, mid - a), .via = f.rz(rp + gr, mid) },
            .{ .to = f.rz(ro, 0) },
        });
        defer w.deinit(gpa);
        try parts.append(gpa, try profile.ring(m, f, w.items));
    }
    const n = b.balls();
    for (0..n) |i| {
        const t = std.math.tau * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
        try parts.append(gpa, try primitive.sphere(m, f.at(.{ rp * @cos(t), rp * @sin(t) }, mid), dw / 2));
    }
    return profile.gather(gpa, parts.items);
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");

test "深沟球轴承 6204：两个圈 + 一圈钢球，体积 = 圆环 - 两圈间的空隙 - 沟道（帕普斯）+ 钢球" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const b: Bearing = .{ .bore = 20, .outer = 47, .width = 14, .axis = .{ 0, 1, 0 } };
    var s = try ballBearing(&m, b);
    defer s.deinit(testing.allocator);
    // 每块都朝外（体积是正的）
    for (s.shells.items) |sh| {
        var one: Solid = .{};
        try one.shells.append(testing.allocator, sh);
        defer one.shells.deinit(testing.allocator);
        const v = (try mesh.tessellate.solidVolume(&m, &one, 0.005)) orelse return error.TestUnexpectedResult;
        try testing.expect(v > 0);
    }
    try testing.expectEqual(2 + b.balls(), s.shells.items.len);
    try testing.expect(b.balls() >= 7 and b.balls() <= 10);
    const vol = (try mesh.tessellate.solidVolume(&m, &s, 0.005)) orelse return error.TestUnexpectedResult;
    const pi = std.math.pi;
    const annulus = pi * (23.5 * 23.5 - 10 * 10) * 14;
    // 两个圈之间的空隙（不算沟道）
    const dw = b.ballDiameter();
    const gap = pi * ((b.pitchRadius() + 0.3 * dw) * (b.pitchRadius() + 0.3 * dw) - (b.pitchRadius() - 0.3 * dw) * (b.pitchRadius() - 0.3 * dw)) * 14;
    // 沟道：半径 gr 的圆在弦距 inset 外的弓形，内外两个弓形的形心对称地在 rp 两侧，合起来 4π rp A
    const gr = 0.52 * dw;
    const inset = 0.3 * dw;
    const seg = gr * gr * std.math.acos(inset / gr) - inset * @sqrt(gr * gr - inset * inset);
    const balls = @as(f64, @floatFromInt(b.balls())) * 4.0 / 3.0 * pi * std.math.pow(f64, dw / 2, 3);
    try testing.expectApproxEqRel(annulus - gap - 4 * pi * b.pitchRadius() * seg + balls, vol, 2e-3);
    try testing.expectError(error.BadBearing, ballBearing(&m, .{ .bore = 20, .outer = 10, .width = 5 }));
}
