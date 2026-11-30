//! 高度场的测试：移植自 JoltPhysics 56d45090 UnitTests/Physics/HeightFieldShapeTests.cpp（MIT）。
//! 随机数换成我们自己的（上游是 mt19937），软体顶点、取三角形、克隆的测试等那些功能移植了再加。
const std = @import("std");
const math = @import("math");
const root = @import("../root.zig");
const collision = @import("../../collision/root.zig");
const Shape = root.Shape;
const query = root.query;
const hfm = root.height_field;
const Settings = hfm.Settings;
const HeightField = root.HeightField;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const testing = std.testing;
const gpa = testing.allocator;
const no_coll = hfm.no_collision_value;
const Face = @import("../../geometry/root.zig").convex_support.Face;

fn expectVec(expected: Vec3, actual: Vec3, tol: f32) !void {
    if (!math.approxEq(expected, actual, tol)) {
        std.debug.print("expected {any}, got {any}\n", .{ expected, actual });
        return error.TestExpectedApproxEq;
    }
}

fn flatSamples(comptime n: usize, h: f32) [n * n]f32 {
    return @splat(h);
}

test "高度场：建的时候的参数错误" {
    var samples = flatSamples(32, 0);
    const ok: Settings = .{ .samples = &samples, .sample_count = 32, .block_size = 2, .bits_per_sample = 8 };
    const s = try Shape.create(gpa, .{ .height_field = ok });
    s.release();

    for ([_]u32{ 1, 9 }) |bs| {
        var t = ok;
        t.block_size = bs;
        try testing.expectError(error.InvalidBlockSize, Shape.create(gpa, .{ .height_field = t }));
    }
    for ([_]u32{ 0, hfm.max_bits_per_sample + 1 }) |b| {
        var t = ok;
        t.bits_per_sample = b;
        try testing.expectError(error.InvalidBitsPerSample, Shape.create(gpa, .{ .height_field = t }));
    }
    {
        // 至少要 2 块
        var small = flatSamples(2, 0);
        var t = ok;
        t.samples = &small;
        t.sample_count = 2;
        try testing.expectError(error.SampleCountTooLow, Shape.create(gpa, .{ .height_field = t }));
    }
    {
        // 块数放不进范围块的位置编码（尺寸先查，不用真的给几十亿个采样）
        var t = ok;
        t.samples = &.{};
        t.sample_count = 2 * ((1 << 14) + 1);
        try testing.expectError(error.SampleCountTooHigh, Shape.create(gpa, .{ .height_field = t }));
    }
    {
        // 子形状编号放不下 x、y：块大小 8 时块数还放得进范围块
        var t = ok;
        t.samples = &.{};
        t.sample_count = (1 << ((32 - 1) / 2)) + 8;
        t.block_size = 8;
        try testing.expectError(error.SubShapeIdOverflow, Shape.create(gpa, .{ .height_field = t }));
    }
    {
        var mats: [257]root.Material = undefined;
        for (&mats, 0..) |*m, i| m.* = @intCast(i);
        var t = ok;
        t.materials = &mats;
        try testing.expectError(error.TooManyMaterials, Shape.create(gpa, .{ .height_field = t }));
    }
    var indices: [31 * 31]u8 = @splat(0);
    {
        indices[10] = 1;
        var t = ok;
        t.materials = &.{7};
        t.material_indices = &indices;
        try testing.expectError(error.InvalidMaterialIndex, Shape.create(gpa, .{ .height_field = t }));
        indices[10] = 0;
    }
    {
        var t = ok;
        t.material_indices = &indices;
        try testing.expectError(error.InvalidMaterialIndexCount, Shape.create(gpa, .{ .height_field = t }));
    }
    {
        var t = ok;
        t.samples = samples[1..];
        try testing.expectError(error.InvalidSampleCount, Shape.create(gpa, .{ .height_field = t }));
    }
}

/// 材质值从 100 开始，下标随机
fn randomMaterials(s: *Settings, mats: []root.Material, indices: []u8, rnd: std.Random) void {
    for (mats, 0..) |*m, i| m.* = @intCast(100 + i);
    s.materials = mats;
    if (mats.len > 1) {
        for (indices) |*k| k.* = rnd.intRangeAtMost(u8, 0, @intCast(mats.len - 1));
        s.material_indices = indices;
    }
}

