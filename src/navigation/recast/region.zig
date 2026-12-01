//! 距离场和分区（上游 RecastRegion.cpp）：每个可走区间到边界的距离；按三种办法把可走区域分成不重叠、轮廓是简单多边形的区域——
//! 分水岭（按距离从高到低漫水，区域最规整，最慢）、单调（逐行扫，最快，会出细长区域）、分层（单调后合成不重叠的层，给 TileCache 用）；
//! 再合并太小的区域、去掉孤岛。
//! 移植自 recastnavigation 9f4ce64 Recast/Source/RecastRegion.cpp（zlib）。
const std = @import("std");
const hf_mod = @import("heightfield.zig");
const Allocator = std.mem.Allocator;
const CompactHeightfield = hf_mod.CompactHeightfield;
const CompactSpan = hf_mod.CompactSpan;
const getCon = hf_mod.getCon;
const not_connected = hf_mod.not_connected;
const null_area = hf_mod.null_area;
const border_reg = hf_mod.border_reg;

const LevelStackEntry = struct { x: i32, y: i32, index: i32 };

fn connected(s: CompactSpan, dir: u2) bool {
    return getCon(s, dir) != not_connected;
}

/// 到边界的距离（直邻 2、斜邻 3 的两遍扫描；上游 calculateDistanceField）
fn calculateDistanceField(chf: *const CompactHeightfield, src: []u16) u16 {
    const w = chf.width;
    const h = chf.height;
    @memset(src, 0xffff);
    // 边界：四邻里有缺的或者区域不同的
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                const s = chf.spans[i];
                const area = chf.areas[i];
                var nc: u32 = 0;
                for (0..4) |d| {
                    const dir: u2 = @intCast(d);
                    if (connected(s, dir) and area == chf.areas[chf.neighbor(x, y, s, dir)]) nc += 1;
                }
                if (nc != 4) src[i] = 0;
            }
        }
    }
    // 第一遍
    y = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                relax(chf, src, i, x, y, 0, 3);
                relax(chf, src, i, x, y, 3, 2);
            }
        }
    }
    // 第二遍
    y = h - 1;
    while (y >= 0) : (y -= 1) {
        var x: i32 = w - 1;
        while (x >= 0) : (x -= 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                relax(chf, src, i, x, y, 2, 1);
                relax(chf, src, i, x, y, 1, 0);
            }
        }
    }
    var max_dist: u16 = 0;
    for (src) |d| max_dist = @max(d, max_dist);
    return max_dist;
}

fn relax(chf: *const CompactHeightfield, src: []u16, i: usize, x: i32, y: i32, dir: u2, dir2: u2) void {
    const s = chf.spans[i];
    if (!connected(s, dir)) return;
    const ax = x + hf_mod.dirOffsetX(dir);
    const ay = y + hf_mod.dirOffsetZ(dir);
    const ai = chf.neighbor(x, y, s, dir);
    const as = chf.spans[ai];
    if (@as(i32, src[ai]) + 2 < src[i]) src[i] = src[ai] + 2;
    if (connected(as, dir2)) {
        const aai = chf.neighbor(ax, ay, as, dir2);
        if (@as(i32, src[aai]) + 3 < src[i]) src[i] = src[aai] + 3;
    }
}

/// 3×3 盒式模糊（距离不超过 thr 的不动；上游 boxBlur）
fn boxBlur(chf: *const CompactHeightfield, thr_in: i32, src: []const u16, dst: []u16) void {
    const w = chf.width;
    const h = chf.height;
    const thr = thr_in * 2;
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                const s = chf.spans[i];
                const cd = src[i];
                if (cd <= thr) {
                    dst[i] = cd;
                    continue;
                }
                var d: i32 = cd;
                for (0..4) |di| {
                    const dir: u2 = @intCast(di);
                    if (connected(s, dir)) {
                        const ax = x + hf_mod.dirOffsetX(dir);
                        const ay = y + hf_mod.dirOffsetZ(dir);
                        const ai = chf.neighbor(x, y, s, dir);
                        d += src[ai];
                        const as = chf.spans[ai];
                        const dir2: u2 = dir +% 1;
                        if (connected(as, dir2)) {
                            d += src[chf.neighbor(ax, ay, as, dir2)];
                        } else {
                            d += cd;
                        }
                    } else {
                        d += @as(i32, cd) * 2;
                    }
                }
                dst[i] = @intCast(@divTrunc(d + 5, 9));
            }
        }
    }
}

