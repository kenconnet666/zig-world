//! 真显卡上的测试：画一个立方体，拾取中心得到它的编号和朝向相机的那个面，角上是空白；验证层不报错。
const std = @import("std");
const gpu = @import("gpu").vulkan;
const scene = @import("scene.zig");
const Camera = @import("camera.zig").Camera;
const HostService = @import("service.zig").HostService;

/// 单位立方体（-0.5..0.5），每个面两个三角形、四个独立顶点（法线不共用），子编号 = 面号 0..5（+x -x +y -y +z -z）
fn cube(pos: *[24][3]f32, nrm: *[24][3]f32, tris: *[12][3]u32, tags: *[12]u32) void {
    const axes = [_][3]f32{ .{ 1, 0, 0 }, .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } };
    for (axes, 0..) |n, f| {
        // 面上的两个切向（u × v = n，逆时针朝外）
        const k: usize = for (n, 0..) |x, i| {
            if (x != 0) break i;
        } else unreachable;
        var u: [3]f32 = .{ 0, 0, 0 };
        var v: [3]f32 = .{ 0, 0, 0 };
        u[(k + 1) % 3] = 1;
        v[(k + 2) % 3] = n[k];
        const corners = [_][2]f32{ .{ -0.5, -0.5 }, .{ 0.5, -0.5 }, .{ 0.5, 0.5 }, .{ -0.5, 0.5 } };
        for (corners, 0..) |c, j| {
            for (0..3) |i| pos[f * 4 + j][i] = n[i] * 0.5 + u[i] * c[0] + v[i] * c[1];
            nrm[f * 4 + j] = n;
        }
        const b: u32 = @intCast(f * 4);
        tris[f * 2] = .{ b, b + 1, b + 2 };
        tris[f * 2 + 1] = .{ b, b + 2, b + 3 };
        tags[f * 2] = @intCast(f);
        tags[f * 2 + 1] = @intCast(f);
    }
}

test "三维渲染：画立方体，拾取中心得到编号 7 和朝向相机的 +z 面（顶视图），角上空白；换尺寸、回收网格不报错" {
    const t = std.testing;
    var dev: gpu.Device = undefined;
    try dev.init(t.allocator, t.io, .{});
    defer dev.deinit();
    var frames = try gpu.FrameLoop.init(&dev);
    defer frames.deinit(&dev);
    var svc = try HostService.init(&dev, &frames, 1);
    defer svc.deinit();
    const s = svc.service();

    var pos: [24][3]f32 = undefined;
    var nrm: [24][3]f32 = undefined;
    var tris: [12][3]u32 = undefined;
    var tags: [12]u32 = undefined;
    cube(&pos, &nrm, &tris, &tags);
    const mesh = s.upload(&.{ .positions = &pos, .normals = &nrm, .triangles = &tris, .tags = &tags }).?;

    var cam: Camera = .{ .distance = 4 };
    cam.setView(.top);
    const items = [_]scene.Item{.{ .mesh = mesh, .id = 7, .highlight = 4 }};
    const edges = [_][3]f32{ .{ -0.5, -0.5, 0.5 }, .{ 0.5, -0.5, 0.5 } };
    const lines = [_]scene.Lines{.{ .points = &edges }};
    const sc: scene.Scene = .{ .camera = cam.matrices(1), .items = &items, .lines = &lines };

    // 一帧离屏：登记、画（帧本身的目标随便给一张 1×1 的图）
    var dummy = try gpu.Image.init(&dev, .{ .width = 1, .height = 1, .format = .r8g8b8a8_srgb, .usage = .{ .color_attachment = true, .transfer_src = true }, .name = "test dummy" });
    defer dummy.deinit(&dev);
    for ([_]u32{ 96, 128 }) |size| {
        svc.beginFrame();
        const tex = s.draw(42, .{ size, size }, &sc).?;
        try t.expectEqual(size, tex.width);
        var f = try frames.beginOffscreen(&dev, &dummy);
        f.beginRendering(.{ 0, 0, 0, 1 });
        f.endRendering();
        svc.renderAll(&f);
        var cap = try frames.endOffscreen(&dev, &f);
        cap.deinit(dev.gpa);
        const hit = s.pick(42, size / 2, size / 2).?;
        try t.expectEqual(@as(u32, 7), hit.id);
        try t.expectEqual(@as(u32, 4), hit.tag);
        try t.expectApproxEqAbs(@as(f32, 0.5), hit.point[2], 1e-3);
        try t.expect(s.pick(42, 1, 1) == null);
    }
    s.release(mesh);
    try t.expectEqual(@as(u32, 0), dev.validationErrors());
}
