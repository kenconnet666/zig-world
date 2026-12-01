//! 区域轮廓（上游 RecastContour.cpp）：沿每个区域的边界走一圈得到原始轮廓，按最大偏差简化（区域之间的门口顶点必留），
//! 太长的边拆开；有洞的区域把洞接到外轮廓上。
//! 移植自 recastnavigation 9f4ce64 Recast/Source/RecastContour.cpp（zlib）。
//!
//! 和上游不同（自己定的）：洞和候选对角线的排序用稳定排序（上游 qsort，相等时的先后看 C 库）；
//! 接洞时查相交传对角线自己的顶点（上游误传了 diags[i]，i 是洞的序号，可能读到没初始化的项；这个参数是冗余的，
//! 和端点相接的边本来就靠相等判断跳过）。
const std = @import("std");
const Real = @import("../real.zig").Real;
const V3 = hf_mod.V3;
const hf_mod = @import("heightfield.zig");
const Allocator = std.mem.Allocator;
const CompactHeightfield = hf_mod.CompactHeightfield;
const getCon = hf_mod.getCon;
const not_connected = hf_mod.not_connected;
const border_reg = hf_mod.border_reg;
const border_vertex = hf_mod.border_vertex;
const area_border = hf_mod.area_border;
const contour_reg_mask = hf_mod.contour_reg_mask;

/// 一个简单、不重叠的轮廓（格坐标）
pub const Contour = struct {
    /// 简化后的顶点：每个 4 个数（x, y, z, 区域和标志）
    verts: []i32,
    /// 原始顶点，格式同上
    rverts: []i32,
    reg: u16,
    area: u8,

    pub fn nverts(c: Contour) usize {
        return c.verts.len / 4;
    }
};

/// 一组轮廓（上游 rcContourSet）
pub const ContourSet = struct {
    conts: std.ArrayList(Contour) = .empty,
    bmin: V3,
    bmax: V3,
    cs: Real,
    ch: Real,
    width: i32,
    height: i32,
    border_size: i32,
    max_error: Real,

    pub fn deinit(cset: *ContourSet, gpa: Allocator) void {
        for (cset.conts.items) |c| {
            gpa.free(c.verts);
            gpa.free(c.rverts);
        }
        cset.conts.deinit(gpa);
        cset.* = undefined;
    }
};

/// 拐角的高度和是不是瓦片边上的点（之后要去掉；上游 getCornerHeight）
fn getCornerHeight(x: i32, y: i32, i: usize, dir: u2, chf: *const CompactHeightfield, is_border_vertex: *bool) i32 {
    const s = chf.spans[i];
    var ch: i32 = s.y;
    const dirp: u2 = dir +% 1;
    var regs: [4]u32 = .{ 0, 0, 0, 0 };
    // 区域和区域类型合起来，免得两种区域之间的边界点被去掉
    regs[0] = @as(u32, chf.spans[i].reg) | (@as(u32, chf.areas[i]) << 16);
    if (getCon(s, dir) != not_connected) {
        const ax = x + hf_mod.dirOffsetX(dir);
        const ay = y + hf_mod.dirOffsetZ(dir);
        const ai = chf.neighbor(x, y, s, dir);
        const as = chf.spans[ai];
        ch = @max(ch, @as(i32, as.y));
        regs[1] = @as(u32, as.reg) | (@as(u32, chf.areas[ai]) << 16);
        if (getCon(as, dirp) != not_connected) {
            const ai2 = chf.neighbor(ax, ay, as, dirp);
            const as2 = chf.spans[ai2];
            ch = @max(ch, @as(i32, as2.y));
            regs[2] = @as(u32, as2.reg) | (@as(u32, chf.areas[ai2]) << 16);
        }
    }
    if (getCon(s, dirp) != not_connected) {
        const ax = x + hf_mod.dirOffsetX(dirp);
        const ay = y + hf_mod.dirOffsetZ(dirp);
        const ai = chf.neighbor(x, y, s, dirp);
        const as = chf.spans[ai];
        ch = @max(ch, @as(i32, as.y));
        regs[3] = @as(u32, as.reg) | (@as(u32, chf.areas[ai]) << 16);
        if (getCon(as, dir) != not_connected) {
            const ai2 = chf.neighbor(ax, ay, as, dir);
            const as2 = chf.spans[ai2];
            ch = @max(ch, @as(i32, as2.y));
            regs[2] = @as(u32, as2.reg) | (@as(u32, chf.areas[ai2]) << 16);
        }
    }
    // 两个一样的外部格子接两个同类型的内部格子、都不出界：瓦片边上的点
    for (0..4) |j| {
        const a = j;
        const b = (j + 1) & 3;
        const c = (j + 2) & 3;
        const d = (j + 3) & 3;
        const two_same_exts = (regs[a] & regs[b] & border_reg) != 0 and regs[a] == regs[b];
        const two_ints = ((regs[c] | regs[d]) & border_reg) == 0;
        const ints_same_area = (regs[c] >> 16) == (regs[d] >> 16);
        const no_zeros = regs[a] != 0 and regs[b] != 0 and regs[c] != 0 and regs[d] != 0;
        if (two_same_exts and two_ints and ints_same_area and no_zeros) {
            is_border_vertex.* = true;
            break;
        }
    }
    return ch;
}

