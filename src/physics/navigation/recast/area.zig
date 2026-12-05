//! 紧凑高度场上的区域处理（上游 RecastArea.cpp）：按角色半径腐蚀可走区域、区域编号的中值滤波、
//! 盒子 / 凸多边形 / 圆柱范围里标区域、凸多边形外扩。
//! 移植自 recastnavigation 9f4ce64 Recast/Source/RecastArea.cpp（zlib）。
const std = @import("std");
const math = @import("core").math;
const Vec3d = math.Vec3d;
const hf_mod = @import("heightfield.zig");
const Allocator = std.mem.Allocator;
const CompactHeightfield = hf_mod.CompactHeightfield;
const getCon = hf_mod.getCon;
const not_connected = hf_mod.not_connected;
const null_area = hf_mod.null_area;

/// 离边界（不可走或缺邻居的区间）近于 erosion_radius 的区间标成不可走（上游 rcErodeWalkableArea）：
/// 先标边界，再两遍扫描算近似距离（直邻 2、斜邻 3）
pub fn erodeWalkableArea(gpa: Allocator, erosion_radius: i32, chf: *CompactHeightfield) Allocator.Error!void {
    const w = chf.width;
    const h = chf.height;
    const dist = try gpa.alloc(u8, @intCast(chf.span_count));
    defer gpa.free(dist);
    @memset(dist, 0xff);
    // 边界
    var z: i32 = 0;
    while (z < h) : (z += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const cell = chf.cells[@intCast(x + z * w)];
            for (cell.index..cell.index + cell.count) |i| {
                if (chf.areas[i] == null_area) {
                    dist[i] = 0;
                    continue;
                }
                const s = chf.spans[i];
                // 四个方向都要有可走的邻居
                var n: u32 = 0;
                for (0..4) |d| {
                    const dir: u2 = @intCast(d);
                    if (getCon(s, dir) == not_connected) break;
                    if (chf.areas[chf.neighbor(x, z, s, dir)] == null_area) break;
                    n += 1;
                }
                if (n != 4) dist[i] = 0;
            }
        }
    }
    // 第一遍：从左下往右上
    z = 0;
    while (z < h) : (z += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const cell = chf.cells[@intCast(x + z * w)];
            for (cell.index..cell.index + cell.count) |i| {
                const s = chf.spans[i];
                relax(chf, dist, i, x, z, s, 0, 3);
                relax(chf, dist, i, x, z, s, 3, 2);
            }
        }
    }
    // 第二遍：从右上往左下
    z = h - 1;
    while (z >= 0) : (z -= 1) {
        var x: i32 = w - 1;
        while (x >= 0) : (x -= 1) {
            const cell = chf.cells[@intCast(x + z * w)];
            for (cell.index..cell.index + cell.count) |i| {
                const s = chf.spans[i];
                relax(chf, dist, i, x, z, s, 2, 1);
                relax(chf, dist, i, x, z, s, 1, 0);
            }
        }
    }
    const min_dist: u8 = @truncate(@as(u32, @bitCast(erosion_radius * 2)));
    for (dist, chf.areas) |d, *a| {
        if (d < min_dist) a.* = null_area;
    }
}

/// 从 dir 方向的直邻（+2）和它再往 dir2 方向的斜邻（+3）更新距离
fn relax(chf: *const CompactHeightfield, dist: []u8, i: usize, x: i32, z: i32, s: hf_mod.CompactSpan, dir: u2, dir2: u2) void {
    if (getCon(s, dir) == not_connected) return;
    const ax = x + hf_mod.dirOffsetX(dir);
    const az = z + hf_mod.dirOffsetZ(dir);
    const ai = chf.neighbor(x, z, s, dir);
    const as = chf.spans[ai];
    const nd: u8 = @intCast(@min(@as(i32, dist[ai]) + 2, 255));
    if (nd < dist[i]) dist[i] = nd;
    if (getCon(as, dir2) != not_connected) {
        const bi = chf.neighbor(ax, az, as, dir2);
        const nd2: u8 = @intCast(@min(@as(i32, dist[bi]) + 3, 255));
        if (nd2 < dist[i]) dist[i] = nd2;
    }
}

/// 区域编号的 3×3 中值滤波，去掉噪点（上游 rcMedianFilterWalkableArea）
pub fn medianFilterWalkableArea(gpa: Allocator, chf: *CompactHeightfield) Allocator.Error!void {
    const w = chf.width;
    const h = chf.height;
    const areas = try gpa.alloc(u8, @intCast(chf.span_count));
    defer gpa.free(areas);
    @memset(areas, 0xff);
    var z: i32 = 0;
    while (z < h) : (z += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const cell = chf.cells[@intCast(x + z * w)];
            for (cell.index..cell.index + cell.count) |i| {
                const s = chf.spans[i];
                if (chf.areas[i] == null_area) {
                    areas[i] = chf.areas[i];
                    continue;
                }
                var nei: [9]u8 = @splat(chf.areas[i]);
                for (0..4) |d| {
                    const dir: u2 = @intCast(d);
                    if (getCon(s, dir) == not_connected) continue;
                    const ax = x + hf_mod.dirOffsetX(dir);
                    const az = z + hf_mod.dirOffsetZ(dir);
                    const ai = chf.neighbor(x, z, s, dir);
                    if (chf.areas[ai] != null_area) nei[d * 2] = chf.areas[ai];
                    const as = chf.spans[ai];
                    const dir2: u2 = dir +% 1;
                    if (getCon(as, dir2) != not_connected) {
                        const bi = chf.neighbor(ax, az, as, dir2);
                        if (chf.areas[bi] != null_area) nei[d * 2 + 1] = chf.areas[bi];
                    }
                }
                std.sort.insertion(u8, &nei, {}, std.sort.asc(u8));
                areas[i] = nei[4];
            }
        }
    }
    @memcpy(chf.areas, areas);
}

