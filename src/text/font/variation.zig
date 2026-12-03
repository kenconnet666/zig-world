//! 可变字体：fvar（轴）、avar（轴坐标的分段映射）、gvar（每个字形的元组变体：点的增量）。
//! 按 OpenType 规范 fvar / avar / gvar 一章和"OpenType Font Variations Overview"写，对照 read-fonts
//! tables/variations.rs（scalar_for）和 tables/gvar/deltas.rs（没被引用的点的增量按 IUP 的方式插值，源自 FreeType ttgxvar.c）。
//!
//! 坐标一律用归一化的 F2Dot14（-1～1，默认值是 0）；`Fvar.normalize` 把用户坐标（wght 400 这种）换成归一化坐标并过 avar。
const std = @import("std");
const sfnt = @import("sfnt.zig");
const read = sfnt.read;
const Error = sfnt.Error;

/// 最多支持的轴数（Segoe UI Variable 是 wght + opsz；超过的字体按不可变处理）
pub const max_axes = 16;

pub const Axis = struct {
    tag: sfnt.Tag,
    min: f32,
    default: f32,
    max: f32,
};

/// 归一化坐标（每个轴一个 F2Dot14）
pub const Coords = struct {
    values: [max_axes]i16 = @splat(0),
    len: u8 = 0,

    pub fn slice(c: *const Coords) []const i16 {
        return c.values[0..c.len];
    }

    /// 全是默认值（不用套变体）
    pub fn isDefault(c: *const Coords) bool {
        for (c.slice()) |v| if (v != 0) return false;
        return true;
    }
};

fn fixed(v: i32) f32 {
    return @as(f32, @floatFromInt(v)) / 65536.0;
}

pub const Fvar = struct {
    fvar: []const u8,
    avar: ?[]const u8,
    axes_offset: u16,
    axis_count: u16,
    axis_size: u16,

    /// 不是可变字体返回 null
    pub fn init(f: *const sfnt.Font) Error!?Fvar {
        const t = (try f.table(sfnt.tag("fvar"))) orelse return null;
        const count = try read(u16, t, 8);
        if (count == 0 or count > max_axes) return null;
        const v: Fvar = .{ .fvar = t, .avar = try f.table(sfnt.tag("avar")), .axes_offset = try read(u16, t, 4), .axis_count = count, .axis_size = try read(u16, t, 10) };
        _ = try sfnt.slice(t, v.axes_offset, @as(usize, count) * v.axis_size);
        return v;
    }

    pub fn axis(v: *const Fvar, i: usize) Axis {
        const o = v.axes_offset + i * v.axis_size;
        return .{
            .tag = std.mem.readInt(u32, v.fvar[o..][0..4], .big),
            .min = fixed(std.mem.readInt(i32, v.fvar[o + 4 ..][0..4], .big)),
            .default = fixed(std.mem.readInt(i32, v.fvar[o + 8 ..][0..4], .big)),
            .max = fixed(std.mem.readInt(i32, v.fvar[o + 12 ..][0..4], .big)),
        };
    }

    pub fn findAxis(v: *const Fvar, t: sfnt.Tag) ?usize {
        for (0..v.axis_count) |i| if (v.axis(i).tag == t) return i;
        return null;
    }

    /// 用户坐标（按轴的 tag 给，没给的取默认）→ 归一化坐标（同 HarfBuzz 的 hb_ot_var_normalize_variations：
    /// 先按轴范围归一化成 16.16 定点、过 avar（1.0 的分段映射和 2.0 的增量），最后四舍五入成 F2Dot14）
    pub fn normalize(v: *const Fvar, settings: []const struct { sfnt.Tag, f32 }) Coords {
        var c16: [max_axes]i32 = @splat(0);
        const n: usize = v.axis_count;
        // 同 hb_font_set_variations：一个设置作用在所有同标签的轴上，后面的覆盖前面的
        for (0..n) |i| {
            const a = v.axis(i);
            var value: ?f32 = null;
            for (settings) |s| if (s[0] == a.tag) {
                value = s[1];
            };
            if (value) |val| c16[i] = @intFromFloat(sfnt.roundHalfUp(normalizeAxis(a, val) * 65536.0));
        }
        if (v.avar) |avar| applyAvar(avar, c16[0..n]);
        var c: Coords = .{ .len = @intCast(n) };
        for (0..n) |i| c.values[i] = @intCast(std.math.clamp((c16[i] + 2) >> 2, std.math.minInt(i16), std.math.maxInt(i16)));
        return c;
    }
};

