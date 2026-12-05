//! 导出 glTF 2.0 二进制（.glb）：建好的体当网格、装配的零件当节点、运动算例的帧烘焙成动画（M7「烘焙成动画」）。
//! 别的软件（Blender、浏览器里的 glTF 查看器、游戏引擎）都能直接打开播放。
//! - 每个体一个网格（位置、法线、三角形，体坐标），材质的基色按体的颜色（sRGB 换成线性）；
//! - 有算例时每个零件一个节点、引用它的体，节点的平移 / 转动按帧做动画通道（线性插值；四元数换成 glTF 的 x, y, z, w）；
//!   没有算例时每个体一个节点、放在原点；
//! - 根节点做单位和坐标换算：文档是毫米、z 朝上，glTF 是米、y 朝上（绕 x 转 -90°、缩放 0.001），零件节点保持文档的坐标。
//! 格式见 Khronos glTF 2.0 规范（GLB：12 字节文件头 + JSON 块 + BIN 块，各自 4 字节对齐）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const document = @import("document.zig");

const Vec3f = [3]f32;

/// 二进制缓冲区和它上面的视图、访问器（往里加数据时记下）
const Bin = struct {
    a: Allocator,
    data: std.ArrayList(u8) = .empty,
    views: std.ArrayList([]const u8) = .empty,
    accessors: std.ArrayList([]const u8) = .empty,

    /// 加一段数据（4 字节对齐）和一个视图，返回视图下标
    fn view(b: *Bin, bytes: []const u8, target: ?u32) !usize {
        while (b.data.items.len % 4 != 0) try b.data.append(b.a, 0);
        const off = b.data.items.len;
        try b.data.appendSlice(b.a, bytes);
        const t = if (target) |x| try b.a.print(",\"target\":{d}", .{x}) else "";
        try b.views.append(b.a, try b.a.print("{{\"buffer\":0,\"byteOffset\":{d},\"byteLength\":{d}{s}}}", .{ off, bytes.len, t }));
        return b.views.items.len - 1;
    }

    /// 加一个访问器（extra 是 min / max 之类的额外字段，以逗号开头），返回下标
    fn accessor(b: *Bin, v: usize, component: u32, count: usize, kind: []const u8, extra: []const u8) !usize {
        try b.accessors.append(b.a, try b.a.print("{{\"bufferView\":{d},\"componentType\":{d},\"count\":{d},\"type\":\"{s}\"{s}}}", .{ v, component, count, kind, extra }));
        return b.accessors.items.len - 1;
    }
};

const float = 5126;
const uint = 5125;
const array_buffer = 34962;
const element_array_buffer = 34963;

fn srgbToLinear(c: f32) f32 {
    return if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
}

fn bytesOf(comptime T: type, items: []const T) []const u8 {
    return std.mem.sliceAsBytes(items);
}