/// 网格范围 [min, max]（格），裁到场里；完全在外面时 null
fn footprint(chf: *const CompactHeightfield, bmin: Vec3d, bmax: Vec3d) ?struct { x0: i32, y0: i32, z0: i32, x1: i32, y1: i32, z1: i32 } {
    var x0: i32 = @intFromFloat((bmin[0] - chf.bmin[0]) / chf.cs);
    const y0: i32 = @intFromFloat((bmin[1] - chf.bmin[1]) / chf.ch);
    var z0: i32 = @intFromFloat((bmin[2] - chf.bmin[2]) / chf.cs);
    var x1: i32 = @intFromFloat((bmax[0] - chf.bmin[0]) / chf.cs);
    const y1: i32 = @intFromFloat((bmax[1] - chf.bmin[1]) / chf.ch);
    var z1: i32 = @intFromFloat((bmax[2] - chf.bmin[2]) / chf.cs);
    if (x1 < 0 or x0 >= chf.width or z1 < 0 or z0 >= chf.height) return null;
    if (x0 < 0) x0 = 0;
    if (x1 >= chf.width) x1 = chf.width - 1;
    if (z0 < 0) z0 = 0;
    if (z1 >= chf.height) z1 = chf.height - 1;
    return .{ .x0 = x0, .y0 = y0, .z0 = z0, .x1 = x1, .y1 = y1, .z1 = z1 };
}

/// 盒子里的可走区间标成 area_id（上游 rcMarkBoxArea）
pub fn markBoxArea(bmin: Vec3d, bmax: Vec3d, area_id: u8, chf: *CompactHeightfield) void {
    const f = footprint(chf, bmin, bmax) orelse return;
    var z = f.z0;
    while (z <= f.z1) : (z += 1) {
        var x = f.x0;
        while (x <= f.x1) : (x += 1) {
            const cell = chf.cells[@intCast(x + z * chf.width)];
            for (cell.index..cell.index + cell.count) |i| {
                const y: i32 = chf.spans[i].y;
                if (y < f.y0 or y > f.y1) continue;
                if (chf.areas[i] == null_area) continue;
                chf.areas[i] = area_id;
            }
        }
    }
}

fn pointInPoly(verts: []const f64, p: Vec3d) bool {
    const n = verts.len / 3;
    var inside = false;
    var j = n - 1;
    for (0..n) |i| {
        defer j = i;
        const vi = verts[i * 3 ..];
        const vj = verts[j * 3 ..];
        if ((vi[2] > p[2]) == (vj[2] > p[2])) continue;
        if (p[0] >= (vj[0] - vi[0]) * (p[2] - vi[2]) / (vj[2] - vi[2]) + vi[0]) continue;
        inside = !inside;
    }
    return inside;
}

/// 凸多边形（投影到 xz 平面，从 min_y 拉伸到 max_y）里的可走区间标成 area_id（上游 rcMarkConvexPolyArea）
pub fn markConvexPolyArea(verts: []const f64, min_y: f64, max_y: f64, area_id: u8, chf: *CompactHeightfield) void {
    var bmin: Vec3d = verts[0..3].*;
    var bmax: Vec3d = verts[0..3].*;
    var i: usize = 3;
    while (i < verts.len) : (i += 3) {
        for (0..3) |k| {
            bmin[k] = @min(bmin[k], verts[i + k]);
            bmax[k] = @max(bmax[k], verts[i + k]);
        }
    }
    bmin[1] = min_y;
    bmax[1] = max_y;
    const f = footprint(chf, bmin, bmax) orelse return;
    var z = f.z0;
    while (z <= f.z1) : (z += 1) {
        var x = f.x0;
        while (x <= f.x1) : (x += 1) {
            const cell = chf.cells[@intCast(x + z * chf.width)];
            for (cell.index..cell.index + cell.count) |si| {
                if (chf.areas[si] == null_area) continue;
                const y: i32 = chf.spans[si].y;
                if (y < f.y0 or y > f.y1) continue;
                const p = Vec3d{ chf.bmin[0] + (@as(f64, @floatFromInt(x)) + 0.5) * chf.cs, 0, chf.bmin[2] + (@as(f64, @floatFromInt(z)) + 0.5) * chf.cs };
                if (pointInPoly(verts, p)) chf.areas[si] = area_id;
            }
        }
    }
}