/// 同 HarfBuzz 的 normalize_axis_value：范围先保证 min ≤ default ≤ max，等于默认值就是 0
fn normalizeAxis(a: Axis, value_in: f32) f32 {
    const lo = @min(a.default, a.min);
    const hi = @max(a.default, a.max);
    const value = std.math.clamp(value_in, lo, hi);
    if (value == a.default) return 0;
    if (value < a.default) return (value - a.default) / (a.default - lo);
    return (value - a.default) / (hi - a.default);
}

// ---- 不报错的读数（avar 2、ItemVariationStore 用：越界读出 0）----

fn rd16(d: []const u8, o: usize) u16 {
    if (o + 2 > d.len) return 0;
    return std.mem.readInt(u16, d[o..][0..2], .big);
}

fn rdi16(d: []const u8, o: usize) i16 {
    return @bitCast(rd16(d, o));
}

fn rd32(d: []const u8, o: usize) u32 {
    if (o + 4 > d.len) return 0;
    return std.mem.readInt(u32, d[o..][0..4], .big);
}

fn rd8(d: []const u8, o: usize) u8 {
    return if (o < d.len) d[o] else 0;
}

fn sub32(d: []const u8, at: usize) []const u8 {
    const off = rd32(d, at);
    if (off == 0 or off >= d.len) return &.{};
    return d[off..];
}

/// avar：每个轴一组 (from, to) 分段映射（1.0），2.0 在后面再加按 ItemVariationStore 算的增量；坐标是 16.16
fn applyAvar(t: []const u8, c: []i32) void {
    const major = rd16(t, 0);
    if (major != 1 and major != 2) return;
    const count: usize = rd16(t, 6);
    var off: usize = 8;
    for (0..count) |i| {
        const pairs: usize = rd16(t, off);
        if (i < c.len) {
            const mapped = mapSegment(t[@min(off + 2, t.len)..], pairs, @as(f32, @floatFromInt(c[i])) / 65536.0);
            c[i] = @intFromFloat(sfnt.roundHalfUp(mapped * 65536.0));
        }
        off += 2 + pairs * 4;
    }
    if (major < 2) return;
    // avar 2：轴到变体索引的映射和增量存储（偏移从表头算）
    const map = sub32(t, off);
    const store: VarStore = .{ .data = sub32(t, off + 4) };
    var c214: [max_axes]i16 = undefined;
    for (c, 0..) |v, i| c214[i] = @intFromFloat(sfnt.roundHalfUp(@as(f32, @floatFromInt(v)) / 4.0));
    var out: [max_axes]i32 = undefined;
    for (c, 0..) |v, i| {
        const delta = store.delta(deltaSetIndex(map, @intCast(i)), c214[0..c.len]);
        const d = std.math.clamp(delta * 4, -@as(f32, 1 << 17), @as(f32, 1 << 17));
        out[i] = std.math.clamp(v + @as(i32, @intFromFloat(sfnt.roundHalfUp(d))), -(1 << 16), 1 << 16);
    }
    @memcpy(c, out[0..c.len]);
}

/// 分段映射（同 HarfBuzz 的 SegmentMaps::map_float，含它对不规范数据的容错：两头重复的 ±1 去掉、多个相同 from 取靠近 0 的、段外平移）
fn mapSegment(m: []const u8, len: usize, value: f32) f32 {
    const from = struct {
        fn f(d: []const u8, k: usize) f32 {
            return @as(f32, @floatFromInt(rdi16(d, k * 4))) / 16384.0;
        }
    }.f;
    const to = struct {
        fn f(d: []const u8, k: usize) f32 {
            return @as(f32, @floatFromInt(rdi16(d, k * 4 + 2))) / 16384.0;
        }
    }.f;
    if (len == 0) return value;
    if (len == 1) return value - from(m, 0) + to(m, 0);
    var start: usize = 0;
    var end: usize = len;
    if (from(m, 0) == -1 and to(m, 0) == -1 and from(m, 1) == -1) start += 1;
    if (from(m, end - 1) == 1 and to(m, end - 1) == 1 and from(m, end - 2) == 1) end -= 1;
    // 先找相等的
    var i = start;
    while (i < end and value != from(m, i)) i += 1;
    if (i < end) {
        var j = i;
        while (j + 1 < end and value == from(m, j + 1)) j += 1;
        if (i == j) return to(m, i);
        if (i + 2 == j) return to(m, i + 1);
        if (value < 0) return to(m, j);
        if (value > 0) return to(m, i);
        return if (@abs(to(m, i)) < @abs(to(m, j))) to(m, i) else to(m, j);
    }
    i = start;
    while (i < end and !(value < from(m, i))) i += 1;
    if (i == start) return value - from(m, start) + to(m, start);
    if (i == end) return value - from(m, end - 1) + to(m, end - 1);
    const denom = from(m, i) - from(m, i - 1);
    return to(m, i - 1) + ((to(m, i) - to(m, i - 1)) * (value - from(m, i - 1))) / denom;
}

