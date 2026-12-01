//! 三角形光栅化成高度场（上游 RecastRasterization.cpp）：三角形先按行（z）再按列（x）切成格子里的多边形，
//! 每格多边形的 y 范围对齐到格高，作为实心区间加进高度场。这段很热，保持和上游一样的写法。
//! 移植自 recastnavigation 9f4ce64 Recast/Source/RecastRasterization.cpp（zlib）。
const std = @import("std");
const hf_mod = @import("heightfield.zig");
const Allocator = std.mem.Allocator;
const Heightfield = hf_mod.Heightfield;

fn overlapBounds(a_min: [3]f32, a_max: [3]f32, b_min: [3]f32, b_max: [3]f32) bool {
    return a_min[0] <= b_max[0] and a_max[0] >= b_min[0] and
        a_min[1] <= b_max[1] and a_max[1] >= b_min[1] and
        a_min[2] <= b_max[2] and a_max[2] >= b_min[2];
}

/// 凸多边形（最多 12 个顶点）沿 axis = axis_offset 切成两半（上游 dividePoly）：out1 在 axis_offset 下面（差值 ≥ 0 的一侧）
fn dividePoly(in: []const f32, n_in: usize, out1: []f32, n_out1: *usize, out2: []f32, n_out2: *usize, axis_offset: f32, axis: usize) void {
    std.debug.assert(n_in <= 12);
    var delta: [12]f32 = undefined;
    for (0..n_in) |i| delta[i] = axis_offset - in[i * 3 + axis];
    var p1: usize = 0;
    var p2: usize = 0;
    n_out1.* = 0;
    n_out2.* = 0;
    if (n_in == 0) return; // 前面的行 / 列已经切完了
    var b = n_in - 1;
    for (0..n_in) |a| {
        const same_side = (delta[a] >= 0) == (delta[b] >= 0);
        if (!same_side) {
            const s = delta[b] / (delta[b] - delta[a]);
            for (0..3) |k| out1[p1 * 3 + k] = in[b * 3 + k] + (in[a * 3 + k] - in[b * 3 + k]) * s;
            @memcpy(out2[p2 * 3 ..][0..3], out1[p1 * 3 ..][0..3]);
            p1 += 1;
            p2 += 1;
            // 切线上的点上面已经加过
            if (delta[a] > 0) {
                @memcpy(out1[p1 * 3 ..][0..3], in[a * 3 ..][0..3]);
                p1 += 1;
            } else if (delta[a] < 0) {
                @memcpy(out2[p2 * 3 ..][0..3], in[a * 3 ..][0..3]);
                p2 += 1;
            }
        } else {
            // 切线上的点两边都加
            if (delta[a] >= 0) {
                @memcpy(out1[p1 * 3 ..][0..3], in[a * 3 ..][0..3]);
                p1 += 1;
                if (delta[a] != 0) {
                    b = a;
                    continue;
                }
            }
            @memcpy(out2[p2 * 3 ..][0..3], in[a * 3 ..][0..3]);
            p2 += 1;
        }
        b = a;
    }
    n_out1.* = p1;
    n_out2.* = p2;
}

