//! 连杆：两头是半圆的长圆形板（两个孔的中心就是两个半圆的圆心），按孔距、板宽、厚度、孔径造；
//! 厚度对称地分在两个孔心所在平面两侧（装配时转动关节直接放在孔心上）。
const std = @import("std");
const math = @import("core").math;
const profile = @import("profile.zig");
const base = @import("../geom/root.zig").base;
const Vec3 = @Vector(3, f64);
const Model = @import("../model/sweep.zig").Model;
const Solid = @import("../model/sweep.zig").Solid;
const Wire = @import("../model/sweep.zig").Wire;

pub const Link = struct {
    /// 两个孔的中心、板面的法向
    start: Vec3 = .{ 0, 0, 0 },
    end: Vec3 = .{ 100, 0, 0 },
    normal: Vec3 = .{ 0, 0, 1 },
    /// 板宽（两头半圆的直径）、厚度、孔径（0 是不开孔）
    width: f64,
    thickness: f64,
    hole: f64 = 0,
};

pub fn link(m: *Model, l: Link) (profile.Error || error{BadLink})!Solid {
    const length = math.length(l.end - l.start);
    if (!(length > 0) or !(l.width > 0) or !(l.thickness > 0) or !(l.hole >= 0) or !(l.hole < l.width)) return error.BadLink;
    const f = profile.Frame.withX(l.start, l.normal, l.end - l.start);
    if (!(@abs(@reduce(.Add, f.x * (l.end - l.start)) - length) < 1e-9 * @max(1, length))) return error.BadLink; // 孔心连线不在板面里
    const r = l.width / 2;
    const h = -l.thickness / 2;
    // 绕法向逆时针：下边 → 右半圆 → 上边 → 左半圆
    var outer = try profile.wire(m, f.at(.{ 0, -r }, h), &.{
        .{ .to = f.at(.{ length, -r }, h) },
        .{ .to = f.at(.{ length, r }, h), .via = f.at(.{ length + r, 0 }, h) },
        .{ .to = f.at(.{ 0, r }, h) },
        .{ .to = f.at(.{ 0, -r }, h), .via = f.at(.{ -r, 0 }, h) },
    });
    defer outer.deinit(m.gpa);
    var holes: [2]Wire = .{ .empty, .empty };
    defer for (&holes) |*w| w.deinit(m.gpa);
    const n: usize = if (l.hole > 0) 2 else 0;
    if (n > 0) {
        holes[0] = try profile.hole(m, f, .{ 0, 0 }, l.hole / 2, h);
        holes[1] = try profile.hole(m, f, .{ length, 0 }, l.hole / 2, h);
    }
    return profile.prism(m, f, outer.items, holes[0..n], l.thickness);
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");

test "连杆：体积 = (矩形 + 一个整圆 - 两个孔) × 厚度，厚度对称分在孔心平面两侧；孔比板宽大报错" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const l: Link = .{ .start = .{ 0, 0, 0 }, .end = .{ 0, 60, 80 }, .normal = .{ 1, 0, 0 }, .width = 30, .thickness = 8, .hole = 12 };
    var s = try link(&m, l);
    defer s.deinit(testing.allocator);
    const pi = std.math.pi;
    const want = (100 * 30 + pi * 15 * 15 - 2 * pi * 6 * 6) * 8;
    const vol = (try mesh.tessellate.solidVolume(&m, &s, 0.005)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(want, vol, 2e-3);
    // 包围盒的 x 是 ±4
    var lo: f64 = std.math.inf(f64);
    var hi: f64 = -std.math.inf(f64);
    for (s.shells.items[0].items) |face| {
        var it = m.faceEdges(face);
        while (it.next()) |e| {
            const p = m.point(m.front(e)).*;
            lo = @min(lo, p[0]);
            hi = @max(hi, p[0]);
        }
    }
    try testing.expectApproxEqAbs(-4, lo, 1e-9);
    try testing.expectApproxEqAbs(4, hi, 1e-9);
    try testing.expectError(error.BadLink, link(&m, .{ .width = 10, .thickness = 1, .hole = 12 }));
}