/// 距离场（建分区前要先建；上游 rcBuildDistanceField）
pub fn buildDistanceField(gpa: Allocator, chf: *CompactHeightfield) Allocator.Error!void {
    gpa.free(chf.dist);
    chf.dist = &.{};
    const n: usize = @intCast(chf.span_count);
    const src = try gpa.alloc(u16, n);
    errdefer gpa.free(src);
    const dst = try gpa.alloc(u16, n);
    defer gpa.free(dst);
    chf.max_distance = calculateDistanceField(chf, src);
    boxBlur(chf, 1, src, dst);
    // 模糊的结果在 dst
    @memcpy(src, dst);
    chf.dist = src;
}

/// 从一个格子开始漫水，标成区域 r；碰到别的区域的就停（上游 floodRegion）
fn floodRegion(gpa: Allocator, x: i32, y: i32, i: i32, level: u16, r: u16, chf: *const CompactHeightfield, src_reg: []u16, src_dist: []u16, stack: *std.ArrayList(LevelStackEntry)) Allocator.Error!bool {
    const area = chf.areas[@intCast(i)];
    stack.clearRetainingCapacity();
    try stack.append(gpa, .{ .x = x, .y = y, .index = i });
    src_reg[@intCast(i)] = r;
    src_dist[@intCast(i)] = 0;
    const lev: u16 = if (level >= 2) level - 2 else 0;
    var count: u32 = 0;
    while (stack.pop()) |back| {
        const cx = back.x;
        const cy = back.y;
        const ci: usize = @intCast(back.index);
        const cs = chf.spans[ci];
        // 邻居（8 连通）里已经有别的区域了吗
        var ar: u16 = 0;
        for (0..4) |di| {
            const dir: u2 = @intCast(di);
            if (!connected(cs, dir)) continue;
            const ax = cx + hf_mod.dirOffsetX(dir);
            const ay = cy + hf_mod.dirOffsetZ(dir);
            const ai = chf.neighbor(cx, cy, cs, dir);
            if (chf.areas[ai] != area) continue;
            const nr = src_reg[ai];
            if (nr & border_reg != 0) continue; // 边框不算
            if (nr != 0 and nr != r) {
                ar = nr;
                break;
            }
            const as = chf.spans[ai];
            const dir2: u2 = dir +% 1;
            if (connected(as, dir2)) {
                const ai2 = chf.neighbor(ax, ay, as, dir2);
                if (chf.areas[ai2] != area) continue;
                const nr2 = src_reg[ai2];
                if (nr2 != 0 and nr2 != r) {
                    ar = nr2;
                    break;
                }
            }
        }
        if (ar != 0) {
            src_reg[ci] = 0;
            continue;
        }
        count += 1;
        // 往邻居扩
        for (0..4) |di| {
            const dir: u2 = @intCast(di);
            if (!connected(cs, dir)) continue;
            const ax = cx + hf_mod.dirOffsetX(dir);
            const ay = cy + hf_mod.dirOffsetZ(dir);
            const ai = chf.neighbor(cx, cy, cs, dir);
            if (chf.areas[ai] != area) continue;
            if (chf.dist[ai] >= lev and src_reg[ai] == 0) {
                src_reg[ai] = r;
                src_dist[ai] = 0;
                try stack.append(gpa, .{ .x = ax, .y = ay, .index = @intCast(ai) });
            }
        }
    }
    return count > 0;
}

