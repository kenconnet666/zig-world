//! 从一层（盖过障碍物之后）建多边形网格：单调分区、沿区域边界走出轮廓并简化、三角化合成多边形、算邻接和瓦片边上的门口。
//! 移植自 recastnavigation 9f4ce64 DetourTileCache/Source/DetourTileCacheBuilder.cpp 的 dtBuildTileCacheRegions、
//! dtBuildTileCacheContours、dtBuildTileCachePolyMesh（zlib）。
//!
//! 和上游不同（自己定的）：
//! - 轮廓直接用 Recast 的 `Contour`（顶点是 i32），三角化、合并、去掉瓦片边上的顶点用 recast/mesh.zig 的 `buildPolys`
//!  （上游 TileCache 抄了一份 RecastMesh 的代码、改成字节顶点）。所以也带上了 Recast 后来加的「放松的三角化」兜底，
//!   去顶点时的缓冲区按需分配（上游定长 48 条边，超了就不去或报错；临时顶点数组按 3 个数开、按 4 个数写，会越界）。
//! - 区域的邻居最多 16 个，满了不再加（上游不查，会越界）。
const std = @import("std");
const Real = @import("../real.zig").Real;
const Allocator = std.mem.Allocator;
const layer_mod = @import("layer.zig");
const contour = @import("../recast/contour.zig");
const mesh_mod = @import("../recast/mesh.zig");
const Layer = layer_mod.Layer;
const Contour = contour.Contour;
const PolyMesh = mesh_mod.PolyMesh;

pub const Error = mesh_mod.Error || error{ RegionIdOverflow, ContourTooComplex };

/// 每个多边形最多几个顶点（和 Detour 一样）
pub const max_verts_per_poly = 6;
/// 轮廓顶点第四个数：要去掉的顶点
const remove_vertex_flag: i32 = 0x80;

fn dirOffsetX(dir: u2) i32 {
    return ([4]i32{ -1, 0, 1, 0 })[dir];
}

fn dirOffsetY(dir: u2) i32 {
    return ([4]i32{ 0, 1, 0, -1 })[dir];
}

fn isConnected(layer: *const Layer, ia: usize, ib: usize, walkable_climb: i32) bool {
    if (layer.areas[ia] != layer.areas[ib]) return false;
    return @abs(@as(i32, layer.heights[ia]) - @as(i32, layer.heights[ib])) <= walkable_climb;
}

// ─── 分区 ───

const SweepSpan = struct {
    /// 和上一行同一个邻居相接的格子数
    ns: u16 = 0,
    id: u8 = 0,
    nei: u8 = 0,
};

const max_region_neis = 16;

const MonotoneRegion = struct {
    area: i32 = 0,
    neis: [max_region_neis]u8 = undefined,
    nneis: u8 = 0,
    reg_id: u8 = 0xff,
    area_id: u8 = 0,

    fn addUniqueLast(r: *MonotoneRegion, v: u8) void {
        if (r.nneis > 0 and r.neis[r.nneis - 1] == v) return;
        if (r.nneis >= max_region_neis) return;
        r.neis[r.nneis] = v;
        r.nneis += 1;
    }
};

fn canMerge(old_id: u8, new_id: u8, regs: []const MonotoneRegion) bool {
    var count: usize = 0;
    for (regs) |reg| {
        if (reg.reg_id != old_id) continue;
        for (reg.neis[0..reg.nneis]) |nei| {
            if (regs[nei].reg_id == new_id) count += 1;
        }
    }
    return count == 1;
}

