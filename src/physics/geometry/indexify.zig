//! 三角形列表 → 顶点 + 下标，焦接距离在 weld_distance 以内的顶点；焦接后退化的三角形丢掉。
//! 做法：沿包围盒最长的轴对半递归切分（离切面 weld_distance 以内的点两边都放），点少了再两两比较。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/Indexify.cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;

pub const default_weld_distance: f32 = 1.0e-4;

pub const Triangle = struct {
    v: [3][3]f32,
    material: u32 = 0,
    user_data: u32 = 0,
};

pub const IndexedTriangle = struct {
    idx: [3]u32,
    material: u32 = 0,
    user_data: u32 = 0,

    pub fn isDegenerate(t: IndexedTriangle, vertices: []const [3]f32) bool {
        const v0: Vec3 = vertices[t.idx[0]];
        const v1: Vec3 = vertices[t.idx[1]];
        const v2: Vec3 = vertices[t.idx[2]];
        return math.isNearZero(math.cross(v1 - v0, v2 - v0), 1.0e-12);
    }

    /// 轮换到最小的下标在前（表示的是同一个三角形），用来判重。
    pub fn lowestIndexFirst(t: IndexedTriangle) IndexedTriangle {
        var r = t;
        const i = t.idx;
        r.idx = if (i[0] < i[1])
            (if (i[0] < i[2]) i else .{ i[2], i[0], i[1] })
        else if (i[1] < i[2]) .{ i[1], i[2], i[0] } else .{ i[2], i[0], i[1] };
        return r;
    }
};

pub const Result = struct {
    vertices: [][3]f32,
    triangles: []IndexedTriangle,

    pub fn deinit(r: *Result, gpa: Allocator) void {
        gpa.free(r.vertices);
        gpa.free(r.triangles);
        r.* = undefined;
    }
};

const Ctx = struct {
    tris: []const Triangle,
    welded: []u32,
    weld: f32,

    fn pos(c: Ctx, vi: u32) Vec3 {
        return c.tris[vi / 3].v[vi % 3];
    }

    /// 追到链上最小的下标
    fn root(c: Ctx, vi: u32) u32 {
        var i = vi;
        while (c.welded[i] < i) i = c.welded[i];
        return i;
    }

    fn bruteForce(c: Ctx, idx: []const u32) void {
        const weld_sq = c.weld * c.weld;
        for (idx, 0..) |a, k| {
            const pa = c.pos(a);
            for (idx[k + 1 ..]) |b| {
                if (math.lengthSq(c.pos(b) - pa) <= weld_sq) {
                    const ra = c.root(a);
                    const rb = c.root(b);
                    const lo = @min(ra, rb);
                    // 高的链到低的；起点也直接指过去，免得链太长
                    c.welded[@max(ra, rb)] = lo;
                    c.welded[a] = lo;
                    c.welded[b] = lo;
                    break;
                }
            }
        }
    }

    fn recurse(c: Ctx, idx: []u32, scratch: []u32, depth: u32) void {
        if (idx.len <= 8 or depth == 0) return c.bruteForce(idx);
        var lo: Vec3 = @splat(std.math.floatMax(f32));
        var hi: Vec3 = @splat(-std.math.floatMax(f32));
        for (idx) |vi| {
            lo = @min(lo, c.pos(vi));
            hi = @max(hi, c.pos(vi));
        }
        const axis = math.maxComponentIndex(hi - lo);
        const center: [3]f32 = math.scale(lo + hi, 0.5);
        const split = center[axis];
        // 分成：左边 [0, w)、右边 [end, len)、两边都放的先放 scratch
        var r: usize = 0;
        var w: usize = 0;
        var end: usize = idx.len;
        var both: usize = 0;
        while (r < end) {
            const p: [3]f32 = c.pos(idx[r]);
            const d = p[axis] - split;
            if (d < -c.weld) {
                idx[w] = idx[r];
                r += 1;
                w += 1;
            } else if (d > c.weld) {
                end -= 1;
                std.mem.swap(u32, &idx[r], &idx[end]);
            } else {
                scratch[both] = idx[r];
                both += 1;
                r += 1;
            }
        }
        if (both == idx.len) return c.bruteForce(idx); // 切不开
        const left = w;
        const right = idx.len - end;
        @memcpy(idx[w..][0..both], scratch[0..both]);
        c.recurse(idx[0 .. left + both], scratch, depth - 1);
        c.recurse(idx[left..][0 .. right + both], scratch, depth - 1);
    }
};

