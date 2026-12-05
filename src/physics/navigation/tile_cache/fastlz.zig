//! FastLZ：很快的 LZ77 无损压缩（TileCache 压缩层数据用，上游 RecastDemo 的 FastLZCompressor）。
//! 两个级别：1 级距离不超过 8 KB，2 级多了远距离匹配和重复字节的快速路径；不到 64 KB 的输入用 1 级。
//! 移植自 recastnavigation 9f4ce64 RecastDemo/Contrib/fastlz/fastlz.c（FastLZ 0.1，Ariya Hidayat，MIT）。
//!
//! 和上游不同（自己定的）：解压时每个读写都查边界（上游的 FASTLZ_SAFE 只查了写和字面量的读，匹配长度 / 距离字节会读过头），
//! 坏数据返回 error.Corrupt（上游返回 0）。压缩结果和上游逐字节一样。
//!
//! Copyright (C) 2005-2007 Ariya Hidayat (ariya@kde.org)
//! Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
//! documentation files (the "Software"), to deal in the Software without restriction, including without limitation
//! the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
//! permit persons to whom the Software is furnished to do so, subject to the following conditions:
//! The above copyright notice and this permission notice shall be included in all copies or substantial portions of
//! the Software.
//! THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
//! WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
//! COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
//! OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
const std = @import("std");

const max_copy = 32;
const max_len = 264; // 256 + 8
const hash_log = 13;
const hash_size = 1 << hash_log;
const hash_mask = hash_size - 1;

pub const Error = error{Corrupt};

/// TileCache 用的压缩器（上游 RecastDemo 的 FastLZCompressor）
pub const Compressor = struct {
    pub fn maxCompressedSize(_: Compressor, n: usize) usize {
        return max_compressed_size(n);
    }
    pub fn compress(_: Compressor, src: []const u8, dst: []u8) usize {
        return compress_fn(src, dst);
    }
    pub fn decompress(_: Compressor, src: []const u8, dst: []u8) Error!usize {
        return decompress_fn(src, dst);
    }
};
// 结构体里同名的方法会遮住文件级的函数，用别名调
const max_compressed_size = maxCompressedSize;
const compress_fn = compress;
const decompress_fn = decompress;

/// 输出缓冲区至少要多大（上游：比输入大 5%，至少 66 字节）
pub fn maxCompressedSize(n: usize) usize {
    return @max(66, n + (n + 19) / 20);
}

/// 压缩；返回写了多少字节。out 至少 maxCompressedSize(input.len)
pub fn compress(input: []const u8, out: []u8) usize {
    return if (input.len < 65536) compressLevel(1, input, out) else compressLevel(2, input, out);
}

/// 解压；返回写了多少字节
pub fn decompress(input: []const u8, out: []u8) Error!usize {
    // 空输入压出来是空的（上游这里会读 input[0]）
    if (input.len == 0) return 0;
    return switch ((input[0] >> 5) + 1) {
        1 => decompressLevel(1, input, out),
        2 => decompressLevel(2, input, out),
        else => error.Corrupt,
    };
}

fn readU16(p: []const u8, i: usize) u32 {
    return @as(u32, p[i]) | (@as(u32, p[i + 1]) << 8);
}

fn hash(p: []const u8, i: usize) usize {
    var v = readU16(p, i);
    v ^= readU16(p, i + 1) ^ (v >> (16 - hash_log));
    return v & hash_mask;
}