/// 单调分区：逐行扫描，和上一行只有一段连续相接的接着用它的区域；再把小区域并进相邻的大区域（上游 dtBuildTileCacheRegions）
pub fn buildRegions(gpa: Allocator, layer: *Layer, walkable_climb: i32) Error!void {
    const w: usize = layer.header.width;
    const h: usize = layer.header.height;
    @memset(layer.regs, 0xff);
    const sweeps = try gpa.alloc(SweepSpan, w);
    defer gpa.free(sweeps);
    @memset(sweeps, .{});

    var prev_count: [256]u8 = undefined;
    var reg_id: usize = 0;
    for (0..h) |y| {
        @memset(prev_count[0..reg_id], 0);
        var sweep_id: usize = 0;
        for (0..w) |x| {
            const idx = x + y * w;
            if (layer.areas[idx] == layer_mod.null_area) continue;
            var sid: u8 = 0xff;
            // -x
            if (x > 0 and isConnected(layer, idx, idx - 1, walkable_climb)) {
                if (layer.regs[idx - 1] != 0xff) sid = layer.regs[idx - 1];
            }
            if (sid == 0xff) {
                sid = @intCast(sweep_id);
                sweep_id += 1;
                sweeps[sid].nei = 0xff;
                sweeps[sid].ns = 0;
            }
            // -y
            if (y > 0 and isConnected(layer, idx, idx - w, walkable_climb)) {
                const nr = layer.regs[idx - w];
                if (nr != 0xff) {
                    // 第一个邻居
                    if (sweeps[sid].ns == 0) sweeps[sid].nei = nr;
                    if (sweeps[sid].nei == nr) {
                        sweeps[sid].ns += 1;
                        prev_count[nr] +%= 1;
                    } else {
                        // 不止一个邻居
                        sweeps[sid].nei = 0xff;
                    }
                }
            }
            layer.regs[idx] = sid;
        }
        // 只和上一行一个区域连续相接的并过去，否则新开一个区域
        for (sweeps[0..sweep_id]) |*s| {
            if (s.nei != 0xff and @as(u16, prev_count[s.nei]) == s.ns) {
                s.id = s.nei;
            } else {
                if (reg_id == 255) return error.RegionIdOverflow;
                s.id = @intCast(reg_id);
                reg_id += 1;
            }
        }
        for (layer.regs[y * w ..][0..w]) |*r| {
            if (r.* != 0xff) r.* = sweeps[r.*].id;
        }
    }

    // 区域和邻居
    const nregs = reg_id;
    const regs = try gpa.alloc(MonotoneRegion, nregs);
    defer gpa.free(regs);
    @memset(regs, .{});
    for (0..h) |y| {
        for (0..w) |x| {
            const idx = x + y * w;
            const ri = layer.regs[idx];
            if (ri == 0xff) continue;
            regs[ri].area += 1;
            regs[ri].area_id = layer.areas[idx];
            if (y > 0 and isConnected(layer, idx, idx - w, walkable_climb)) {
                const rai = layer.regs[idx - w];
                if (rai != 0xff and rai != ri) {
                    regs[ri].addUniqueLast(rai);
                    regs[rai].addUniqueLast(ri);
                }
            }
        }
    }
    for (regs, 0..) |*r, i| r.reg_id = @intCast(i);
    // 并进最大的、同类型、只有一处相接的邻居
    for (regs) |*reg| {
        var merge: ?u8 = null;
        var mergea: i32 = 0;
        for (reg.neis[0..reg.nneis]) |nei| {
            const regn = &regs[nei];
            if (reg.reg_id == regn.reg_id) continue;
            if (reg.area_id != regn.area_id) continue;
            if (regn.area > mergea and canMerge(reg.reg_id, regn.reg_id, regs)) {
                mergea = regn.area;
                merge = nei;
            }
        }
        if (merge) |m| {
            const old_id = reg.reg_id;
            const new_id = regs[m].reg_id;
            for (regs) |*r| {
                if (r.reg_id == old_id) r.reg_id = new_id;
            }
        }
    }
    // 编号压紧
    var remap: [256]u8 = @splat(0);
    for (regs) |r| remap[r.reg_id] = 1;
    var n: u8 = 0;
    for (&remap) |*r| {
        if (r.* != 0) {
            r.* = n;
            n += 1;
        }
    }
    for (regs) |*r| r.reg_id = remap[r.reg_id];
    layer.reg_count = n;
    for (layer.regs) |*r| {
        if (r.* != 0xff) r.* = regs[r.*].reg_id;
    }
}

// ─── 轮廓 ───

/// 走轮廓用的临时缓冲（顶点每个 4 个字节：x, y, z, 邻居区域）
const TempContour = struct {
    verts: []u8,
    nverts: usize = 0,
    poly: []u16,
    npoly: usize = 0,

    fn vert(t: *TempContour, i: usize) *[4]u8 {
        return t.verts[i * 4 ..][0..4];
    }

    /// 加一个顶点；和前两个顶点在同一条轴对齐线上（邻居也一样）时只挪最后一个（上游 appendVertex）
    fn append(t: *TempContour, x: i32, y: i32, z: i32, r: u8) bool {
        if (t.nverts > 1) {
            const pa = t.vert(t.nverts - 2);
            const pb = t.vert(t.nverts - 1);
            if (pb[3] == r) {
                if (pa[0] == pb[0] and pb[0] == x) {
                    // 沿 z 轴
                    pb[1] = @intCast(y);
                    pb[2] = @intCast(z);
                    return true;
                } else if (pa[2] == pb[2] and pb[2] == z) {
                    // 沿 x 轴
                    pb[0] = @intCast(x);
                    pb[1] = @intCast(y);
                    return true;
                }
            }
        }
        if (t.nverts + 1 > t.verts.len / 4) return false;
        t.vert(t.nverts).* = .{ @intCast(x), @intCast(y), @intCast(z), r };
        t.nverts += 1;
        return true;
    }
};

