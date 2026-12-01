//! 高度场分层（上游 RecastLayers.cpp）：把紧凑高度场分成若干张互不重叠的 2D 层（每格最多一个高度），
//! 给 TileCache 存瓦片、运行时重建用。
//! 移植自 recastnavigation 9f4ce64 Recast/Source/RecastLayers.cpp（zlib）。
const std = @import("std");
const Real = @import("../real.zig").Real;
const V3 = hf_mod.V3;
const hf_mod = @import("heightfield.zig");
const Allocator = std.mem.Allocator;
const CompactHeightfield = hf_mod.CompactHeightfield;

pub const Error = Allocator.Error || error{
    /// 区域或一行里的扫描段超过 254 个（编号存成字节，0xff 是特殊值）
    RegionIdOverflow,
    /// 一个格上重叠的可走平台太多（超过 max_layers）
    LayerOverflow,
};

/// 每个区域最多和多少个区域重叠（必须 < 255，层编号存成字节）
const max_layers = 63;
/// 每个区域最多记多少个邻居（记不下只是多出几个区域）
const max_neis = 16;

/// 一张层（上游 rcHeightfieldLayer）
pub const HeightfieldLayer = struct {
    bmin: V3,
    bmax: V3,
    cs: Real,
    ch: Real,
    width: i32,
    height: i32,
    /// 有数据的范围
    minx: i32,
    maxx: i32,
    miny: i32,
    maxy: i32,
    /// 高度范围（格单位，相对高度场底部）
    hmin: i32,
    hmax: i32,
    /// 每格的高度（相对 hmin，0xff 是没有）
    heights: []u8,
    areas: []u8,
    /// 低 4 位：四个方向在同一层里连着；高 4 位：四个方向是到别的层的门口
    cons: []u8,
};

/// 一组层（上游 rcHeightfieldLayerSet）
pub const HeightfieldLayerSet = struct {
    layers: []HeightfieldLayer = &.{},

    pub fn deinit(lset: *HeightfieldLayerSet, gpa: Allocator) void {
        for (lset.layers) |l| {
            gpa.free(l.heights);
            gpa.free(l.areas);
            gpa.free(l.cons);
        }
        gpa.free(lset.layers);
        lset.* = undefined;
    }
};

const LayerRegion = struct {
    layers: [max_layers]u8 = undefined,
    neis: [max_neis]u8 = undefined,
    ymin: u16 = 0xffff,
    ymax: u16 = 0,
    layer_id: u8 = 0xff,
    nlayers: u8 = 0,
    nneis: u8 = 0,
    /// 合并后的区域里打头的那个
    base: bool = false,
};

fn contains(a: []const u8, v: u8) bool {
    return std.mem.indexOfScalar(u8, a, v) != null;
}

/// 不在里面就加；满了返回 false
fn addUnique(a: []u8, an: *u8, v: u8) bool {
    if (contains(a[0..an.*], v)) return true;
    if (an.* >= a.len) return false;
    a[an.*] = v;
    an.* += 1;
    return true;
}

fn overlapRange(amin: u16, amax: u16, bmin: u16, bmax: u16) bool {
    return !(amin > bmax or amax < bmin);
}

const SweepSpan = struct {
    /// 和上一行邻居相接的格数
    ns: u16 = 0,
    /// 区域编号
    id: u8 = 0,
    /// 上一行的邻居区域
    nei: u8 = 0xff,
};

