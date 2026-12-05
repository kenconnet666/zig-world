//! 编辑器相机：绕目标点转（偏航绕 z、俯仰）、平移、推拉、标准视图、按包围盒居中。世界坐标 z 朝上（CAD 的习惯）。
//! 状态用 f64（大场景里慢慢拖也不抖），矩阵换成 f32 交给显卡。纯数学，无头测试。
const std = @import("std");
const math = @import("core").math;
const scene = @import("scene.zig");
const Vec3d = @Vector(3, f64);
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;

pub const StandardView = enum { front, back, left, right, top, bottom, iso };

pub const Camera = struct {
    target: Vec3d = .{ 0, 0, 0 },
    distance: f64 = 5,
    /// 偏航：从 +x 轴绕 z 逆时针（弧度）；俯仰：视线和 xy 平面的夹角，正的是从上往下看
    yaw: f64 = std.math.degreesToRadians(-60.0),
    pitch: f64 = std.math.degreesToRadians(30.0),
    fov_y: f32 = std.math.degreesToRadians(40.0),
    /// 正交投影（高度 = distance × tan(fov/2) × 2，和透视在目标点处一样大）
    ortho: bool = false,

    const max_pitch = std.math.degreesToRadians(89.9);

    /// 从目标点指向相机的单位向量
    pub fn back(c: Camera) Vec3d {
        return .{ @cos(c.pitch) * @cos(c.yaw), @cos(c.pitch) * @sin(c.yaw), @sin(c.pitch) };
    }

    pub fn eye(c: Camera) Vec3d {
        return c.target + c.back() * @as(Vec3d, @splat(c.distance));
    }

    /// 屏幕右方和上方（世界坐标）
    pub fn axes(c: Camera) [2]Vec3d {
        const right: Vec3d = .{ -@sin(c.yaw), @cos(c.yaw), 0 };
        const b = c.back();
        const up: Vec3d = .{ b[1] * right[2] - b[2] * right[1], b[2] * right[0] - b[0] * right[2], b[0] * right[1] - b[1] * right[0] };
        return .{ right, up };
    }

    /// 拖动旋转：每像素 0.3°，向右拖场景向右转、向上拖从下往上看
    pub fn orbit(c: *Camera, dx: f32, dy: f32) void {
        const k = std.math.degreesToRadians(0.3);
        c.yaw -= dx * k;
        c.pitch = std.math.clamp(c.pitch + dy * k, -max_pitch, max_pitch);
    }

    /// 平移：目标点跟着指针走（viewport_h 是视口的像素高，目标点处一个像素对应的长度换算）
    pub fn pan(c: *Camera, dx: f32, dy: f32, viewport_h: f32) void {
        const per_px = 2 * c.distance * @tan(@as(f64, c.fov_y) / 2) / @max(viewport_h, 1);
        const ax = c.axes();
        c.target += ax[0] * @as(Vec3d, @splat(-dx * per_px)) + ax[1] * @as(Vec3d, @splat(dy * per_px));
    }

    /// 推拉：滚轮一格距离乘 1.15（向下滚拉远）
    pub fn dolly(c: *Camera, wheel: f32) void {
        c.distance = std.math.clamp(c.distance * std.math.pow(f64, 1.15, wheel), 1e-6, 1e9);
    }

    pub fn setView(c: *Camera, v: StandardView) void {
        const d = std.math.degreesToRadians;
        c.yaw, c.pitch = switch (v) {
            .front => .{ d(-90.0), 0 },
            .back => .{ d(90.0), 0 },
            .right => .{ 0, 0 },
            .left => .{ d(180.0), 0 },
            .top => .{ d(-90.0), max_pitch },
            .bottom => .{ d(-90.0), -max_pitch },
            .iso => .{ d(-45.0), std.math.atan(@as(f64, 1) / @sqrt(2.0)) },
        };
    }

    /// 目标点放在包围盒中心、距离让包围球刚好放进视野（aspect = 宽 / 高）
    pub fn fit(c: *Camera, lo: Vec3d, hi: Vec3d, aspect: f32) void {
        c.target = (lo + hi) * @as(Vec3d, @splat(0.5));
        const d = hi - lo;
        const r = @max(@sqrt(@reduce(.Add, d * d)) / 2, 1e-6);
        const half = @min(@as(f64, c.fov_y), 2 * std.math.atan(@tan(@as(f64, c.fov_y) / 2) * aspect)) / 2;
        c.distance = r / @sin(half) * 1.05;
    }

    /// 正视于一个平面：视线沿 -normal（从 normal 那一侧看），俯仰夹在 ±89.9°（绝对水平的面从正上 / 正下方看）
    pub fn face(c: *Camera, normal: Vec3d) void {
        const n = normal / @as(Vec3d, @splat(@sqrt(@reduce(.Add, normal * normal))));
        c.pitch = std.math.clamp(std.math.asin(std.math.clamp(n[2], -1, 1)), -max_pitch, max_pitch);
        // 水平的面：偏航取 -90°（和「顶」视图一样，屏幕右方是 +x）
        if (@abs(n[0]) + @abs(n[1]) > 1e-9) c.yaw = std.math.atan2(n[1], n[0]) else c.yaw = std.math.degreesToRadians(-90.0);
    }

    /// 视口里的一点（像素，左上角是原点）发出的视线：起点和单位方向（透视从眼睛出发，正交从相机平面上对应的点出发）
    pub fn ray(c: Camera, px: [2]f64, size: [2]f64) struct { origin: Vec3d, dir: Vec3d } {
        const ax = c.axes();
        const b = c.back();
        const aspect = size[0] / @max(size[1], 1);
        const nx = 2 * px[0] / @max(size[0], 1) - 1;
        const ny = 1 - 2 * px[1] / @max(size[1], 1);
        const t = @tan(@as(f64, c.fov_y) / 2);
        if (c.ortho) {
            const h = c.distance * t;
            const o = c.target + ax[0] * @as(Vec3d, @splat(nx * h * aspect)) + ax[1] * @as(Vec3d, @splat(ny * h)) + b * @as(Vec3d, @splat(c.distance));
            return .{ .origin = o, .dir = -b };
        }
        const d = -b + ax[0] * @as(Vec3d, @splat(nx * t * aspect)) + ax[1] * @as(Vec3d, @splat(ny * t));
        return .{ .origin = c.eye(), .dir = d / @as(Vec3d, @splat(@sqrt(@reduce(.Add, d * d)))) };
    }

    /// 世界里的一点在视口里的像素位置（左上角是原点）；在眼睛后面（透视）是 null
    pub fn project(c: Camera, w: Vec3d, size: [2]f64) ?[2]f64 {
        const ax = c.axes();
        const b = c.back();
        const aspect = size[0] / @max(size[1], 1);
        const t = @tan(@as(f64, c.fov_y) / 2);
        var nx: f64 = undefined;
        var ny: f64 = undefined;
        if (c.ortho) {
            const h = c.distance * t;
            const r = w - c.target;
            nx = @reduce(.Add, r * ax[0]) / (h * aspect);
            ny = @reduce(.Add, r * ax[1]) / h;
        } else {
            const r = w - c.eye();
            const depth = -@reduce(.Add, r * b);
            if (depth <= 1e-12) return null;
            nx = @reduce(.Add, r * ax[0]) / (depth * t * aspect);
            ny = @reduce(.Add, r * ax[1]) / (depth * t);
        }
        return .{ (nx + 1) / 2 * size[0], (1 - ny) / 2 * size[1] };
    }

    /// 观察和投影矩阵（反向深度，透视是无穷远远平面）
    pub fn matrices(c: Camera, aspect: f32) scene.CameraMatrices {
        const e = c.eye();
        const ax = c.axes();
        const eye32: Vec3 = @floatCast(e);
        const view = Mat4.lookAt(eye32, @floatCast(c.target), @floatCast(ax[1]));
        const near: f32 = @floatCast(@max(c.distance * 1e-3, 1e-6));
        const proj = if (c.ortho) blk: {
            const h: f32 = @floatCast(c.distance * @tan(@as(f64, c.fov_y) / 2));
            const far: f32 = @floatCast(c.distance * 1e3);
            break :blk Mat4.orthographicReverseZ(-h * aspect, h * aspect, -h, h, -far, far);
        } else Mat4.perspectiveReverseZ(c.fov_y, aspect, near);
        return .{ .view = view.toArray(), .proj = proj.toArray(), .eye = eye32 };
    }
};