/// DeltaSetIndexMap：序号（字形号、轴号……）→ 变体索引 outer << 16 | inner；表是空的就是恒等映射，超出范围用最后一项（同 HarfBuzz）
pub fn deltaSetIndex(map: []const u8, index: u32) u32 {
    if (map.len == 0) return index;
    const format = rd8(map, 0);
    const entry_format = rd8(map, 1);
    const count: u32 = if (format == 0) rd16(map, 2) else rd32(map, 2);
    if (count == 0) return 0;
    const data_at: usize = if (format == 0) 4 else 6;
    const width: usize = ((entry_format >> 4) & 3) + 1;
    const inner_bits: u5 = @intCast((entry_format & 0xF) + 1);
    const i = @min(index, count - 1);
    var v: u32 = 0;
    for (0..width) |k| v = (v << 8) | rd8(map, data_at + @as(usize, i) * width + k);
    return ((v >> inner_bits) << 16) | (v & ((@as(u32, 1) << inner_bits) - 1));
}

/// ItemVariationStore（GDEF 的设备表变体索引、HVAR、avar 2 等共用的增量存储）。索引是 outer << 16 | inner，
/// 增量是各区域增量乘以区域在当前坐标下的比例之和（字体单位，带小数）。同 HarfBuzz 的 ItemVariationStore::get_delta
pub const VarStore = struct {
    data: []const u8 = &.{},

    pub fn delta(s: VarStore, index: u32, coords: []const i16) f32 {
        if (s.data.len == 0 or coords.len == 0) return 0;
        const outer = index >> 16;
        const inner = index & 0xFFFF;
        if (outer >= rd16(s.data, 6)) return 0;
        const regions = sub32(s.data, 2);
        const axis_count = rd16(regions, 0);
        const region_count = rd16(regions, 2);
        const item = sub32(s.data, 8 + @as(usize, outer) * 4);
        if (inner >= rd16(item, 0)) return 0;
        const word_field = rd16(item, 2);
        const long_words = word_field & 0x8000 != 0;
        const word_count: usize = word_field & 0x7FFF;
        const region_index_count: usize = rd16(item, 4);
        const word_size: usize = if (long_words) 4 else 2;
        const small_size: usize = if (long_words) 2 else 1;
        const row_size = word_count * word_size + (region_index_count -| word_count) * small_size;
        var at = 6 + region_index_count * 2 + @as(usize, inner) * row_size;
        var sum: f32 = 0;
        for (0..region_index_count) |i| {
            const region = rd16(item, 6 + i * 2);
            const d: i32 = if (i < word_count)
                (if (long_words) @as(i32, @bitCast(rd32(item, at))) else rdi16(item, at))
            else if (long_words) rdi16(item, at) else @as(i8, @bitCast(rd8(item, at)));
            at += if (i < word_count) word_size else small_size;
            if (d == 0 or region >= region_count) continue;
            sum += @as(f32, @floatFromInt(d)) * regionScalar(regions, region, axis_count, coords);
        }
        return sum;
    }

    fn regionScalar(regions: []const u8, region: u16, axis_count: u16, coords: []const i16) f32 {
        var v: f32 = 1;
        for (0..axis_count) |a| {
            const r = 4 + (@as(usize, region) * axis_count + a) * 6;
            const start: i32 = rdi16(regions, r);
            const peak: i32 = rdi16(regions, r + 2);
            const end: i32 = rdi16(regions, r + 4);
            const coord: i32 = if (a < coords.len) coords[a] else 0;
            if (start > peak or peak > end) continue;
            if (start < 0 and end > 0 and peak != 0) continue;
            if (peak == 0 or coord == peak) continue;
            if (coord <= start or end <= coord) return 0;
            v *= if (coord < peak)
                @as(f32, @floatFromInt(coord - start)) / @as(f32, @floatFromInt(peak - start))
            else
                @as(f32, @floatFromInt(end - coord)) / @as(f32, @floatFromInt(end - peak));
        }
        return v;
    }
};