/// 返回的两个数组归调用方（Result.deinit）。
pub fn indexify(gpa: Allocator, tris: []const Triangle, weld_distance: f32) Allocator.Error!Result {
    const n = tris.len * 3;
    const idx = try gpa.alloc(u32, n);
    defer gpa.free(idx);
    const welded = try gpa.alloc(u32, n);
    defer gpa.free(welded);
    for (idx, welded, 0..) |*a, *b, i| {
        a.* = @intCast(i);
        b.* = @intCast(i);
    }
    {
        const scratch = try gpa.alloc(u32, n);
        defer gpa.free(scratch);
        const c: Ctx = .{ .tris = tris, .welded = welded, .weld = weld_distance };
        c.recurse(idx, scratch, 32);
    }
    // 从小到大补完链（指向的一定已经指到最小的了）
    var count: usize = 0;
    for (welded, 0..) |*w, i| {
        w.* = welded[w.*];
        if (w.* == i) count += 1;
    }
    const vertices = try gpa.alloc([3]f32, count);
    errdefer gpa.free(vertices);
    var k: u32 = 0;
    for (0..n) |i| {
        if (welded[i] == i) {
            welded[i] = k;
            vertices[k] = tris[i / 3].v[i % 3];
            k += 1;
        } else {
            welded[i] = welded[welded[i]];
        }
    }
    var out: std.ArrayList(IndexedTriangle) = try .initCapacity(gpa, tris.len);
    errdefer out.deinit(gpa);
    for (tris, 0..) |t, ti| {
        const it: IndexedTriangle = .{ .idx = .{ welded[ti * 3], welded[ti * 3 + 1], welded[ti * 3 + 2] }, .material = t.material, .user_data = t.user_data };
        if (!it.isDegenerate(vertices)) out.appendAssumeCapacity(it);
    }
    return .{ .vertices = vertices, .triangles = try out.toOwnedSlice(gpa) };
}

const testing = std.testing;

test "索引化：焦接相邻三角形的共用顶点，丢掉退化的" {
    // 10×10 的网格，200 个三角形、600 个顶点，焦接后应是 11×11 = 121 个；再加一个焦接后退化的三角形
    var tris: std.ArrayList(Triangle) = .empty;
    defer tris.deinit(testing.allocator);
    for (0..10) |z| for (0..10) |x| {
        const fx: f32 = @floatFromInt(x);
        const fz: f32 = @floatFromInt(z);
        try tris.append(testing.allocator, .{ .v = .{ .{ fx, 0, fz }, .{ fx, 0, fz + 1 }, .{ fx + 1, 0, fz + 1 } } });
        try tris.append(testing.allocator, .{ .v = .{ .{ fx, 0, fz }, .{ fx + 1, 0, fz + 1 }, .{ fx + 1, 0, fz } } });
    };
    try tris.append(testing.allocator, .{ .v = .{ .{ 0, 0, 0 }, .{ 0.00001, 0, 0 }, .{ 1, 0, 0 } } });
    var r = try indexify(testing.allocator, tris.items, default_weld_distance);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(121, r.vertices.len);
    try testing.expectEqual(200, r.triangles.len);
    for (r.triangles) |t| try testing.expect(!t.isDegenerate(r.vertices));
    try testing.expectEqual([3]u32{ 0, 2, 1 }, (IndexedTriangle{ .idx = .{ 2, 1, 0 } }).lowestIndexFirst().idx);
    try testing.expectEqual([3]u32{ 1, 2, 3 }, (IndexedTriangle{ .idx = .{ 2, 3, 1 } }).lowestIndexFirst().idx);
}