const testing = std.testing;

test "相机：目标点投到视口中心；标准视图的朝向；平移保持距离；居中后包围盒在视野里" {
    var c: Camera = .{ .target = .{ 1, 2, 3 }, .distance = 10 };
    const m = c.matrices(1.5);
    const view: Mat4 = .{ .cols = @bitCast(m.view) };
    const proj: Mat4 = .{ .cols = @bitCast(m.proj) };
    const clip = proj.mul(view).mulVec(.{ 1, 2, 3, 1 });
    try testing.expectApproxEqAbs(@as(f32, 0), clip[0] / clip[3], 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0), clip[1] / clip[3], 1e-5);
    // 世界的 +z 在屏幕上朝上（Vulkan 的 NDC y 向下）
    const up = proj.mul(view).mulVec(.{ 1, 2, 4, 1 });
    try testing.expect(up[1] / up[3] < 0);
    c.setView(.top);
    try testing.expect(c.back()[2] > 0.999);
    c.setView(.front);
    try testing.expectApproxEqAbs(@as(f64, -1), c.back()[1], 1e-12);
    const before = c.eye() - c.target;
    c.pan(30, -10, 600);
    const after = c.eye() - c.target;
    try testing.expectApproxEqAbs(@reduce(.Add, before * before), @reduce(.Add, after * after), 1e-9);
    c.fit(.{ -1, -1, -1 }, .{ 1, 1, 1 }, 1);
    try testing.expect(c.distance > @sqrt(3.0));
    c.dolly(1);
    try testing.expect(c.distance > @sqrt(3.0) * 1.1);
}