/// 每个采样从上往下打一条射线，比较位置、材质、洞（上游 sValidateGetPosition）
fn validatePositions(s: Settings, max_error: f32) !*Shape {
    const shp = try Shape.create(gpa, .{ .height_field = s });
    errdefer shp.release();
    const hf = &shp.kind.height_field;
    const n = s.sample_count;
    var max_diff: f32 = -1;
    for (0..n) |y| for (0..n) |x| {
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        const ray: query.RayCast = .{ .origin = s.offset + s.scale * Vec3{ fx, 100, fy }, .direction = math.scale(Vec3{ 0, -200, 0 }, s.scale[1]) };
        var hit: query.RayCastResult = .{};
        _ = shp.castRay(ray, .{}, &hit);
        const h = s.samples[y * n + x];
        const xi: u32 = @intCast(x);
        const yi: u32 = @intCast(y);
        if (h != no_coll) {
            try testing.expect(!hf.isNoCollision(xi, yi));
            const orig = s.offset + s.scale * Vec3{ fx, h, fy };
            const sp = hf.position(xi, yi);
            max_diff = @max(max_diff, math.length(orig - sp));
            // 材质在三角形上，不在采样点上
            if (x < n - 1 and y < n - 1) {
                const m1: root.Material = if (s.material_indices.len > 0) s.materials[s.material_indices[y * (n - 1) + x]] else if (s.materials.len > 0) s.materials[0] else 0;
                try testing.expectEqual(m1, hf.materialAt(xi, yi));
            }
            // 边上的射线可能打中也可能打不中
            if (x > 0 and y > 0 and x < n - 1 and y < n - 1) try expectVec(sp, ray.pointAt(hit.fraction), 1e-3);
        } else {
            try testing.expect(hf.isNoCollision(xi, yi));
            try testing.expect(hit.fraction > 1);
        }
    };
    try testing.expect(max_diff <= max_error);
    return shp;
}

test "高度场：平面（带偏移、缩放、随机的洞和 256 种材质），1 位就能精确表示" {
    var prng = std.Random.DefaultPrng.init(1);
    const rnd = prng.random();
    var samples = flatSamples(32, 1);
    for (0..10) |_| samples[rnd.uintLessThan(usize, samples.len)] = no_coll;
    var s: Settings = .{ .offset = .{ 3, 5, 7 }, .scale = .{ 9, 13, 17 }, .sample_count = 32, .bits_per_sample = 1, .block_size = 4, .samples = &samples };
    try testing.expectEqual(1, s.bitsPerSampleForError(0));
    var mats: [256]root.Material = undefined;
    var indices: [31 * 31]u8 = undefined;
    randomMaterials(&s, &mats, &indices, rnd);
    (try validatePositions(s, 0)).release();
}

test "高度场：贴着原点的平面也没有量化误差" {
    var prng = std.Random.DefaultPrng.init(2);
    var samples = flatSamples(32, 1.0e-6);
    var s: Settings = .{ .sample_count = 32, .bits_per_sample = 1, .block_size = 4, .samples = &samples };
    try testing.expectEqual(1, s.bitsPerSampleForError(0));
    var mats: [50]root.Material = undefined;
    var indices: [31 * 31]u8 = undefined;
    randomMaterials(&s, &mats, &indices, prng.random());
    (try validatePositions(s, 0)).release();
}

test "高度场：随机高度，每个采样 1～16 位，误差在量化步长以内" {
    const lo: f32 = -5;
    const hi: f32 = 10;
    var bits: u32 = 1;
    while (bits <= hfm.max_bits_per_sample) : (bits += 1) {
        var prng = std.Random.DefaultPrng.init(3);
        const rnd = prng.random();
        var samples: [32 * 32]f32 = undefined;
        for (&samples) |*h| h.* = lo + rnd.float(f32) * (hi - lo);
        var s: Settings = .{ .offset = .{ 0.3, 0.5, 0.7 }, .scale = .{ 1.1, 1.2, 1.3 }, .sample_count = 32, .bits_per_sample = bits, .block_size = 4, .samples = &samples };
        const steps: f32 = @floatFromInt((@as(u32, 1) << @intCast(bits)) - 1);
        try testing.expect(s.bitsPerSampleForError(0.5 * (hi - lo) / steps) <= bits);
        var mats: [1]root.Material = undefined;
        randomMaterials(&s, &mats, &.{}, rnd);
        (try validatePositions(s, s.scale[1] * (hi - lo) / steps)).release();
    }
}

