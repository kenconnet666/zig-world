//! 修补 Zig 0.17 LLVM 后端写出的 PDB，让 LLDB 认得函数（移植自 my-agent-tools 的 src/debug/zig_pdb.rs）。
//!
//! 毛病：Zig 把函数调试类型里的 void 返回值写成大小 0 的 DIBasicType，而 LLVM 约定写 null（zig-0.17.1
//! src/codegen/llvm.zig 的 `getDebugType(pt, .void)`）。生成 CodeView 时它降成 T_NOTYPE（0），于是所有返回 void 的函数的
//! LF_PROCEDURE / LF_MFUNCTION 返回类型都是 0，LLDB 的 PDB 读取器因此建不出函数：调用栈里函数名退成最近的导出符号，
//! 参数、局部变量一个都看不到。做法：在 TPI 流里把这些记录的返回类型改成 T_VOID（3），原地改 4 字节，可以反复做；
//! TPI 的哈希流不动（LLDB 默认的读取器不校验它）。
const std = @import("std");

const magic = "Microsoft C/C++ MSF 7.00\r\n\x1aDS\x00\x00\x00";
const tpi_stream = 2;
const lf_procedure: u16 = 0x1008;
const lf_mfunction: u16 = 0x1009;
const t_notype: u32 = 0;
const t_void: u32 = 3;

pub const Error = error{ NotPdb, BadBlockSize, Truncated, NoStream, BadRecord, OutOfMemory };

/// MSF 里一个流：由若干块拼成，按流内偏移读写（一个整数可能跨块）
const Stream = struct {
    blocks: []const u32,
    block_size: usize,

    fn pos(s: Stream, off: usize) Error!usize {
        if (off / s.block_size >= s.blocks.len) return error.Truncated;
        return @as(usize, s.blocks[off / s.block_size]) * s.block_size + off % s.block_size;
    }
    fn byte(s: Stream, data: []const u8, off: usize) Error!u8 {
        const p = try s.pos(off);
        if (p >= data.len) return error.Truncated;
        return data[p];
    }
    fn int(s: Stream, comptime T: type, data: []const u8, off: usize) Error!T {
        var out: T = 0;
        for (0..@sizeOf(T)) |i| out |= @as(T, try s.byte(data, off + i)) << @intCast(8 * i);
        return out;
    }
    fn writeU32(s: Stream, data: []u8, off: usize, v: u32) Error!void {
        for (0..4) |i| {
            const p = try s.pos(off + i);
            if (p >= data.len) return error.Truncated;
            data[p] = @truncate(v >> @intCast(8 * i));
        }
    }
};

fn le32(data: []const u8, at: usize) Error!u32 {
    if (at + 4 > data.len) return error.Truncated;
    return std.mem.readInt(u32, data[at..][0..4], .little);
}

/// 第 index 个流的块表（目录也是按块存的流，块号在 block_map 那一块里）
fn stream(a: std.mem.Allocator, data: []const u8, index: usize) Error!Stream {
    if (!std.mem.startsWith(u8, data, magic)) return error.NotPdb;
    const bs: usize = try le32(data, 32);
    if (!std.math.isPowerOfTwo(bs) or bs < 512 or bs > 65536) return error.BadBlockSize;
    const dir_bytes: usize = try le32(data, 44);
    const block_map: usize = try le32(data, 52);
    const dir_blocks = try a.alloc(u32, std.math.divCeil(usize, dir_bytes, bs) catch unreachable);
    for (dir_blocks, 0..) |*b, i| b.* = try le32(data, block_map * bs + 4 * i);
    const dir: Stream = .{ .blocks = dir_blocks, .block_size = bs };
    const count: usize = try dir.int(u32, data, 0);
    if (index >= count) return error.NoStream;
    // 目录：流数、各流大小、各流的块号（大小 0xFFFFFFFF 的流没有块）
    const blocksOf = struct {
        fn f(size: u32, block: usize) usize {
            return if (size == std.math.maxInt(u32)) 0 else std.math.divCeil(usize, size, block) catch unreachable;
        }
    }.f;
    var at: usize = 4 + 4 * count;
    for (0..index) |i| at += 4 * blocksOf(try dir.int(u32, data, 4 + 4 * i), bs);
    const n = blocksOf(try dir.int(u32, data, 4 + 4 * index), bs);
    const blocks = try a.alloc(u32, n);
    for (blocks, 0..) |*b, k| b.* = try dir.int(u32, data, at + 4 * k);
    return .{ .blocks = blocks, .block_size = bs };
}