/// 沿区域边界走一圈，记下每条边界边的拐角（上游 walkContour）
fn walkContour(gpa: Allocator, x_in: i32, y_in: i32, i_in: usize, chf: *const CompactHeightfield, flags: []u8, points: *std.ArrayList(i32)) Allocator.Error!void {
    var x = x_in;
    var y = y_in;
    var i = i_in;
    // 第一条没连上的边
    var dir: u2 = 0;
    while (flags[i] & (@as(u8, 1) << dir) == 0) dir += 1;
    const start_dir = dir;
    const start_i = i;
    const area = chf.areas[i];
    var iter: u32 = 0;
    while (true) {
        iter += 1;
        if (iter >= 40000) break;
        if (flags[i] & (@as(u8, 1) << dir) != 0) {
            // 这条边的拐角
            var is_border_vertex = false;
            var is_area_border = false;
            var px = x;
            const py = getCornerHeight(x, y, i, dir, chf, &is_border_vertex);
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
            var r: i32 = 0;
            const s = chf.spans[i];
            if (getCon(s, dir) != not_connected) {
                const ai = chf.neighbor(x, y, s, dir);
                r = chf.spans[ai].reg;
                if (area != chf.areas[ai]) is_area_border = true;
            }
            if (is_border_vertex) r |= border_vertex;
            if (is_area_border) r |= area_border;
            try points.appendSlice(gpa, &.{ px, py, pz, r });
            flags[i] &= ~(@as(u8, 1) << dir); // 走过的边去掉
            dir +%= 1; // 顺时针转
        } else {
            const s = chf.spans[i];
            if (getCon(s, dir) == not_connected) return; // 不该发生
            const nx = x + hf_mod.dirOffsetX(dir);
            const ny = y + hf_mod.dirOffsetZ(dir);
            const ni = chf.neighbor(x, y, s, dir);
            x = nx;
            y = ny;
            i = ni;
            dir +%= 3; // 逆时针转
        }
        if (start_i == i and start_dir == dir) break;
    }
}

/// 点到线段距离的平方（上游 distancePtSeg）
fn distancePtSeg(x: i32, z: i32, px: i32, pz: i32, qx: i32, qz: i32) Real {
    const pqx: Real = @floatFromInt(qx - px);
    const pqz: Real = @floatFromInt(qz - pz);
    var dx: Real = @floatFromInt(x - px);
    var dz: Real = @floatFromInt(z - pz);
    const d = pqx * pqx + pqz * pqz;
    var t = pqx * dx + pqz * dz;
    if (d > 0) t /= d;
    if (t < 0) {
        t = 0;
    } else if (t > 1) {
        t = 1;
    }
    dx = @as(Real, @floatFromInt(px)) + t * pqx - @as(Real, @floatFromInt(x));
    dz = @as(Real, @floatFromInt(pz)) + t * pqz - @as(Real, @floatFromInt(z));
    return dx * dx + dz * dz;
}