/// 一个元组在这组坐标下的权重（0 表示不起作用）
fn scalarFor(peak: []const i16, intermediate: ?[2][]const i16, coords: []const i16) f32 {
    var scalar: f32 = 1;
    for (peak, 0..) |p, i| {
        if (p == 0) continue;
        const c: i32 = if (i < coords.len) coords[i] else 0;
        if (c == 0) return 0;
        if (p == c) continue;
        if (intermediate) |im| {
            const start: i32 = im[0][i];
            const end: i32 = im[1][i];
            // 不包住自己的峰、或者跨过默认值的区间无效，按 1 算（和规范、read-fonts 一致）
            if (start > p or p > end or (start < 0 and end > 0)) continue;
            if (c < start or c > end) return 0;
            if (c < p) scalar *= @as(f32, @floatFromInt(c - start)) / @as(f32, @floatFromInt(p - start)) else scalar *= @as(f32, @floatFromInt(end - c)) / @as(f32, @floatFromInt(end - p));
        } else {
            // 没给区间：从 0 到峰
            if (c < @min(0, p) or c > @max(0, p)) return 0;
            scalar *= @as(f32, @floatFromInt(c)) / @as(f32, @floatFromInt(p));
        }
    }
    return scalar;
}

pub const Point = struct { x: f32, y: f32 };

