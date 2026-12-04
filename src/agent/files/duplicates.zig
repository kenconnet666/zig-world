//! duplicates：跨文件（也包括同一个文件里）找结构相同的代码段，同 IDEA 的“重复的代码段”、jscpd；同 Rust 版 mat 的 files/duplicates.rs。
//!
//! 按行比：每行去掉首尾空白；空行、注释、导入（import / use / Zig 的 @import 和别名）、只有括号标点的行不算。
//! 默认忽略名字和字面量的差异（标识符、字符串、数字各换成一个占位，关键字留着）；`exact` 时逐字比。
//! 连续 min_lines 行相同算一处，向下延长到不同为止；同一段只报一次（长的盖住短的）。
//! 多行的 import / export 列表整个跳过；只是罗列的行（`a,`、`key: value,`、Zig 的常量表和字段默认值）还参与比对，
//! 但一段里实在的行不到一半、不到 3 行就不报。文件开头说了是生成的（`@generated`、DO NOT EDIT、“生成的，不要手改”）不看（只扫一个文件时照样看）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("../tool.zig");
const walk = @import("walk.zig");
const search = @import("search.zig");

pub const Args = struct {
    path: ?[]const u8 = null,
    include: []const []const u8 = &.{},
    exclude: []const []const u8 = &.{},
    min_lines: ?u32 = null,
    exact: bool = false,
    limit: ?u32 = null,

    pub const docs = .{
        .path = "Directory or file to scan, relative to the project root or absolute. Default: the project root.",
        .include = "Only files matching these globs (relative to `path`). Default: common source files (zig, ts, tsx, js, rs, vue, css …).",
        .exclude = "Skip files matching these globs; a bare directory name skips that subtree (e.g. [\".test\", \"dist\"]).",
        .min_lines = "Minimum length of a duplicate in significant lines (blank lines, comments, imports and bracket-only lines don't count). Default 6.",
        .exact = "Compare text exactly. Default false: identifiers, strings and numbers are normalized, so copy-paste with renamed variables is found too.",
        .limit = "Max groups shown (largest first). Default 20.",
    };
    pub const aliases = .{.{ "paths", "path" }};
};

pub const definition = tool.define(.{
    .name = "duplicates",
    .title = "重复代码",
    .description = "Find duplicated code blocks across files (and within a file), like IDEA's duplicated code fragments: compares significant lines, ignoring renamed identifiers and literals unless exact=true.",
    .read_only = true,
}, Args, call);

const source_exts = [_][]const u8{ "zig", "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "vue", "rs", "py", "go", "java", "kt", "cs", "c", "h", "cpp", "hpp", "css", "scss", "slang" };

const keywords = std.StaticStringMap(void).initComptime(.{
    .{"if"},     .{"else"},     .{"for"},       .{"while"},    .{"do"},       .{"return"},      .{"break"},   .{"continue"}, .{"switch"},  .{"case"},
    .{"default"}, .{"function"}, .{"const"},    .{"let"},      .{"var"},      .{"new"},         .{"this"},    .{"class"},    .{"extends"}, .{"implements"},
    .{"interface"}, .{"type"},  .{"enum"},      .{"import"},   .{"export"},   .{"from"},        .{"as"},      .{"async"},    .{"await"},   .{"yield"},
    .{"try"},    .{"catch"},    .{"finally"},   .{"throw"},    .{"typeof"},   .{"instanceof"},  .{"in"},      .{"of"},       .{"void"},    .{"null"},
    .{"undefined"}, .{"true"},  .{"false"},     .{"fn"},       .{"pub"},      .{"impl"},        .{"struct"},  .{"match"},    .{"mut"},     .{"ref"},
    .{"self"},   .{"Self"},     .{"loop"},      .{"where"},    .{"use"},      .{"mod"},         .{"crate"},   .{"super"},    .{"static"},  .{"def"},
    .{"elif"},   .{"pass"},     .{"lambda"},    .{"None"},     .{"True"},     .{"False"},       .{"and"},     .{"or"},       .{"not"},     .{"comptime"},
    .{"orelse"}, .{"defer"},    .{"errdefer"},  .{"inline"},   .{"union"},    .{"anytype"},     .{"unreachable"}, .{"test"},  .{"error"},
});

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

fn allWord(s: []const u8, extra: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!(isWordChar(c) or std.mem.findScalar(u8, extra, c) != null)) return false;
    return true;
}