/// 光栅化一个三角形（上游 rasterizeTri）
fn rasterizeTri(gpa: Allocator, v0: []const f32, v1: []const f32, v2: []const f32, area: u8, hf: *Heightfield, inv_cs: f32, inv_ch: f32, flag_merge_threshold: i32) Allocator.Error!void {
    var tri_min: [3]f32 = v0[0..3].*;
    var tri_max: [3]f32 = v0[0..3].*;
    for (0..3) |k| {
        tri_min[k] = @min(tri_min[k], v1[k]);
        tri_min[k] = @min(tri_min[k], v2[k]);
        tri_max[k] = @max(tri_max[k], v1[k]);
        tri_max[k] = @max(tri_max[k], v2[k]);
    }
    // 碰不到高度场的跳过
    if (!overlapBounds(tri_min, tri_max, hf.bmin, hf.bmax)) return;
    const w = hf.width;
    const h = hf.height;
    const by = hf.bmax[1] - hf.bmin[1];
    const cs = hf.cs;

    // 三角形在 z 方向占的行（从 -1 开始，好在瓦片开头正确地切）
    var z0: i32 = @intFromFloat((tri_min[2] - hf.bmin[2]) * inv_cs);
    var z1: i32 = @intFromFloat((tri_max[2] - hf.bmin[2]) * inv_cs);
    z0 = std.math.clamp(z0, -1, h - 1);
    z1 = std.math.clamp(z1, 0, h - 1);

    var buf: [4][7 * 3]f32 = undefined;
    var in: []f32 = &buf[0];
    var in_row: []f32 = &buf[1];
    var p1: []f32 = &buf[2];
    var p2: []f32 = &buf[3];
    @memcpy(in[0..3], v0[0..3]);
    @memcpy(in[3..6], v1[0..3]);
    @memcpy(in[6..9], v2[0..3]);
    var nv_row: usize = undefined;
    var nv_in: usize = 3;

    var z = z0;
    while (z <= z1) : (z += 1) {
        // 切出这一行，剩下的留给后面的行
        const cell_z = hf.bmin[2] + @as(f32, @floatFromInt(z)) * cs;
        dividePoly(in, nv_in, in_row, &nv_row, p1, &nv_in, cell_z + cs, 2);
        std.mem.swap([]f32, &in, &p1);
        if (nv_row < 3) continue;
        if (z < 0) continue;

        // 这一行的 x 范围
        var min_x = in_row[0];
        var max_x = in_row[0];
        for (1..nv_row) |v| {
            if (min_x > in_row[v * 3]) min_x = in_row[v * 3];
            if (max_x < in_row[v * 3]) max_x = in_row[v * 3];
        }
        var x0: i32 = @intFromFloat((min_x - hf.bmin[0]) * inv_cs);
        var x1: i32 = @intFromFloat((max_x - hf.bmin[0]) * inv_cs);
        if (x1 < 0 or x0 >= w) continue;
        x0 = std.math.clamp(x0, -1, w - 1);
        x1 = std.math.clamp(x1, 0, w - 1);

        var nv: usize = undefined;
        var nv2 = nv_row;
        var x = x0;
        while (x <= x1) : (x += 1) {
            // 切出这一格
            const cx = hf.bmin[0] + @as(f32, @floatFromInt(x)) * cs;
            dividePoly(in_row, nv2, p1, &nv, p2, &nv2, cx + cs, 0);
            std.mem.swap([]f32, &in_row, &p2);
            if (nv < 3) continue;
            if (x < 0) continue;

            // 区间的上下沿
            var span_min = p1[1];
            var span_max = p1[1];
            for (1..nv) |v| {
                span_min = @min(span_min, p1[v * 3 + 1]);
                span_max = @max(span_max, p1[v * 3 + 1]);
            }
            span_min -= hf.bmin[1];
            span_max -= hf.bmin[1];
            // 整个在高度场外的跳过
            if (span_max < 0) continue;
            if (span_min > by) continue;
            if (span_min < 0) span_min = 0;
            if (span_max > by) span_max = by;
            // 对齐到格高
            const smin: u16 = @intCast(std.math.clamp(@as(i32, @intFromFloat(@floor(span_min * inv_ch))), 0, hf_mod.span_max_height));
            const smax: u16 = @intCast(std.math.clamp(@as(i32, @intFromFloat(@ceil(span_max * inv_ch))), @as(i32, smin) + 1, hf_mod.span_max_height));
            try hf.addSpan(gpa, x, z, smin, smax, area, flag_merge_threshold);
        }
    }
}

/// 光栅化一个三角形（上游 rcRasterizeTriangle）
pub fn rasterizeTriangle(gpa: Allocator, v0: []const f32, v1: []const f32, v2: []const f32, area: u8, hf: *Heightfield, flag_merge_threshold: i32) Allocator.Error!void {
    try rasterizeTri(gpa, v0, v1, v2, area, hf, 1.0 / hf.cs, 1.0 / hf.ch, flag_merge_threshold);
}

/// 光栅化带下标的三角形网格（上游 rcRasterizeTriangles）；flag_merge_threshold 一般是 walkable_climb
pub fn rasterizeTriangles(gpa: Allocator, verts: []const f32, tris: []const i32, areas: []const u8, hf: *Heightfield, flag_merge_threshold: i32) Allocator.Error!void {
    const inv_cs = 1.0 / hf.cs;
    const inv_ch = 1.0 / hf.ch;
    for (areas, 0..) |a, i| {
        const t = tris[3 * i ..][0..3];
        try rasterizeTri(gpa, verts[@intCast(t[0] * 3)..], verts[@intCast(t[1] * 3)..], verts[@intCast(t[2] * 3)..], a, hf, inv_cs, inv_ch, flag_merge_threshold);
    }
}

const testing = std.testing;

test "光栅化：平放的四边形铺满一层" {
    const gpa = testing.allocator;
    var hf: Heightfield = try .init(gpa, 4, 4, .{ 0, 0, 0 }, .{ 4, 4, 4 }, 1, 0.5);
    defer hf.deinit(gpa);
    const verts = [_]f32{ 0, 1, 0, 4, 1, 0, 4, 1, 4, 0, 1, 4 };
    const tris = [_]i32{ 0, 2, 1, 0, 3, 2 };
    const areas = [_]u8{ hf_mod.walkable_area, hf_mod.walkable_area };
    try rasterizeTriangles(gpa, &verts, &tris, &areas, &hf, 1);
    try testing.expectEqual(@as(usize, 16), hf.spanCount());
    for (hf.spans) |s| {
        try testing.expectEqual(@as(u16, 2), s.?.smin);
        try testing.expectEqual(@as(u16, 3), s.?.smax);
    }
}
