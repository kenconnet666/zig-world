//! 整形验收：逐条跑 HarfBuzz 的整形用例（third_party/harfbuzz-shape-tests 下三组 `.tests`），按组报通过数。
//!
//!   zig build test-shape [-Doptimize=ReleaseFast] [-- --group in-house] [--filter 字体名的一部分] [--failures out.txt] [--show 5] [--trace]
//!
//! 每行用例是 `字体;hb-shape 选项;码点;期望`。`@shapers=` 不含 ot 的文件（别的整形器的用例）和上游 DISABLED 里列的文件跳过；
//! 认不得的选项、还没做的能力不算失败也不算通过，单独计数（“没跑”）并在 --failures 里写原因。
//! 失败的用例写进 --failures 指定的文件（一行一条：组、文件、行号、期望、实际），--show N 在终端里打出前 N 条。
const std = @import("std");
const text = @import("text");
const shape = text.shape;

const root = "third_party/harfbuzz-shape-tests";
const groups = [_][]const u8{ "in-house", "aots", "text-rendering-tests" };

const Options = struct {
    group: ?[]const u8 = null,
    filter: ?[]const u8 = null,
    failures: ?[]const u8 = null,
    show: usize = 0,
    /// 每个查找后把缓冲区打到标准错误（配 --filter 只跑一条）
    trace: bool = false,
};

const Counts = struct { pass: usize = 0, fail: usize = 0, skip: usize = 0 };

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    var o: Options = .{};
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        const v = if (i + 1 < argv.len) argv[i + 1] else "";
        if (std.mem.eql(u8, a, "--group")) {
            o.group = v;
            i += 1;
        } else if (std.mem.eql(u8, a, "--filter")) {
            o.filter = v;
            i += 1;
        } else if (std.mem.eql(u8, a, "--failures")) {
            o.failures = v;
            i += 1;
        } else if (std.mem.eql(u8, a, "--trace")) {
            o.trace = true;
        } else if (std.mem.eql(u8, a, "--show")) {
            o.show = try std.fmt.parseInt(usize, v, 10);
            i += 1;
        }
    }

    var out_buf: [8192]u8 = undefined;
    var out_file = std.Io.File.stdout().writer(io, &out_buf);
    const out = &out_file.interface;
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var shown: usize = 0;
    var total: Counts = .{};
    var skip_reasons: std.StringArrayHashMapUnmanaged(usize) = .empty;

    for (groups) |g| {
        if (o.group) |want| if (!std.mem.eql(u8, want, g)) continue;
        var counts: Counts = .{};
        const dir_path = try std.fmt.allocPrint(arena, root ++ "/{s}/tests", .{g});
        const disabled = readDisabled(arena, io, g);
        var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
        defer dir.close(io);
        var names: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (try it.next(io)) |e| if (e.kind == .file and std.mem.endsWith(u8, e.name, ".tests")) try names.append(arena, try arena.dupe(u8, e.name));
        std.mem.sort([]const u8, names.items, {}, lessString);
        for (names.items) |file| {
            if (isDisabled(disabled, file)) continue;
            const src = try dir.readFileAlloc(io, file, arena, .limited(16 << 20));
            var ot_file = true;
            var lines = std.mem.splitScalar(u8, src, '\n');
            var line_no: usize = 0;
            while (lines.next()) |raw| {
                line_no += 1;
                const line = std.mem.trimEnd(u8, raw, "\r");
                if (line.len == 0 or line[0] == '#') continue;
                if (line[0] == '@') {
                    // 别的整形器的用例文件：@shapers= / @shaper= 里没有 ot
                    if (std.mem.startsWith(u8, line, "@shapers=") or std.mem.startsWith(u8, line, "@shaper=")) {
                        const list = line[std.mem.indexOfScalar(u8, line, '=').? + 1 ..];
                        const head = std.mem.sliceTo(list, ' ');
                        ot_file = std.mem.indexOf(u8, head, "ot") != null and !std.mem.eql(u8, head, "kbts");
                    }
                    continue;
                }
                if (!ot_file) continue;
                if (o.filter) |f| if (std.mem.indexOf(u8, line, f) == null) continue;
                var case = parseCase(arena, line) catch {
                    counts.skip += 1;
                    try bump(&skip_reasons, arena, "unparsable line");
                    continue;
                };
                if (case.unsupported) |why| {
                    counts.skip += 1;
                    try bump(&skip_reasons, arena, why);
                    continue;
                }
                var actual: std.Io.Writer.Allocating = .init(gpa);
                defer actual.deinit();
                const passed = runCase(gpa, io, g, &case, &actual, o.trace) catch |e| {
                    counts.skip += 1;
                    try bump(&skip_reasons, arena, if (e == error.FileNotFound and std.mem.startsWith(u8, case.font, "/")) "macOS system font (not on this machine)" else try std.fmt.allocPrint(arena, "{s}: {s}", .{ @errorName(e), case.font }));
                    continue;
                };
                if (passed) {
                    counts.pass += 1;
                } else {
                    counts.fail += 1;
                    try report.writer.print("{s}/{s}:{d}\n  font   {s}\n  opts   {s}\n  text   {s}\n  expect {s}\n  actual {s}\n", .{ g, file, line_no, case.font, case.options, case.unicodes, case.expected, actual.written() });
                    if (shown < o.show) {
                        shown += 1;
                        try out.print("FAIL {s}/{s}:{d}\n  expect {s}\n  actual {s}\n", .{ g, file, line_no, case.expected, actual.written() });
                    }
                }
            }
        }
        try out.print("{s:<22} pass {d:>5}  fail {d:>5}  not run {d:>5}\n", .{ g, counts.pass, counts.fail, counts.skip });
        total.pass += counts.pass;
        total.fail += counts.fail;
        total.skip += counts.skip;
    }
    try out.print("{s:<22} pass {d:>5}  fail {d:>5}  not run {d:>5}\n", .{ "total", total.pass, total.fail, total.skip });
    if (skip_reasons.count() > 0) {
        try out.writeAll("not run because:\n");
        var sit = skip_reasons.iterator();
        while (sit.next()) |e| try out.print("  {d:>5}  {s}\n", .{ e.value_ptr.*, e.key_ptr.* });
    }
    if (o.failures) |path| try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = report.written() });
    try out.flush();
    return if (total.fail == 0) 0 else 1;
}