/// 已有的区域往外长到还没归属的格子里（上游 expandRegions）。fill_stack 时把这一层露出来的格子都放进栈
fn expandRegions(gpa: Allocator, max_iter: i32, level: u16, chf: *const CompactHeightfield, src_reg: []u16, src_dist: []u16, stack: *std.ArrayList(LevelStackEntry), fill_stack: bool) Allocator.Error!void {
    const w = chf.width;
    const h = chf.height;
    if (fill_stack) {
        stack.clearRetainingCapacity();
        var y: i32 = 0;
        while (y < h) : (y += 1) {
            var x: i32 = 0;
            while (x < w) : (x += 1) {
                const c = chf.cells[@intCast(x + y * w)];
                for (c.index..c.index + c.count) |i| {
                    if (chf.dist[i] >= level and src_reg[i] == 0 and chf.areas[i] != null_area) try stack.append(gpa, .{ .x = x, .y = y, .index = @intCast(i) });
                }
            }
        }
    } else {
        // 已经有区域的标掉
        for (stack.items) |*e| {
            if (src_reg[@intCast(e.index)] != 0) e.index = -1;
        }
    }
    const Dirty = struct { index: usize, region: u16, distance2: u16 };
    var dirty: std.ArrayList(Dirty) = .empty;
    defer dirty.deinit(gpa);
    var iter: i32 = 0;
    while (stack.items.len > 0) {
        var failed: usize = 0;
        dirty.clearRetainingCapacity();
        for (stack.items) |*e| {
            const x = e.x;
            const y = e.y;
            if (e.index < 0) {
                failed += 1;
                continue;
            }
            const i: usize = @intCast(e.index);
            var r = src_reg[i];
            var d2: u16 = 0xffff;
            const area = chf.areas[i];
            const s = chf.spans[i];
            for (0..4) |di| {
                const dir: u2 = @intCast(di);
                if (!connected(s, dir)) continue;
                const ai = chf.neighbor(x, y, s, dir);
                if (chf.areas[ai] != area) continue;
                if (src_reg[ai] > 0 and src_reg[ai] & border_reg == 0) {
                    if (@as(i32, src_dist[ai]) + 2 < @as(i32, d2)) {
                        r = src_reg[ai];
                        d2 = src_dist[ai] + 2;
                    }
                }
            }
            if (r != 0) {
                e.index = -1; // 用掉了
                try dirty.append(gpa, .{ .index = i, .region = r, .distance2 = d2 });
            } else {
                failed += 1;
            }
        }
        for (dirty.items) |d| {
            src_reg[d.index] = d.region;
            src_dist[d.index] = d.distance2;
        }
        if (failed == stack.items.len) break;
        if (level > 0) {
            iter += 1;
            if (iter >= max_iter) break;
        }
    }
}

/// 还没归属的格子按距离分到各层的栈里（上游 sortCellsByLevel）
fn sortCellsByLevel(gpa: Allocator, start_level_in: u16, chf: *const CompactHeightfield, src_reg: []const u16, stacks: []std.ArrayList(LevelStackEntry), log_levels_per_stack: u4) Allocator.Error!void {
    const w = chf.width;
    const h = chf.height;
    const start_level: i32 = start_level_in >> log_levels_per_stack;
    for (stacks) |*s| s.clearRetainingCapacity();
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                if (chf.areas[i] == null_area or src_reg[i] != 0) continue;
                const level: i32 = chf.dist[i] >> log_levels_per_stack;
                var sid = start_level - level;
                if (sid >= @as(i32, @intCast(stacks.len))) continue;
                if (sid < 0) sid = 0;
                try stacks[@intCast(sid)].append(gpa, .{ .x = x, .y = y, .index = @intCast(i) });
            }
        }
    }
}

/// 上一层剩下的（还没归属的）接到这一层（上游 appendStacks）
fn appendStacks(gpa: Allocator, src: []const LevelStackEntry, dst: *std.ArrayList(LevelStackEntry), src_reg: []const u16) Allocator.Error!void {
    for (src) |e| {
        if (e.index < 0 or src_reg[@intCast(e.index)] != 0) continue;
        try dst.append(gpa, e);
    }
}

/// 合并时用的区域信息（上游 rcRegion）
const Region = struct {
    span_count: i32 = 0,
    id: u16,
    area_type: u8 = 0,
    remap: bool = false,
    visited: bool = false,
    overlap: bool = false,
    connects_to_border: bool = false,
    ymin: u16 = 0xffff,
    ymax: u16 = 0,
    /// 沿轮廓的相邻区域（按顺序）
    connections: std.ArrayList(i32) = .empty,
    /// 同一列里上下重叠的区域
    floors: std.ArrayList(i32) = .empty,

    fn deinit(r: *Region, gpa: Allocator) void {
        r.connections.deinit(gpa);
        r.floors.deinit(gpa);
    }
};

fn initRegions(gpa: Allocator, n: usize) Allocator.Error![]Region {
    const regions = try gpa.alloc(Region, n);
    for (regions, 0..) |*r, i| r.* = .{ .id = @intCast(i) };
    return regions;
}

fn freeRegions(gpa: Allocator, regions: []Region) void {
    for (regions) |*r| r.deinit(gpa);
    gpa.free(regions);
}

/// 去掉相邻的重复（首尾也算相邻）
fn removeAdjacentNeighbours(reg: *Region) void {
    const c = &reg.connections;
    var i: usize = 0;
    while (i < c.items.len and c.items.len > 1) {
        const ni = (i + 1) % c.items.len;
        if (c.items[i] == c.items[ni]) {
            _ = c.orderedRemove(i);
        } else {
            i += 1;
        }
    }
}