/// 把建好的文档写成 .glb（a 分配，调用方释放 / 用 arena）
pub fn write(a: Allocator, built: *const document.Built) ![]u8 {
    var bin: Bin = .{ .a = a };
    var meshes: std.ArrayList([]const u8) = .empty;
    var materials: std.ArrayList([]const u8) = .empty;
    for (built.bodies.items, 0..) |*b, i| {
        // 位置的 min / max（规范要求）
        var lo: Vec3f = @splat(std.math.inf(f32));
        var hi: Vec3f = @splat(-std.math.inf(f32));
        for (b.positions.items) |p| for (0..3) |k| {
            lo[k] = @min(lo[k], p[k]);
            hi[k] = @max(hi[k], p[k]);
        };
        if (b.positions.items.len == 0) {
            lo = @splat(0);
            hi = @splat(0);
        }
        const n = b.positions.items.len;
        const pv = try bin.view(bytesOf(Vec3f, b.positions.items), array_buffer);
        const pa = try bin.accessor(pv, float, n, "VEC3", try a.print(",\"min\":[{d},{d},{d}],\"max\":[{d},{d},{d}]", .{ lo[0], lo[1], lo[2], hi[0], hi[1], hi[2] }));
        const nv = try bin.view(bytesOf(Vec3f, b.normals.items), array_buffer);
        const na = try bin.accessor(nv, float, n, "VEC3", "");
        const iv = try bin.view(bytesOf([3]u32, b.triangles.items), element_array_buffer);
        const ia = try bin.accessor(iv, uint, b.triangles.items.len * 3, "SCALAR", "");
        try meshes.append(a, try a.print("{{\"name\":{f},\"primitives\":[{{\"attributes\":{{\"POSITION\":{d},\"NORMAL\":{d}}},\"indices\":{d},\"material\":{d}}}]}}", .{ std.json.fmt(b.name, .{}), pa, na, ia, i }));
        const c = b.color;
        try materials.append(a, try a.print("{{\"name\":{f},\"pbrMetallicRoughness\":{{\"baseColorFactor\":[{d},{d},{d},1],\"metallicFactor\":0.3,\"roughnessFactor\":0.55}}}}", .{ std.json.fmt(b.name, .{}), srgbToLinear(c[0]), srgbToLinear(c[1]), srgbToLinear(c[2]) }));
    }
    // 节点：0 是根（单位和坐标换算），其余是零件 / 体
    var nodes: std.ArrayList([]const u8) = .empty;
    var children: std.ArrayList(u8) = .empty;
    var animations: []const u8 = "";
    const study: ?*const document.assembly.Result = if (built.study) |*s| (if (s.frames.len > 0) s else null) else null;
    if (study) |s| {
        const frames = s.frames;
        const nf = frames.len;
        // 时间（共用）
        const times = try a.alloc(f32, nf);
        for (times, frames) |*t, f| t.* = @floatCast(f.t);
        const tv = try bin.view(bytesOf(f32, times), null);
        const ta = try bin.accessor(tv, float, nf, "SCALAR", try a.print(",\"min\":[{d}],\"max\":[{d}]", .{ times[0], times[nf - 1] }));
        var channels: std.ArrayList(u8) = .empty;
        var samplers: std.ArrayList(u8) = .empty;
        for (s.part_body, 0..) |body, pi| {
            const node = pi + 1;
            const tr = try a.alloc(Vec3f, nf);
            const rot = try a.alloc([4]f32, nf);
            for (frames, tr, rot) |f, *t, *r| {
                const p = f.positions[pi];
                const q = f.rotations[pi];
                t.* = .{ @floatCast(p[0]), @floatCast(p[1]), @floatCast(p[2]) };
                r.* = .{ @floatCast(q[1]), @floatCast(q[2]), @floatCast(q[3]), @floatCast(q[0]) };
            }
            const trv = try bin.view(bytesOf(Vec3f, tr), null);
            const tra = try bin.accessor(trv, float, nf, "VEC3", "");
            const rv = try bin.view(bytesOf([4]f32, rot), null);
            const ra = try bin.accessor(rv, float, nf, "VEC4", "");
            const si = pi * 2;
            if (pi > 0) {
                try channels.append(a, ',');
                try samplers.append(a, ',');
            }
            try channels.appendSlice(a, try a.print("{{\"sampler\":{d},\"target\":{{\"node\":{d},\"path\":\"translation\"}}}},{{\"sampler\":{d},\"target\":{{\"node\":{d},\"path\":\"rotation\"}}}}", .{ si, node, si + 1, node }));
            try samplers.appendSlice(a, try a.print("{{\"input\":{d},\"output\":{d},\"interpolation\":\"LINEAR\"}},{{\"input\":{d},\"output\":{d},\"interpolation\":\"LINEAR\"}}", .{ ta, tra, ta, ra }));
            const t0 = tr[0];
            const r0 = rot[0];
            try nodes.append(a, try a.print("{{\"name\":\"part {d}\",\"mesh\":{d},\"translation\":[{d},{d},{d}],\"rotation\":[{d},{d},{d},{d}]}}", .{ pi, body, t0[0], t0[1], t0[2], r0[0], r0[1], r0[2], r0[3] }));
            if (pi > 0) try children.append(a, ',');
            try children.appendSlice(a, try a.print("{d}", .{node}));
        }
        animations = try a.print(",\"animations\":[{{\"name\":\"study\",\"channels\":[{s}],\"samplers\":[{s}]}}]", .{ channels.items, samplers.items });
    } else for (built.bodies.items, 0..) |*b, bi| {
        try nodes.append(a, try a.print("{{\"name\":{f},\"mesh\":{d}}}", .{ std.json.fmt(b.name, .{}), bi }));
        if (bi > 0) try children.append(a, ',');
        try children.appendSlice(a, try a.print("{d}", .{bi + 1}));
    }
    // JSON
    var json: std.Io.Writer.Allocating = .init(a);
    const w = &json.writer;
    try w.print("{{\"asset\":{{\"version\":\"2.0\",\"generator\":\"zig-world mech\"}},\"scene\":0,\"scenes\":[{{\"nodes\":[0]}}],", .{});
    try w.print("\"nodes\":[{{\"name\":\"root (mm, z-up)\",\"rotation\":[-0.70710678,0,0,0.70710678],\"scale\":[0.001,0.001,0.001],\"children\":[{s}]}}", .{children.items});
    for (nodes.items) |n| try w.print(",{s}", .{n});
    try w.writeAll("],\"meshes\":[");
    for (meshes.items, 0..) |x, i| try w.print("{s}{s}", .{ if (i > 0) "," else "", x });
    try w.writeAll("],\"materials\":[");
    for (materials.items, 0..) |x, i| try w.print("{s}{s}", .{ if (i > 0) "," else "", x });
    try w.writeAll("],\"accessors\":[");
    for (bin.accessors.items, 0..) |x, i| try w.print("{s}{s}", .{ if (i > 0) "," else "", x });
    try w.writeAll("],\"bufferViews\":[");
    for (bin.views.items, 0..) |x, i| try w.print("{s}{s}", .{ if (i > 0) "," else "", x });
    while (bin.data.items.len % 4 != 0) try bin.data.append(a, 0);
    try w.print("],\"buffers\":[{{\"byteLength\":{d}}}]{s}}}", .{ bin.data.items.len, animations });
    // JSON 块按 4 字节补空格
    while (json.written().len % 4 != 0) try w.writeByte(' ');
    const js = json.written();
    // GLB：文件头（magic、版本 2、总长）+ JSON 块 + BIN 块
    const total = 12 + 8 + js.len + 8 + bin.data.items.len;
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, total);
    const put = struct {
        fn u32le(o: *std.ArrayList(u8), al: Allocator, x: u32) !void {
            var buf: [4]u8 = undefined;
            std.mem.writeInt(u32, &buf, x, .little);
            try o.appendSlice(al, &buf);
        }
    }.u32le;
    try put(&out, a, 0x46546C67); // "glTF"
    try put(&out, a, 2);
    try put(&out, a, @intCast(total));
    try put(&out, a, @intCast(js.len));
    try put(&out, a, 0x4E4F534A); // "JSON"
    try out.appendSlice(a, js);
    try put(&out, a, @intCast(bin.data.items.len));
    try put(&out, a, 0x004E4942); // "BIN\0"
    try out.appendSlice(a, bin.data.items);
    return out.items;
}