/// Zig 的 `[pub] const 名字[: 类型] = 值;` 里的值（去掉分号）
fn zigConstValue(t: []const u8) ?[]const u8 {
    var rest = t;
    if (std.mem.startsWith(u8, rest, "pub ")) rest = rest[4..];
    if (!std.mem.startsWith(u8, rest, "const ")) return null;
    rest = rest[6..];
    const eq = std.mem.find(u8, rest, " = ") orelse return null;
    var name = rest[0..eq];
    if (std.mem.findScalar(u8, name, ':')) |c| name = name[0..c];
    name = std.mem.trim(u8, name, " ");
    if (!allWord(name, "")) return null;
    return std.mem.trim(u8, std.mem.trimEnd(u8, rest[eq + 3 ..], ";"), " ");
}

/// 一行算不算数：不是空行、注释、导入、只有括号标点
fn significant(line: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, line, " \t\r");
    if (t.len == 0) return null;
    for ([_][]const u8{ "//", "/*", "*", "#", "import ", "use ", "} from ", "export {", "export * from" }) |p| if (std.mem.startsWith(u8, t, p)) return null;
    if (zigConstValue(t)) |v| if (std.mem.startsWith(u8, v, "@import(") or (v.len > 0 and (std.ascii.isAlphabetic(v[0]) or v[0] == '_') and allWord(v, "."))) return null;
    const closing_tag = std.mem.startsWith(u8, t, "</") and t[t.len - 1] == '>' and std.mem.findScalar(u8, t, ' ') == null;
    if (closing_tag or std.mem.findNone(u8, t, "{}()[];,<>/ \t") == null) return null;
    return t;
}

/// 只是罗列的行（列表项、简单的键值、Zig 的常量表 / 字段初始化 / 字段默认值、对照的 switch 分支、测试块里的 `_ = x;`）
fn listing(line: []const u8) bool {
    const t = std.mem.trim(u8, std.mem.trimEnd(u8, line, ",;"), " ");
    const zig_table = std.mem.startsWith(u8, t, "pub const ") or (if (std.mem.find(u8, t, " = ")) |i| std.mem.findScalar(u8, t[0..i], ':') != null else false);
    if (zig_table) if (zigConstValue(t)) |v| if (v.len > 0 and (std.ascii.isDigit(v[0]) or v[0] == '-' or v[0] == '\'' or v[0] == '"')) return true;
    if (t.len > 0 and t[0] == '.') if (std.mem.find(u8, t, " = ")) |i| {
        if (allWord(t[1..i], "") and std.mem.findAny(u8, t[i..], "{}") == null) return true;
    };
    if (std.mem.startsWith(u8, t, "_ = ")) {
        const rest = t[4..];
        if (allWord(rest, "$.") or std.mem.startsWith(u8, rest, "@import(")) return true;
    }
    if (std.mem.find(u8, t, " => ")) |i| {
        const atom = struct {
            fn f(s0: []const u8) bool {
                const s = std.mem.trim(u8, s0, " ");
                return s.len > 0 and std.mem.findAny(u8, s, "({ ") == null and (std.ascii.isAlphanumeric(s[0]) or std.mem.findScalar(u8, ".'\"-", s[0]) != null);
            }
        }.f;
        if (atom(t[0..i]) and atom(t[i + 4 ..])) return true;
    }
    if (std.mem.find(u8, t, " = ")) |i| if (std.mem.findScalar(u8, t[0..i], ':')) |c| {
        if (allWord(std.mem.trim(u8, t[0..c], " "), "")) {
            const v = std.mem.trim(u8, t[i + 3 ..], " ");
            const simple = std.mem.eql(u8, v, "null") or std.mem.eql(u8, v, ".{}") or std.mem.eql(u8, v, "true") or std.mem.eql(u8, v, "false") or std.mem.eql(u8, v, "undefined") or
                (v.len > 0 and (std.ascii.isDigit(v[0]) or v[0] == '-')) or (v.len > 1 and v[0] == '.' and allWord(v[1..], ""));
            if (simple) return true;
        }
    };
    var item = if (std.mem.startsWith(u8, t, "type ")) t[5..] else t;
    if (std.mem.find(u8, item, " as ")) |i| item = item[0..i];
    if (allWord(item, "$.") and !keywords.has(item)) return true;
    if (std.mem.findScalar(u8, t, ':')) |c| {
        var key = std.mem.trim(u8, t[0..c], " ");
        key = std.mem.trimEnd(u8, key, "?");
        if (std.mem.startsWith(u8, key, "readonly ")) key = key[9..];
        const value = t[c + 1 ..];
        const simple = std.mem.findAny(u8, value, "(){}=?") == null;
        return (allWord(key, "$.") or (key.len > 0 and (key[0] == '\'' or key[0] == '"'))) and simple;
    }
    return false;
}