test "高度场：全是洞时不分配内存" {
    var prng = std.Random.DefaultPrng.init(4);
    var samples = flatSamples(32, no_coll);
    var s: Settings = .{ .sample_count = 32, .samples = &samples };
    try testing.expectEqual(1, s.bitsPerSampleForError(0));
    var mats: [50]root.Material = undefined;
    var indices: [31 * 31]u8 = undefined;
    randomMaterials(&s, &mats, &indices, prng.random());
    const shp = try validatePositions(s, 0);
    defer shp.release();
    const hf = &shp.kind.height_field;
    try testing.expectEqual(0, hf.height_samples.len + hf.range_blocks.len + hf.active_edges.len + hf.material_indices.items.len);
}

fn randomField(samples: []f32, rnd: std.Random) void {
    for (samples) |*h| h.* = -5 + rnd.float(f32) * 15;
}

test "高度场：取高度和原始采样一致（整块和一部分）" {
    var prng = std.Random.DefaultPrng.init(5);
    var samples: [32 * 32]f32 = undefined;
    randomField(&samples, prng.random());
    samples[10] = no_coll;
    const s: Settings = .{ .offset = .{ 0.3, 0.5, 0.7 }, .scale = .{ 1.1, 1.2, 1.3 }, .sample_count = 32, .bits_per_sample = 8, .block_size = 4, .samples = &samples };
    const shp = try Shape.create(gpa, .{ .height_field = s });
    defer shp.release();
    const hf = &shp.kind.height_field;
    var got: [32 * 32]f32 = undefined;
    hf.getHeights(0, 0, 32, 32, &got, 32);
    for (got, samples, 0..) |g, h, i| {
        if (i == 10) try testing.expectEqual(no_coll, g) else try testing.expectApproxEqAbs(s.offset[1] + s.scale[1] * h, g, 0.05);
    }
    // 随机高度不能从块范围里得到好处，误差受每个采样的位数限制
    const tol: f32 = 15.0 / 254.0;
    var part: [16 * 8]f32 = undefined;
    hf.getHeights(4, 8, 16, 8, &part, 16);
    for (0..8) |y| for (0..16) |x| {
        try testing.expectApproxEqAbs(s.offset[1] + s.scale[1] * samples[(8 + y) * 32 + 4 + x], part[y * 16 + x], tol);
    };
}

test "高度场：改一块高度，周围受影响的块重新量化，更远的不变" {
    var prng = std.Random.DefaultPrng.init(6);
    const rnd = prng.random();
    var samples: [32 * 32]f32 = undefined;
    randomField(&samples, rnd);
    const s: Settings = .{ .offset = .{ 0.3, 0.5, 0.7 }, .scale = .{ 1.1, 1.2, 1.3 }, .sample_count = 32, .bits_per_sample = 8, .block_size = 4, .samples = &samples, .min_height_value = -5, .max_height_value = 10 };
    const shp = try Shape.create(gpa, .{ .height_field = s });
    defer shp.release();
    const hf = &shp.kind.height_field;
    var original: [32 * 32]f32 = undefined;
    hf.getHeights(0, 0, 32, 32, &original, 32);

    const sx = 4;
    const sy = 16;
    const cx = 16;
    const cy = 8;
    var patch: [cx * cy]f32 = undefined;
    randomField(&patch, rnd);
    const no_idx = (sy + 1) * 32 + sx + 2;
    patch[1 * cx + 2] = no_coll;
    try hf.setHeights(gpa, sx, sy, cx, cy, &patch, cx, 0.996195);

    const tol: f32 = 15.0 / 254.0;
    var verify: [32 * 32]f32 = undefined;
    hf.getHeights(0, 0, 32, 32, &verify, 32);
    for (0..32) |y| for (0..32) |x| {
        const i = y * 32 + x;
        if (i == no_idx) {
            try testing.expectEqual(no_coll, verify[i]);
        } else if (x >= sx and x < sx + cx and y >= sy and y < sy + cy) {
            try testing.expectApproxEqAbs(patch[(y - sy) * cx + x - sx], verify[i], tol);
        } else if (x + s.block_size >= sx and x < sx + cx and y + s.block_size >= sy and y < sy + cy) {
            try testing.expectApproxEqAbs(original[i], verify[i], tol); // 没改，但重新量化过
        } else {
            try testing.expectEqual(original[i], verify[i]); // 没改，也不在受影响的范围里
        }
    };
}