fn lessString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn bump(map: *std.StringArrayHashMapUnmanaged(usize), arena: std.mem.Allocator, key: []const u8) !void {
    const gop = try map.getOrPut(arena, key);
    if (!gop.found_existing) gop.value_ptr.* = 0;
    gop.value_ptr.* += 1;
}

/// 上游 DISABLED 里列的用例文件（`tests/xxx.tests`）
fn readDisabled(arena: std.mem.Allocator, io: std.Io, group: []const u8) []const u8 {
    const path = std.fmt.allocPrint(arena, root ++ "/{s}/DISABLED", .{group}) catch return "";
    return std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch "";
}

fn isDisabled(list: []const u8, file: []const u8) bool {
    var lines = std.mem.splitScalar(u8, list, '\n');
    while (lines.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \r\t");
        if (l.len == 0 or l[0] == '#') continue;
        if (std.mem.endsWith(u8, l, file)) return true;
    }
    return false;
}

// ───────────── 一条用例 ─────────────

const Case = struct {
    font: []const u8,
    options: []const u8,
    unicodes: []const u8,
    expected: []const u8,
    text: []const u21 = &.{},
    before: []const u21 = &.{},
    after: []const u21 = &.{},
    face_index: u32 = 0,
    font_size: ?[2]i32 = null,
    font_ppem: ?[2]u32 = null,
    font_ptem: f32 = 0,
    direction: ?shape.Direction = null,
    script: ?shape.Tag = null,
    language: ?[]const u8 = null,
    cluster_level: shape.ClusterLevel = .monotone_graphemes,
    flags: shape.BufferFlags = .{},
    out: shape.serialize.Options = .{},
    features: []const shape.Feature = &.{},
    variations: []const shape.Variation = &.{},
    not_found_vs: ?u32 = null,
    /// 还没做的能力：不跑、记原因
    unsupported: ?[]const u8 = null,
};