/// 去掉空白；不是 exact 时名字换成 I、字符串换成 S、数字换成 N（关键字留着）
fn normalize(a: Allocator, line: []const u8, exact: bool) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    if (exact) {
        var it = std.mem.tokenizeAny(u8, line, " \t");
        var first = true;
        while (it.next()) |w| {
            if (!first) try out.append(a, ' ');
            first = false;
            try out.appendSlice(a, w);
        }
        return out.items;
    }
    while (i < line.len) {
        const c = line[i];
        if (std.ascii.isAlphabetic(c) or c == '_' or c == '$' or c >= 0x80) {
            const start = i;
            while (i < line.len and (isWordChar(line[i]) or line[i] == '$')) i += 1;
            const word = line[start..i];
            try out.appendSlice(a, if (keywords.has(word)) word else "I");
            try out.append(a, ' ');
        } else if (std.ascii.isDigit(c)) {
            while (i < line.len and (std.ascii.isAlphanumeric(line[i]) or line[i] == '.' or line[i] == '_')) i += 1;
            try out.append(a, 'N');
        } else if (c == '"' or c == '\'' or c == '`') {
            i += 1;
            while (i < line.len and line[i] != c) : (i += 1) {
                if (line[i] == '\\') i += 1;
            }
            i += 1;
            try out.append(a, 'S');
        } else {
            if (c != ' ' and c != '\t') try out.append(a, c);
            i += 1;
        }
    }
    return out.items;
}

/// 文件开头几行说了是生成的
fn isGenerated(text: []const u8) bool {
    const head = text[0..@min(text.len, 600)];
    return std.mem.find(u8, head, "@generated") != null or std.mem.find(u8, head, "DO NOT EDIT") != null or std.mem.find(u8, head, "生成的，不要手改") != null or std.mem.find(u8, head, "生成的，别手改") != null;
}

const Lines = struct { hashes: []const u64, numbers: []const usize, listing: []const bool };
const Place = struct { file: usize, start: usize };
const Group = struct { places: []const Place, len: usize, solid: usize };

