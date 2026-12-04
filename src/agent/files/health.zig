//! file_health：文件健康检查（同 Rust 版 mat 的 files/health.rs）——换行风格（混用、和仓库多数不一致）、BOM、NUL 字节、
//! 其他控制字符、不是 UTF-8、末尾没换行；可以一次修好（fix_*）。
//! 控制字符（退格、响铃……）多半是脚本写文件时把 `\b`、`\a` 当成了转义：只报位置，不自动修（不知道原来该是什么）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("../tool.zig");
const text_mod = @import("text.zig");
const walk = @import("walk.zig");

pub const Args = struct {
    paths: []const []const u8 = &.{},
    include: []const []const u8 = &.{},
    fix_eol: ?enum { lf, crlf } = null,
    fix_bom: bool = false,
    fix_final_newline: bool = false,
    fix_nul: bool = false,

    pub const docs = .{
        .paths = "Files or directories to check (relative or absolute). Default: the project root. Directories obey .gitignore.",
        .include = "Only files matching these globs, e.g. [\"**/*.ts\", \"**/*.zig\"]. Default: common text/source extensions.",
        .fix_eol = "Fix: convert line endings to \"lf\" or \"crlf\".",
        .fix_bom = "Fix: remove the UTF-8 BOM.",
        .fix_final_newline = "Fix: add a missing final newline.",
        .fix_nul = "Fix: replace NUL bytes in text files with the two characters \"\\0\" (an escape), so the file is text again.",
    };
    pub const aliases = .{.{ "path", "paths" }};
};

pub const definition = tool.define(.{
    .name = "file_health",
    .title = "文件健康",
    .description = "Check text files for mixed or minority line endings, UTF-8 BOM, NUL bytes, other control characters, invalid UTF-8 and a missing final newline; optionally fix line endings, BOM, final newline and NUL bytes.",
}, Args, call);