pub const Gvar = struct {
    t: []const u8,
    axis_count: u16,
    shared_count: u16,
    shared_offset: u32,
    glyph_count: u16,
    long_offsets: bool,
    data_offset: u32,

    pub fn init(f: *const sfnt.Font) Error!?Gvar {
        const t = (try f.table(sfnt.tag("gvar"))) orelse return null;
        return .{
            .t = t,
            .axis_count = try read(u16, t, 4),
            .shared_count = try read(u16, t, 6),
            .shared_offset = try read(u32, t, 8),
            .glyph_count = try read(u16, t, 12),
            .long_offsets = (try read(u16, t, 14)) & 1 != 0,
            .data_offset = try read(u32, t, 16),
        };
    }

    fn glyphData(g: *const Gvar, id: u16) Error![]const u8 {
        if (id >= g.glyph_count) return &.{};
        const start: usize, const end: usize = if (g.long_offsets)
            .{ try read(u32, g.t, 20 + @as(usize, id) * 4), try read(u32, g.t, 24 + @as(usize, id) * 4) }
        else
            .{ @as(usize, try read(u16, g.t, 20 + @as(usize, id) * 2)) * 2, @as(usize, try read(u16, g.t, 22 + @as(usize, id) * 2)) * 2 };
        if (end <= start) return &.{};
        return sfnt.slice(g.t, g.data_offset + start, end - start);
    }

    /// 给字形的点（含最后 4 个幻影点）加上变体增量。`orig` 是原始点（插值用），`contour_ends` 是轮廓的结束点号
    /// （复合字形传空：点是部件的偏移，不插值）。`scratch` 至少要有 3 × 点数 的容量
    pub fn apply(g: *const Gvar, id: u16, coords: []const i16, orig: []const Point, out: []Point, contour_ends: []const u16, scratch: []Point) Error!void {
        const d = try g.glyphData(id);
        if (d.len == 0) return;
        const n = orig.len;
        std.debug.assert(out.len == n and scratch.len >= 2 * n);
        const header = try read(u16, d, 0);
        const tuple_count = header & 0x0FFF;
        var serialized: usize = try read(u16, d, 2);
        var shared_points: ?[]const u8 = null;
        if (header & 0x8000 != 0) {
            const start = serialized;
            serialized = try skipPoints(d, serialized);
            shared_points = d[start..serialized];
        }
        const deltas = scratch[0..n];
        const moved = scratch[n .. 2 * n];
        var hdr: usize = 4;
        for (0..tuple_count) |_| {
            const size = try read(u16, d, hdr);
            const index = try read(u16, d, hdr + 2);
            hdr += 4;
            const ac: usize = g.axis_count;
            var peak_buf: [max_axes]i16 = undefined;
            var start_buf: [max_axes]i16 = undefined;
            var end_buf: [max_axes]i16 = undefined;
            if (ac > max_axes) return error.Unsupported;
            if (index & 0x8000 != 0) {
                for (0..ac) |i| peak_buf[i] = try read(i16, d, hdr + i * 2);
                hdr += ac * 2;
            } else {
                const k = index & 0x0FFF;
                if (k >= g.shared_count) return error.Malformed;
                for (0..ac) |i| peak_buf[i] = try read(i16, g.t, g.shared_offset + (@as(usize, k) * ac + i) * 2);
            }
            var intermediate: ?[2][]const i16 = null;
            if (index & 0x4000 != 0) {
                for (0..ac) |i| start_buf[i] = try read(i16, d, hdr + i * 2);
                for (0..ac) |i| end_buf[i] = try read(i16, d, hdr + (ac + i) * 2);
                hdr += ac * 4;
                intermediate = .{ start_buf[0..ac], end_buf[0..ac] };
            }
            const tuple_data = try sfnt.slice(d, serialized, size);
            serialized += size;
            const scalar = scalarFor(peak_buf[0..ac], intermediate, coords);
            if (scalar == 0) continue;
            // 点号：私有的在本元组数据开头，否则用共享的
            var pos: usize = 0;
            var points_src: []const u8 = undefined;
            var points_pos: usize = 0;
            if (index & 0x2000 != 0) {
                points_src = tuple_data;
                pos = try skipPoints(tuple_data, 0);
            } else if (shared_points) |sp| {
                points_src = sp;
            } else {
                points_src = &.{0}; // 没有共享点号：等于"所有点"
            }
            const count = try pointCount(points_src, &points_pos);
            const all = count == 0;
            const refs: usize = if (all) n else count;
            // 先把这个元组引用到的点的增量写进 deltas（没引用的标成 NaN）
            for (deltas) |*p| p.* = .{ .x = std.math.nan(f32), .y = std.math.nan(f32) };
            var it: PointIter = .{ .src = points_src, .pos = points_pos, .remaining = count };
            var xs: DeltaIter = .{ .src = tuple_data, .pos = pos };
            var ys: DeltaIter = .{ .src = tuple_data, .pos = try skipDeltas(tuple_data, pos, refs) };
            for (0..refs) |r| {
                const p: usize = if (all) r else (try it.next()) orelse return error.Malformed;
                const dx = try xs.next();
                const dy = try ys.next();
                if (p < n) deltas[p] = .{ .x = @floatFromInt(dx), .y = @floatFromInt(dy) };
            }
            // 没引用的点：轮廓里按 IUP 插值（幻影点、复合字形的部件不插值，增量是 0）
            if (!all and contour_ends.len > 0) {
                for (orig, deltas, moved) |o, dl, *m| m.* = if (std.math.isNan(dl.x)) o else .{ .x = o.x + dl.x, .y = o.y + dl.y };
                var start: usize = 0;
                for (contour_ends) |e| {
                    const end: usize = e;
                    if (end < start or end >= n) break;
                    interpolateUntouched(orig[start .. end + 1], deltas[start .. end + 1], moved[start .. end + 1]);
                    start = end + 1;
                }
                for (orig, deltas, moved) |o, *dl, m| {
                    if (std.math.isNan(dl.x)) dl.* = .{ .x = m.x - o.x, .y = m.y - o.y };
                }
            }
            for (out, deltas) |*o, dl| if (!std.math.isNan(dl.x)) {
                o.x += dl.x * scalar;
                o.y += dl.y * scalar;
            };
        }
    }
};