fn replaceNeighbour(reg: *Region, old_id: u16, new_id: u16) void {
    var changed = false;
    for (reg.connections.items) |*c| {
        if (c.* == old_id) {
            c.* = new_id;
            changed = true;
        }
    }
    for (reg.floors.items) |*f| {
        if (f.* == old_id) f.* = new_id;
    }
    if (changed) removeAdjacentNeighbours(reg);
}

fn canMergeWithRegion(a: *const Region, b: *const Region) bool {
    if (a.area_type != b.area_type) return false;
    var n: u32 = 0;
    for (a.connections.items) |c| {
        if (c == b.id) n += 1;
    }
    if (n > 1) return false;
    for (a.floors.items) |f| {
        if (f == b.id) return false;
    }
    return true;
}

fn addUniqueFloorRegion(gpa: Allocator, reg: *Region, n: i32) Allocator.Error!void {
    for (reg.floors.items) |f| {
        if (f == n) return;
    }
    try reg.floors.append(gpa, n);
}

fn addUniqueConnection(gpa: Allocator, reg: *Region, n: i32) Allocator.Error!void {
    for (reg.connections.items) |c| {
        if (c == n) return;
    }
    try reg.connections.append(gpa, n);
}

/// b 并进 a：两个轮廓在相接处拼起来（上游 mergeRegions）
fn mergeRegions(gpa: Allocator, a: *Region, b: *Region) Allocator.Error!bool {
    const aid = a.id;
    const bid = b.id;
    const acon = try gpa.dupe(i32, a.connections.items);
    defer gpa.free(acon);
    const bcon = b.connections.items;
    const insa = std.mem.indexOfScalar(i32, acon, bid) orelse return false;
    const insb = std.mem.indexOfScalar(i32, bcon, aid) orelse return false;
    a.connections.clearRetainingCapacity();
    if (acon.len > 1) {
        for (0..acon.len - 1) |i| try a.connections.append(gpa, acon[(insa + 1 + i) % acon.len]);
    }
    if (bcon.len > 1) {
        for (0..bcon.len - 1) |i| try a.connections.append(gpa, bcon[(insb + 1 + i) % bcon.len]);
    }
    removeAdjacentNeighbours(a);
    for (b.floors.items) |f| try addUniqueFloorRegion(gpa, a, f);
    a.span_count += b.span_count;
    b.span_count = 0;
    b.connections.clearRetainingCapacity();
    return true;
}

fn isRegionConnectedToBorder(reg: *const Region) bool {
    return std.mem.indexOfScalar(i32, reg.connections.items, 0) != null;
}

/// 这个方向的邻居不是同一个区域
fn isSolidEdge(chf: *const CompactHeightfield, src_reg: []const u16, x: i32, y: i32, i: usize, dir: u2) bool {
    const s = chf.spans[i];
    var r: u16 = 0;
    if (connected(s, dir)) r = src_reg[chf.neighbor(x, y, s, dir)];
    return r != src_reg[i];
}