const epsilon: f64 = 1e-6;

fn safeNormalize(v: *Vec3d) void {
    const sq = v[0] * v[0] + v[1] * v[1] + v[2] * v[2];
    if (sq > epsilon) {
        const inv = 1.0 / @sqrt(sq);
        v[0] *= inv;
        v[1] *= inv;
        v[2] *= inv;
    }
}

/// 凸多边形沿顶点法线往外扩 offset，尖角处加点切成斜角（给 markConvexPolyArea 用；上游 rcOffsetPoly）。
/// out 最多要 2 × 顶点数；放不下时返回 0
pub fn offsetPoly(verts: []const f64, offset: f64, out: []f64) usize {
    // 斜接变成斜切的界限（同 SVG 的 stroke-miterlimit）
    const miter_limit: f64 = 1.20;
    const n = verts.len / 3;
    const max_out = out.len / 3;
    var n_out: usize = 0;
    for (0..n) |vi| {
        const a = verts[((vi + n - 1) % n) * 3 ..][0..3];
        const b = verts[vi * 3 ..][0..3];
        const c = verts[((vi + 1) % n) * 3 ..][0..3];
        // xz 平面上 A→B、B→C 的方向
        var prev_dir = Vec3d{ b[0] - a[0], 0, b[2] - a[2] };
        safeNormalize(&prev_dir);
        var cur_dir = Vec3d{ c[0] - b[0], 0, c[2] - b[2] };
        safeNormalize(&cur_dir);
        const cross = cur_dir[0] * prev_dir[2] - prev_dir[0] * cur_dir[2];
        // 两条边逆时针的法线
        const prev_nx = -prev_dir[2];
        const prev_nz = prev_dir[0];
        const cur_nx = -cur_dir[2];
        const cur_nz = cur_dir[0];
        // 两条法线的平均：角上要挪的方向和比例
        var miter_x = (prev_nx + cur_nx) * 0.5;
        var miter_z = (prev_nz + cur_nz) * 0.5;
        const miter_sq = miter_x * miter_x + miter_z * miter_z;
        // 平均的长度小于约 0.69444 时角够尖，切斜角
        const bevel = miter_sq * miter_limit * miter_limit < 1.0;
        if (miter_sq > epsilon) {
            const s = 1.0 / miter_sq;
            miter_x *= s;
            miter_z *= s;
        }
        if (bevel and cross < 0) {
            // 凸的尖角：两个斜切点
            if (n_out + 2 > max_out) return 0;
            const d = (1.0 - (prev_dir[0] * cur_dir[0] + prev_dir[2] * cur_dir[2])) * 0.5;
            out[n_out * 3 + 0] = b[0] + (-prev_nx + prev_dir[0] * d) * offset;
            out[n_out * 3 + 1] = b[1];
            out[n_out * 3 + 2] = b[2] + (-prev_nz + prev_dir[2] * d) * offset;
            n_out += 1;
            out[n_out * 3 + 0] = b[0] + (-cur_nx - cur_dir[0] * d) * offset;
            out[n_out * 3 + 1] = b[1];
            out[n_out * 3 + 2] = b[2] + (-cur_nz - cur_dir[2] * d) * offset;
            n_out += 1;
        } else {
            if (n_out + 1 > max_out) return 0;
            out[n_out * 3 + 0] = b[0] - miter_x * offset;
            out[n_out * 3 + 1] = b[1];
            out[n_out * 3 + 2] = b[2] - miter_z * offset;
            n_out += 1;
        }
    }
    return n_out;
}

/// 竖直圆柱（底面中心 pos）里的可走区间标成 area_id（上游 rcMarkCylinderArea）
pub fn markCylinderArea(pos: Vec3d, radius: f64, height: f64, area_id: u8, chf: *CompactHeightfield) void {
    const bmin = Vec3d{ pos[0] - radius, pos[1], pos[2] - radius };
    const bmax = Vec3d{ pos[0] + radius, pos[1] + height, pos[2] + radius };
    const f = footprint(chf, bmin, bmax) orelse return;
    const r2 = radius * radius;
    var z = f.z0;
    while (z <= f.z1) : (z += 1) {
        var x = f.x0;
        while (x <= f.x1) : (x += 1) {
            const cell = chf.cells[@intCast(x + z * chf.width)];
            const cx = chf.bmin[0] + (@as(f64, @floatFromInt(x)) + 0.5) * chf.cs;
            const cz = chf.bmin[2] + (@as(f64, @floatFromInt(z)) + 0.5) * chf.cs;
            const dx = cx - pos[0];
            const dz = cz - pos[2];
            // 离圆心太远的整列跳过
            if (dx * dx + dz * dz >= r2) continue;
            for (cell.index..cell.index + cell.count) |i| {
                if (chf.areas[i] == null_area) continue;
                const y: i32 = chf.spans[i].y;
                if (y >= f.y0 and y <= f.y1) chf.areas[i] = area_id;
            }
        }
    }
}