/// 打包的点号：个数（1 或 2 字节）+ 若干段（控制字节：0x80 是 16 位，低 7 位是段长 - 1），值是逐个累加的差
fn pointCount(src: []const u8, pos: *usize) Error!usize {
    const b0 = (try sfnt.slice(src, pos.*, 1))[0];
    pos.* += 1;
    if (b0 & 0x80 == 0) return b0;
    const b1 = (try sfnt.slice(src, pos.*, 1))[0];
    pos.* += 1;
    return (@as(usize, b0 & 0x7F) << 8) | b1;
}

fn skipPoints(src: []const u8, start: usize) Error!usize {
    var pos = start;
    var remaining = try pointCount(src, &pos);
    while (remaining > 0) {
        const ctrl = (try sfnt.slice(src, pos, 1))[0];
        pos += 1;
        const run: usize = @min(@as(usize, ctrl & 0x7F) + 1, remaining);
        pos += run * @as(usize, if (ctrl & 0x80 != 0) 2 else 1);
        remaining -= run;
    }
    if (pos > src.len) return error.Malformed;
    return pos;
}

const PointIter = struct {
    src: []const u8,
    pos: usize,
    remaining: usize,
    run_left: usize = 0,
    words: bool = false,
    value: usize = 0,

    fn next(it: *PointIter) Error!?usize {
        if (it.remaining == 0) return null;
        if (it.run_left == 0) {
            const ctrl = (try sfnt.slice(it.src, it.pos, 1))[0];
            it.pos += 1;
            it.run_left = @as(usize, ctrl & 0x7F) + 1;
            it.words = ctrl & 0x80 != 0;
        }
        const d: usize = if (it.words) try read(u16, it.src, it.pos) else (try sfnt.slice(it.src, it.pos, 1))[0];
        it.pos += if (it.words) 2 else 1;
        it.value += d;
        it.run_left -= 1;
        it.remaining -= 1;
        return it.value;
    }
};

/// 打包的增量：控制字节（高两位 00 是 8 位、01 是 16 位、10 全是 0、11 是 32 位，低 6 位是段长 - 1），一次取一个值
const DeltaIter = struct {
    src: []const u8,
    pos: usize,
    left: u8 = 0,
    kind: u2 = 0,

    fn next(it: *DeltaIter) Error!i32 {
        if (it.left == 0) {
            const ctrl = (try sfnt.slice(it.src, it.pos, 1))[0];
            it.pos += 1;
            it.left = (ctrl & 0x3F) + 1;
            it.kind = @intCast(ctrl >> 6);
        }
        it.left -= 1;
        switch (it.kind) {
            0 => {
                it.pos += 1;
                return try read(i8, it.src, it.pos - 1);
            },
            1 => {
                it.pos += 2;
                return try read(i16, it.src, it.pos - 2);
            },
            2 => return 0,
            3 => {
                it.pos += 4;
                return try read(i32, it.src, it.pos - 4);
            },
        }
    }
};

/// 跳过 count 个打包的增量（找 y 增量的起点）
fn skipDeltas(src: []const u8, start: usize, count: usize) Error!usize {
    var pos = start;
    var left = count;
    while (left > 0) {
        const ctrl = (try sfnt.slice(src, pos, 1))[0];
        pos += 1;
        const run: usize = @as(usize, ctrl & 0x3F) + 1;
        const size: usize = switch (ctrl >> 6) {
            0 => 1,
            1 => 2,
            2 => 0,
            else => 4,
        };
        pos += run * size;
        left -|= run;
    }
    if (pos > src.len) return error.Malformed;
    return pos;
}

/// 一个轮廓里没被引用的点的位置：在两个引用点之间按坐标插值，只有一个引用点就整体平移（规范的"Inferred deltas"）
fn interpolateUntouched(orig: []const Point, deltas: []const Point, moved: []Point) void {
    var first: ?usize = null;
    var last: usize = 0;
    for (deltas, 0..) |d, i| {
        if (std.math.isNan(d.x)) continue;
        if (first) |_| interpolate(orig, moved, last + 1, i, last, i) else first = i;
        last = i;
    }
    const f = first orelse return;
    if (last == f) {
        const dx = moved[f].x - orig[f].x;
        const dy = moved[f].y - orig[f].y;
        for (moved, orig, 0..) |*m, o, i| if (i != f) {
            m.* = .{ .x = o.x + dx, .y = o.y + dy };
        };
        return;
    }
    interpolate(orig, moved, last + 1, orig.len, last, f);
    interpolate(orig, moved, 0, f, last, f);
}

