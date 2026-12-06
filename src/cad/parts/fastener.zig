//! 紧固件：六角头螺栓（ISO 4014 / 4017）、六角螺母（ISO 4032）。
//! 螺纹按简化画法不造出来（螺栓杆、螺母孔都是公称直径的圆柱，同各家 CAD 标准件库的默认显示）；头 / 螺母是对边宽 s 的正六棱柱，
//! 不倒角。对边宽、头高、螺母高没给时按标准查表（粗牙 M3～M36），表外的直径按 s = 1.5 d、k = 0.625 d、m = 0.85 d 估。
//! 螺栓的杆从头里一半的深度起，和头求并（不让两个面贴在一起：并的时候是圆柱穿过平面，最稳的情形）。
const std = @import("std");
const ops = @import("../ops/root.zig");
const primitive = @import("../model/primitive.zig");
const profile = @import("profile.zig");
const base = @import("../geom/root.zig").base;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const Model = @import("../model/sweep.zig").Model;
const Solid = @import("../model/sweep.zig").Solid;

/// 标准尺寸：公称直径 d、对边宽 s、螺栓头高 k、螺母高 m（mm）
const Size = struct { d: f64, s: f64, k: f64, m: f64 };
const sizes = [_]Size{
    .{ .d = 3, .s = 5.5, .k = 2, .m = 2.4 },     .{ .d = 4, .s = 7, .k = 2.8, .m = 3.2 },     .{ .d = 5, .s = 8, .k = 3.5, .m = 4.7 },
    .{ .d = 6, .s = 10, .k = 4, .m = 5.2 },      .{ .d = 8, .s = 13, .k = 5.3, .m = 6.8 },    .{ .d = 10, .s = 16, .k = 6.4, .m = 8.4 },
    .{ .d = 12, .s = 18, .k = 7.5, .m = 10.8 },  .{ .d = 16, .s = 24, .k = 10, .m = 14.8 },    .{ .d = 20, .s = 30, .k = 12.5, .m = 18 },
    .{ .d = 24, .s = 36, .k = 15, .m = 21.5 },   .{ .d = 30, .s = 46, .k = 18.7, .m = 25.6 }, .{ .d = 36, .s = 55, .k = 22.5, .m = 31 },
};

/// 直径 d 的标准尺寸（表里没有就按比例估）
pub fn standardSize(d: f64) Size {
    for (sizes) |s| if (@abs(s.d - d) < 1e-9) return s;
    return .{ .d = d, .s = 1.5 * d, .k = 0.625 * d, .m = 0.85 * d };
}

pub const Bolt = struct {
    /// 头的支承面（头和杆交界）的中心、沿杆往尖的轴向
    origin: Vec3 = .{ 0, 0, 0 },
    axis: Vec3 = .{ 0, 0, -1 },
    /// 公称直径、杆长（公称长度，不含头）；头高、对边宽是 0 时按标准
    diameter: f64,
    length: f64,
    head_height: f64 = 0,
    across_flats: f64 = 0,
};

pub const Nut = struct {
    /// 一个端面的中心、轴向（螺母从端面沿它长出去）
    origin: Vec3 = .{ 0, 0, 0 },
    axis: Vec3 = .{ 0, 0, 1 },
    diameter: f64,
    height: f64 = 0,
    across_flats: f64 = 0,
};

/// 正六边形（对边宽 s，一个顶点在 +x）
fn hexagon(s: f64) [6]Vec2 {
    const r = s / @sqrt(3.0);
    var out: [6]Vec2 = undefined;
    for (&out, 0..) |*p, i| {
        const a = std.math.tau * @as(f64, @floatFromInt(i)) / 6;
        p.* = .{ r * @cos(a), r * @sin(a) };
    }
    return out;
}

/// 六角头螺栓；tol 是求并的容差
pub fn hexBolt(m: *Model, b: Bolt, tol: f64) !Solid {
    const std_size = standardSize(b.diameter);
    const k = if (b.head_height > 0) b.head_height else std_size.k;
    const s = if (b.across_flats > 0) b.across_flats else std_size.s;
    if (!(b.diameter > 0) or !(b.length > 0) or !(s > b.diameter)) return error.BadFastener;
    const f = profile.Frame.init(b.origin, b.axis);
    // 头：从支承面往后 k
    var head = try profile.polygonPrism(m, f, &hexagon(s), -k, k);
    defer head.deinit(m.gpa);
    var shank = try primitive.cylinder(m, f.at(.{ 0, 0 }, -k / 2), f.z, b.diameter / 2, b.length + k / 2);
    defer shank.deinit(m.gpa);
    return ops.unite(m, &head, &shank, tol);
}

/// 六角螺母：六棱柱带公称直径的孔
pub fn hexNut(m: *Model, n: Nut) (profile.Error || error{BadFastener})!Solid {
    const std_size = standardSize(n.diameter);
    const h = if (n.height > 0) n.height else std_size.m;
    const s = if (n.across_flats > 0) n.across_flats else std_size.s;
    if (!(n.diameter > 0) or !(s > n.diameter)) return error.BadFastener;
    const f = profile.Frame.init(n.origin, n.axis);
    const hex = hexagon(s);
    var segs: [6]profile.Seg = undefined;
    for (&segs, 0..) |*sg, i| sg.* = .{ .to = f.at(hex[(i + 1) % 6], 0) };
    var outer = try profile.wire(m, f.at(hex[0], 0), &segs);
    defer outer.deinit(m.gpa);
    var h0 = try profile.hole(m, f, .{ 0, 0 }, n.diameter / 2, 0);
    defer h0.deinit(m.gpa);
    return profile.prism(m, f, outer.items, &.{h0}, h);
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");

fn hexArea(s: f64) f64 {
    return @sqrt(3.0) / 2.0 * s * s;
}

test "六角头螺栓 M10×40：头按标准（s 16、k 6.4），体积 = 六棱柱 + 杆；六角螺母 M10：六棱柱 - 孔" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    var b = try hexBolt(&m, .{ .origin = .{ 5, 0, 20 }, .axis = .{ 0, 0, -1 }, .diameter = 10, .length = 40 }, 0.01);
    defer b.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), b.shells.items.len);
    const want = hexArea(16) * 6.4 + std.math.pi * 25 * 40;
    const vol = (try mesh.tessellate.solidVolume(&m, &b, 0.005)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(want, vol, 2e-3);
    var n = try hexNut(&m, .{ .axis = .{ 1, 0, 0 }, .diameter = 10 });
    defer n.deinit(testing.allocator);
    const nv = (try mesh.tessellate.solidVolume(&m, &n, 0.005)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel((hexArea(16) - std.math.pi * 25) * 8.4, nv, 2e-3);
    try testing.expectError(error.BadFastener, hexBolt(&m, .{ .diameter = 10, .length = 0 }, 0.01));
}