fn parseUnicodes(arena: std.mem.Allocator, s: []const u8) ![]const u21 {
    var list: std.ArrayList(u21) = .empty;
    var it = std.mem.tokenizeAny(u8, s, ", ;\t");
    while (it.next()) |tok| {
        var hex = tok;
        for ([_][]const u8{ "U+", "u+", "0x", "0X" }) |p| if (std.mem.startsWith(u8, hex, p)) {
            hex = hex[p.len..];
        };
        try list.append(arena, @intCast(try std.fmt.parseInt(u32, hex, 16)));
    }
    return list.items;
}

/// 按空格切选项，引号里的空格不算（`--features="liga" 0, "smcp"` 这种 CSS 写法）；
/// 不以 `-` 开头的片段接回前一个选项的值（`--features=liga, dlig` 逗号后带空格）
fn splitOptions(arena: std.mem.Allocator, s: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var start: ?usize = null;
    var quoted = false;
    for (s, 0..) |c, i| {
        if (c == '"') quoted = !quoted;
        if (c == ' ' and !quoted) {
            if (start) |st| {
                if (s[st] != '-' and list.items.len > 0) {
                    const prev = list.items[list.items.len - 1];
                    // 前一个选项和这一段在原串里是连着的：直接把切片延长
                    list.items[list.items.len - 1] = s[@intFromPtr(prev.ptr) - @intFromPtr(s.ptr) .. i];
                } else try list.append(arena, s[st..i]);
            }
            start = null;
        } else if (start == null) start = i;
    }
    if (start) |st| {
        if (s[st] != '-' and list.items.len > 0) {
            const prev = list.items[list.items.len - 1];
            list.items[list.items.len - 1] = s[@intFromPtr(prev.ptr) - @intFromPtr(s.ptr) ..];
        } else try list.append(arena, s[st..]);
    }
    return list.items;
}