fn compressLevel(comptime level: u2, input: []const u8, out: []u8) usize {
    // 1 级距离上限 8192；2 级近距离 8191、远距离再加 65535
    const max_distance: usize = if (level == 1) 8192 else 8191;
    const max_far_distance: usize = 65535 + max_distance - 1;
    const length = input.len;
    var op: usize = 0;
    if (length < 4) {
        if (length == 0) return 0;
        // 只有字面量
        out[0] = @intCast(length - 1);
        @memcpy(out[1..][0..length], input);
        return length + 1;
    }
    const ip_bound = length - 2;
    const ip_limit: isize = @as(isize, @intCast(length)) - 12;
    var htab: [hash_size]usize = @splat(0);

    // 先是字面量
    var copy: usize = 2;
    out[0] = max_copy - 1;
    out[1] = input[0];
    out[2] = input[1];
    op = 3;
    var ip: usize = 2;

    while (@as(isize, @intCast(ip)) < ip_limit) {
        var len: usize = 3;
        var anchor = ip;
        var ref: usize = undefined;
        var distance: usize = undefined;
        const matched: bool = blk: {
            // 重复字节
            if (level == 2 and input[ip] == input[ip - 1] and readU16(input, ip - 1) == readU16(input, ip + 1)) {
                distance = 1;
                ip += 3;
                ref = anchor - 1 + 3;
                break :blk true;
            }
            // 可能的匹配
            const hval = hash(input, ip);
            ref = htab[hval];
            distance = anchor - ref;
            htab[hval] = anchor;
            // 前 3 个字节对得上吗
            if (distance == 0 or distance >= (if (level == 1) max_distance else max_far_distance)) break :blk false;
            for (0..3) |_| {
                const eq = input[ref] == input[ip];
                ref += 1;
                ip += 1;
                if (!eq) break :blk false;
            }
            // 远距离至少要 5 字节
            if (level == 2 and distance >= max_distance) {
                for (0..2) |_| {
                    const eq = input[ip] == input[ref];
                    ip += 1;
                    ref += 1;
                    if (!eq) break :blk false;
                }
                len += 2;
            }
            break :blk true;
        };
        if (!matched) {
            out[op] = input[anchor];
            op += 1;
            anchor += 1;
            ip = anchor;
            copy += 1;
            if (copy == max_copy) {
                copy = 0;
                out[op] = max_copy - 1;
                op += 1;
            }
            continue;
        }

        // 最后一个对上的字节
        ip = anchor + len;
        // 距离减一存
        distance -= 1;
        if (distance == 0) {
            // 距离 0 是重复字节
            const x = input[ip - 1];
            while (ip < ip_bound) {
                const eq = input[ref] == x;
                ref += 1;
                if (!eq) break;
                ip += 1;
            }
        } else {
            // 外面查过 ip_limit，前 8 个不会越界
            const done = for (0..8) |_| {
                const eq = input[ref] == input[ip];
                ref += 1;
                ip += 1;
                if (!eq) break true;
            } else false;
            if (!done) {
                while (ip < ip_bound) {
                    const eq = input[ref] == input[ip];
                    ref += 1;
                    ip += 1;
                    if (!eq) break;
                }
            }
        }

        // 有字面量就补上长度，没有就退回去盖掉长度字节
        if (copy != 0) out[op - copy - 1] = @intCast(copy - 1) else op -= 1;
        copy = 0;

        // 长度减一存（1 表示 3 字节）
        ip -= 3;
        len = ip - anchor;

        if (level == 2) {
            if (distance < max_distance) {
                if (len < 7) {
                    out[op] = @intCast((len << 5) + (distance >> 8));
                    out[op + 1] = @truncate(distance);
                    op += 2;
                } else {
                    out[op] = @intCast((7 << 5) + (distance >> 8));
                    op += 1;
                    len -= 7;
                    while (len >= 255) : (len -= 255) {
                        out[op] = 255;
                        op += 1;
                    }
                    out[op] = @intCast(len);
                    out[op + 1] = @truncate(distance);
                    op += 2;
                }
            } else {
                // 远距离
                distance -= max_distance;
                if (len < 7) {
                    out[op] = @intCast((len << 5) + 31);
                    op += 1;
                } else {
                    out[op] = (7 << 5) + 31;
                    op += 1;
                    len -= 7;
                    while (len >= 255) : (len -= 255) {
                        out[op] = 255;
                        op += 1;
                    }
                    out[op] = @intCast(len);
                    op += 1;
                }
                out[op] = 255;
                out[op + 1] = @intCast(distance >> 8);
                out[op + 2] = @truncate(distance);
                op += 3;
            }
        } else {
            while (len > max_len - 2) {
                out[op] = @intCast((7 << 5) + (distance >> 8));
                out[op + 1] = max_len - 2 - 7 - 2;
                out[op + 2] = @truncate(distance);
                op += 3;
                len -= max_len - 2;
            }
            if (len < 7) {
                out[op] = @intCast((len << 5) + (distance >> 8));
                out[op + 1] = @truncate(distance);
                op += 2;
            } else {
                out[op] = @intCast((7 << 5) + (distance >> 8));
                out[op + 1] = @intCast(len - 7);
                out[op + 2] = @truncate(distance);
                op += 3;
            }
        }

        // 匹配末尾更新哈希
        htab[hash(input, ip)] = ip;
        ip += 1;
        htab[hash(input, ip)] = ip;
        ip += 1;
        // 先当作字面量
        out[op] = max_copy - 1;
        op += 1;
    }

    // 剩下的都是字面量
    while (ip <= ip_bound + 1) : (ip += 1) {
        out[op] = input[ip];
        op += 1;
        copy += 1;
        if (copy == max_copy) {
            copy = 0;
            out[op] = max_copy - 1;
            op += 1;
        }
    }
    if (copy != 0) out[op - copy - 1] = @intCast(copy - 1) else op -= 1;
    // 2 级的标记
    if (level == 2) out[0] |= 1 << 5;
    return op;
}