/// 球比格子最高的角低 0.25：一定要和这个格子碰撞
fn cellCollides(shp: *const Shape, heights: []const f32, n: usize, x: usize, y: usize) bool {
    const top = @max(@max(heights[y * n + x], heights[y * n + x + 1]), @max(heights[(y + 1) * n + x], heights[(y + 1) * n + x + 1]));
    const sphere_pos: Vec3 = .{ @as(f32, @floatFromInt(x)) + 0.5, top + 0.5 - 0.25, @as(f32, @floatFromInt(y)) + 0.5 };
    const sphere = Shape.create(gpa, .{ .sphere = .{ .radius = 0.5 } }) catch unreachable;
    defer sphere.release();
    var col: query.AnyHit(collision.CollideShapeResult) = .{};
    collision.collideShapeVsShape(sphere, shp, @splat(1), @splat(1), Mat4.translation(sphere_pos), Mat4.identity, .{}, .{}, .{}, &col, root.no_filter);
    return col.hit != null;
}

test "高度场：块数不是 2 的幂时改高度，粗的层按 1 << level 的步长更新" {
    // 20 × 20 个采样、块大小 2：每边 10 块。只有最细一层的步长是 (块数 + 1) / 2
    var samples = flatSamples(20, 0);
    const shp = try Shape.create(gpa, .{ .height_field = .{ .sample_count = 20, .block_size = 2, .min_height_value = 0, .max_height_value = 200, .samples = &samples } });
    defer shp.release();
    const hf = &shp.kind.height_field;
    const raised = flatSamples(6 * 4, 100);
    try hf.setHeights(gpa, 0, 16, 6, 4, raised[0 .. 6 * 4], 6, 0.996195);
    var heights: [20 * 20]f32 = undefined;
    hf.getHeights(0, 0, 20, 20, &heights, 20);
    for (0..19) |y| for (0..19) |x| {
        // 跳过抬高的矩形和连着它的格子
        if (x < 6 and y + 1 >= 16) continue;
        try testing.expect(cellCollides(shp, &heights, 20, x, y));
    };
    try testing.expect(cellCollides(shp, &heights, 20, 1, 17));
}

test "高度场：块数是奇数的层，改到最后一块时上一层的最后一块也更新" {
    // 每边 10 块，往上是 5、3 块（不是 2）
    var samples = flatSamples(20, 0);
    const shp = try Shape.create(gpa, .{ .height_field = .{ .sample_count = 20, .block_size = 2, .min_height_value = 0, .max_height_value = 200, .samples = &samples } });
    defer shp.release();
    const hf = &shp.kind.height_field;
    const raised = flatSamples(20 * 4, 100);
    try hf.setHeights(gpa, 0, 16, 20, 4, raised[0 .. 20 * 4], 20, 0.996195);
    var heights: [20 * 20]f32 = undefined;
    hf.getHeights(0, 0, 20, 20, &heights, 20);
    for (16..19) |y| for (0..19) |x| try testing.expect(cellCollides(shp, &heights, 20, x, y));
}

test "高度场：平的、块数不是 2 的幂时，边上的查询不进超出边界的块" {
    // 按每边 16 块建网格，超出的块范围是反的；平的时候反量化后可能不反了
    const n = 20;
    const max_c: f32 = n - 1;
    var samples = flatSamples(n, 100);
    const shp = try Shape.create(gpa, .{ .height_field = .{ .sample_count = n, .block_size = 2, .samples = &samples } });
    defer shp.release();
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    for (0..n) |i| {
        const fi: f32 = @floatFromInt(i);
        for ([_]Vec3{ .{ max_c + 0.5, 100.5, fi }, .{ fi, 100.5, max_c + 0.5 } }) |p| {
            var all: query.AllHits(collision.CollideShapeResult) = .init(gpa);
            defer all.deinit();
            collision.collideShapeVsShape(sphere, shp, @splat(1), @splat(1), Mat4.translation(p), Mat4.identity, .{}, .{}, .{}, &all, root.no_filter);
            try testing.expect(all.hits.items.len > 0);
            for (all.hits.items) |h| {
                try testing.expect(h.contact_point_on2[0] <= max_c);
                try testing.expect(h.contact_point_on2[2] <= max_c);
            }
        }
    }
}