const testing = std.testing;

test "glTF：曲柄滑块示例导出成 .glb——文件头、JSON 能解析、节点 / 网格 / 动画的数目对，BIN 的长度和声明的一致" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/slider_crank.mech", a, .limited(1 << 20));
    var diag: @import("core").jsonc.Diagnostic = .{};
    const doc = try document.parse(a, text, &diag);
    var built = try document.build(gpa, &doc);
    defer built.deinit();
    const glb = try write(a, &built);
    try testing.expectEqual(@as(u32, 0x46546C67), std.mem.readInt(u32, glb[0..4], .little));
    try testing.expectEqual(@as(u32, @intCast(glb.len)), std.mem.readInt(u32, glb[8..12], .little));
    const jl = std.mem.readInt(u32, glb[12..16], .little);
    const js = glb[20 .. 20 + jl];
    const parsed = try std.json.parseFromSlice(std.json.Value, a, js, .{});
    const root = parsed.value.object;
    const parts = built.study.?.part_body.len;
    try testing.expectEqual(parts + 1, root.get("nodes").?.array.items.len);
    try testing.expectEqual(built.bodies.items.len, root.get("meshes").?.array.items.len);
    const anim = root.get("animations").?.array.items[0].object;
    try testing.expectEqual(parts * 2, anim.get("channels").?.array.items.len);
    const bin_len = std.mem.readInt(u32, glb[20 + jl ..][0..4], .little);
    try testing.expectEqual(root.get("buffers").?.array.items[0].object.get("byteLength").?.integer, @as(i64, bin_len));
    try testing.expectEqual(glb.len, 20 + jl + 8 + bin_len);
}
