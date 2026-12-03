//! trak 表：按字号给每个字素簇的前进加一个字距调整值（对照 HarfBuzz 的 hb-aat-layout-trak-table.hh）。
//! 表里每条轨迹（track 值，0 是普通）给出若干字号下的调整值；取 track 0，按当前字号（没设时 CoreText 的默认 12 磅）线性插值。
const std = @import("std");
const common = @import("common.zig");
const u16At = common.u16At;
const u32At = common.u32At;
const i16At = common.i16At;
const Buffer = @import("../shape/buffer.zig").Buffer;
const Font = @import("../shape/font.zig").Font;

/// CoreText 不给字号时用的默认值
const default_ptem = 12.0;

pub fn hasData(t: []const u8) bool {
    return u32At(t, 0) != 0;
}

fn fixed(t: []const u8, o: usize) f32 {
    return @as(f32, @floatFromInt(@as(i32, @bitCast(u32At(t, o))))) / 65536.0;
}

/// 一条轨迹在 ptem 处的值（字号表 sizes 有 n 项，值数组在表头 values 处）
fn trackValue(t: []const u8, sizes: usize, n: usize, values: usize, ptem: f32) f32 {
    const v = struct {
        fn f(tt: []const u8, at: usize, i: usize) f32 {
            return @floatFromInt(i16At(tt, at + i * 2));
        }
    }.f;
    if (n == 0) return 0;
    if (n == 1) return v(t, values, 0);
    var i: usize = 0;
    while (i < n and fixed(t, sizes + i * 4) < ptem) i += 1;
    if (i == 0) return v(t, values, 0);
    if (i == n) return v(t, values, n - 1);
    if (fixed(t, sizes + i * 4) == ptem) return v(t, values, i);
    // 在 i - 1 和 i 之间插值（字号表倒序是字体的错，交换）
    var s0 = fixed(t, sizes + (i - 1) * 4);
    var s1 = fixed(t, sizes + i * 4);
    var v0 = v(t, values, i - 1);
    var v1 = v(t, values, i);
    if (s1 < s0) {
        std.mem.swap(f32, &s0, &s1);
        std.mem.swap(f32, &v0, &v1);
    }
    if (ptem < s0) return v0;
    if (ptem > s1) return v1;
    if (s0 == s1) return (v0 + v1) * 0.5;
    return v0 + (ptem - s0) / (s1 - s0) * (v1 - v0);
}

/// TrackData 在 ptem、轨迹 track 处的值（按轨迹值插值）
fn tracking(t: []const u8, data_off: usize, ptem: f32, track: f32) f32 {
    if (data_off == 0) return 0;
    const count: usize = u16At(t, data_off);
    const n: usize = u16At(t, data_off + 2);
    const sizes: usize = u32At(t, data_off + 4);
    const entries = data_off + 8;
    const entry = struct {
        fn value(tt: []const u8, at: usize, i: usize) f32 {
            return fixed(tt, at + i * 8);
        }
        fn values(tt: []const u8, at: usize, i: usize) usize {
            return u16At(tt, at + i * 8 + 6);
        }
    };
    if (count == 0) return 0;
    if (count == 1) return trackValue(t, sizes, n, entry.values(t, entries, 0), ptem);
    var i: usize = 0;
    var j: usize = count - 1;
    while (i + 1 < count and entry.value(t, entries, i + 1) <= track) i += 1;
    while (j > 0 and entry.value(t, entries, j - 1) >= track) j -= 1;
    const a = trackValue(t, sizes, n, entry.values(t, entries, i), ptem);
    if (i == j) return a;
    const b = trackValue(t, sizes, n, entry.values(t, entries, j), ptem);
    const t0 = entry.value(t, entries, i);
    const t1 = entry.value(t, entries, j);
    if (t0 == t1) return (a + b) * 0.5;
    return a + (track - t0) / (t1 - t0) * (b - a);
}

/// 给每个字素簇的第一个字形加前进（横排加 x，竖排从 y 减）
pub fn apply(t: []const u8, font: *const Font, buf: *Buffer) void {
    const ptem: f32 = if (font.ptem > 0) font.ptem else default_ptem;
    const horizontal = buf.direction.horizontal();
    const value = tracking(t, u16At(t, if (horizontal) 6 else 8), ptem, 0);
    const add = if (horizontal) font.scalefX(value) else font.scalefY(value);
    const info = buf.infos();
    const pos = buf.positions();
    for (info, pos, 0..) |i, *p, k| {
        if (k > 0 and i.isContinuation()) continue;
        if (horizontal) p.x_advance +|= add else p.y_advance -|= add;
    }
}