/// 沿区域边界走一圈，按顺序记下边界外的区域（上游 walkContour）
fn walkContour(gpa: Allocator, x_in: i32, y_in: i32, i_in: usize, dir_in: u2, chf: *const CompactHeightfield, src_reg: []const u16, cont: *std.ArrayList(i32)) Allocator.Error!void {
    var x = x_in;
    var y = y_in;
    var i = i_in;
    var dir = dir_in;
    const start_dir = dir;
    const start_i = i;
    const ss = chf.spans[i];
    var cur_reg: u16 = 0;
    if (connected(ss, dir)) cur_reg = src_reg[chf.neighbor(x, y, ss, dir)];
    try cont.append(gpa, cur_reg);
    var iter: u32 = 0;
    while (true) {
        iter += 1;
        if (iter >= 40000) break;
        const s = chf.spans[i];
        if (isSolidEdge(chf, src_reg, x, y, i, dir)) {
            // 这条边的拐角
            var r: u16 = 0;
            if (connected(s, dir)) r = src_reg[chf.neighbor(x, y, s, dir)];
            if (r != cur_reg) {
                cur_reg = r;
                try cont.append(gpa, cur_reg);
            }
            dir +%= 1; // 顺时针转
        } else {
            if (!connected(s, dir)) return; // 不该发生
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
    // 去掉相邻的重复
    if (cont.items.len > 1) {
        var j: usize = 0;
        while (j < cont.items.len) {
            const nj = (j + 1) % cont.items.len;
            if (cont.items[j] == cont.items[nj]) {
                _ = cont.orderedRemove(j);
            } else {
                j += 1;
            }
        }
    }
}

/// 去掉孤岛、合并太小的区域、压缩编号（上游 mergeAndFilterRegions）；返回新的最大编号
fn mergeAndFilterRegions(gpa: Allocator, min_region_area: i32, merge_region_size: i32, max_region_id: u16, chf: *const CompactHeightfield, src_reg: []u16) Allocator.Error!u16 {
    const w = chf.width;
    const h = chf.height;
    const nreg: usize = @as(usize, max_region_id) + 1;
    const regions = try initRegions(gpa, nreg);
    defer freeRegions(gpa, regions);

    // 找区域的边，沿轮廓记相邻区域
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            const ni = c.index + c.count;
            for (c.index..ni) |i| {
                const r = src_reg[i];
                if (r == 0 or r >= nreg) continue;
                const reg = &regions[r];
                reg.span_count += 1;
                // 同一列的其他区间：上下重叠的区域
                for (c.index..ni) |j| {
                    if (i == j) continue;
                    const floor_id = src_reg[j];
                    if (floor_id == 0 or floor_id >= nreg) continue;
                    if (floor_id == r) reg.overlap = true;
                    try addUniqueFloorRegion(gpa, reg, floor_id);
                }
                // 已经找到过轮廓了
                if (reg.connections.items.len > 0) continue;
                reg.area_type = chf.areas[i];
                // 在边上吗
                var ndir: i32 = -1;
                for (0..4) |d| {
                    if (isSolidEdge(chf, src_reg, x, y, i, @intCast(d))) {
                        ndir = @intCast(d);
                        break;
                    }
                }
                if (ndir != -1) try walkContour(gpa, x, y, i, @intCast(ndir), chf, src_reg, &reg.connections);
            }
        }
    }

    // 去掉太小的孤岛（连到瓦片边上的不去，大小估不准）
    var stack: std.ArrayList(i32) = .empty;
    defer stack.deinit(gpa);
    var trace: std.ArrayList(i32) = .empty;
    defer trace.deinit(gpa);
    for (regions, 0..) |*reg, i| {
        if (reg.id == 0 or reg.id & border_reg != 0) continue;
        if (reg.span_count == 0) continue;
        if (reg.visited) continue;
        var connects_to_border = false;
        var span_count: i32 = 0;
        stack.clearRetainingCapacity();
        trace.clearRetainingCapacity();
        reg.visited = true;
        try stack.append(gpa, @intCast(i));
        while (stack.pop()) |ri| {
            const creg = &regions[@intCast(ri)];
            span_count += creg.span_count;
            try trace.append(gpa, ri);
            for (creg.connections.items) |cj| {
                if (cj & border_reg != 0) {
                    connects_to_border = true;
                    continue;
                }
                const nei = &regions[@intCast(cj)];
                if (nei.visited) continue;
                if (nei.id == 0 or nei.id & border_reg != 0) continue;
                try stack.append(gpa, nei.id);
                nei.visited = true;
            }
        }
        if (span_count < min_region_area and !connects_to_border) {
            for (trace.items) |t| {
                regions[@intCast(t)].span_count = 0;
                regions[@intCast(t)].id = 0;
            }
        }
    }

    // 太小的区域并到相邻的最小区域里
    while (true) {
        var merge_count: u32 = 0;
        for (regions) |*reg| {
            if (reg.id == 0 or reg.id & border_reg != 0) continue;
            if (reg.overlap) continue;
            if (reg.span_count == 0) continue;
            if (reg.span_count > merge_region_size and isRegionConnectedToBorder(reg)) continue;
            var smallest: i32 = 0xfffffff;
            var merge_id = reg.id;
            for (reg.connections.items) |cj| {
                if (cj & border_reg != 0) continue;
                const mreg = &regions[@intCast(cj)];
                if (mreg.id == 0 or mreg.id & border_reg != 0 or mreg.overlap) continue;
                if (mreg.span_count < smallest and canMergeWithRegion(reg, mreg) and canMergeWithRegion(mreg, reg)) {
                    smallest = mreg.span_count;
                    merge_id = mreg.id;
                }
            }
            if (merge_id != reg.id) {
                const old_id = reg.id;
                const target = &regions[merge_id];
                if (try mergeRegions(gpa, target, reg)) {
                    // 指向这个区域的都改指新的
                    for (regions) |*rj| {
                        if (rj.id == 0 or rj.id & border_reg != 0) continue;
                        if (rj.id == old_id) rj.id = merge_id;
                        replaceNeighbour(rj, old_id, merge_id);
                    }
                    merge_count += 1;
                }
            }
        }
        if (merge_count == 0) break;
    }
    const max_id = compressRegionIds(regions);
    remapRegions(regions, src_reg);
    return max_id;
}