/// dir 方向的邻居区域；没连上时是门口（0xf8 + 方向）或硬边（0xff）（上游 getNeighbourReg）
fn neighbourReg(layer: *const Layer, ax: i32, ay: i32, dir: u2) u8 {
    const w: i32 = layer.header.width;
    const ia: usize = @intCast(ax + ay * w);
    const con = layer.cons[ia] & 0xf;
    const portal = layer.cons[ia] >> 4;
    const mask = @as(u8, 1) << dir;
    if (con & mask == 0) {
        if (portal & mask != 0) return 0xf8 + @as(u8, dir);
        return 0xff;
    }
    const ib: usize = @intCast(ax + dirOffsetX(dir) + (ay + dirOffsetY(dir)) * w);
    return layer.regs[ib];
}

/// 沿区域边界走一圈（上游 walkContour）；缓冲区放不下时 false
fn walkContour(layer: *const Layer, x_in: i32, y_in: i32, cont: *TempContour) bool {
    const w: i32 = layer.header.width;
    const h: i32 = layer.header.height;
    var x = x_in;
    var y = y_in;
    cont.nverts = 0;
    const reg = layer.regs[@intCast(x + y * w)];
    // 第一条边界边
    const start_dir: u2 = for (0..4) |i| {
        const dir: u2 = @intCast((i + 3) & 3);
        if (neighbourReg(layer, x, y, dir) != reg) break dir;
    } else return true;
    var dir = start_dir;
    const max_iter = w * h;
    var iter: i32 = 0;
    while (iter < max_iter) : (iter += 1) {
        const rn = neighbourReg(layer, x, y, dir);
        var nx = x;
        var ny = y;
        var ndir = dir;
        if (rn != layer.regs[@intCast(x + y * w)]) {
            // 边界边：记下这条边的起点
            var px = x;
            var pz = y;
            switch (dir) {
                0 => pz += 1,
                1 => {
                    px += 1;
                    pz += 1;
                },
                2 => px += 1,
                3 => {},
            }
            if (!cont.append(px, layer.heights[@intCast(x + y * w)], pz, rn)) return false;
            ndir = dir +% 1; // 顺时针转
        } else {
            // 往前走
            nx = x + dirOffsetX(dir);
            ny = y + dirOffsetY(dir);
            ndir = dir +% 3; // 逆时针转
        }
        if (iter > 0 and x == x_in and y == y_in and dir == start_dir) break;
        x = nx;
        y = ny;
        dir = ndir;
    }
    // 最后一个和第一个重合就去掉
    const pa = cont.vert(cont.nverts - 1);
    const pb = cont.vert(0);
    if (pa[0] == pb[0] and pa[2] == pb[2]) cont.nverts -= 1;
    return true;
}

fn distancePtSeg(x: i32, z: i32, px: i32, pz: i32, qx: i32, qz: i32) Real {
    const pqx: Real = @floatFromInt(qx - px);
    const pqz: Real = @floatFromInt(qz - pz);
    var dx: Real = @floatFromInt(x - px);
    var dz: Real = @floatFromInt(z - pz);
    const d = pqx * pqx + pqz * pqz;
    var t = pqx * dx + pqz * dz;
    if (d > 0) t /= d;
    t = std.math.clamp(t, 0, 1);
    dx = @as(Real, @floatFromInt(px)) + t * pqx - @as(Real, @floatFromInt(x));
    dz = @as(Real, @floatFromInt(pz)) + t * pqz - @as(Real, @floatFromInt(z));
    return dx * dx + dz * dz;
}