test "高度场：改材质（新材质追加、位数变多、不给材质表）" {
    const n = 32;
    const n1 = n - 1;
    var samples = flatSamples(n, 0);
    var indices: [n1 * n1]u8 = @splat(0);
    const m = [_]root.Material{ 10, 11, 12, 13, 14, 15 };
    const shp = try Shape.create(gpa, .{ .height_field = .{ .sample_count = n, .bits_per_sample = 8, .block_size = 4, .samples = &samples, .materials = m[0..1], .material_indices = &indices } });
    defer shp.release();
    const hf = &shp.kind.height_field;
    var state: [n1 * n1]root.Material = @splat(m[0]);
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();

    const Check = struct {
        fn run(h: *const HeightField, st: []const root.Material) !void {
            var got: [n1 * n1]u8 = undefined;
            h.getMaterials(0, 0, n1, n1, &got, n1);
            for (st, got) |want, g| try testing.expectEqual(want, h.materials.items[g]);
        }
        fn update(h: *HeightField, st: []root.Material, r: std.Random, x0: u32, y0: u32, sx: u32, sy: u32, list: ?[]const root.Material) !void {
            const ml = list orelse h.materials.items;
            const patch = try gpa.alloc(u8, sx * sy);
            defer gpa.free(patch);
            for (0..sy) |y| for (0..sx) |x| {
                const k = r.intRangeAtMost(u8, 0, @intCast(ml.len - 1));
                patch[y * sx + x] = k;
                st[(y0 + y) * n1 + x0 + x] = ml[k];
            };
            try h.setMaterials(gpa, x0, y0, sx, sy, patch, sx, list);
        }
    };
    try Check.run(hf, &state);
    try Check.update(hf, &state, rnd, 4, 16, 16, 8, &.{ m[1], m[0] });
    try Check.run(hf, &state);
    try Check.update(hf, &state, rnd, 8, 16, 16, 8, &.{ m[0], m[2] });
    try Check.run(hf, &state);
    try Check.update(hf, &state, rnd, 8, 8, 16, 8, &.{ m[0], m[1], m[2], m[3] });
    try Check.run(hf, &state);
    try Check.update(hf, &state, rnd, 0, 0, 30, 30, &.{ m[0], m[1], m[4], m[2], m[3] });
    try Check.run(hf, &state);
    try Check.update(hf, &state, rnd, 1, 1, 30, 30, &.{ m[4], m[3], m[0], m[1], m[2], m[5] });
    try Check.run(hf, &state);
    try Check.update(hf, &state, rnd, 2, 5, 10, 15, null);
    try Check.run(hf, &state);
    for (0..n1) |y| for (0..n1) |x| try testing.expectEqual(state[y * n1 + x], hf.materialAt(@intCast(x), @intCast(y)));
}

/// 带一个洞的平滑高度场，查询结果能解析地算出来（上游 SinCosHeightField）
const SinCos = struct {
    const hole_x = 10;
    const hole_y = 13;
    settings: Settings,
    samples: []f32,
    shape: *Shape,

    fn height(x: usize, y: usize) f32 {
        return @sin(0.3 * @as(f32, @floatFromInt(x))) * @cos(0.25 * @as(f32, @floatFromInt(y)));
    }
    fn isHole(x: usize, y: usize) bool {
        return x == hole_x and y == hole_y;
    }

    fn init(n: u32) !SinCos {
        const samples = try gpa.alloc(f32, @as(usize, n) * n);
        errdefer gpa.free(samples);
        for (0..n) |y| for (0..n) |x| {
            samples[y * n + x] = if (isHole(x, y)) no_coll else height(x, y);
        };
        // 每个采样 16 位：量化误差小到能和解析曲面比
        const s: Settings = .{ .offset = .{ -20, 3, -15 }, .scale = .{ 1.5, 2, 1.25 }, .sample_count = n, .block_size = 2, .bits_per_sample = hfm.max_bits_per_sample, .samples = samples };
        return .{ .settings = s, .samples = samples, .shape = try Shape.create(gpa, .{ .height_field = s }) };
    }
    fn deinit(self: *SinCos) void {
        self.shape.release();
        gpa.free(self.samples);
    }
    fn hf(self: *const SinCos) *const HeightField {
        return &self.shape.kind.height_field;
    }
    fn position(self: *const SinCos, x: usize, y: usize) Vec3 {
        return self.settings.offset + self.settings.scale * Vec3{ @floatFromInt(x), height(x, y), @floatFromInt(y) };
    }

    const Tri = struct { x: u32, y: u32, t: u32, has_collision: bool, v: [3]Vec3, centroid: Vec3, normal: Vec3 };

    /// 三角形 0 是 (x, y)、(x, y + 1)、(x + 1, y + 1)，三角形 1 是 (x, y)、(x + 1, y + 1)、(x + 1, y)（法线朝上）
    fn triangle(self: *const SinCos, x: u32, y: u32, t: u32) Tri {
        const x2 = if (t == 0) x else x + 1;
        const y2 = if (t == 0) y + 1 else y;
        var v = [3]Vec3{ self.position(x, y), self.position(x2, y2), self.position(x + 1, y + 1) };
        if (t == 1) std.mem.swap(Vec3, &v[1], &v[2]);
        const normal = math.normalize(math.cross(v[1] - v[0], v[2] - v[0]));
        return .{ .x = x, .y = y, .t = t, .has_collision = !isHole(x, y) and !isHole(x2, y2) and !isHole(x + 1, y + 1), .v = v, .centroid = (v[0] + v[1] + v[2]) / @as(Vec3, @splat(3)), .normal = normal };
    }

    fn expectId(self: *const SinCos, id: query.SubShapeId, tri: Tri) !void {
        const c = self.hf().decode(id);
        try testing.expectEqual(tri.x, c.x);
        try testing.expectEqual(tri.y, c.y);
        try testing.expectEqual(tri.t, c.triangle);
    }
};