/// 压缩区域编号（上游两个合并函数末尾共用的那段）
fn compressRegionIds(regions: []Region) u16 {
    for (regions) |*r| r.remap = r.id != 0 and r.id & border_reg == 0;
    var gen: u16 = 0;
    for (regions, 0..) |*r, i| {
        if (!r.remap) continue;
        const old_id = r.id;
        gen += 1;
        const new_id = gen;
        for (regions[i..]) |*rj| {
            if (rj.id == old_id) {
                rj.id = new_id;
                rj.remap = false;
            }
        }
    }
    return gen;
}

fn remapRegions(regions: []const Region, src_reg: []u16) void {
    for (src_reg) |*s| {
        if (s.* & border_reg == 0) s.* = regions[s.*].id;
    }
}

/// 单调区域合成不重叠的层，去掉太小的（上游 mergeAndFilterLayerRegions）；返回新的最大编号
fn mergeAndFilterLayerRegions(gpa: Allocator, min_region_area: i32, max_region_id: u16, chf: *const CompactHeightfield, src_reg: []u16) Allocator.Error!u16 {
    const w = chf.width;
    const h = chf.height;
    const nreg: usize = @as(usize, max_region_id) + 1;
    const regions = try initRegions(gpa, nreg);
    defer freeRegions(gpa, regions);

    // 邻居和重叠的区域
    var lregs: std.ArrayList(i32) = .empty;
    defer lregs.deinit(gpa);
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            lregs.clearRetainingCapacity();
            for (c.index..c.index + c.count) |i| {
                const s = chf.spans[i];
                const ri = src_reg[i];
                if (ri == 0 or ri >= nreg) continue;
                const reg = &regions[ri];
                reg.span_count += 1;
                reg.area_type = chf.areas[i];
                reg.ymin = @min(reg.ymin, s.y);
                reg.ymax = @max(reg.ymax, s.y);
                try lregs.append(gpa, ri);
                for (0..4) |d| {
                    const dir: u2 = @intCast(d);
                    if (!connected(s, dir)) continue;
                    const rai = src_reg[chf.neighbor(x, y, s, dir)];
                    if (rai > 0 and rai < nreg and rai != ri) try addUniqueConnection(gpa, reg, rai);
                    if (rai & border_reg != 0) reg.connects_to_border = true;
                }
            }
            // 同一列的区域互相重叠
            if (lregs.items.len >= 2) {
                for (0..lregs.items.len - 1) |i| {
                    for (i + 1..lregs.items.len) |j| {
                        if (lregs.items[i] != lregs.items[j]) {
                            try addUniqueFloorRegion(gpa, &regions[@intCast(lregs.items[i])], lregs.items[j]);
                            try addUniqueFloorRegion(gpa, &regions[@intCast(lregs.items[j])], lregs.items[i]);
                        }
                    }
                }
            }
        }
    }

    // 从区域建二维的层：不重叠的单调区域合在一起
    var layer_id: u16 = 1;
    for (regions) |*r| r.id = 0;
    var stack: std.ArrayList(i32) = .empty;
    defer stack.deinit(gpa);
    for (1..nreg) |i| {
        const root = &regions[i];
        if (root.id != 0) continue;
        root.id = layer_id;
        stack.clearRetainingCapacity();
        try stack.append(gpa, @intCast(i));
        while (stack.items.len > 0) {
            // 从前面取
            const reg = &regions[@intCast(stack.orderedRemove(0))];
            const ncons = reg.connections.items.len;
            for (0..ncons) |j| {
                const nei = reg.connections.items[j];
                const regn = &regions[@intCast(nei)];
                if (regn.id != 0) continue;
                // 不同区域类型的不连
                if (reg.area_type != regn.area_type) continue;
                // 和根重叠的不连
                if (std.mem.indexOfScalar(i32, root.floors.items, nei) != null) continue;
                try stack.append(gpa, nei);
                regn.id = layer_id;
                for (regn.floors.items) |f| try addUniqueFloorRegion(gpa, root, f);
                root.ymin = @min(root.ymin, regn.ymin);
                root.ymax = @max(root.ymax, regn.ymax);
                root.span_count += regn.span_count;
                regn.span_count = 0;
                root.connects_to_border = root.connects_to_border or regn.connects_to_border;
            }
        }
        layer_id += 1;
    }
    // 去掉太小的
    for (regions) |r| {
        if (r.span_count > 0 and r.span_count < min_region_area and !r.connects_to_border) {
            const reg = r.id;
            for (regions) |*rj| {
                if (rj.id == reg) rj.id = 0;
            }
        }
    }
    const max_id = compressRegionIds(regions);
    remapRegions(regions, src_reg);
    return max_id;
}