/// 按最大偏差简化：邻居变化的点必留，再往偏差最大的地方加点（上游 simplifyContour）
fn simplifyContour(cont: *TempContour, max_error: Real) void {
    cont.npoly = 0;
    const n = cont.nverts;
    for (0..n) |i| {
        const j = (i + 1) % n;
        // 墙段的开头
        if (cont.verts[j * 4 + 3] != cont.verts[i * 4 + 3]) {
            cont.poly[cont.npoly] = @intCast(i);
            cont.npoly += 1;
        }
    }
    if (cont.npoly < 2) {
        // 没有变化：取左下和右上两个点开始
        var llx: i32 = cont.verts[0];
        var llz: i32 = cont.verts[2];
        var lli: usize = 0;
        var urx: i32 = cont.verts[0];
        var urz: i32 = cont.verts[2];
        var uri: usize = 0;
        for (1..n) |i| {
            const x: i32 = cont.verts[i * 4];
            const z: i32 = cont.verts[i * 4 + 2];
            if (x < llx or (x == llx and z < llz)) {
                llx = x;
                llz = z;
                lli = i;
            }
            if (x > urx or (x == urx and z > urz)) {
                urx = x;
                urz = z;
                uri = i;
            }
        }
        cont.poly[0] = @intCast(lli);
        cont.poly[1] = @intCast(uri);
        cont.npoly = 2;
    }
    // 加点直到原始点都在误差里
    var i: usize = 0;
    while (i < cont.npoly) {
        const ii = (i + 1) % cont.npoly;
        const ai: usize = cont.poly[i];
        const ax: i32 = cont.verts[ai * 4];
        const az: i32 = cont.verts[ai * 4 + 2];
        const bi: usize = cont.poly[ii];
        const bx: i32 = cont.verts[bi * 4];
        const bz: i32 = cont.verts[bi * 4 + 2];
        // 按字典序遍历这一段，反方向的段算出一样的偏差
        var maxd: Real = 0;
        var maxi: ?usize = null;
        var ci: usize = undefined;
        var cinc: usize = undefined;
        var endi: usize = undefined;
        if (bx > ax or (bx == ax and bz > az)) {
            cinc = 1;
            ci = (ai + cinc) % n;
            endi = bi;
        } else {
            cinc = n - 1;
            ci = (bi + cinc) % n;
            endi = ai;
        }
        while (ci != endi) : (ci = (ci + cinc) % n) {
            const d = distancePtSeg(cont.verts[ci * 4], cont.verts[ci * 4 + 2], ax, az, bx, bz);
            if (d > maxd) {
                maxd = d;
                maxi = ci;
            }
        }
        if (maxi != null and maxd > max_error * max_error) {
            cont.npoly += 1;
            var j = cont.npoly - 1;
            while (j > i) : (j -= 1) cont.poly[j] = cont.poly[j - 1];
            cont.poly[i + 1] = @intCast(maxi.?);
        } else {
            i += 1;
        }
    }
    // 从序号最小的点开始重排
    var start: usize = 0;
    for (1..cont.npoly) |k| {
        if (cont.poly[k] < cont.poly[start]) start = k;
    }
    cont.nverts = 0;
    for (0..cont.npoly) |k| {
        const j = (start + k) % cont.npoly;
        const src = cont.vert(cont.poly[j]).*;
        cont.vert(cont.nverts).* = src;
        cont.nverts += 1;
    }
}

/// 拐角的高度（周围四格里能爬上去的最高的）；只有一个门口方向、四格同区域时这个点可以去掉（上游 getCornerHeight）
fn cornerHeight(layer: *const Layer, x: i32, y: i32, z: i32, walkable_climb: i32, should_remove: *bool) u8 {
    const w: i32 = layer.header.width;
    const h: i32 = layer.header.height;
    var n: u32 = 0;
    var portal: u8 = 0xf;
    var height: u8 = 0;
    var preg: u8 = 0xff;
    var all_same_reg = true;
    var dz: i32 = -1;
    while (dz <= 0) : (dz += 1) {
        var dx: i32 = -1;
        while (dx <= 0) : (dx += 1) {
            const px = x + dx;
            const pz = z + dz;
            if (px >= 0 and pz >= 0 and px < w and pz < h) {
                const idx: usize = @intCast(px + pz * w);
                const lh: i32 = layer.heights[idx];
                if (@abs(lh - y) <= walkable_climb and layer.areas[idx] != layer_mod.null_area) {
                    height = @max(height, @as(u8, @intCast(lh)));
                    portal &= layer.cons[idx] >> 4;
                    if (preg != 0xff and preg != layer.regs[idx]) all_same_reg = false;
                    preg = layer.regs[idx];
                    n += 1;
                }
            }
        }
    }
    should_remove.* = n > 1 and @popCount(portal) == 1 and all_same_reg;
    return height;
}

pub fn freeContours(gpa: Allocator, conts: []Contour) void {
    for (conts) |c| gpa.free(c.verts);
    gpa.free(conts);
}