/// 建高度场分层（上游 rcBuildHeightfieldLayers）。border_size 是瓦片边框的格数
pub fn buildHeightfieldLayers(gpa: Allocator, chf: *const CompactHeightfield, border_size: i32, walkable_height: i32) Error!HeightfieldLayerSet {
    const w = chf.width;
    const h = chf.height;
    const span_count: usize = @intCast(chf.span_count);
    const src_reg = try gpa.alloc(u8, span_count);
    defer gpa.free(src_reg);
    @memset(src_reg, 0xff);
    const sweeps = try gpa.alloc(SweepSpan, @intCast(w));
    defer gpa.free(sweeps);

    // 可走区域分成单调的区域（逐行扫，和上一行唯一相接的段并进去）
    var prev_count: [256]i32 = undefined;
    var reg_id: u8 = 0;
    var y = border_size;
    while (y < h - border_size) : (y += 1) {
        @memset(prev_count[0..reg_id], 0);
        var sweep_id: u8 = 0;
        var x = border_size;
        while (x < w - border_size) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                const s = chf.spans[i];
                if (chf.areas[i] == hf_mod.null_area) continue;
                var sid: u8 = 0xff;
                // -x
                if (hf_mod.getCon(s, 0) != hf_mod.not_connected) {
                    const ai = chf.neighbor(x, y, s, 0);
                    if (chf.areas[ai] != hf_mod.null_area and src_reg[ai] != 0xff) sid = src_reg[ai];
                }
                if (sid == 0xff) {
                    // 自己定的：上游 sweepId 是字节，超过 255 会回绕；这里报错
                    if (sweep_id == 0xff or sweep_id >= sweeps.len) return error.RegionIdOverflow;
                    sid = sweep_id;
                    sweep_id += 1;
                    sweeps[sid] = .{};
                }
                // -z
                if (hf_mod.getCon(s, 3) != hf_mod.not_connected) {
                    const ai = chf.neighbor(x, y, s, 3);
                    const nr = src_reg[ai];
                    if (nr != 0xff) {
                        // 第一个邻居
                        if (sweeps[sid].ns == 0) sweeps[sid].nei = nr;
                        if (sweeps[sid].nei == nr) {
                            sweeps[sid].ns += 1;
                            prev_count[nr] += 1;
                        } else {
                            // 不止一个邻居
                            sweeps[sid].nei = 0xff;
                        }
                    }
                }
                src_reg[i] = sid;
            }
        }
        // 段编号换成区域编号：和上一行唯一、完整相接的并进那个区域，否则开新区域
        for (sweeps[0..sweep_id]) |*sw| {
            if (sw.nei != 0xff and prev_count[sw.nei] == sw.ns) {
                sw.id = sw.nei;
            } else {
                if (reg_id == 255) return error.RegionIdOverflow;
                sw.id = reg_id;
                reg_id += 1;
            }
        }
        x = border_size;
        while (x < w - border_size) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            for (c.index..c.index + c.count) |i| {
                if (src_reg[i] != 0xff) src_reg[i] = sweeps[src_reg[i]].id;
            }
        }
    }

    const nregs: usize = reg_id;
    const regs = try gpa.alloc(LayerRegion, nregs);
    defer gpa.free(regs);
    @memset(regs, .{});

    // 区域的邻居、和哪些区域上下重叠
    y = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const c = chf.cells[@intCast(x + y * w)];
            var lregs: [max_layers]u8 = undefined;
            var nlregs: usize = 0;
            for (c.index..c.index + c.count) |i| {
                const s = chf.spans[i];
                const ri = src_reg[i];
                if (ri == 0xff) continue;
                regs[ri].ymin = @min(regs[ri].ymin, s.y);
                regs[ri].ymax = @max(regs[ri].ymax, s.y);
                // 这格上所有的区域
                if (nlregs < max_layers) {
                    lregs[nlregs] = ri;
                    nlregs += 1;
                }
                for (0..4) |d| {
                    const dir: u2 = @intCast(d);
                    if (hf_mod.getCon(s, dir) == hf_mod.not_connected) continue;
                    const rai = src_reg[chf.neighbor(x, y, s, dir)];
                    // 加不进去只会多出几个区域，不要紧
                    if (rai != 0xff and rai != ri) _ = addUnique(&regs[ri].neis, &regs[ri].nneis, rai);
                }
            }
            // 重叠的区域
            if (nlregs >= 2) {
                for (0..nlregs - 1) |i| {
                    for (i + 1..nlregs) |j| {
                        if (lregs[i] == lregs[j]) continue;
                        const ri = &regs[lregs[i]];
                        const rj = &regs[lregs[j]];
                        if (!addUnique(&ri.layers, &ri.nlayers, lregs[j]) or !addUnique(&rj.layers, &rj.nlayers, lregs[i])) return error.LayerOverflow;
                    }
                }
            }
        }
    }

    // 区域连成 2D 层（广度优先，不和根区域重叠、高度范围 < 255）
    var layer_id: u8 = 0;
    const max_stack = 64;
    var stack: [max_stack]u8 = undefined;
    for (0..nregs) |i| {
        const root = &regs[i];
        if (root.layer_id != 0xff) continue; // 访问过了
        root.layer_id = layer_id;
        root.base = true;
        var nstack: usize = 1;
        stack[0] = @intCast(i);
        while (nstack > 0) {
            // 从前面取
            const reg = &regs[stack[0]];
            nstack -= 1;
            for (0..nstack) |j| stack[j] = stack[j + 1];
            for (reg.neis[0..reg.nneis]) |nei| {
                const regn = &regs[nei];
                if (regn.layer_id != 0xff) continue;
                // 和根区域重叠
                if (contains(root.layers[0..root.nlayers], nei)) continue;
                // 高度范围太大
                const ymin = @min(root.ymin, regn.ymin);
                const ymax = @max(root.ymax, regn.ymax);
                if (@as(i32, ymax) - ymin >= 255) continue;
                if (nstack < max_stack) {
                    stack[nstack] = nei;
                    nstack += 1;
                    regn.layer_id = layer_id;
                    // 重叠的区域并到根上
                    for (regn.layers[0..regn.nlayers]) |l| {
                        if (!addUnique(&root.layers, &root.nlayers, l)) return error.LayerOverflow;
                    }
                    root.ymin = @min(root.ymin, regn.ymin);
                    root.ymax = @max(root.ymax, regn.ymax);
                }
            }
        }
        layer_id +%= 1;
    }

    // 高度接近、不重叠的层合并（上游这里的加法按 u16 回绕，照搬）
    const merge_height: u16 = @truncate(@as(u32, @bitCast(walkable_height)) *% 4);
    for (0..nregs) |i| {
        const ri = &regs[i];
        if (!ri.base) continue;
        const new_id = ri.layer_id;
        while (true) {
            var old_id: u8 = 0xff;
            for (0..nregs) |j| {
                if (i == j) continue;
                const rj = &regs[j];
                if (!rj.base) continue;
                // 离得远
                if (!overlapRange(ri.ymin, ri.ymax +% merge_height, rj.ymin, rj.ymax +% merge_height)) continue;
                // 高度范围太大
                const ymin = @min(ri.ymin, rj.ymin);
                const ymax = @max(ri.ymax, rj.ymax);
                if (@as(i32, ymax) - ymin >= 255) continue;
                // 和 rj 同层的区域都不能和 ri 重叠（区域编号就是 regs 的下标）
                var overlap = false;
                for (0..nregs) |k| {
                    if (regs[k].layer_id != rj.layer_id) continue;
                    if (contains(ri.layers[0..ri.nlayers], @intCast(k))) {
                        overlap = true;
                        break;
                    }
                }
                if (overlap) continue;
                old_id = rj.layer_id;
                break;
            }
            if (old_id == 0xff) break; // 没有能合的
            for (regs) |*rj| {
                if (rj.layer_id != old_id) continue;
                rj.base = false;
                rj.layer_id = new_id;
                for (rj.layers[0..rj.nlayers]) |l| {
                    if (!addUnique(&ri.layers, &ri.nlayers, l)) return error.LayerOverflow;
                }
                ri.ymin = @min(ri.ymin, rj.ymin);
                ri.ymax = @max(ri.ymax, rj.ymax);
            }
        }
    }

    // 层编号压紧
    var remap: [256]u8 = @splat(0);
    for (regs) |r| remap[r.layer_id] = 1;
    var nlayers: usize = 0;
    for (&remap) |*m| {
        if (m.* != 0) {
            m.* = @intCast(nlayers);
            nlayers += 1;
        } else {
            m.* = 0xff;
        }
    }
    for (regs) |*r| r.layer_id = remap[r.layer_id];

    var lset: HeightfieldLayerSet = .{};
    if (nlayers == 0) return lset;

    const lw = w - border_size * 2;
    const lh = h - border_size * 2;
    // 去掉边框的包围盒
    var bmin = chf.bmin;
    var bmax = chf.bmax;
    const border_f = @as(Real, @floatFromInt(border_size)) * chf.cs;
    bmin[0] += border_f;
    bmin[2] += border_f;
    bmax[0] -= border_f;
    bmax[2] -= border_f;

    const layers = try gpa.alloc(HeightfieldLayer, nlayers);
    var built: usize = 0;
    errdefer {
        lset.layers = layers[0..built];
        lset.deinit(gpa);
    }
    const grid_size: usize = @intCast(lw * lh);
    for (layers, 0..) |*layer, li| {
        const cur_id: u8 = @intCast(li);
        const heights = try gpa.alloc(u8, grid_size);
        errdefer gpa.free(heights);
        const areas = try gpa.alloc(u8, grid_size);
        errdefer gpa.free(areas);
        const cons = try gpa.alloc(u8, grid_size);
        @memset(heights, 0xff);
        @memset(areas, 0);
        @memset(cons, 0);
        // 层的高度范围
        var hmin: i32 = 0;
        var hmax: i32 = 0;
        for (regs) |r| {
            if (r.base and r.layer_id == cur_id) {
                hmin = r.ymin;
                hmax = r.ymax;
            }
        }
        layer.* = .{
            .bmin = .{ bmin[0], bmin[1] + @as(Real, @floatFromInt(hmin)) * chf.ch, bmin[2] },
            .bmax = .{ bmax[0], bmin[1] + @as(Real, @floatFromInt(hmax)) * chf.ch, bmax[2] },
            .cs = chf.cs,
            .ch = chf.ch,
            .width = lw,
            .height = lh,
            .minx = lw,
            .maxx = 0,
            .miny = lh,
            .maxy = 0,
            .hmin = hmin,
            .hmax = hmax,
            .heights = heights,
            .areas = areas,
            .cons = cons,
        };
        built += 1;
        // 从紧凑高度场拷高度和区域类型
        var ly: i32 = 0;
        while (ly < lh) : (ly += 1) {
            var lx: i32 = 0;
            while (lx < lw) : (lx += 1) {
                const cx = border_size + lx;
                const cy = border_size + ly;
                const c = chf.cells[@intCast(cx + cy * w)];
                for (c.index..c.index + c.count) |j| {
                    const s = chf.spans[j];
                    if (src_reg[j] == 0xff) continue; // 没分到区域
                    const lid = regs[src_reg[j]].layer_id;
                    if (lid != cur_id) continue; // 不是这一层
                    layer.minx = @min(layer.minx, lx);
                    layer.maxx = @max(layer.maxx, lx);
                    layer.miny = @min(layer.miny, ly);
                    layer.maxy = @max(layer.maxy, ly);
                    const idx: usize = @intCast(lx + ly * lw);
                    heights[idx] = @truncate(@as(u32, @bitCast(@as(i32, s.y) - hmin)));
                    areas[idx] = chf.areas[j];
                    // 连接
                    var portal: u8 = 0;
                    var con: u8 = 0;
                    for (0..4) |d| {
                        const dir: u2 = @intCast(d);
                        if (hf_mod.getCon(s, dir) == hf_mod.not_connected) continue;
                        const ax = cx + hf_mod.dirOffsetX(dir);
                        const ay = cy + hf_mod.dirOffsetZ(dir);
                        const ai = chf.neighbor(cx, cy, s, dir);
                        const alid: u8 = if (src_reg[ai] != 0xff) regs[src_reg[ai]].layer_id else 0xff;
                        // 门口
                        if (chf.areas[ai] != hf_mod.null_area and lid != alid) {
                            portal |= @as(u8, 1) << dir;
                            // 门口两边的高度对齐
                            const as_y: i32 = chf.spans[ai].y;
                            if (as_y > hmin) heights[idx] = @max(heights[idx], @as(u8, @truncate(@as(u32, @bitCast(as_y - hmin)))));
                        }
                        // 同层里连着
                        if (chf.areas[ai] != hf_mod.null_area and lid == alid) {
                            const nx = ax - border_size;
                            const ny = ay - border_size;
                            if (nx >= 0 and ny >= 0 and nx < lw and ny < lh) con |= @as(u8, 1) << dir;
                        }
                    }
                    cons[idx] = (portal << 4) | con;
                }
            }
        }
        if (layer.minx > layer.maxx) {
            layer.minx = 0;
            layer.maxx = 0;
        }
        if (layer.miny > layer.maxy) {
            layer.miny = 0;
            layer.maxy = 0;
        }
    }
    lset.layers = layers;
    return lset;
}
