//! Zig 挪文件时改引用（同 Rust 版 mat 的 refactor/zig_imports.rs）：zls 不支持 `workspace/willRenameFiles`，
//! 这里自己改 `@import("…")` / `@embedFile("…")` 里的相对路径。项目（往上最近的 build.zig）里的每个 .zig 文件：
//! 指向被挪文件的改成新的相对路径；被挪的文件自己换了目录，它里面指向没挪的文件的也跟着改。
//! 模块名（`@import("std")`、build.zig 里登记的包）不是路径，不动。
const std = @import("std");
const Allocator = std.mem.Allocator;
const walk = @import("../files/walk.zig");
const text_mod = @import("../files/text.zig");
const path = std.Io.Dir.path;

pub const Edit = @import("edit.zig").Edit;
pub const FileEdits = struct { path: []const u8, edits: []const Edit };
/// 被挪的一个文件（目录已展开成文件）
pub const Move = struct { from: []const u8, to: []const u8 };

/// 比较用的键：Windows 的路径不分大小写
fn key(a: Allocator, p: []const u8) ![]const u8 {
    const n = try normalize(a, p);
    const out = try std.ascii.allocLowerString(a, n);
    std.mem.replaceScalar(u8, out, '/', '\\');
    return out;
}

/// 去掉路径里的 `.` 和 `..`（只按字面，不碰文件系统）
pub fn normalize(a: Allocator, p: []const u8) ![]const u8 {
    return path.resolveAlloc(a, &.{p});
}

/// 从目录 dir 到 target 的相对路径（用 /）
pub fn relative(a: Allocator, dir: []const u8, target: []const u8) ![]const u8 {
    var da: std.ArrayList([]const u8) = .empty;
    var ta: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, try normalize(a, dir), "/\\");
    while (it.next()) |x| try da.append(a, x);
    it = std.mem.tokenizeAny(u8, try normalize(a, target), "/\\");
    while (it.next()) |x| try ta.append(a, x);
    var common: usize = 0;
    while (common < da.items.len and common < ta.items.len and std.ascii.eqlIgnoreCase(da.items[common], ta.items[common])) common += 1;
    var parts: std.ArrayList([]const u8) = .empty;
    for (da.items[common..]) |_| try parts.append(a, "..");
    try parts.appendSlice(a, ta.items[common..]);
    return std.mem.join(a, "/", parts.items);
}

const Literal = struct { start: usize, end: usize };

/// `@import("…")`、`@embedFile("…")` 里字符串的位置（不含引号；带转义的不算）
fn literals(a: Allocator, text: []const u8) ![]const Literal {
    var out: std.ArrayList(Literal) = .empty;
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, text, i, '@')) |at| {
        i = at + 1;
        const rest = text[at + 1 ..];
        const name_len: usize = if (std.mem.startsWith(u8, rest, "import(")) 6 else if (std.mem.startsWith(u8, rest, "embedFile(")) 9 else continue;
        var j = at + 1 + name_len + 1;
        while (j < text.len and std.ascii.isWhitespace(text[j])) j += 1;
        if (j >= text.len or text[j] != '"') continue;
        const s = j + 1;
        const close = std.mem.findAnyPos(u8, text, s, "\"\\\n") orelse continue;
        if (text[close] != '"' or close == s) continue;
        var k = close + 1;
        while (k < text.len and std.ascii.isWhitespace(text[k])) k += 1;
        if (k >= text.len or text[k] != ')') continue;
        try out.append(a, .{ .start = s, .end = close });
        i = k;
    }
    return out.items;
}

fn exists(io: std.Io, p: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return true;
}

/// files：被挪的每个文件。返回要改的文件（挪之前的路径）和字节区间替换（位置按 text.read 读出的内容）
pub fn rewrites(a: Allocator, io: std.Io, root: []const u8, files: []const Move) ![]const FileEdits {
    var moved: std.StringHashMapUnmanaged([]const u8) = .empty;
    for (files) |m| try moved.put(a, try key(a, m.from), m.to);
    const found = try walk.collect(a, io, root, .{ .include = &.{"**/*.zig"} });
    var out: std.ArrayList(FileEdits) = .empty;
    for (found.files) |f| {
        var why: []const u8 = "";
        const file = text_mod.read(a, io, f.path, &why) catch continue;
        const dir = path.dirname(f.path) orelse root;
        const new_dir: ?[]const u8 = if (moved.get(try key(a, f.path))) |t| path.dirname(t) else null;
        var edits: std.ArrayList(Edit) = .empty;
        for (try literals(a, file.text)) |lit| {
            const spec = file.text[lit.start..lit.end];
            // 模块名：不含路径分隔符、没有扩展名
            if (std.mem.findAny(u8, spec, "/\\") == null and path.extension(spec).len == 0) continue;
            const target = try normalize(a, try path.join(a, &.{ dir, spec }));
            const new_target = if (moved.get(try key(a, target))) |t| t else if (new_dir != null and exists(io, target)) target else continue;
            const rel = try relative(a, new_dir orelse dir, new_target);
            if (!std.mem.eql(u8, rel, spec)) try edits.append(a, .{ .start = lit.start, .end = lit.end, .text = rel });
        }
        if (edits.items.len > 0) try out.append(a, .{ .path = f.path, .edits = edits.items });
    }
    return out.items;
}