/// 在内存里的 PDB 上修补，返回改了几个函数类型
pub fn patch(gpa: std.mem.Allocator, data: []u8) Error!usize {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const tpi = try stream(arena.allocator(), data, tpi_stream);
    // TPI 头：版本、头大小、首个类型号、末个类型号、类型记录字节数……
    const header: usize = try tpi.int(u32, data, 4);
    const records: usize = try tpi.int(u32, data, 16);
    var off = header;
    var changed: usize = 0;
    while (off + 4 <= header + records) {
        const len: usize = try tpi.int(u16, data, off);
        const kind = try tpi.int(u16, data, off + 2);
        if (len < 2) return error.BadRecord;
        // 两种记录的第一个字段都是返回类型
        if ((kind == lf_procedure or kind == lf_mfunction) and try tpi.int(u32, data, off + 4) == t_notype) {
            try tpi.writeU32(data, off + 4, t_void);
            changed += 1;
        }
        off += 2 + len;
    }
    return changed;
}

/// 修补 pdb 文件，返回改了几个（没有要改的就不写文件）
pub fn patchFile(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !usize {
    const data = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 30));
    defer gpa.free(data);
    const n = try patch(gpa, data);
    if (n > 0) try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
    return n;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

/// 造一个最小的 MSF：块 512 字节；流 0、1 空，流 2 是 TPI（头 + 记录），块故意倒着放、记录跨块
fn fakePdb(a: std.mem.Allocator, records: []const struct { u16, []const u8 }) ![]u8 {
    const bs = 512;
    var tpi: std.ArrayList(u8) = .empty;
    try tpi.appendNTimes(a, 0, 56);
    std.mem.writeInt(u32, tpi.items[4..8], 56, .little);
    var recs: std.ArrayList(u8) = .empty;
    for (records) |r| {
        try put(a, &recs, u16, @intCast(r[1].len + 2));
        try put(a, &recs, u16, r[0]);
        try recs.appendSlice(a, r[1]);
    }
    std.mem.writeInt(u32, tpi.items[16..20], @intCast(recs.items.len), .little);
    try tpi.appendSlice(a, recs.items);
    const tpi_blocks = (tpi.items.len + bs - 1) / bs;
    const total = 3 + tpi_blocks;
    const data = try a.alloc(u8, total * bs);
    @memset(data, 0);
    @memcpy(data[0..magic.len], magic);
    var dir: std.ArrayList(u8) = .empty;
    for ([_]u32{ 3, 0, std.math.maxInt(u32), @intCast(tpi.items.len) }) |v| try put(a, &dir, u32, v);
    for (0..tpi_blocks) |i| {
        const b = total - 1 - i;
        const chunk = tpi.items[i * bs .. @min((i + 1) * bs, tpi.items.len)];
        @memcpy(data[b * bs ..][0..chunk.len], chunk);
        try put(a, &dir, u32, @intCast(b));
    }
    @memcpy(data[2 * bs ..][0..dir.items.len], dir.items);
    std.mem.writeInt(u32, data[bs..][0..4], 2, .little);
    for ([_][2]u32{ .{ 32, bs }, .{ 40, @intCast(total) }, .{ 44, @intCast(dir.items.len) }, .{ 52, 1 } }) |kv| std.mem.writeInt(u32, data[kv[0]..][0..4], kv[1], .little);
    return data;
}

fn put(a: std.mem.Allocator, list: *std.ArrayList(u8), comptime T: type, v: T) !void {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    try list.appendSlice(a, &b);
}

fn procBody(a: std.mem.Allocator, ret: u32) ![]u8 {
    const b = try a.alloc(u8, 12);
    std.mem.writeInt(u32, b[0..4], ret, .little);
    @memcpy(b[4..12], &[_]u8{ 0, 0, 2, 0, 0x7a, 0x2c, 0, 0 });
    return b;
}

test "PDB 修补：返回 T_NOTYPE 的函数类型改成 T_VOID（跨块的也算）、别的不动、再做一次不改、不是 PDB 报错" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const filler = try a.alloc(u8, 430);
    @memset(filler, 0);
    const pdb = try fakePdb(a, &.{ .{ lf_procedure, try procBody(a, 0x40) }, .{ 0x1203, filler }, .{ lf_procedure, try procBody(a, 0) }, .{ lf_mfunction, try procBody(a, 0) }, .{ 0x1505, &@as([12]u8, @splat(0)) } });
    try testing.expectEqual(@as(usize, 2), try patch(testing.allocator, pdb));
    const tpi = try stream(a, pdb, tpi_stream);
    var off: usize = 56;
    var rets: std.ArrayList(u32) = .empty;
    while (off < 56 + try tpi.int(u32, pdb, 16)) {
        const len: usize = try tpi.int(u16, pdb, off);
        const kind = try tpi.int(u16, pdb, off + 2);
        if (kind == lf_procedure or kind == lf_mfunction) try rets.append(a, try tpi.int(u32, pdb, off + 4));
        off += 2 + len;
    }
    try testing.expectEqualSlices(u32, &.{ 0x40, t_void, t_void }, rets.items);
    try testing.expectEqual(@as(usize, 0), try patch(testing.allocator, pdb));
    const not = try a.alloc(u8, 1024);
    @memset(not, 0);
    try testing.expectError(error.NotPdb, patch(testing.allocator, not));
}