/// 在 simplified 的第 i 个点后面插入原始点 maxi
fn insertPoint(gpa: Allocator, simplified: *std.ArrayList(i32), i: usize, points: []const i32, maxi: usize) Allocator.Error!void {
    try simplified.insertSlice(gpa, (i + 1) * 4, &.{ points[maxi * 4], points[maxi * 4 + 1], points[maxi * 4 + 2], @intCast(maxi) });
}

/// 简化轮廓（上游 simplifyContour）：先留下区域变化的点（没有时取左下、右上两个点），再不断加偏差最大的原始点直到都在误差内，
/// 然后拆开太长的边；最后每个点的第 4 个数换成邻居区域和标志
fn simplifyContour(gpa: Allocator, points: []const i32, simplified: *std.ArrayList(i32), max_error: Real, max_edge_len: i32, build_flags: i32) Allocator.Error!void {
    const pn = points.len / 4;
    var has_connections = false;
    var k: usize = 0;
    while (k < points.len) : (k += 4) {
        if (points[k + 3] & contour_reg_mask != 0) {
            has_connections = true;
            break;
        }
    }
    if (has_connections) {
        // 有门口：区域变化的地方都加一个点
        for (0..pn) |i| {
            const ii = (i + 1) % pn;
            const different_regs = (points[i * 4 + 3] & contour_reg_mask) != (points[ii * 4 + 3] & contour_reg_mask);
            const area_borders = (points[i * 4 + 3] & area_border) != (points[ii * 4 + 3] & area_border);
            if (different_regs or area_borders) try simplified.appendSlice(gpa, &.{ points[i * 4], points[i * 4 + 1], points[i * 4 + 2], @intCast(i) });
        }
    }
    if (simplified.items.len == 0) {
        // 没有门口：取左下和右上两个点开始
        var llx = points[0];
        var lly = points[1];
        var llz = points[2];
        var lli: i32 = 0;
        var urx = points[0];
        var ury = points[1];
        var urz = points[2];
        var uri: i32 = 0;
        var i: usize = 0;
        while (i < points.len) : (i += 4) {
            const x = points[i];
            const y = points[i + 1];
            const z = points[i + 2];
            if (x < llx or (x == llx and z < llz)) {
                llx = x;
                lly = y;
                llz = z;
                lli = @intCast(i / 4);
            }
            if (x > urx or (x == urx and z > urz)) {
                urx = x;
                ury = y;
                urz = z;
                uri = @intCast(i / 4);
            }
        }
        try simplified.appendSlice(gpa, &.{ llx, lly, llz, lli, urx, ury, urz, uri });
    }

    // 加点直到所有原始点都在误差内
    var i: usize = 0;
    while (i < simplified.items.len / 4) {
        const ii = (i + 1) % (simplified.items.len / 4);
        var ax = simplified.items[i * 4];
        var az = simplified.items[i * 4 + 2];
        const ai: usize = @intCast(simplified.items[i * 4 + 3]);
        var bx = simplified.items[ii * 4];
        var bz = simplified.items[ii * 4 + 2];
        const bi: usize = @intCast(simplified.items[ii * 4 + 3]);
        var maxd: Real = 0;
        var maxi: i32 = -1;
        var ci: usize = undefined;
        var cinc: usize = undefined;
        var endi: usize = undefined;
        // 按字典序遍历这一段，反方向的段算出来的最大偏差一样
        if (bx > ax or (bx == ax and bz > az)) {
            cinc = 1;
            ci = (ai + cinc) % pn;
            endi = bi;
        } else {
            cinc = pn - 1;
            ci = (bi + cinc) % pn;
            endi = ai;
            std.mem.swap(i32, &ax, &bx);
            std.mem.swap(i32, &az, &bz);
        }
        // 只细分外边和区域类型之间的边
        if ((points[ci * 4 + 3] & contour_reg_mask) == 0 or (points[ci * 4 + 3] & area_border) != 0) {
            while (ci != endi) {
                const d = distancePtSeg(points[ci * 4], points[ci * 4 + 2], ax, az, bx, bz);
                if (d > maxd) {
                    maxd = d;
                    maxi = @intCast(ci);
                }
                ci = (ci + cinc) % pn;
            }
        }
        if (maxi != -1 and maxd > max_error * max_error) {
            try insertPoint(gpa, simplified, i, points, @intCast(maxi));
        } else {
            i += 1;
        }
    }

    // 拆开太长的边
    if (max_edge_len > 0 and (build_flags & (hf_mod.contour_tess_wall_edges | hf_mod.contour_tess_area_edges)) != 0) {
        i = 0;
        while (i < simplified.items.len / 4) {
            const ii = (i + 1) % (simplified.items.len / 4);
            const ax = simplified.items[i * 4];
            const az = simplified.items[i * 4 + 2];
            const ai: usize = @intCast(simplified.items[i * 4 + 3]);
            const bx = simplified.items[ii * 4];
            const bz = simplified.items[ii * 4 + 2];
            const bi: usize = @intCast(simplified.items[ii * 4 + 3]);
            var maxi: i32 = -1;
            const ci = (ai + 1) % pn;
            var tess = false;
            // 墙边
            if ((build_flags & hf_mod.contour_tess_wall_edges) != 0 and (points[ci * 4 + 3] & contour_reg_mask) == 0) tess = true;
            // 区域类型之间的边
            if ((build_flags & hf_mod.contour_tess_area_edges) != 0 and (points[ci * 4 + 3] & area_border) != 0) tess = true;
            if (tess) {
                const dx = bx - ax;
                const dz = bz - az;
                if (dx * dx + dz * dz > max_edge_len * max_edge_len) {
                    // 按字典序取中点，两个方向拆出来的一样
                    const n: usize = if (bi < ai) bi + pn - ai else bi - ai;
                    if (n > 1) {
                        if (bx > ax or (bx == ax and bz > az)) {
                            maxi = @intCast((ai + n / 2) % pn);
                        } else {
                            maxi = @intCast((ai + (n + 1) / 2) % pn);
                        }
                    }
                }
            }
            if (maxi != -1) {
                try insertPoint(gpa, simplified, i, points, @intCast(maxi));
            } else {
                i += 1;
            }
        }
    }

    // 边界点标志取自当前原始点，邻居区域取自下一个原始点
    for (0..simplified.items.len / 4) |j| {
        const bi: usize = @intCast(simplified.items[j * 4 + 3]);
        const ai = (bi + 1) % pn;
        simplified.items[j * 4 + 3] = (points[ai * 4 + 3] & (contour_reg_mask | area_border)) | (points[bi * 4 + 3] & border_vertex);
    }
}