fn decompressLevel(comptime level: u2, input: []const u8, out: []u8) Error!usize {
    const max_distance: usize = 8191;
    var ip: usize = 0;
    var op: usize = 0;
    var ctrl: usize = input[0] & 31;
    ip = 1;
    while (true) {
        if (ctrl >= 32) {
            // 匹配：长度和距离
            var len = (ctrl >> 5) - 1;
            const ofs = (ctrl & 31) << 8;
            var back = ofs;
            if (len == 7 - 1) {
                if (level == 1) {
                    len += try byteAt(input, &ip);
                } else {
                    while (true) {
                        const code = try byteAt(input, &ip);
                        len += code;
                        if (code != 255) break;
                    }
                }
            }
            const code = try byteAt(input, &ip);
            back += code;
            // 2 级：16 位的远距离
            if (level == 2 and code == 255 and ofs == 31 << 8) {
                const hi = try byteAt(input, &ip);
                const lo = try byteAt(input, &ip);
                back = ((hi << 8) + lo) + max_distance;
            }
            // 从 op - back - 1 开始拷 len + 3 个字节（可以和正在写的重叠，逐字节往前拷）
            if (op + len + 3 > out.len) return error.Corrupt;
            if (back + 1 > op) return error.Corrupt;
            var ref = op - back - 1;
            for (0..len + 3) |_| {
                out[op] = out[ref];
                op += 1;
                ref += 1;
            }
        } else {
            // 字面量
            const n = ctrl + 1;
            if (op + n > out.len or ip + n > input.len) return error.Corrupt;
            @memcpy(out[op..][0..n], input[ip..][0..n]);
            op += n;
            ip += n;
        }
        if (ip >= input.len) break;
        ctrl = input[ip];
        ip += 1;
    }
    return op;
}

fn byteAt(input: []const u8, ip: *usize) Error!usize {
    if (ip.* >= input.len) return error.Corrupt;
    const b = input[ip.*];
    ip.* += 1;
    return b;
}

fn roundTrip(input: []const u8) !void {
    const gpa = std.testing.allocator;
    const comp = try gpa.alloc(u8, maxCompressedSize(input.len));
    defer gpa.free(comp);
    const n = compress(input, comp);
    const back = try gpa.alloc(u8, input.len);
    defer gpa.free(back);
    try std.testing.expectEqual(input.len, try decompress(comp[0..n], back));
    try std.testing.expectEqualSlices(u8, input, back);
}

test "FastLZ：短输入、重复字节、长匹配、随机数据和两个级别都能原样还原；坏数据报错" {
    const gpa = std.testing.allocator;
    try roundTrip("");
    try roundTrip("ab");
    try roundTrip("abcdefghijklmnop");
    const buf = try gpa.alloc(u8, 200_000);
    defer gpa.free(buf);
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    // 像层数据：大片重复夹着少量变化
    for (buf, 0..) |*b, i| b.* = if (r.uintLessThan(u32, 20) == 0) r.int(u8) else @truncate(i / 300);
    try roundTrip(buf[0..60_000]); // 1 级
    try roundTrip(buf); // 2 级（含远距离）
    r.bytes(buf[0..5000]);
    try roundTrip(buf[0..5000]);
    @memset(buf, 9);
    try roundTrip(buf[0..70_000]);
    try roundTrip(buf[0..1000]);
    var out: [64]u8 = undefined;
    try std.testing.expectError(error.Corrupt, decompress(&.{ 0xe0, 0x05 }, &out));
}