/// 每个区域一个轮廓（下标是区域编号；走不出来的是空的）。顶点第四个数：低 4 位门口方向（0xf 不是门口），0x80 要去掉
///（上游 dtBuildTileCacheContours）。用 freeContours 释放
pub fn buildContours(gpa: Allocator, layer: *const Layer, walkable_climb: i32, max_error: Real) Error![]Contour {
    const w: usize = layer.header.width;
    const h: usize = layer.header.height;
    const conts = try gpa.alloc(Contour, layer.reg_count);
    @memset(conts, .{ .verts = &.{}, .rverts = &.{}, .reg = 0, .area = 0 });
    errdefer freeContours(gpa, conts);
    // 临时缓冲：绕层两圈
    const max_temp = (w + h) * 2 * 2;
    const tverts = try gpa.alloc(u8, max_temp * 4);
    defer gpa.free(tverts);
    const tpoly = try gpa.alloc(u16, max_temp);
    defer gpa.free(tpoly);
    var temp: TempContour = .{ .verts = tverts, .poly = tpoly };

    for (0..h) |y| {
        for (0..w) |x| {
            const ri = layer.regs[x + y * w];
            if (ri == 0xff) continue;
            const cont = &conts[ri];
            if (cont.verts.len > 0) continue;
            cont.reg = ri;
            cont.area = layer.areas[x + y * w];
            if (!walkContour(layer, @intCast(x), @intCast(y), &temp)) return error.ContourTooComplex;
            simplifyContour(&temp, max_error);
            if (temp.nverts == 0) continue;
            const verts = try gpa.alloc(i32, temp.nverts * 4);
            var j = temp.nverts - 1;
            for (0..temp.nverts) |i| {
                defer j = i;
                const v = temp.vert(j).*;
                // 邻居区域存在边的起点
                const nei = temp.vert(i)[3];
                var should_remove = false;
                const lh = cornerHeight(layer, v[0], v[1], v[2], walkable_climb, &should_remove);
                var flags: i32 = 0x0f;
                if (nei != 0xff and nei >= 0xf8) flags = nei - 0xf8;
                if (should_remove) flags |= remove_vertex_flag;
                verts[j * 4 ..][0..4].* = .{ v[0], lh, v[2], flags };
            }
            cont.verts = verts;
        }
    }
    return conts;
}

// ─── 多边形网格 ───

fn overlapRangeExl(amin: u16, amax: u16, bmin: u16, bmax: u16) bool {
    return !(amin >= bmax or amax <= bmin);
}

fn sorted(a: u16, b: u16) [2]u16 {
    return if (a > b) .{ b, a } else .{ a, b };
}

/// 从轮廓建多边形网格（格坐标，每个多边形最多 6 个顶点；上游 dtBuildTileCachePolyMesh）。
/// 开放边和轮廓上的门口段重合的，邻接写成 0x8000 | 方向。flags 全 0（调用方按区域填）
pub fn buildPolyMesh(gpa: Allocator, conts: []const Contour) Error!PolyMesh {
    const nvp = max_verts_per_poly;
    var mesh = try mesh_mod.buildPolys(gpa, conts, nvp, remove_vertex_flag);
    errdefer mesh.deinit(gpa);
    const edges = try mesh_mod.buildEdges(gpa, mesh.polys, mesh.npolys, mesh.nverts, nvp, true);
    defer gpa.free(edges);
    // 门口
    for (conts) |cont| {
        const n = cont.nverts();
        if (n < 3) continue;
        var k = n - 1;
        for (0..n) |j| {
            defer k = j;
            const va = cont.verts[k * 4 ..][0..4];
            const vb = cont.verts[j * 4 ..][0..4];
            const dir: u16 = @intCast(va[3] & 0xf);
            if (dir == 0xf) continue;
            // 0、2 是竖着的边（x 一样），1、3 是横着的
            const axis: usize = if (dir == 0 or dir == 2) 0 else 2;
            const other: usize = 2 - axis;
            const c: u16 = @intCast(va[axis]);
            const r = sorted(@intCast(va[other]), @intCast(vb[other]));
            for (edges) |*e| {
                // 跳过连上的边
                if (e.poly[0] != e.poly[1]) continue;
                const eva = mesh.verts[@as(usize, e.vert[0]) * 3 ..];
                const evb = mesh.verts[@as(usize, e.vert[1]) * 3 ..];
                if (eva[axis] == c and evb[axis] == c) {
                    const er = sorted(eva[other], evb[other]);
                    if (overlapRangeExl(r[0], r[1], er[0], er[1])) e.poly_edge[1] = dir;
                }
            }
        }
    }
    mesh_mod.storeAdjacency(mesh.polys, nvp, edges);
    mesh.flags = try gpa.alloc(u16, mesh.npolys);
    @memset(mesh.flags, 0);
    return mesh;
}
