//! 文本文件的读写（文件类工具共用，同 Rust 版 mat 的 files/text.rs）：识别 BOM、换行风格、二进制；
//! 写入经同目录的临时文件再替换，不会写出半个文件。
//!
//! IDE 开着时（docs/design/agent.md 阶段 6），worker 在每次工具调用前装上 `overlay`（本线程的）：
//! 读时开着、没保存的文件取编辑器里的文字，写时开着的文件交给 IDE（写进缓冲并保存，能撤销），没开着的照常写盘。
const std = @import("std");
const Allocator = std.mem.Allocator;

/// 文件开在编辑器里时的读写钩子（实现在 ../ide.zig 的 Session）
pub const Overlay = struct {
    ctx: *anyopaque,
    /// 编辑器里没保存的文件内容（含 BOM，和磁盘上的一样是原始字节）；null：按磁盘读
    read: *const fn (ctx: *anyopaque, path: []const u8) ?[]const u8,
    /// 写进编辑器并保存；false：没开着（或 IDE 没接住），照常写盘
    write: *const fn (ctx: *anyopaque, a: Allocator, path: []const u8, bytes: []const u8) bool,
};

/// 这个线程上正在跑的工具调用的钩子（工具调用各在各的线程里，所以按线程放）
pub threadlocal var overlay: ?Overlay = null;

/// 单个文件的上限：再大的多半不是源码
pub const max_file: usize = 16 * 1024 * 1024;

pub const Eol = enum {
    lf,
    crlf,
    /// 两种都有
    mixed,
    /// 没有换行（单行或空文件）
    none,

    pub fn name(e: Eol) []const u8 {
        return switch (e) {
            .lf => "LF",
            .crlf => "CRLF",
            .mixed => "混合",
            .none => "无换行",
        };
    }
};

pub const TextFile = struct {
    /// 去掉 BOM 后的文字（UTF-8）
    text: []const u8,
    bom: bool,
    eol: Eol,
    /// 取的是 IDE 编辑器里没保存的内容
    from_editor: bool = false,
};

/// CRLF 和单独的 LF 各几个
pub fn countEol(text: []const u8) struct { crlf: usize, lf: usize } {
    var crlf: usize = 0;
    var lf: usize = 0;
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, text, i, '\n')) |at| : (i = at + 1) {
        if (at > 0 and text[at - 1] == '\r') crlf += 1 else lf += 1;
    }
    return .{ .crlf = crlf, .lf = lf };
}

pub fn detectEol(text: []const u8) Eol {
    const c = countEol(text);
    if (c.crlf == 0 and c.lf == 0) return .none;
    if (c.lf == 0) return .crlf;
    if (c.crlf == 0) return .lf;
    return .mixed;
}

/// 前 8KB 里有 NUL 就当二进制
pub fn looksBinary(bytes: []const u8) bool {
    return std.mem.findScalar(u8, bytes[0..@min(bytes.len, 8192)], 0) != null;
}

pub const ReadError = error{ NotFound, IsDir, TooLarge, Binary, NotUtf8, Unreadable, OutOfMemory };

/// 读 UTF-8 文本文件（可带 BOM）；why 里是给人看的原因（报错时）
pub fn read(a: Allocator, io: std.Io, path: []const u8, why: *[]const u8) ReadError!TextFile {
    if (overlay) |o| if (o.read(o.ctx, path)) |bytes| {
        var t = try decode(bytes, why);
        t.from_editor = true;
        return t;
    };
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(max_file + 1)) catch |e| {
        why.* = switch (e) {
            error.FileNotFound => "找不到这个文件",
            error.IsDir => "是目录",
            error.StreamTooLong => "超过 16 MB 上限",
            else => a.print("读不到（{t}）", .{e}) catch "读不到",
        };
        return switch (e) {
            error.FileNotFound => error.NotFound,
            error.IsDir => error.IsDir,
            error.StreamTooLong => error.TooLarge,
            error.OutOfMemory => error.OutOfMemory,
            else => error.Unreadable,
        };
    };
    return decode(bytes, why);
}

pub fn decode(bytes: []const u8, why: *[]const u8) ReadError!TextFile {
    const bom = std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF");
    const body = if (bom) bytes[3..] else bytes;
    if (looksBinary(body)) {
        why.* = "是二进制文件（含 NUL 字节）";
        return error.Binary;
    }
    if (!std.unicode.utf8ValidateSlice(body)) {
        why.* = "不是 UTF-8";
        return error.NotUtf8;
    }
    return .{ .text = body, .bom = bom, .eol = detectEol(body) };
}

/// 原子写：同目录临时文件写完再替换；需要时建上级目录。文件开在 IDE 里时交给 IDE（见 overlay）
pub fn writeAtomic(a: Allocator, io: std.Io, path: []const u8, parts: []const []const u8) !void {
    if (overlay) |o| if (o.write(o.ctx, a, path, try std.mem.concat(a, u8, parts))) return;
    const dir = std.Io.Dir.path.dirname(path) orelse ".";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    const tmp = try a.print("{s}{c}.{s}.mat-{d}.tmp", .{ dir, std.Io.Dir.path.sep, std.Io.Dir.path.basename(path), std.os.windows.GetCurrentProcessId() });
    {
        var f = try std.Io.Dir.cwd().createFile(io, tmp, .{});
        defer f.close(io);
        for (parts) |p| try f.writeStreamingAll(io, p);
    }
    std.Io.Dir.cwd().rename(tmp, std.Io.Dir.cwd(), path, io) catch |e| {
        std.Io.Dir.cwd().deleteFile(io, tmp) catch {};
        return e;
    };
}

/// 换行换成指定风格（先统一成 LF）
pub fn convertEol(a: Allocator, text: []const u8, to: Eol) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, text.len);
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c == '\r' and i + 1 < text.len and text[i + 1] == '\n') continue;
        if (c == '\n' and to == .crlf) try out.append(a, '\r');
        try out.append(a, c);
    }
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "文本：换行风格、二进制、BOM、不是 UTF-8；换行转换；原子写" {
    try testing.expectEqual(Eol.lf, detectEol("a\nb\n"));
    try testing.expectEqual(Eol.crlf, detectEol("a\r\nb\r\n"));
    try testing.expectEqual(Eol.mixed, detectEol("a\r\nb\n"));
    try testing.expectEqual(Eol.none, detectEol("ab"));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("a\r\nb\r\nc", try convertEol(a, "a\r\nb\nc", .crlf));
    var why: []const u8 = "";
    const t = try decode("\xEF\xBB\xBFx\r\ny", &why);
    try testing.expect(t.bom and t.eol == .crlf);
    try testing.expectEqualStrings("x\r\ny", t.text);
    try testing.expectError(error.Binary, decode("a\x00b", &why));
    try testing.expectError(error.NotUtf8, decode("\xff\xfe", &why));
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", a);
    const p = try std.Io.Dir.path.join(a, &.{ base, "sub", "f.txt" });
    try writeAtomic(a, testing.io, p, &.{ "he", "llo" });
    const back = try read(a, testing.io, p, &why);
    try testing.expectEqualStrings("hello", back.text);
    try testing.expectError(error.NotFound, read(a, testing.io, "C:/no/such/file.txt", &why));
}