test "高度场：沿法线把球扫向每个三角形的重心，正好扫一半碰到；洞去掉 6 个三角形" {
    const radius: f32 = 0.1; // 小到球在三角形里、碰不到相邻的
    const dist: f32 = 0.5;
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = radius } });
    defer sphere.release();
    for ([_]u32{ 32, 33 }) |n| { // 2 的幂和非 2 的幂
        var f = try SinCos.init(n);
        defer f.deinit();
        var hits: usize = 0;
        var misses: usize = 0;
        for (0..n - 1) |y| for (0..n - 1) |x| for (0..2) |t| {
            const tri = f.triangle(@intCast(x), @intCast(y), @intCast(t));
            try testing.expect(tri.normal[1] > 0);
            const start = tri.centroid + math.scale(tri.normal, radius + dist);
            const cast: collision.ShapeCast = .fromWorldTransform(sphere, @splat(1), Mat4.translation(start), math.scale(tri.normal, -2 * dist));
            var col: query.ClosestHit(collision.ShapeCastResult) = .{};
            collision.castShapeVsShapeWorld(cast, .{}, f.shape, @splat(1), root.no_filter, Mat4.identity, .{}, .{}, &col);
            if (tri.has_collision) {
                hits += 1;
                const h = col.hit.?;
                try testing.expectApproxEqAbs(0.5, h.fraction, 1e-5);
                try expectVec(tri.centroid, h.contact.contact_point_on1, 1e-5);
                try expectVec(tri.centroid, h.contact.contact_point_on2, 1e-5);
                try expectVec(tri.normal, -math.normalize(h.contact.penetration_axis), 1e-4);
                try testing.expectEqual(0, h.contact.penetration_depth);
                try f.expectId(h.contact.sub_shape_id2, tri);
                try testing.expect(!h.is_back_face_hit);
            } else {
                misses += 1;
                try testing.expect(col.hit == null);
            }
        };
        try testing.expectEqual(6, misses);
        try testing.expectEqual(2 * (n - 1) * (n - 1) - 6, hits);
    }
}

test "高度场：沿法线打射线，正好一半命中重心；法线、子形状编号对；背面默认忽略" {
    for ([_]u32{ 32, 33 }) |n| {
        var f = try SinCos.init(n);
        defer f.deinit();
        var hits: usize = 0;
        var misses: usize = 0;
        for (0..n - 1) |y| for (0..n - 1) |x| for (0..2) |t| {
            const tri = f.triangle(@intCast(x), @intCast(y), @intCast(t));
            const ray: query.RayCast = .{ .origin = tri.centroid + tri.normal, .direction = math.scale(tri.normal, -2) };
            var hit: query.RayCastResult = .{};
            try testing.expectEqual(tri.has_collision, f.shape.castRay(ray, .{}, &hit));
            var all: query.AllHits(query.RayCastResult) = .init(gpa);
            defer all.deinit();
            f.shape.castRayAll(ray, .{}, .{}, &all, root.no_filter);
            if (tri.has_collision) {
                hits += 1;
                try testing.expectApproxEqAbs(0.5, hit.fraction, 1e-5);
                try f.expectId(hit.sub_shape_id, tri);
                const p = ray.pointAt(hit.fraction);
                try expectVec(tri.centroid, p, 1e-5);
                try expectVec(tri.normal, f.shape.surfaceNormal(hit.sub_shape_id, p), 1e-4);
                try testing.expectEqual(1, all.hits.items.len);
                try testing.expectApproxEqAbs(0.5, all.hits.items[0].fraction, 1e-5);
                try f.expectId(all.hits.items[0].sub_shape_id, tri);
            } else {
                misses += 1;
                try testing.expect(hit.fraction > 1);
                try testing.expectEqual(0, all.hits.items.len);
            }
        };
        try testing.expectEqual(6, misses);
        try testing.expectEqual(2 * (n - 1) * (n - 1) - 6, hits);
    }
}