test "相机：屏幕点的射线穿过投影到那里的世界点（透视、正交）；视口中心是目标点；正视于平面时视线沿法向" {
    const size: [2]f64 = .{ 1200, 800 };
    for ([_]bool{ false, true }) |ortho| {
        var c: Camera = .{ .target = .{ 3, -1, 2 }, .distance = 40, .ortho = ortho };
        const mid = c.project(c.target, size).?;
        try testing.expectApproxEqAbs(@as(f64, 600), mid[0], 1e-9);
        try testing.expectApproxEqAbs(@as(f64, 400), mid[1], 1e-9);
        const w: Vec3d = .{ 10, 4, -3 };
        const px = c.project(w, size).?;
        const r = c.ray(px, size);
        // w 到射线的距离是 0
        const v = w - r.origin;
        const along = @reduce(.Add, v * r.dir);
        const off = v - r.dir * @as(Vec3d, @splat(along));
        try testing.expectApproxEqAbs(@as(f64, 0), @sqrt(@reduce(.Add, off * off)), 1e-9);
        try testing.expect(along > 0);
        // 屏幕上往右是相机的右方
        const right = c.project(c.target + c.axes()[0], size).?;
        try testing.expect(right[0] > 600);
        // 和显卡用的矩阵一致（Vulkan 的 NDC y 向下）
        const m = c.matrices(@floatCast(size[0] / size[1]));
        const view: Mat4 = .{ .cols = @bitCast(m.view) };
        const proj: Mat4 = .{ .cols = @bitCast(m.proj) };
        const clip = proj.mul(view).mulVec(.{ @floatCast(w[0]), @floatCast(w[1]), @floatCast(w[2]), 1 });
        try testing.expectApproxEqAbs(px[0], (clip[0] / clip[3] + 1) / 2 * size[0], 1e-2);
        try testing.expectApproxEqAbs(px[1], (clip[1] / clip[3] + 1) / 2 * size[1], 1e-2);
    }
    var c: Camera = .{};
    c.face(.{ 0, -1, 0 });
    try testing.expectApproxEqAbs(@as(f64, -1), c.back()[1], 1e-12);
    c.face(.{ 0, 0, 1 });
    try testing.expect(c.back()[2] > 0.999);
    // 俯视时屏幕右方是 +x
    try testing.expectApproxEqAbs(@as(f64, 1), c.axes()[0][0], 1e-9);
}