/// build.zig 里按项目根的相对路径提到的被挪文件（`b.path("src/x.zig")` 这种不自动改，提醒一下）
pub fn buildScriptMentions(a: Allocator, io: std.Io, root: []const u8, files: []const Move) ![]const []const u8 {
    const build = std.Io.Dir.cwd().readFileAlloc(io, try path.join(a, &.{ root, "build.zig" }), a, .limited(4 << 20)) catch return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    for (files) |m| {
        const rel = relUnder(root, m.from) orelse continue;
        const fwd = try a.dupe(u8, rel);
        std.mem.replaceScalar(u8, fwd, '\\', '/');
        if (std.mem.find(u8, build, try a.print("\"{s}\"", .{fwd})) != null) try out.append(a, fwd);
    }
    return out.items;
}

fn relUnder(dir: []const u8, p: []const u8) ?[]const u8 {
    const d = std.mem.trimEnd(u8, dir, "\\/");
    if (p.len <= d.len + 1 or !std.ascii.eqlIgnoreCase(p[0..d.len], d) or (p[d.len] != '\\' and p[d.len] != '/')) return null;
    return p[d.len + 1 ..];
}

// ───────────── 测试 ─────────────

const testing = std.testing;
const tool = @import("../tool.zig");

fn applyEdits(a: Allocator, text: []const u8, edits: []const Edit) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    for (edits) |e| {
        try out.appendSlice(a, text[at..e.start]);
        try out.appendSlice(a, e.text);
        at = e.end;
    }
    try out.appendSlice(a, text[at..]);
    return out.items;
}

fn editsFor(list: []const FileEdits, p: []const u8) ?[]const Edit {
    for (list) |fe| if (std.ascii.eqlIgnoreCase(fe.path, p)) return fe.edits;
    return null;
}

test "Zig 挪文件和目录：引用它的、它引用别人的相对路径都改，模块名不动" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const a = f.ctx.arena;
    const io = testing.io;
    const root = f.ctx.ws.root;
    try f.write("build.zig", "const m = b.path(\"src/b.zig\");\n");
    try f.write("src/a.zig", "const std = @import(\"std\");\nconst b = @import(\"b.zig\");\n");
    try f.write("src/b.zig", "const c = @import(\"sub/c.zig\");\nconst spv = @embedFile(\"sub/x.spv\");\n");
    try f.write("src/sub/c.zig", "const a = @import(\"../a.zig\");\n");
    try f.write("src/sub/x.spv", "");
    const src = try path.join(a, &.{ root, "src" });
    const p = struct {
        fn j(al: Allocator, base: []const u8, rel: []const u8) []const u8 {
            const out = path.join(al, &.{ base, rel }) catch unreachable;
            std.mem.replaceScalar(u8, out, '/', '\\');
            return out;
        }
    }.j;

    // 挪一个文件
    const one = [_]Move{.{ .from = p(a, src, "b.zig"), .to = p(a, src, "x/b.zig") }};
    const e1 = try rewrites(a, io, root, &one);
    try testing.expectEqual(@as(usize, 2), e1.len);
    try testing.expectEqualStrings("const std = @import(\"std\");\nconst b = @import(\"x/b.zig\");\n", try applyEdits(a, try f.read("src/a.zig"), editsFor(e1, p(a, src, "a.zig")).?));
    try testing.expectEqualStrings("const c = @import(\"../sub/c.zig\");\nconst spv = @embedFile(\"../sub/x.spv\");\n", try applyEdits(a, try f.read("src/b.zig"), editsFor(e1, p(a, src, "b.zig")).?));
    const mentioned = try buildScriptMentions(a, io, root, &one);
    try testing.expectEqual(@as(usize, 1), mentioned.len);
    try testing.expectEqualStrings("src/b.zig", mentioned[0]);

    // 挪目录：目录里的互相引用不变，进出的改
    const dir_moves = [_]Move{ .{ .from = p(a, src, "sub/c.zig"), .to = p(a, src, "deep/sub/c.zig") }, .{ .from = p(a, src, "sub/x.spv"), .to = p(a, src, "deep/sub/x.spv") } };
    const e2 = try rewrites(a, io, root, &dir_moves);
    try testing.expectEqualStrings("const a = @import(\"../../a.zig\");\n", try applyEdits(a, try f.read("src/sub/c.zig"), editsFor(e2, p(a, src, "sub/c.zig")).?));
    try testing.expectEqualStrings("const c = @import(\"deep/sub/c.zig\");\nconst spv = @embedFile(\"deep/sub/x.spv\");\n", try applyEdits(a, try f.read("src/b.zig"), editsFor(e2, p(a, src, "b.zig")).?));
    try testing.expect(editsFor(e2, p(a, src, "a.zig")) == null);
}