test "高度场：点投到曲面上落在重心；高度场外的点不投" {
    for ([_]u32{ 32, 33 }) |n| {
        var f = try SinCos.init(n);
        defer f.deinit();
        var hits: usize = 0;
        var misses: usize = 0;
        for (0..n - 1) |y| for (0..n - 1) |x| for (0..2) |t| {
            const tri = f.triangle(@intCast(x), @intCast(y), @intCast(t));
            const r = f.hf().projectOntoSurface(tri.centroid + Vec3{ 0, 10, 0 });
            try testing.expectEqual(tri.has_collision, r != null);
            if (r) |sp| {
                hits += 1;
                try expectVec(tri.centroid, sp.position, 1e-5);
                try f.expectId(sp.sub_shape_id, tri);
            } else misses += 1;
        };
        try testing.expectEqual(6, misses);
        try testing.expectEqual(2 * (n - 1) * (n - 1) - 6, hits);
        // 33 个采样时还测了内部补到块大小倍数的那部分
        const s = f.settings;
        const max_c: f32 = @as(f32, @floatFromInt(n - 1)) + 0.5;
        const inside: f32 = 5.5;
        for ([_]Vec3{ .{ -0.5, 0, inside }, .{ inside, 0, -0.5 }, .{ max_c, 0, inside }, .{ inside, 0, max_c } }) |p| {
            try testing.expect(f.hf().projectOntoSurface(s.offset + s.scale * p) == null);
        }
    }
}

test "高度场：支撑面就是三角形，里外颠倒的缩放反转绕序" {
    for ([_]u32{ 32, 33 }) |n| {
        var f = try SinCos.init(n);
        defer f.deinit();
        for (0..n - 1) |y| for (0..n - 1) |x| for (0..2) |t| {
            const tri = f.triangle(@intCast(x), @intCast(y), @intCast(t));
            if (!tri.has_collision) continue;
            const sp = f.hf().projectOntoSurface(tri.centroid + Vec3{ 0, 10, 0 }).?;
            try f.expectId(sp.sub_shape_id, tri);
            var face2: Face = .{};
            f.shape.supportingFace(sp.sub_shape_id, .{ 0, 1, 0 }, @splat(1), Mat4.identity, &face2);
            try testing.expectEqual(3, face2.items().len);
            for (0..3) |i| try expectVec(tri.v[i], face2.items()[i], 1e-5);
            const scale: Vec3 = .{ -1, 2, 3 };
            const m = Mat4.fromTrs(.{ 1, 2, 3 }, math.Quat.fromAxisAngle(.{ 0, 1, 0 }, 0.3), @splat(1));
            const ms = m.mul(Mat4.scaling(scale));
            face2.clear();
            f.shape.supportingFace(sp.sub_shape_id, .{ 0, 1, 0 }, scale, m, &face2);
            try testing.expectEqual(3, face2.items().len);
            try expectVec(ms.mulPoint(tri.v[0]), face2.items()[0], 1e-4);
            try expectVec(ms.mulPoint(tri.v[2]), face2.items()[1], 1e-4);
            try expectVec(ms.mulPoint(tri.v[1]), face2.items()[2], 1e-4);
        };
    }
}