/// 两倍有向面积（逆时针为正；上游 calcAreaOfPolygon2D）
fn calcAreaOfPolygon2D(verts: []const i32) i32 {
    const n = verts.len / 4;
    var area: i32 = 0;
    var j = n - 1;
    for (0..n) |i| {
        const vi = verts[i * 4 ..];
        const vj = verts[j * 4 ..];
        area += vi[0] * vj[2] - vj[0] * vi[2];
        j = i;
    }
    return @divTrunc(area + 1, 2);
}

pub fn prev(i: usize, n: usize) usize {
    return if (i >= 1) i - 1 else n - 1;
}
pub fn next(i: usize, n: usize) usize {
    return if (i + 1 < n) i + 1 else 0;
}

fn area2(a: []const i32, b: []const i32, c: []const i32) i32 {
    return (b[0] - a[0]) * (c[2] - a[2]) - (c[0] - a[0]) * (b[2] - a[2]);
}
/// c 严格在 a→b 的左边
pub fn left(a: []const i32, b: []const i32, c: []const i32) bool {
    return area2(a, b, c) < 0;
}
pub fn leftOn(a: []const i32, b: []const i32, c: []const i32) bool {
    return area2(a, b, c) <= 0;
}
fn collinear(a: []const i32, b: []const i32, c: []const i32) bool {
    return area2(a, b, c) == 0;
}

/// ab 和 cd 真相交（交点在两条线段内部）
pub fn intersectProp(a: []const i32, b: []const i32, c: []const i32, d: []const i32) bool {
    if (collinear(a, b, c) or collinear(a, b, d) or collinear(c, d, a) or collinear(c, d, b)) return false;
    return (left(a, b, c) != left(a, b, d)) and (left(c, d, a) != left(c, d, b));
}