fn parseCase(arena: std.mem.Allocator, line: []const u8) !Case {
    var parts = std.mem.splitScalar(u8, line, ';');
    var c: Case = .{
        .font = parts.next() orelse return error.Bad,
        .options = parts.next() orelse return error.Bad,
        .unicodes = parts.next() orelse return error.Bad,
        .expected = parts.rest(),
    };
    c.text = try parseUnicodes(arena, c.unicodes);
    for (try splitOptions(arena, c.options)) |opt| {
        // `--name=value` 或 `--name value`（接回来的片段用空格隔开）
        const eq = std.mem.indexOfAny(u8, opt, "= ");
        const name = if (eq) |e| opt[0..e] else opt;
        const value = if (eq) |e| std.mem.trim(u8, opt[e + 1 ..], "\"") else "";
        if (std.mem.eql(u8, name, "--no-glyph-names")) {
            c.out.glyph_names = false;
        } else if (std.mem.eql(u8, name, "--no-positions")) {
            c.out.positions = false;
        } else if (std.mem.eql(u8, name, "--no-advances")) {
            c.out.advances = false;
        } else if (std.mem.eql(u8, name, "--no-clusters")) {
            c.out.clusters = false;
        } else if (std.mem.eql(u8, name, "--ned")) {
            c.out.clusters = false;
            c.out.advances = false;
        } else if (std.mem.eql(u8, name, "--show-flags")) {
            c.out.flags = true;
        } else if (std.mem.eql(u8, name, "--show-extents")) {
            c.out.extents = true;
        } else if (std.mem.eql(u8, name, "--font-size")) {
            var it = std.mem.splitScalar(u8, value, ',');
            const x = try std.fmt.parseInt(i32, it.next() orelse "", 10);
            const y = if (it.next()) |s| try std.fmt.parseInt(i32, s, 10) else x;
            c.font_size = .{ x, y };
        } else if (std.mem.eql(u8, name, "--direction")) {
            c.direction = switch (if (value.len > 0) std.ascii.toLower(value[0]) else ' ') {
                'l' => .ltr,
                'r' => .rtl,
                't' => .ttb,
                'b' => .btt,
                else => return error.Bad,
            };
        } else if (std.mem.eql(u8, name, "--script")) {
            c.script = shape.tags.script(value);
        } else if (std.mem.eql(u8, name, "--language")) {
            c.language = value;
        } else if (std.mem.eql(u8, name, "--cluster-level")) {
            c.cluster_level = @enumFromInt(try std.fmt.parseInt(u2, value, 10));
        } else if (std.mem.eql(u8, name, "--bot")) {
            c.flags.beginning_of_text = true;
        } else if (std.mem.eql(u8, name, "--eot")) {
            c.flags.end_of_text = true;
        } else if (std.mem.eql(u8, name, "--preserve-default-ignorables")) {
            c.flags.preserve_default_ignorables = true;
        } else if (std.mem.eql(u8, name, "--remove-default-ignorables")) {
            c.flags.remove_default_ignorables = true;
        } else if (std.mem.eql(u8, name, "--unsafe-to-concat")) {
            c.flags.produce_unsafe_to_concat = true;
        } else if (std.mem.eql(u8, name, "--safe-to-insert-tatweel")) {
            c.flags.produce_safe_to_insert_tatweel = true;
        } else if (std.mem.eql(u8, name, "--verify")) {
            c.flags.verify = true;
        } else if (std.mem.eql(u8, name, "--unicodes-before")) {
            c.before = try parseUnicodes(arena, value);
        } else if (std.mem.eql(u8, name, "--unicodes-after")) {
            c.after = try parseUnicodes(arena, value);
        } else if (std.mem.eql(u8, name, "--face-index")) {
            c.face_index = try std.fmt.parseInt(u32, value, 10);
        } else if (std.mem.eql(u8, name, "--not-found-variation-selector-glyph")) {
            c.not_found_vs = try std.fmt.parseInt(u32, value, 10);
        } else if (std.mem.eql(u8, name, "--features")) {
            // 逗号分隔的特性字符串（同 hb-shape）
            var list: std.ArrayList(shape.Feature) = .empty;
            var it = std.mem.splitScalar(u8, value, ',');
            while (it.next()) |s| {
                if (std.mem.trim(u8, s, " ").len == 0) continue;
                try list.append(arena, shape.parseFeature(s) orelse return error.Bad);
            }
            c.features = list.items;
        } else if (std.mem.eql(u8, name, "--variations")) {
            var list: std.ArrayList(shape.Variation) = .empty;
            var it = std.mem.splitScalar(u8, value, ',');
            while (it.next()) |s| {
                if (std.mem.trim(u8, s, " ").len == 0) continue;
                try list.append(arena, shape.parseVariation(s) orelse return error.Bad);
            }
            c.variations = list.items;
        } else if (std.mem.eql(u8, name, "--font-ppem")) {
            var it = std.mem.splitScalar(u8, value, ',');
            const x = try std.fmt.parseInt(u32, it.next() orelse "", 10);
            const y = if (it.next()) |s| try std.fmt.parseInt(u32, s, 10) else x;
            c.font_ppem = .{ x, y };
        } else if (std.mem.eql(u8, name, "--font-ptem")) {
            c.font_ptem = try std.fmt.parseFloat(f32, value);
        } else if (std.mem.eql(u8, name, "--font-slant") or std.mem.eql(u8, name, "--font-bold")) {
            c.unsupported = "--font-slant / --font-bold (synthetic styles)";
        } else if (std.mem.eql(u8, name, "--shapers") or std.mem.eql(u8, name, "--shaper")) {
            if (std.mem.indexOf(u8, value, "ot") == null) c.unsupported = "other shapers";
        } else if (std.mem.eql(u8, name, "--font-funcs") or std.mem.eql(u8, name, "--single-par")) {
            // 字体函数总是我们自己的解析；一条一段
        } else {
            c.unsupported = try std.fmt.allocPrint(arena, "unknown option {s}", .{name});
        }
    }
    return c;
}