test "高度场：碰撞、扫掠、射线和用它自己的三角形建的网格结果一样" {
    const n = 16;
    var prng = std.Random.DefaultPrng.init(8);
    const rnd = prng.random();
    var samples: [n * n]f32 = undefined;
    for (&samples, 0..) |*h, i| h.* = @sin(@as(f32, @floatFromInt(i % n)) * 0.7) * 0.8 + rnd.float(f32) * 0.3;
    samples[5 * n + 7] = no_coll;
    samples[11 * n + 3] = no_coll;
    const hs = try Shape.create(gpa, .{ .height_field = .{ .sample_count = n, .block_size = 4, .bits_per_sample = 16, .samples = &samples, .offset = .{ -8, 0, -8 }, .scale = .{ 1, 1.5, 1 } } });
    defer hs.release();
    const hf = &hs.kind.height_field;

    // 同样的三角形建网格（顶点用高度场解压后的位置）
    var verts: [n * n][3]f32 = undefined;
    for (0..n) |y| for (0..n) |x| {
        verts[y * n + x] = hf.position(@intCast(x), @intCast(y));
    };
    var tris: std.ArrayList(root.mesh.IndexedTriangle) = .empty;
    defer tris.deinit(gpa);
    for (0..n - 1) |y| for (0..n - 1) |x| {
        const xi: u32 = @intCast(x);
        const yi: u32 = @intCast(y);
        const a = yi * n + xi;
        const quad = [2][3]u32{ .{ a, a + n, a + n + 1 }, .{ a, a + n + 1, a + 1 } };
        for (quad) |q| {
            var ok = true;
            for (q) |v| ok = ok and !hf.isNoCollision(v % n, v / n);
            if (ok) try tris.append(gpa, .{ .idx = q });
        }
    };
    const ms = try Shape.create(gpa, .{ .mesh = .{ .vertices = &verts, .triangles = tris.items } });
    defer ms.release();

    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 0.6 } });
    defer sphere.release();
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 0.4, 0.3, 0.7 } } });
    defer box.release();
    const settings: collision.CollideShapeSettings = .{ .active_edge_mode = .collide_with_all };
    var hits: usize = 0;
    for (0..300) |_| {
        const p: Vec3 = .{ rnd.float(f32) * 18 - 9, rnd.float(f32) * 3 - 1, rnd.float(f32) * 18 - 9 };
        const m = Mat4.fromTrs(p, math.Quat.fromAxisAngle(math.normalize(p + Vec3{ 0.1, 2, 0.3 }), rnd.float(f32) * 6), @splat(1));
        for ([_]*Shape{ sphere, box }) |s1| {
            var a: query.AllHits(collision.CollideShapeResult) = .init(gpa);
            defer a.deinit();
            var b: query.AllHits(collision.CollideShapeResult) = .init(gpa);
            defer b.deinit();
            collision.collideShapeVsShape(s1, hs, @splat(1), @splat(1), m, Mat4.identity, .{}, .{}, settings, &a, root.no_filter);
            collision.collideShapeVsShape(s1, ms, @splat(1), @splat(1), m, Mat4.identity, .{}, .{}, settings, &b, root.no_filter);
            try testing.expectEqual(b.hits.items.len, a.hits.items.len);
            hits += a.hits.items.len;
            var da: [64]f32 = undefined;
            var db: [64]f32 = undefined;
            for (a.hits.items, b.hits.items, 0..) |x, y, i| {
                da[i] = x.penetration_depth;
                db[i] = y.penetration_depth;
            }
            const k = a.hits.items.len;
            std.mem.sort(f32, da[0..k], {}, std.sort.asc(f32));
            std.mem.sort(f32, db[0..k], {}, std.sort.asc(f32));
            for (da[0..k], db[0..k]) |x, y| try testing.expectApproxEqAbs(y, x, 1e-4);

            // 往下扫 4 米
            const cast: collision.ShapeCast = .init(s1, @splat(1), m, .{ 0, -4, 0 });
            var ca: query.ClosestHit(collision.ShapeCastResult) = .{};
            var cb: query.ClosestHit(collision.ShapeCastResult) = .{};
            collision.castShapeVsShapeWorld(cast, .{}, hs, @splat(1), root.no_filter, Mat4.identity, .{}, .{}, &ca);
            collision.castShapeVsShapeWorld(cast, .{}, ms, @splat(1), root.no_filter, Mat4.identity, .{}, .{}, &cb);
            try testing.expectEqual(cb.hit == null, ca.hit == null);
            if (cb.hit) |h| try testing.expectApproxEqAbs(h.fraction, ca.hit.?.fraction, 1e-4);
        }
        // 射线
        const ray: query.RayCast = .{ .origin = p + Vec3{ 0, 2, 0 }, .direction = .{ rnd.float(f32) - 0.5, -6, rnd.float(f32) - 0.5 } };
        var ra: query.RayCastResult = .{};
        var rb: query.RayCastResult = .{};
        try testing.expectEqual(ms.castRay(ray, .{}, &rb), hs.castRay(ray, .{}, &ra));
        try testing.expectApproxEqAbs(rb.fraction, ra.fraction, 1e-5);
    }
    try testing.expect(hits > 100);
}