/// 矩形范围里的可走区间标成 reg_id（边框用）
fn paintRectRegion(minx: i32, maxx: i32, miny: i32, maxy: i32, reg_id: u16, chf: *const CompactHeightfield, src_reg: []u16) void {
    var y = miny;
    while (y < maxy) : (y += 1) {
        var x = minx;
        while (x < maxx) : (x += 1) {
            const c = chf.cells[@intCast(x + y * chf.width)];
            for (c.index..c.index + c.count) |i| {
                if (chf.areas[i] != null_area) src_reg[i] = reg_id;
            }
        }
    }
}

/// 四周的边框标成四个边框区域，返回下一个编号
fn paintBorders(border_size: i32, chf: *CompactHeightfield, src_reg: []u16, first_id: u16) u16 {
    var id = first_id;
    const w = chf.width;
    const h = chf.height;
    if (border_size > 0) {
        const bw = @min(w, border_size);
        const bh = @min(h, border_size);
        paintRectRegion(0, bw, 0, h, id | border_reg, chf, src_reg);
        id += 1;
        paintRectRegion(w - bw, w, 0, h, id | border_reg, chf, src_reg);
        id += 1;
        paintRectRegion(0, w, 0, bh, id | border_reg, chf, src_reg);
        id += 1;
        paintRectRegion(0, w, h - bh, h, id | border_reg, chf, src_reg);
        id += 1;
    }
    chf.border_size = border_size;
    return id;
}

const null_nei: u16 = 0xffff;
const SweepSpan = struct { rid: u16 = 0, id: u16 = 0, ns: u16 = 0, nei: u16 = 0 };

/// 逐行扫描分区（单调和分层共用；上游两个函数里一样的那段），返回下一个编号
fn sweepRegions(gpa: Allocator, border_size: i32, chf: *const CompactHeightfield, src_reg: []u16, first_id: u16) Allocator.Error!u16 {
    const w = chf.width;
    const h = chf.height;
    var id = first_id;
    // 上游按 max(w, h) 分配；一行里新起的段可能更多，这里按需要长
    var sweeps: std.ArrayList(SweepSpan) = .empty;
    defer sweeps.deinit(gpa);
    try sweeps.resize(gpa, @intCast(@max(w, h)));
    var prev: std.ArrayList(i32) = .empty;
    defer prev.deinit(gpa);
    var y = border_size;
    while (y < h - border_size) : (y += 1) {
        try prev.resize(gpa, @as(usize, id) + 1);
        @memset(prev.items, 0);
        var rid: u16 = 1;
        var x = border_size;
        while (x < w - border_size) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                const s = chf.spans[i];
                if (chf.areas[i] == null_area) continue;
                // -x 方向
                var previd: u16 = 0;
                if (connected(s, 0)) {
                    const ai = chf.neighbor(x, y, s, 0);
                    if (src_reg[ai] & border_reg == 0 and chf.areas[i] == chf.areas[ai]) previd = src_reg[ai];
                }
                if (previd == 0) {
                    previd = rid;
                    rid += 1;
                    if (previd >= sweeps.items.len) try sweeps.resize(gpa, @as(usize, previd) + 1);
                    sweeps.items[previd].rid = previd;
                    sweeps.items[previd].ns = 0;
                    sweeps.items[previd].nei = 0;
                }
                // -y 方向
                if (connected(s, 3)) {
                    const ai = chf.neighbor(x, y, s, 3);
                    if (src_reg[ai] != 0 and src_reg[ai] & border_reg == 0 and chf.areas[i] == chf.areas[ai]) {
                        const nr = src_reg[ai];
                        const sw = &sweeps.items[previd];
                        if (sw.nei == 0 or sw.nei == nr) {
                            sw.nei = nr;
                            sw.ns += 1;
                            prev.items[nr] += 1;
                        } else {
                            sw.nei = null_nei;
                        }
                    }
                }
                src_reg[i] = previd;
            }
        }
        // 定下唯一的编号：只和下面一个区域整段相接的沿用它
        for (1..rid) |i| {
            const sw = &sweeps.items[i];
            if (sw.nei != null_nei and sw.nei != 0 and prev.items[sw.nei] == @as(i32, sw.ns)) {
                sw.id = sw.nei;
            } else {
                sw.id = id;
                id += 1;
            }
        }
        // 换成新编号
        x = border_size;
        while (x < w - border_size) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                if (src_reg[i] > 0 and src_reg[i] < rid) src_reg[i] = sweeps.items[src_reg[i]].id;
            }
        }
    }
    return id;
}