fn interpolate(orig: []const Point, moved: []Point, from: usize, to: usize, ref1: usize, ref2: usize) void {
    if (from >= to) return;
    inline for (.{ "x", "y" }) |c| {
        const swap = @field(orig[ref1], c) > @field(orig[ref2], c);
        const lo = if (swap) ref2 else ref1;
        const hi = if (swap) ref1 else ref2;
        const in1 = @field(orig[lo], c);
        const in2 = @field(orig[hi], c);
        const out1 = @field(moved[lo], c);
        const out2 = @field(moved[hi], c);
        if (in1 != in2 or out1 == out2) {
            const scale = if (in1 != in2) (out2 - out1) / (in2 - in1) else 0;
            const d1 = out1 - in1;
            const d2 = out2 - in2;
            for (orig[from..to], moved[from..to]) |o, *m| {
                const v = @field(o, c);
                @field(m, c) = if (v <= in1) v + d1 else if (v >= in2) v + d2 else out1 + (v - in1) * scale;
            }
        }
    }
}

test "可变字体：标量（峰、区间、默认值）" {
    const t = std.testing;
    try t.expectEqual(1, scalarFor(&.{16384}, null, &.{16384}));
    try t.expectEqual(0.5, scalarFor(&.{16384}, null, &.{8192}));
    try t.expectEqual(0, scalarFor(&.{16384}, null, &.{-8192}));
    try t.expectEqual(0, scalarFor(&.{16384}, null, &.{0}));
    // 峰为 0 的轴不管
    try t.expectEqual(1, scalarFor(&.{ 0, 16384 }, null, &.{ 5000, 16384 }));
    // 区间 [0.5, 1]，峰 0.75：在 0.625 处是一半
    try t.expectEqual(0.5, scalarFor(&.{12288}, .{ &.{8192}, &.{16384} }, &.{10240}));
}

test "可变字体：没被引用的点按两侧插值、只有一个引用点整体平移（规范的例子）" {
    const t = std.testing;
    const nan = std.math.nan(f32);
    const orig = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 50, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 150, .y = 0 } };
    var moved = [_]Point{ .{ .x = 10, .y = 0 }, orig[1], .{ .x = 120, .y = 0 }, orig[3] };
    const deltas = [_]Point{ .{ .x = 10, .y = 0 }, .{ .x = nan, .y = nan }, .{ .x = 20, .y = 0 }, .{ .x = nan, .y = nan } };
    interpolateUntouched(&orig, &deltas, &moved);
    try t.expectEqual(65, moved[1].x); // 两个引用点之间线性插值
    try t.expectEqual(170, moved[3].x); // 在外侧取更近那个的增量
    var shifted = [_]Point{ orig[0], orig[1], .{ .x = 107, .y = 3 }, orig[3] };
    const one = [_]Point{ .{ .x = nan, .y = nan }, .{ .x = nan, .y = nan }, .{ .x = 7, .y = 3 }, .{ .x = nan, .y = nan } };
    interpolateUntouched(&orig, &one, &shifted);
    try t.expectEqual(Point{ .x = 157, .y = 3 }, shifted[3]);
}

test "可变字体：Segoe UI Variable 的轴、归一化坐标" {
    const t = std.testing;
    const bytes = try sfnt.loadSystemFontForTest("SegUIVar.ttf");
    defer t.allocator.free(bytes);
    const f = try sfnt.Font.init(bytes, 0);
    const v = (try Fvar.init(&f)).?;
    const w = v.findAxis(sfnt.tag("wght")).?;
    const wa = v.axis(w);
    try t.expectEqual(400, wa.default);
    try t.expect(wa.min <= 300 and wa.max >= 700);
    const c = v.normalize(&.{.{ sfnt.tag("wght"), wa.max }});
    try t.expectEqual(16384, c.values[w]);
    const d = v.normalize(&.{});
    try t.expect(d.isDefault());
    try t.expect((try Gvar.init(&f)) != null);
    // 不是可变字体
    const segoe = try sfnt.loadSystemFontForTest("segoeui.ttf");
    defer t.allocator.free(segoe);
    const sf = try sfnt.Font.init(segoe, 0);
    try t.expectEqual(null, try Fvar.init(&sf));
}