const text_ext = [_][]const u8{ "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "json", "jsonc", "md", "rs", "toml", "yaml", "yml", "css", "scss", "html", "vue", "svelte", "go", "py", "cs", "c", "h", "cpp", "hpp", "java", "kt", "swift", "sh", "ps1", "psm1", "txt", "xml", "svg", "sql", "graphql", "lua", "zig", "zon", "wgsl", "glsl", "hlsl", "slang" };

fn wantedByExt(path: []const u8) bool {
    const ext = std.Io.Dir.path.extension(path);
    if (ext.len < 2) return false;
    for (text_ext) |e| if (std.ascii.eqlIgnoreCase(ext[1..], e)) return true;
    return false;
}

const Report = struct { path: []const u8, shown: []const u8, issues: []const []const u8, fixed: ?[]const u8 };

fn call(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const fixing = args.fix_eol != null or args.fix_bom or args.fix_final_newline or args.fix_nul;
    const roots: []const []const u8 = if (args.paths.len == 0) &.{ctx.ws.root} else blk: {
        const out = try a.alloc([]const u8, args.paths.len);
        for (args.paths, out) |p, *o| o.* = try ctx.ws.resolve(a, p);
        break :blk out;
    };
    var files: std.ArrayList([]const u8) = .empty;
    for (roots) |root| {
        const st = std.Io.Dir.cwd().statFile(ctx.io, root, .{}) catch return ctx.fail("没有这个路径：{s}", .{ctx.ws.show(a, root)});
        if (st.kind != .directory) {
            try files.append(a, root);
            continue;
        }
        const r = try walk.collect(a, ctx.io, root, .{ .include = args.include });
        for (r.files) |f| if (args.include.len > 0 or wantedByExt(f.path)) try files.append(a, f.path);
    }
    var lf_files: usize = 0;
    var crlf_files: usize = 0;
    var reports: std.ArrayList(Report) = .empty;
    for (files.items) |path| {
        const bytes = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, a, .limited(text_mod.max_file)) catch continue;
        var issues: std.ArrayList([]const u8) = .empty;
        const bom = std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF");
        const body = if (bom) bytes[3..] else bytes;
        const nul = std.mem.countScalar(u8, body, 0);
        if (nul > 0) try issues.append(a, try a.print("{d} 个 NUL 字节", .{nul}));
        if (!std.unicode.utf8ValidateSlice(body)) {
            try issues.append(a, "不是 UTF-8");
            try reports.append(a, .{ .path = path, .shown = ctx.ws.show(a, path), .issues = issues.items, .fixed = null });
            continue;
        }
        if (bom) try issues.append(a, "有 UTF-8 BOM");
        // 除了制表、换行、回车、换页之外的控制字符（NUL 上面单独算了）
        var controls: usize = 0;
        var first_line: usize = 0;
        var first_cp: u21 = 0;
        var line: usize = 1;
        var it: std.unicode.Utf8Iterator = .{ .bytes = body, .i = 0 };
        while (it.nextCodepoint()) |c| {
            if (c == '\n') line += 1;
            const control = (c < 0x20 or (c >= 0x7F and c < 0xA0)) and c != '\t' and c != '\n' and c != '\r' and c != 0x0C and c != 0;
            if (!control) continue;
            if (controls == 0) {
                first_line = line;
                first_cp = c;
            }
            controls += 1;
        }
        if (controls > 0) try issues.append(a, try a.print("{d} 个控制字符（第一个在第 {d} 行，U+{X:0>4}；多半是脚本把 \\b、\\a 之类当成了转义）", .{ controls, first_line, first_cp }));
        const eols = text_mod.countEol(body);
        if (eols.crlf > 0 and eols.lf == 0) crlf_files += 1 else if (eols.lf > 0 and eols.crlf == 0) lf_files += 1 else if (eols.crlf > 0 and eols.lf > 0) try issues.append(a, try a.print("换行混用（CRLF {d}、LF {d}）", .{ eols.crlf, eols.lf }));
        if (body.len > 0 and body[body.len - 1] != '\n') try issues.append(a, "末尾没有换行");
        // 要修的话算出新内容
        var fixed: []const u8 = body;
        if (args.fix_nul and nul > 0) fixed = try std.mem.replaceOwned(u8, a, fixed, "\x00", "\\0");
        if (args.fix_eol) |e| fixed = try text_mod.convertEol(a, fixed, if (e == .crlf) .crlf else .lf);
        if (args.fix_final_newline and fixed.len > 0 and fixed[fixed.len - 1] != '\n') {
            const crlf = args.fix_eol == .crlf or (args.fix_eol == null and eols.crlf > 0 and eols.lf == 0);
            fixed = try std.mem.concat(a, u8, &.{ fixed, if (crlf) "\r\n" else "\n" });
        }
        const keep_bom = bom and !args.fix_bom;
        const new_bytes = try std.mem.concat(a, u8, &.{ if (keep_bom) "\xEF\xBB\xBF" else "", fixed });
        const changed = fixing and !std.mem.eql(u8, new_bytes, bytes);
        if (issues.items.len > 0 or changed) try reports.append(a, .{ .path = path, .shown = ctx.ws.show(a, path), .issues = issues.items, .fixed = if (changed) new_bytes else null });
    }

    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "查了 {d} 个文件：LF {d} 个，CRLF {d} 个\n", .{ files.items.len, lf_files, crlf_files });
    if (lf_files > 0 and crlf_files > 0) try out.print(a, "注意：仓库里两种换行都有，少数是 {s}（git 的 core.autocrlf 检出时会改换行，看 .gitattributes）\n", .{if (lf_files >= crlf_files) "CRLF" else "LF"});
    var fixed_count: usize = 0;
    for (reports.items) |r| {
        var note: []const u8 = "";
        if (r.fixed) |bytes| {
            text_mod.writeAtomic(a, ctx.io, r.path, &.{bytes}) catch |e| return ctx.fail("写不进 {s}：{t}", .{ r.shown, e });
            fixed_count += 1;
            note = "（已修）";
        }
        try out.print(a, "- {s}{s}：", .{ r.shown, note });
        if (r.issues.len == 0) try out.appendSlice(a, "换行已统一") else for (r.issues, 0..) |iss, i| try out.print(a, "{s}{s}", .{ if (i > 0) "，" else "", iss });
        try out.append(a, '\n');
    }
    if (reports.items.len == 0) try out.appendSlice(a, "没有问题\n") else if (fixing) try out.print(a, "修了 {d} 个文件\n", .{fixed_count});
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "file_health：换行混用、BOM、NUL、控制字符、末尾没换行；修换行和末尾换行" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "ok.zig", .data = "a\nb\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "mixed.zig", .data = "\xEF\xBB\xBFa\r\nb\nc" });
    try tmp.dir.writeFile(io, .{ .sub_path = "ctl.txt", .data = "x\x08y\x00\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "skip.bin", .data = "zz" });
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena.allocator());
    var services: tool.Services = .{ .gpa = testing.allocator, .io = io };
    defer services.deinit();
    var ctx: tool.Ctx = .{ .gpa = testing.allocator, .arena = arena.allocator(), .io = io, .ws = .{ .root = root }, .services = &services };
    var out = try call(&ctx, .{});
    try testing.expect(std.mem.find(u8, out, "查了 3 个文件") != null);
    try testing.expect(std.mem.find(u8, out, "- mixed.zig：有 UTF-8 BOM，换行混用（CRLF 1、LF 1），末尾没有换行") != null);
    try testing.expect(std.mem.find(u8, out, "1 个 NUL 字节") != null);
    try testing.expect(std.mem.find(u8, out, "1 个控制字符（第一个在第 1 行，U+0008") != null);
    out = try call(&ctx, .{ .paths = &.{"mixed.zig"}, .fix_eol = .lf, .fix_final_newline = true, .fix_bom = true });
    try testing.expect(std.mem.find(u8, out, "（已修）") != null);
    const fixed = try tmp.dir.readFileAlloc(io, "mixed.zig", arena.allocator(), .limited(100));
    try testing.expectEqualStrings("a\nb\nc\n", fixed);
}