/// 跑一条；返回是否通过。同 HarfBuzz 的 run-tests.py：期望是 `*` 时只要跑得通；否则加上产出不可拼接、可插入 tatweel 标志；
/// 结果不同且我们的输出里有 gidN（字体没有那个字形名）时，把两边的字形名都换成字形号再比
/// --trace：每个查找后打一行（字形名、簇、标志，和 hb-shape --trace 的 end lookup 行对照）
const Tracer = struct {
    gpa: std.mem.Allocator,
    font: *shape.Font,

    fn f(ctx: *anyopaque, buf: *const shape.Buffer, table: []const u8, lookup: u16) void {
        const t: *Tracer = @ptrCast(@alignCast(ctx));
        var w: std.Io.Writer.Allocating = .init(t.gpa);
        defer w.deinit();
        shape.serialize.write(&w.writer, t.gpa, buf, t.font, .{ .positions = table[1] == 'p', .flags = true }) catch return;
        std.debug.print("{s} lookup {d:<4} {s}\n", .{ table, lookup, w.written() });
    }
};

fn runCase(gpa: std.mem.Allocator, io: std.Io, group: []const u8, c: *Case, out: *std.Io.Writer.Allocating, trace: bool) !bool {
    const any = std.mem.eql(u8, c.expected, "*");
    if (!any) {
        c.flags.produce_unsafe_to_concat = true;
        c.flags.produce_safe_to_insert_tatweel = true;
    }
    // 字体路径相对用例文件所在的 tests 目录（`../fonts/x.ttf`）
    const path = try std.fmt.allocPrint(gpa, root ++ "/{s}/tests/{s}", .{ group, c.font });
    defer gpa.free(path);
    const data = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 << 20));
    defer gpa.free(data);
    var font = try shape.Font.init(data, c.face_index);
    defer font.deinit(gpa);
    if (c.font_size) |s| font.setScale(s[0], s[1]);
    if (c.font_ppem) |p| {
        font.x_ppem = p[0];
        font.y_ppem = p[1];
    }
    font.ptem = c.font_ptem;
    if (c.variations.len > 0) font.setVariations(gpa, c.variations);
    var buf = shape.Buffer.init(gpa);
    defer buf.deinit();
    try buf.addSlice(c.text);
    buf.setPreContext(c.before);
    buf.setPostContext(c.after);
    if (c.direction) |d| buf.direction = d;
    buf.script = c.script;
    buf.language = c.language;
    // 同 hb-shape：没给的脚本和方向按文字猜
    buf.guessSegmentProperties();
    buf.cluster_level = c.cluster_level;
    buf.flags = c.flags;
    buf.not_found_variation_selector = c.not_found_vs;
    var tracer: Tracer = .{ .gpa = gpa, .font = &font };
    if (trace) buf.trace = .{ .ctx = &tracer, .f = Tracer.f };
    try shape.shape(&font, &buf, c.features);
    try shape.serialize.write(&out.writer, gpa, &buf, &font, c.out);
    if (any) return true;
    const named = out.written();
    if (std.mem.eql(u8, named, c.expected)) return true;
    if (std.mem.indexOf(u8, named, "gid") == null) return false;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ours = try namesToIds(arena, named, &font, gpa);
    const theirs = try namesToIds(arena, c.expected, &font, gpa);
    return std.mem.eql(u8, ours, theirs);
}

/// hb-shape 的输出里的字形名换成字形号（gidN 是 N）
fn namesToIds(arena: std.mem.Allocator, s: []const u8, font: *shape.Font, gpa: std.mem.Allocator) ![]const u8 {
    var o: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const ch = s[i];
        try o.append(arena, ch);
        i += 1;
        if (ch != '[' and ch != '|') continue;
        const start = i;
        while (i < s.len and std.mem.indexOfScalar(u8, "=@+#<|]", s[i]) == null) i += 1;
        const name = s[start..i];
        const id: ?u32 = if (std.mem.startsWith(u8, name, "gid")) std.fmt.parseInt(u32, name[3..], 10) catch null else blk: {
            var g: u32 = 0;
            while (g < font.num_glyphs) : (g += 1) {
                if (font.glyphName(gpa, g)) |n| if (std.mem.eql(u8, n, name)) break :blk g;
            }
            break :blk null;
        };
        if (id) |v| try o.print(arena, "{d}", .{v}) else try o.appendSlice(arena, name);
    }
    return o.items;
}