fn call(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const base = if (args.path) |p| try ctx.ws.resolve(a, p) else ctx.ws.root;
    const st = std.Io.Dir.cwd().statFile(ctx.io, base, .{}) catch return ctx.fail("没有这个路径：{s}", .{ctx.ws.show(a, base)});
    var include = args.include;
    if (include.len == 0) {
        const list = try a.alloc([]const u8, source_exts.len);
        for (source_exts, list) |e, *o| o.* = try a.print("*.{s}", .{e});
        include = list;
    }
    const files: []const walk.Entry = if (st.kind == .directory) (try walk.collect(a, ctx.io, base, .{ .include = include, .exclude = args.exclude })).files else blk: {
        const one = try a.alloc(walk.Entry, 1);
        one[0] = .{ .path = base, .rel = std.Io.Dir.path.basename(base) };
        break :blk one;
    };
    const min: usize = @max(args.min_lines orelse 6, 2);
    const limit: usize = @max(args.limit orelse 20, 1);
    const cache = ctx.service(search.FileCache);

    const texts = try a.alloc(?[]const u8, files.len);
    const lines = try a.alloc(Lines, files.len);
    var generated: usize = 0;
    for (files, texts, lines) |f, *t, *l| {
        t.* = cache.get(a, f.path);
        l.* = .{ .hashes = &.{}, .numbers = &.{}, .listing = &.{} };
        const text = t.* orelse continue;
        if (files.len > 1 and isGenerated(text)) {
            generated += 1;
            continue;
        }
        var hashes: std.ArrayList(u64) = .empty;
        var numbers: std.ArrayList(usize) = .empty;
        var lst: std.ArrayList(bool) = .empty;
        var in_list = false;
        var it = std.mem.splitScalar(u8, text, '\n');
        var n: usize = 0;
        while (it.next()) |line| : (n += 1) {
            const tr = std.mem.trim(u8, line, " \t\r");
            if (in_list) {
                in_list = !std.mem.startsWith(u8, tr, "}");
                continue;
            }
            if ((std.mem.startsWith(u8, tr, "import ") or std.mem.startsWith(u8, tr, "export {") or std.mem.startsWith(u8, tr, "export type {")) and std.mem.endsWith(u8, tr, "{")) {
                in_list = true;
                continue;
            }
            const sig = significant(line) orelse continue;
            try hashes.append(a, std.hash.Wyhash.hash(0, try normalize(a, sig, args.exact)));
            try numbers.append(a, n);
            try lst.append(a, listing(sig));
        }
        l.* = .{ .hashes = hashes.items, .numbers = numbers.items, .listing = lst.items };
    }

    // 连续 min 行的窗口 → 出现的位置
    var windows: std.AutoHashMapUnmanaged(u64, std.ArrayList(Place)) = .empty;
    for (lines, 0..) |l, f| {
        if (l.hashes.len < min) continue;
        var s: usize = 0;
        while (s + min <= l.hashes.len) : (s += 1) {
            const h = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(l.hashes[s .. s + min]));
            const gop = try windows.getOrPut(a, h);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(a, .{ .file = f, .start = s });
        }
    }
    // 从每个出现两处以上的窗口延长成整段；已经算进别的段的窗口不再起头
    const covered = try a.alloc([]bool, lines.len);
    for (covered, lines) |*c, l| {
        c.* = try a.alloc(bool, l.hashes.len);
        @memset(c.*, false);
    }
    var order: std.ArrayList([]const Place) = .empty;
    var wit = windows.valueIterator();
    while (wit.next()) |places| if (places.items.len > 1) try order.append(a, places.items);
    std.mem.sort([]const Place, order.items, {}, struct {
        fn less(_: void, x: []const Place, y: []const Place) bool {
            return if (x[0].file != y[0].file) x[0].file < y[0].file else x[0].start < y[0].start;
        }
    }.less);
    var groups: std.ArrayList(Group) = .empty;
    for (order.items) |places| {
        var picked: std.ArrayList(Place) = .empty;
        for (places) |p| {
            if (covered[p.file][p.start]) continue;
            const overlap = for (picked.items) |q| {
                if (q.file == p.file and p.start < q.start + min) break true;
            } else false;
            if (overlap) continue;
            try picked.append(a, p);
        }
        if (picked.items.len < 2) continue;
        // 向下延长：每处的下一行都一样、也不和别处重叠时
        var len = min;
        while (true) {
            const first = picked.items[0];
            if (first.start + len >= lines[first.file].hashes.len) break;
            const want = lines[first.file].hashes[first.start + len];
            const same = for (picked.items) |p| {
                if (p.start + len >= lines[p.file].hashes.len or lines[p.file].hashes[p.start + len] != want) break false;
            } else true;
            const overlaps = for (picked.items) |p| {
                const hit = for (picked.items) |q| {
                    if (q.file == p.file and q.start > p.start and p.start + len + 1 > q.start) break true;
                } else false;
                if (hit) break true;
            } else false;
            if (!same or overlaps) break;
            len += 1;
        }
        for (picked.items) |p| {
            var i = p.start;
            const stop = @max((p.start + len + 1) -| min, p.start + 1);
            while (i < stop and i < covered[p.file].len) : (i += 1) covered[p.file][i] = true;
        }
        const f0 = picked.items[0];
        var solid: usize = 0;
        for (lines[f0.file].listing[f0.start .. f0.start + len]) |is_list| {
            if (!is_list) solid += 1;
        }
        if (solid >= 3 and solid * 2 >= len) try groups.append(a, .{ .places = picked.items, .len = len, .solid = solid });
    }
    // 实在的行越多、出现得越多越靠前
    std.mem.sort(Group, groups.items, {}, struct {
        fn more(_: void, x: Group, y: Group) bool {
            return x.solid * (x.places.len - 1) > y.solid * (y.places.len - 1);
        }
    }.more);

    var out: std.ArrayList(u8) = .empty;
    const mode = if (args.exact) "逐字比" else "忽略名字与字面量的差异";
    const skipped = if (generated > 0) try a.print("，跳过 {d} 个生成的文件", .{generated}) else "";
    try out.print(a, "重复代码：在 {s}（{d} 个文件{s}）里找到 {d} 组（至少 {d} 行算数的行，{s}）\n", .{ ctx.ws.show(a, base), files.len, skipped, groups.items.len, min, mode });
    for (groups.items[0..@min(limit, groups.items.len)]) |g| {
        try out.print(a, "\n## {d} 行 × {d} 处\n", .{ g.len, g.places.len });
        for (g.places) |p| {
            const nums = lines[p.file].numbers;
            const shown = ctx.ws.show(a, files[p.file].path);
            try out.print(a, "  {s}:{d}–{d}\n", .{ if (std.Io.Dir.path.isAbsolute(shown)) files[p.file].rel else shown, nums[p.start] + 1, nums[p.start + g.len - 1] + 1 });
        }
        // 第一处的开头几行，看得出是什么
        const p = g.places[0];
        const text = texts[p.file] orelse "";
        const first = lines[p.file].numbers[p.start];
        const last = lines[p.file].numbers[p.start + g.len - 1];
        var it = std.mem.splitScalar(u8, text, '\n');
        var n: usize = 0;
        var shown_lines: usize = 0;
        while (it.next()) |line| : (n += 1) {
            if (n < first) continue;
            if (n > last or shown_lines == 4) break;
            const trimmed = std.mem.trimEnd(u8, line, " \t\r");
            try out.print(a, "      │ {s}\n", .{trimmed[0..@min(trimmed.len, 320)]});
            shown_lines += 1;
        }
        if (last + 1 - first > 4) try out.appendSlice(a, "      │ …\n");
    }
    if (groups.items.len > limit) try out.print(a, "\n……还有 {d} 组更短的没列（limit 调大，或 min_lines 调大只看长的）\n", .{groups.items.len - limit});
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "duplicates：改了名字的复制粘贴也找得到（exact 时找不到）；罗列的行、导入、生成的文件不算" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const body =
        \\fn total(items: []const Item) u32 {
        \\    var sum: u32 = 0;
        \\    for (items) |it| {
        \\        if (it.enabled) sum += it.price * it.count;
        \\    }
        \\    return sum;
        \\}
        \\
    ;
    const renamed =
        \\const std = @import("std");
        \\fn amount(rows: []const Row) u32 {
        \\    var acc: u32 = 0;
        \\    for (rows) |r| {
        \\        if (r.active) acc += r.cost * r.qty;
        \\    }
        \\    return acc;
        \\}
        \\
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data = body });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.zig", .data = renamed });
    try tmp.dir.writeFile(io, .{ .sub_path = "gen.zig", .data = "// 生成的，不要手改\n" ++ body });
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena.allocator());
    var services: tool.Services = .{ .gpa = testing.allocator, .io = io };
    defer services.deinit();
    var ctx: tool.Ctx = .{ .gpa = testing.allocator, .arena = arena.allocator(), .io = io, .ws = .{ .root = root }, .services = &services };
    var out = try call(&ctx, .{ .min_lines = 4 });
    try testing.expect(std.mem.find(u8, out, "跳过 1 个生成的文件") != null);
    try testing.expect(std.mem.find(u8, out, "找到 1 组") != null);
    try testing.expect(std.mem.find(u8, out, "a.zig:1–6") != null);
    try testing.expect(std.mem.find(u8, out, "b.zig:2–7") != null);
    out = try call(&ctx, .{ .min_lines = 4, .exact = true });
    try testing.expect(std.mem.find(u8, out, "找到 0 组") != null);
    try testing.expect(listing("    .surface = rgb(0xffffff),"));
    try testing.expect(listing("name: ?T = null,"));
    try testing.expect(!listing("if (it.enabled) sum += it.price;"));
    try testing.expect(significant("const kit = @import(\"kit\");") == null);
}