/// a、b、c 共线且 c 在闭线段 ab 上
fn between(a: []const i32, b: []const i32, c: []const i32) bool {
    if (!collinear(a, b, c)) return false;
    if (a[0] != b[0]) return (a[0] <= c[0] and c[0] <= b[0]) or (a[0] >= c[0] and c[0] >= b[0]);
    return (a[2] <= c[2] and c[2] <= b[2]) or (a[2] >= c[2] and c[2] >= b[2]);
}

pub fn intersect(a: []const i32, b: []const i32, c: []const i32, d: []const i32) bool {
    if (intersectProp(a, b, c, d)) return true;
    return between(a, b, c) or between(a, b, d) or between(c, d, a) or between(c, d, b);
}

pub fn vequal(a: []const i32, b: []const i32) bool {
    return a[0] == b[0] and a[2] == b[2];
}

/// 线段 d0-d1 和轮廓（跳过和第 i 个点相接的边）相交吗
fn intersectSegContour(d0: []const i32, d1: []const i32, i: i32, verts: []const i32) bool {
    const n = verts.len / 4;
    for (0..n) |k| {
        const k1 = next(k, n);
        if (i == @as(i32, @intCast(k)) or i == @as(i32, @intCast(k1))) continue;
        const p0 = verts[k * 4 ..];
        const p1 = verts[k1 * 4 ..];
        if (vequal(d0, p0) or vequal(d1, p0) or vequal(d0, p1) or vequal(d1, p1)) continue;
        if (intersect(d0, d1, p0, p1)) return true;
    }
    return false;
}

/// pj 在轮廓第 i 个顶点的锥里吗
fn inCone(i: usize, verts: []const i32, pj: []const i32) bool {
    const n = verts.len / 4;
    const pi = verts[i * 4 ..];
    const pi1 = verts[next(i, n) * 4 ..];
    const pin1 = verts[prev(i, n) * 4 ..];
    // 凸顶点
    if (leftOn(pin1, pi, pi1)) return left(pi, pj, pin1) and left(pj, pi, pi1);
    // 凹顶点
    return !(leftOn(pi, pj, pi1) and leftOn(pj, pi, pin1));
}

/// 去掉 xz 平面上重合的相邻点（不然三角化会乱）
fn removeDegenerateSegments(simplified: *std.ArrayList(i32)) void {
    var npts = simplified.items.len / 4;
    var i: usize = 0;
    while (i < npts) : (i += 1) {
        const ni = next(i, npts);
        if (vequal(simplified.items[i * 4 ..], simplified.items[ni * 4 ..])) {
            simplified.replaceRangeAssumeCapacity(i * 4, 4, &.{});
            npts -= 1;
        }
    }
}

/// 洞 b 从 ib 接到外轮廓 a 的 ia 上（上游 mergeContours）
fn mergeContours(gpa: Allocator, ca: *Contour, cb: *Contour, ia: usize, ib: usize) Allocator.Error!void {
    const na = ca.nverts();
    const nb = cb.nverts();
    const verts = try gpa.alloc(i32, (na + nb + 2) * 4);
    var nv: usize = 0;
    for (0..na + 1) |i| {
        @memcpy(verts[nv * 4 ..][0..4], ca.verts[((ia + i) % na) * 4 ..][0..4]);
        nv += 1;
    }
    for (0..nb + 1) |i| {
        @memcpy(verts[nv * 4 ..][0..4], cb.verts[((ib + i) % nb) * 4 ..][0..4]);
        nv += 1;
    }
    gpa.free(ca.verts);
    ca.verts = verts;
    gpa.free(cb.verts);
    cb.verts = &.{};
}

const Hole = struct { contour: usize, minx: i32 = 0, minz: i32 = 0, leftmost: usize = 0 };

