//! 液压缸（单活塞杆、双作用）：缸筒和活塞杆是两个零件（装配里用滑动关节连起来），按缸径 D、杆径 d、行程造。
//! 其余尺寸按常见比例估（自己定的）：缸壁 0.15 D、后端盖 0.4 D、导向套 0.6 D、活塞厚 0.5 D；
//! 缸筒长 = 后端盖 + 活塞 + 行程 + 导向套，缸筒里是空的油腔（质量对）；杆伸出 extension 时活塞离后端盖 extension，
//! 杆端在缸筒前端外 extension + d。两个都是两头在轴上的开轮廓绕轴一圈，活塞和缸壁、杆和导向套都留间隙、不相交。
//! 耳环 / 铰接座不造：装配里的销轴直接放在两端的轴线上。
const std = @import("std");
const profile = @import("profile.zig");
const Vec3 = @Vector(3, f64);
const Model = @import("../model/sweep.zig").Model;
const Solid = @import("../model/sweep.zig").Solid;

pub const Cylinder = struct {
    /// 后端（缸底）中心、沿杆伸出方向的轴向
    base: Vec3 = .{ 0, 0, 0 },
    axis: Vec3 = .{ 0, 0, 1 },
    /// 缸径 D、杆径 d、行程、当前伸出量（0～行程）
    bore: f64,
    rod: f64,
    stroke: f64,
    extension: f64 = 0,

    fn wall(c: Cylinder) f64 {
        return 0.15 * c.bore;
    }
    fn cap(c: Cylinder) f64 {
        return 0.4 * c.bore;
    }
    fn gland(c: Cylinder) f64 {
        return 0.6 * c.bore;
    }
    fn piston(c: Cylinder) f64 {
        return 0.5 * c.bore;
    }
    /// 缸筒长
    pub fn barrelLength(c: Cylinder) f64 {
        return c.cap() + c.piston() + c.stroke + c.gland();
    }
    /// 两端销轴（缸底和杆端）的距离
    pub fn pinDistance(c: Cylinder) f64 {
        return c.barrelLength() + c.extension + c.rod;
    }
};

pub const Error = profile.Error || error{BadCylinder};

fn check(c: Cylinder) Error!void {
    if (!(c.bore > 0) or !(c.rod > 0) or !(c.rod < c.bore) or !(c.stroke > 0) or !(c.extension >= 0) or !(c.extension <= c.stroke)) return error.BadCylinder;
}

/// 缸筒：外壁 + 后端盖 + 前端导向套，中间是油腔
pub fn barrel(m: *Model, c: Cylinder) Error!Solid {
    try check(c);
    const f = profile.Frame.init(c.base, c.axis);
    const len = c.barrelLength();
    const ro = c.bore / 2 + c.wall();
    // 导向套的孔比杆大 2%
    const rg = c.rod / 2 * 1.02;
    var w = try profile.wire(m, f.rz(0, 0), &.{
        .{ .to = f.rz(ro, 0) },
        .{ .to = f.rz(ro, len) },
        .{ .to = f.rz(rg, len) },
        .{ .to = f.rz(rg, len - c.gland()) },
        .{ .to = f.rz(c.bore / 2, len - c.gland()) },
        .{ .to = f.rz(c.bore / 2, c.cap()) },
        .{ .to = f.rz(0, c.cap()) },
    });
    defer w.deinit(m.gpa);
    return profile.solidOfRevolution(m, f, w.items);
}

/// 活塞杆：活塞（比缸径小 2%）+ 杆
pub fn rod(m: *Model, c: Cylinder) Error!Solid {
    try check(c);
    const f = profile.Frame.init(c.base, c.axis);
    const z0 = c.cap() + c.extension;
    const z1 = z0 + c.piston();
    const end = c.pinDistance();
    const rp = c.bore / 2 * 0.98;
    var w = try profile.wire(m, f.rz(0, z0), &.{
        .{ .to = f.rz(rp, z0) },
        .{ .to = f.rz(rp, z1) },
        .{ .to = f.rz(c.rod / 2, z1) },
        .{ .to = f.rz(c.rod / 2, end) },
        .{ .to = f.rz(0, end) },
    });
    defer w.deinit(m.gpa);
    return profile.solidOfRevolution(m, f, w.items);
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");

test "液压缸：缸筒和活塞杆的体积按分段的圆柱算得上，伸出量改变杆的位置不改变体积；参数不对报错" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const c: Cylinder = .{ .base = .{ 0, 0, 100 }, .axis = .{ 1, 0, 0 }, .bore = 40, .rod = 20, .stroke = 100, .extension = 30 };
    const pi = std.math.pi;
    var b = try barrel(&m, c);
    defer b.deinit(testing.allocator);
    const len = c.barrelLength();
    const ro = 20.0 + 6;
    const rg = 10.0 * 1.02;
    const want_b = pi * ro * ro * len - pi * 20 * 20 * (len - 16 - 24) - pi * rg * rg * 24;
    const vb = (try mesh.tessellate.solidVolume(&m, &b, 0.005)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(want_b, vb, 2e-3);
    var r = try rod(&m, c);
    defer r.deinit(testing.allocator);
    const rp = 20.0 * 0.98;
    const want_r = pi * rp * rp * 20 + pi * 10 * 10 * (c.pinDistance() - 16 - 30 - 20);
    const vr = (try mesh.tessellate.solidVolume(&m, &r, 0.005)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(want_r, vr, 2e-3);
    try testing.expectApproxEqAbs(len + 30 + 20, c.pinDistance(), 1e-12);
    try testing.expectError(error.BadCylinder, barrel(&m, .{ .bore = 20, .rod = 30, .stroke = 10 }));
    try testing.expectError(error.BadCylinder, rod(&m, .{ .bore = 40, .rod = 20, .stroke = 10, .extension = 11 }));
}