/// 单调分区（上游 rcBuildRegionsMonotone）
pub fn buildRegionsMonotone(gpa: Allocator, chf: *CompactHeightfield, border_size: i32, min_region_area: i32, merge_region_area: i32) Allocator.Error!void {
    const src_reg = try gpa.alloc(u16, @intCast(chf.span_count));
    defer gpa.free(src_reg);
    @memset(src_reg, 0);
    var id = paintBorders(border_size, chf, src_reg, 1);
    id = try sweepRegions(gpa, border_size, chf, src_reg, id);
    chf.max_regions = try mergeAndFilterRegions(gpa, min_region_area, merge_region_area, id, chf, src_reg);
    for (chf.spans, src_reg) |*s, r| s.reg = r;
}

/// 分层分区：单调分区后合成不重叠的层（上游 rcBuildLayerRegions）
pub fn buildLayerRegions(gpa: Allocator, chf: *CompactHeightfield, border_size: i32, min_region_area: i32) Allocator.Error!void {
    const src_reg = try gpa.alloc(u16, @intCast(chf.span_count));
    defer gpa.free(src_reg);
    @memset(src_reg, 0);
    var id = paintBorders(border_size, chf, src_reg, 1);
    id = try sweepRegions(gpa, border_size, chf, src_reg, id);
    chf.max_regions = try mergeAndFilterLayerRegions(gpa, min_region_area, id, chf, src_reg);
    for (chf.spans, src_reg) |*s, r| s.reg = r;
}

pub const Error = Allocator.Error || error{RegionIdOverflow};

/// 分水岭分区（要先建距离场；上游 rcBuildRegions）
pub fn buildRegions(gpa: Allocator, chf: *CompactHeightfield, border_size: i32, min_region_area: i32, merge_region_area: i32) Error!void {
    const n: usize = @intCast(chf.span_count);
    const src_reg = try gpa.alloc(u16, n);
    defer gpa.free(src_reg);
    @memset(src_reg, 0);
    const src_dist = try gpa.alloc(u16, n);
    defer gpa.free(src_dist);
    @memset(src_dist, 0);

    const log_nb_stacks = 3;
    const nb_stacks = 1 << log_nb_stacks;
    var lvl_stacks: [nb_stacks]std.ArrayList(LevelStackEntry) = @splat(.empty);
    defer for (&lvl_stacks) |*s| s.deinit(gpa);
    var stack: std.ArrayList(LevelStackEntry) = .empty;
    defer stack.deinit(gpa);

    var region_id = paintBorders(border_size, chf, src_reg, 1);
    var level: u16 = @intCast((@as(i32, chf.max_distance) + 1) & ~@as(i32, 1));
    // 分水岭「溢出」多少（上游注释：和角色半径挂钩通常不错）
    const expand_iters = 8;

    var sid: i32 = -1;
    while (level > 0) {
        level = if (level >= 2) level - 2 else 0;
        sid = (sid + 1) & (nb_stacks - 1);
        const s: usize = @intCast(sid);
        if (sid == 0) {
            try sortCellsByLevel(gpa, level, chf, src_reg, &lvl_stacks, 1);
        } else {
            // 上一层剩下的接过来
            try appendStacks(gpa, lvl_stacks[s - 1].items, &lvl_stacks[s], src_reg);
        }
        // 已有的区域往外长
        try expandRegions(gpa, expand_iters, level, chf, src_reg, src_dist, &lvl_stacks[s], false);
        // 新区域
        var j: usize = 0;
        while (j < lvl_stacks[s].items.len) : (j += 1) {
            const cur = lvl_stacks[s].items[j];
            if (cur.index >= 0 and src_reg[@intCast(cur.index)] == 0) {
                if (try floodRegion(gpa, cur.x, cur.y, cur.index, level, region_id, chf, src_reg, src_dist, &stack)) {
                    if (region_id == 0xffff) return error.RegionIdOverflow;
                    region_id += 1;
                }
            }
        }
    }
    // 剩下的格子并到已有区域
    try expandRegions(gpa, expand_iters * 8, 0, chf, src_reg, src_dist, &stack, true);
    chf.max_regions = try mergeAndFilterRegions(gpa, min_region_area, merge_region_area, region_id, chf, src_reg);
    for (chf.spans, src_reg) |*sp, r| sp.reg = r;
}