/// 一个区域的洞从左到右接到外轮廓上（上游 mergeRegionHoles）
fn mergeRegionHoles(gpa: Allocator, conts: []Contour, outline_idx: usize, holes: []Hole) Allocator.Error!void {
    for (holes) |*h| {
        const v = conts[h.contour].verts;
        h.minx = v[0];
        h.minz = v[2];
        h.leftmost = 0;
        for (1..v.len / 4) |i| {
            const x = v[i * 4];
            const z = v[i * 4 + 2];
            if (x < h.minx or (x == h.minx and z < h.minz)) {
                h.minx = x;
                h.minz = z;
                h.leftmost = i;
            }
        }
    }
    std.sort.insertion(Hole, holes, {}, struct {
        fn lt(_: void, a: Hole, b: Hole) bool {
            return if (a.minx == b.minx) a.minz < b.minz else a.minx < b.minx;
        }
    }.lt);
    var max_verts = conts[outline_idx].nverts();
    for (holes) |h| max_verts += conts[h.contour].nverts();
    const Diag = struct { vert: usize, dist: i32 };
    const diags = try gpa.alloc(Diag, max_verts);
    defer gpa.free(diags);

    for (holes, 0..) |h, i| {
        const hole = &conts[h.contour];
        const outline = &conts[outline_idx];
        var index: i32 = -1;
        var best = h.leftmost;
        for (0..hole.nverts()) |_| {
            // 候选对角线：最佳顶点要在外轮廓三个相邻顶点围成的锥里
            var ndiags: usize = 0;
            const corner = hole.verts[best * 4 ..];
            for (0..outline.nverts()) |j| {
                if (inCone(j, outline.verts, corner)) {
                    const dx = outline.verts[j * 4] - corner[0];
                    const dz = outline.verts[j * 4 + 2] - corner[2];
                    diags[ndiags] = .{ .vert = j, .dist = dx * dx + dz * dz };
                    ndiags += 1;
                }
            }
            // 按长度排，连得越短越好
            std.sort.insertion(Diag, diags[0..ndiags], {}, struct {
                fn lt(_: void, a: Diag, b: Diag) bool {
                    return a.dist < b.dist;
                }
            }.lt);
            // 找一条不和外轮廓、剩下的洞相交的
            index = -1;
            for (diags[0..ndiags]) |dg| {
                const pt = outline.verts[dg.vert * 4 ..];
                var crossed = intersectSegContour(pt, corner, @intCast(dg.vert), outline.verts);
                var k = i;
                while (k < holes.len and !crossed) : (k += 1) crossed = intersectSegContour(pt, corner, -1, conts[holes[k].contour].verts);
                if (!crossed) {
                    index = @intCast(dg.vert);
                    break;
                }
            }
            if (index != -1) break;
            // 这个顶点的对角线都相交，试下一个顶点
            best = (best + 1) % hole.nverts();
        }
        if (index == -1) continue; // 找不到接的地方（上游只记警告）
        try mergeContours(gpa, &conts[outline_idx], hole, @intCast(index), best);
    }
}

/// 从紧凑高度场的区域建轮廓（上游 rcBuildContours）。max_error：简化后的边离原始轮廓的最大偏差（wu）；
/// max_edge_len：边界边的最大长度（格，0 不限）；build_flags 见 contour_tess_*
pub fn buildContours(gpa: Allocator, chf: *const CompactHeightfield, max_error: Real, max_edge_len: i32, build_flags: i32) Allocator.Error!ContourSet {
    const w = chf.width;
    const h = chf.height;
    const border_size = chf.border_size;
    var cset: ContourSet = .{
        .bmin = chf.bmin,
        .bmax = chf.bmax,
        .cs = chf.cs,
        .ch = chf.ch,
        .width = chf.width - chf.border_size * 2,
        .height = chf.height - chf.border_size * 2,
        .border_size = chf.border_size,
        .max_error = max_error,
    };
    errdefer cset.deinit(gpa);
    if (border_size > 0) {
        // 带边框建的：去掉边框的偏移
        const pad = @as(Real, @floatFromInt(border_size)) * chf.cs;
        cset.bmin[0] += pad;
        cset.bmin[2] += pad;
        cset.bmax[0] -= pad;
        cset.bmax[2] -= pad;
    }
    try cset.conts.ensureTotalCapacity(gpa, @max(@as(usize, chf.max_regions), 8));

    const flags = try gpa.alloc(u8, @intCast(chf.span_count));
    defer gpa.free(flags);
    // 标边界：和邻居不是同一个区域的边
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                const s = chf.spans[i];
                if (s.reg == 0 or s.reg & border_reg != 0) {
                    flags[i] = 0;
                    continue;
                }
                var res: u8 = 0;
                for (0..4) |d| {
                    const dir: u2 = @intCast(d);
                    var r: u16 = 0;
                    if (getCon(s, dir) != not_connected) r = chf.spans[chf.neighbor(x, y, s, dir)].reg;
                    if (r == s.reg) res |= @as(u8, 1) << dir;
                }
                flags[i] = res ^ 0xf; // 取反：没连上的边
            }
        }
    }

    var verts: std.ArrayList(i32) = .empty;
    defer verts.deinit(gpa);
    var simplified: std.ArrayList(i32) = .empty;
    defer simplified.deinit(gpa);
    y = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                if (flags[i] == 0 or flags[i] == 0xf) {
                    flags[i] = 0;
                    continue;
                }
                const reg = chf.spans[i].reg;
                if (reg == 0 or reg & border_reg != 0) continue;
                const area = chf.areas[i];
                verts.clearRetainingCapacity();
                simplified.clearRetainingCapacity();
                try walkContour(gpa, x, y, i, chf, flags, &verts);
                try simplifyContour(gpa, verts.items, &simplified, max_error, max_edge_len, build_flags);
                removeDegenerateSegments(&simplified);
                if (simplified.items.len / 4 < 3) continue;
                const sv = try gpa.dupe(i32, simplified.items);
                errdefer gpa.free(sv);
                const rv = try gpa.dupe(i32, verts.items);
                errdefer gpa.free(rv);
                if (border_size > 0) {
                    // 去掉边框的偏移
                    var j: usize = 0;
                    while (j < sv.len) : (j += 4) {
                        sv[j] -= border_size;
                        sv[j + 2] -= border_size;
                    }
                    j = 0;
                    while (j < rv.len) : (j += 4) {
                        rv[j] -= border_size;
                        rv[j + 2] -= border_size;
                    }
                }
                try cset.conts.append(gpa, .{ .verts = sv, .rverts = rv, .reg = reg, .area = area });
            }
        }
    }

    // 有洞时把洞接到外轮廓上
    const conts = cset.conts.items;
    if (conts.len > 0) {
        const winding = try gpa.alloc(i8, conts.len);
        defer gpa.free(winding);
        var nholes: usize = 0;
        for (conts, winding) |cont, *wd| {
            // 反着绕的是洞
            wd.* = if (calcAreaOfPolygon2D(cont.verts) < 0) -1 else 1;
            if (wd.* < 0) nholes += 1;
        }
        if (nholes > 0) {
            // 每个区域一个外轮廓、若干洞
            const nregions: usize = @as(usize, chf.max_regions) + 1;
            const outline = try gpa.alloc(?usize, nregions);
            defer gpa.free(outline);
            @memset(outline, null);
            const hole_count = try gpa.alloc(usize, nregions);
            defer gpa.free(hole_count);
            @memset(hole_count, 0);
            for (conts, winding, 0..) |cont, wd, i| {
                if (wd > 0) outline[cont.reg] = i else hole_count[cont.reg] += 1;
            }
            const hole_start = try gpa.alloc(usize, nregions + 1);
            defer gpa.free(hole_start);
            hole_start[0] = 0;
            for (0..nregions) |r| hole_start[r + 1] = hole_start[r] + hole_count[r];
            const holes = try gpa.alloc(Hole, nholes);
            defer gpa.free(holes);
            @memset(hole_count, 0);
            for (conts, winding, 0..) |cont, wd, i| {
                if (wd < 0) {
                    holes[hole_start[cont.reg] + hole_count[cont.reg]] = .{ .contour = i };
                    hole_count[cont.reg] += 1;
                }
            }
            for (0..nregions) |r| {
                if (hole_count[r] == 0) continue;
                // 没有外轮廓：简化太狠、轮廓自相交了（上游只记错误）
                const o = outline[r] orelse continue;
                try mergeRegionHoles(gpa, conts, o, holes[hole_start[r]..hole_start[r + 1]]);
            }
        }
    }
    return cset;
}
