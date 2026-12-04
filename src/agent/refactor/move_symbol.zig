//! move_symbol（TS/JS）：把顶层声明挪到另一个文件（同 Rust 版 mat 的 refactor/declarations.rs 的 move_symbol）。
//! TS 7 的语言服务还没有“移到文件”，这里自己拼（合并文件就是把一个文件的声明都挪过去）：
//! 1. 声明连同上面的注释整行剪下，接到目标文件末尾（没有就新建）；
//! 2. 引用它的文件里，`import { … } from 'source'` / `export { … } from 'source'` 里挪走的名字分出来，改从目标文件导入（已经从目标导入的就并进去）；
//! 3. 挪走的代码用到的：源文件的导入照样带到目标文件（相对路径重算），源文件里没挪的顶层声明就从源文件导出、在目标文件导入；
//! 4. 源文件剩下的代码还在用挪走的名字时，源文件从目标文件导入它。
//! 写完让语言服务器看一遍这几个文件，有错误就列出来。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const tool = @import("../tool.zig");
const regex = @import("../files/regex.zig");
const text_mod = @import("../files/text.zig");
const lsp = @import("lsp.zig");
const edit = @import("edit.zig");
const decl = @import("declarations.zig");
const get = lsp.get;
const str = lsp.str;
const path = std.Io.Dir.path;

// ───────────── 正则的小包装 ─────────────

const Re = struct {
    re: regex.Regex,
    vm: regex.Vm,

    fn init(a: Allocator, pattern: []const u8) !Re {
        var re = try regex.Regex.compile(a, pattern, .{ .multi_line = true }, null);
        return .{ .re = re, .vm = try regex.Vm.init(a, &re) };
    }

    fn find(r: *Re, text: []const u8, start: usize) ?regex.Span {
        return r.re.find(&r.vm, text, start);
    }

    fn group(r: *Re, text: []const u8, i: usize) ?[]const u8 {
        const s = r.vm.caps[2 * i];
        const e = r.vm.caps[2 * i + 1];
        if (s == std.math.maxInt(usize) or e == std.math.maxInt(usize)) return null;
        return text[s..e];
    }
};

// ───────────── 导入语句 ─────────────

/// 一条具名导入 / 导出：`import type { a, b as c } from './x';`
const Statement = struct {
    start: usize,
    end: usize,
    is_export: bool,
    type_only: bool,
    items: []const []const u8,
    quote: u8,
    spec: []const u8,
    /// 原来是一项一行写的：改完还这么写
    multiline: bool,

    fn render(st: Statement, a: Allocator, items: []const []const u8, spec: []const u8) ![]const u8 {
        const kw = if (st.is_export) "export" else "import";
        const ty = if (st.type_only) " type" else "";
        // `import type { … }` 里的项不能再写 type
        var list: std.ArrayList([]const u8) = .empty;
        for (items) |i| {
            const t = std.mem.trim(u8, i, " ");
            try list.append(a, if (st.type_only and std.mem.startsWith(u8, t, "type ")) t[5..] else t);
        }
        if (st.multiline and list.items.len > 1) {
            var body: std.ArrayList(u8) = .empty;
            for (list.items) |i| try body.print(a, "  {s},\n", .{i});
            return a.print("{s}{s} {{\n{s}}} from {c}{s}{c};\n", .{ kw, ty, body.items, st.quote, spec, st.quote });
        }
        return a.print("{s}{s} {{ {s} }} from {c}{s}{c};\n", .{ kw, ty, try std.mem.join(a, ", ", list.items), st.quote, spec, st.quote });
    }
};

/// 导入项里导入的名字（`type a`、`a as b` → a）与本地名（b）
fn itemNames(item: []const u8) struct { imported: []const u8, local: []const u8 } {
    var t = std.mem.trim(u8, item, " ");
    if (std.mem.startsWith(u8, t, "type ")) t = std.mem.trim(u8, t[5..], " ");
    if (std.mem.find(u8, t, " as ")) |i| return .{ .imported = std.mem.trim(u8, t[0..i], " "), .local = std.mem.trim(u8, t[i + 4 ..], " ") };
    return .{ .imported = t, .local = t };
}

fn statements(a: Allocator, text: []const u8) ![]const Statement {
    var r = try Re.init(a, "^(import|export)(\\s+type)?\\s*\\{([^}]*)\\}\\s*from\\s*(['\"])([^'\"]+)['\"];?[ \\t]*(\\r?\\n)?");
    var out: std.ArrayList(Statement) = .empty;
    var at: usize = 0;
    while (r.find(text, at)) |m| {
        at = if (m.end > m.start) m.end else m.end + 1;
        const body = r.group(text, 3) orelse "";
        var items: std.ArrayList([]const u8) = .empty;
        var parts = std.mem.splitScalar(u8, body, ',');
        while (parts.next()) |p| {
            // 空白合成一个空格
            var parts_w: std.ArrayList([]const u8) = .empty;
            var ws = std.mem.tokenizeAny(u8, p, " \t\r\n");
            while (ws.next()) |w| try parts_w.append(a, w);
            if (parts_w.items.len > 0) try items.append(a, try std.mem.join(a, " ", parts_w.items));
        }
        try out.append(a, .{
            .start = m.start,
            .end = m.end,
            .is_export = std.mem.eql(u8, r.group(text, 1) orelse "", "export"),
            .type_only = r.group(text, 2) != null,
            .items = items.items,
            .quote = if (r.group(text, 4)) |q| q[0] else '\'',
            .spec = r.group(text, 5) orelse "",
            .multiline = std.mem.findScalar(u8, body, '\n') != null,
        });
        if (at > text.len) break;
    }
    return out.items;
}

/// 默认导入、命名空间导入：`import X from 'y'`、`import * as X from 'y'`（本地名、整句）
fn otherImports(a: Allocator, text: []const u8) ![]const [2][]const u8 {
    var r = try Re.init(a, "^import\\s+(?:type\\s+)?(?:\\*\\s+as\\s+)?([A-Za-z_$][\\w$]*)\\s+from\\s*['\"][^'\"]+['\"];?[ \\t]*\\r?\\n?");
    var out: std.ArrayList([2][]const u8) = .empty;
    var at: usize = 0;
    while (r.find(text, at)) |m| {
        try out.append(a, .{ r.group(text, 1) orelse "", text[m.start..m.end] });
        at = if (m.end > m.start) m.end else m.end + 1;
        if (at > text.len) break;
    }
    return out.items;
}

fn words(a: Allocator, text: []const u8) !std.StringHashMapUnmanaged(void) {
    var out: std.StringHashMapUnmanaged(void) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (std.ascii.isAlphabetic(c) or c == '_' or c == '$') {
            const s = i;
            while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_' or text[i] == '$')) i += 1;
            try out.put(a, text[s..i], {});
        } else i += 1;
    }
    return out;
}

// ───────────── 模块路径 ─────────────

fn exists(io: std.Io, p: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return st.kind != .directory;
}

/// 相对导入指向的文件（按 TS 的解析：补扩展名、.js 换成 .ts、目录的 index）
fn resolveSpec(a: Allocator, io: std.Io, from_file: []const u8, spec: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, spec, ".")) return null;
    const base = path.resolveAlloc(a, &.{ path.dirname(from_file) orelse ".", spec }) catch return null;
    var candidates: std.ArrayList([]const u8) = .empty;
    candidates.append(a, base) catch return null;
    const ext = path.extension(base);
    const stem = base[0 .. base.len - ext.len];
    for ([_][]const u8{ ".js", ".jsx", ".mjs", ".cjs" }) |e| if (std.mem.eql(u8, ext, e)) {
        for ([_][]const u8{ "ts", "tsx", "mts", "cts" }) |x| candidates.append(a, a.print("{s}.{s}", .{ stem, x }) catch return null) catch return null;
    };
    for ([_][]const u8{ "ts", "tsx", "mts", "cts", "js", "jsx", "mjs" }) |x| {
        candidates.append(a, a.print("{s}.{s}", .{ base, x }) catch return null) catch return null;
        candidates.append(a, a.print("{s}\\index.{s}", .{ base, x }) catch return null) catch return null;
    }
    for (candidates.items) |c| if (exists(io, c)) return c;
    return null;
}

/// from_file 里导入 target 用的写法：相对路径、去掉扩展名（原来的写法带 .js 就写 .js）
fn specFor(a: Allocator, from_file: []const u8, target: []const u8, like: ?[]const u8) ![]const u8 {
    var spec = try @import("zig_imports.zig").relative(a, path.dirname(from_file) orelse ".", target);
    const with_js = if (like) |l| std.mem.endsWith(u8, l, ".js") else false;
    const slash = if (std.mem.findScalarLast(u8, spec, '/')) |s| s + 1 else 0;
    if (std.mem.findScalarLast(u8, spec, '.')) |dot| if (dot > slash) {
        spec = if (with_js) try std.mem.concat(a, u8, &.{ spec[0..dot], ".js" }) else spec[0..dot];
    };
    if (!std.mem.startsWith(u8, spec, ".")) spec = try std.mem.concat(a, u8, &.{ "./", spec });
    return spec;
}

/// 文件开头的说明注释（/** … */）之后
fn headerEnd(text: []const u8) usize {
    const trimmed = std.mem.trimStart(u8, text, " \t\r\n");
    const lead = text.len - trimmed.len;
    if (std.mem.startsWith(u8, trimmed, "/*")) if (std.mem.find(u8, trimmed, "*/")) |e| {
        const after = lead + e + 2;
        return if (std.mem.findScalarPos(u8, text, after, '\n')) |i| i + 1 else text.len;
    };
    return 0;
}

fn replace(a: Allocator, text: *std.ArrayList(u8), start: usize, end: usize, with: []const u8) !void {
    try text.replaceRange(a, start, end - start, with);
}

/// 往文件里加导入：同一个模块已有同类的具名导入就并进去，否则插在最后一条导入后面（没有导入就在开头的说明注释后面）
fn addImport(a: Allocator, text: *std.ArrayList(u8), is_export: bool, type_only: bool, items: []const []const u8, spec: []const u8) !void {
    if (items.len == 0) return;
    for (try statements(a, text.items)) |st| if (std.mem.eql(u8, st.spec, spec) and st.is_export == is_export and st.type_only == type_only) {
        var merged: std.ArrayList([]const u8) = .empty;
        try merged.appendSlice(a, st.items);
        for (items) |item| {
            const dup = for (merged.items) |m| {
                if (std.mem.eql(u8, itemNames(m).local, itemNames(item).local)) break true;
            } else false;
            if (!dup) try merged.append(a, item);
        }
        return replace(a, text, st.start, st.end, try st.render(a, merged.items, st.spec));
    };
    const blank: Statement = .{ .start = 0, .end = 0, .is_export = is_export, .type_only = type_only, .items = &.{}, .quote = '\'', .spec = "", .multiline = false };
    const line = try blank.render(a, items, spec);
    // 最后一条导入的末尾
    var r = try regex.Regex.compile(a, "^import\\s[^;]*?['\"][^'\"]+['\"];?[ \\t]*\\r?\\n", .{ .multi_line = true, .dot_all = true }, null);
    var vm = try regex.Vm.init(a, &r);
    var at: ?usize = null;
    var from: usize = 0;
    while (r.find(&vm, text.items, from)) |m| {
        at = m.end;
        from = if (m.end > m.start) m.end else m.end + 1;
        if (from > text.items.len) break;
    }
    try text.insertSlice(a, at orelse headerEnd(text.items), line);
}

/// 一个文件里从 source 具名导入 / 再导出的 moved 名字改成从 target；返回有没有改到
fn retarget(a: Allocator, io: std.Io, text: *std.ArrayList(u8), file: []const u8, source: []const u8, target: []const u8, moved: *const std.StringHashMapUnmanaged(void)) !bool {
    var changed = false;
    const Addition = struct { is_export: bool, type_only: bool, items: []const []const u8, like: []const u8 };
    var additions: std.ArrayList(Addition) = .empty;
    const sts = try statements(a, text.items);
    // 从后往前改，前面的位置不变
    var k = sts.len;
    while (k > 0) {
        k -= 1;
        const st = sts[k];
        const f = resolveSpec(a, io, file, st.spec) orelse continue;
        if (!edit.samePath(f, source)) continue;
        var take: std.ArrayList([]const u8) = .empty;
        var keep: std.ArrayList([]const u8) = .empty;
        for (st.items) |i| if (moved.contains(itemNames(i).imported)) try take.append(a, i) else try keep.append(a, i);
        if (take.items.len == 0) continue;
        changed = true;
        const replacement = if (keep.items.len == 0) "" else try st.render(a, keep.items, st.spec);
        const spec = try specFor(a, file, target, st.spec);
        const merge = for (try statements(a, text.items)) |s| {
            if (s.is_export == st.is_export and s.type_only == st.type_only and std.mem.eql(u8, s.spec, spec)) break true;
        } else false;
        if (st.is_export and !merge) {
            // 再导出就放在原来那句的位置：index 的导出表各有顺序，不挤到文件开头
            var line_st = st;
            line_st.is_export = true;
            const moved_line = try line_st.render(a, take.items, spec);
            try replace(a, text, st.start, st.end, try std.mem.concat(a, u8, &.{ replacement, moved_line }));
        } else {
            try replace(a, text, st.start, st.end, replacement);
            try additions.append(a, .{ .is_export = st.is_export, .type_only = st.type_only, .items = take.items, .like = st.spec });
        }
    }
    for (additions.items) |ad| try addImport(a, text, ad.is_export, ad.type_only, ad.items, try specFor(a, file, target, ad.like));
    return changed;
}

/// 目标文件原来从源文件导入的挪走的名字：现在是自己的了，去掉
fn dropItems(a: Allocator, io: std.Io, text: *std.ArrayList(u8), target: []const u8, source: []const u8, moved: *const std.StringHashMapUnmanaged(void)) !void {
    const sts = try statements(a, text.items);
    var k = sts.len;
    while (k > 0) {
        k -= 1;
        const st = sts[k];
        if (st.is_export) continue;
        const f = resolveSpec(a, io, target, st.spec) orelse continue;
        if (!edit.samePath(f, source)) continue;
        var keep: std.ArrayList([]const u8) = .empty;
        for (st.items) |i| if (!moved.contains(itemNames(i).imported)) try keep.append(a, i);
        if (keep.items.len != st.items.len) try replace(a, text, st.start, st.end, if (keep.items.len == 0) "" else try st.render(a, keep.items, st.spec));
    }
}

/// 声明行（没写 export 的加 export 用）：`function f`、`const x`、`class C`、`interface I`、`type T`、`enum E`……
fn declPattern(a: Allocator, name: []const u8, with_indent: bool) ![]const u8 {
    const esc = try regex.escape(a, name);
    return a.print("^{s}((?:declare\\s+)?(?:async\\s+)?(?:function\\*?|const|let|var|class|abstract\\s+class|interface|type|enum)\\s+{s}\\b)", .{ if (with_indent) "([ \\t]*)" else "", esc });
}

pub fn moveSymbol(ctx: *tool.Ctx, server: *lsp.Server, source: []const u8, target: []const u8, names: []const []const u8, dry_run: bool, finish: anytype) ![]const u8 {
    const a = ctx.arena;
    const io = ctx.io;
    if (names.len == 0) return ctx.fail("要给 symbols（要挪的顶层声明的名字）", .{});
    if (lsp.Lang.of(source) != .typescript or lsp.Lang.of(target) != .typescript) return ctx.fail("move_symbol 目前只做 TS/JS 文件（Rust 用 rust-analyzer 的 actions，或者挪整个模块文件）", .{});
    if (edit.samePath(source, target)) return ctx.fail("源文件和目标文件是同一个", .{});
    const decls = try decl.Decls.load(ctx, server, source);
    const src_text = decls.text;

    // 声明在哪、谁在用（按试改名会动的地方算：TS 的 references 不含导入、再导出里的名字）
    var moved: std.ArrayList(decl.Span) = .empty;
    var refs: std.StringHashMapUnmanaged([]const decl.Use) = .empty;
    for (names) |name| {
        const sym = try decls.find(ctx, name);
        try moved.append(a, decls.span(sym) orelse return ctx.fail("`{s}` 是默认导出，先改成具名导出", .{name}));
        try refs.put(a, name, decls.usages(ctx, server, sym) catch &.{});
    }
    std.mem.sort(decl.Span, moved.items, {}, struct {
        fn lt(_: void, x: decl.Span, y: decl.Span) bool {
            return x.start < y.start;
        }
    }.lt);
    for (moved.items[0..moved.items.len -| 1], moved.items[@min(1, moved.items.len)..]) |p, q| if (q.start < p.end) return ctx.fail("`{s}` 和 `{s}` 写在同一个声明里：一起挪也得先拆成两句", .{ p.name, q.name });
    var moved_names: std.StringHashMapUnmanaged(void) = .empty;
    for (moved.items) |m| try moved_names.put(a, m.name, {});
    // 同一句里还有别的没挪的名字（`const a = 1, b = 2`）
    for (decls.symbols) |s| {
        const name = str(get(s, "name")) orelse "";
        if (moved_names.contains(name)) continue;
        const at = decls.pos(get(get(s, "selectionRange"), "start"));
        for (moved.items) |m| if (at >= m.start and at < m.end) return ctx.fail("`{s}` 和 `{s}` 在同一个声明里：一起挪（symbols 里加上 `{s}`），或者先拆开", .{ m.name, name, name });
    }

    // 挪走的代码、源文件剩下的
    var block: std.ArrayList(u8) = .empty;
    var rest: std.ArrayList(u8) = .empty;
    var pos: usize = 0;
    for (moved.items) |m| {
        try rest.appendSlice(a, src_text[pos..m.start]);
        try block.appendSlice(a, src_text[m.start..m.end]);
        if (!std.mem.endsWith(u8, src_text[m.start..m.end], "\n")) try block.append(a, '\n');
        try block.append(a, '\n');
        pos = m.end;
    }
    try rest.appendSlice(a, src_text[pos..]);
    const used_by_block = try words(a, block.items);

    // 剩下的源文件还在用的挪走的名字；引用它的别的文件
    var still_used: std.StringHashMapUnmanaged(void) = .empty;
    var importers: std.ArrayList([]const u8) = .empty;
    var it = refs.iterator();
    while (it.next()) |kv| for (kv.value_ptr.*) |u| {
        const file = lsp.fromUri(a, u.uri) catch continue;
        if (edit.samePath(file, source)) {
            const at = decls.pos(get(u.range, "start"));
            const in_moved = for (moved.items) |m| {
                if (at >= m.start and at < m.end) break true;
            } else false;
            if (!in_moved) try still_used.put(a, kv.key_ptr.*, {});
        } else {
            const dup = for (importers.items) |x| {
                if (edit.samePath(x, file)) break true;
            } else false;
            if (!dup) try importers.append(a, file);
        }
    };

    // 挪走的代码用到的源文件里没挪的顶层声明：从源文件导出、在目标文件导入
    var local_items: std.ArrayList([]const u8) = .empty;
    for (decls.symbols) |s| {
        const name = str(get(s, "name")) orelse continue;
        if (moved_names.contains(name) or !used_by_block.contains(name)) continue;
        var r = try Re.init(a, try declPattern(a, name, true));
        if (r.find(rest.items, 0) != null) {
            const whole_start = r.vm.caps[4];
            const line = if (std.mem.findScalarLast(u8, rest.items[0..whole_start], '\n')) |i| i + 1 else 0;
            if (std.mem.find(u8, rest.items[line..whole_start], "export") == null) try rest.insertSlice(a, whole_start, "export ");
        }
        // documentSymbol 的 kind 分不清类型别名和类：看声明
        var tr = try Re.init(a, try a.print("^\\s*(?:export\\s+)?(?:declare\\s+)?(?:type|interface)\\s+{s}\\b", .{try regex.escape(a, name)}));
        try local_items.append(a, if (tr.find(rest.items, 0) != null) try a.print("type {s}", .{name}) else name);
    }

    // 目标文件：原来的内容（去掉它从源文件导入的挪走的名字），接上挪走的代码，带上要的导入
    const target_exists = exists(io, target);
    var why: []const u8 = "";
    const target_file: ?text_mod.TextFile = if (target_exists) (text_mod.read(a, io, target, &why) catch return ctx.fail("读不了 {s}：{s}", .{ target, why })) else null;
    const target_crlf = if (target_file) |f| f.eol == .crlf else decls.crlf;
    var tgt: std.ArrayList(u8) = .empty;
    if (target_file) |f| try tgt.appendSlice(a, try std.mem.replaceOwned(u8, a, f.text, "\r\n", "\n"));
    try dropItems(a, io, &tgt, target, source, &moved_names);
    // 挪走的代码要导出：别的文件、源文件用到的，或者原来就导出
    for (moved.items) |m| {
        if (m.exported) continue;
        const used_elsewhere = for (refs.get(m.name) orelse &.{}) |u| {
            const f = lsp.fromUri(a, u.uri) catch continue;
            if (!edit.samePath(f, source)) break true;
        } else false;
        if (!still_used.contains(m.name) and !used_elsewhere) continue;
        var r = try Re.init(a, try declPattern(a, m.name, false));
        if (r.find(block.items, 0)) |found| try block.insertSlice(a, found.start, "export ");
    }
    // 源文件的导入里挪走的代码用到的
    for (try statements(a, src_text)) |st| {
        if (st.is_export) continue;
        var items: std.ArrayList([]const u8) = .empty;
        for (st.items) |i| if (used_by_block.contains(itemNames(i).local)) try items.append(a, i);
        if (items.items.len == 0) continue;
        const spec = if (resolveSpec(a, io, source, st.spec)) |file| blk: {
            if (edit.samePath(file, target)) continue;
            break :blk try specFor(a, target, file, st.spec);
        } else if (std.mem.startsWith(u8, st.spec, ".")) try specFor(a, target, try path.resolveAlloc(a, &.{ path.dirname(source) orelse ".", st.spec }), st.spec) else st.spec;
        try addImport(a, &tgt, false, st.type_only, items.items, spec);
    }
    for (try otherImports(a, src_text)) |oi| {
        if (!used_by_block.contains(oi[0]) or std.mem.find(u8, tgt.items, std.mem.trim(u8, oi[1], " \r\n")) != null) continue;
        var line: []const u8 = oi[1];
        var sr = try Re.init(a, "['\"]([^'\"]+)['\"]");
        if (sr.find(line, 0) != null) if (sr.group(line, 1)) |spec| if (std.mem.startsWith(u8, spec, ".")) {
            const file = resolveSpec(a, io, source, spec) orelse try path.resolveAlloc(a, &.{ path.dirname(source) orelse ".", spec });
            line = try std.mem.replaceOwned(u8, a, line, spec, try specFor(a, target, file, spec));
        };
        try tgt.insertSlice(a, headerEnd(tgt.items), line);
    }
    try addImport(a, &tgt, false, false, local_items.items, try specFor(a, target, source, null));
    // 导入都加好了再接上挪来的代码：不然新文件里代码上面的注释会被当成文件说明、导入插到它后面
    if (tgt.items.len > 0 and !std.mem.endsWith(u8, tgt.items, "\n\n")) try tgt.appendSlice(a, if (std.mem.endsWith(u8, tgt.items, "\n")) "\n" else "\n\n");
    try tgt.appendSlice(a, std.mem.trimEnd(u8, block.items, " \t\r\n"));
    try tgt.append(a, '\n');

    // 源文件：还用挪走的名字就从目标导入
    var still: std.ArrayList([]const u8) = .empty;
    for (moved.items) |m| if (still_used.contains(m.name)) try still.append(a, m.name);
    try addImport(a, &rest, false, false, still.items, try specFor(a, source, target, null));
    const rest_text = try collapse(a, rest.items);

    // 引用它的文件：从源文件导入 / 再导出的挪走的名字改从目标文件来
    const Other = struct { file: []const u8, text: []const u8 };
    var others: std.ArrayList(Other) = .empty;
    var warnings: std.ArrayList([]const u8) = .empty;
    for (importers.items) |file| {
        if (edit.samePath(file, target)) continue;
        const original_tf = text_mod.read(a, io, file, &why) catch continue;
        const original = try std.mem.replaceOwned(u8, a, original_tf.text, "\r\n", "\n");
        var updated: std.ArrayList(u8) = .empty;
        try updated.appendSlice(a, original);
        const moved_here = try retarget(a, io, &updated, file, source, target, &moved_names);
        const has_star = std.mem.find(u8, updated.items, "export *") != null;
        if (!moved_here and !has_star) try warnings.append(a, try a.print("{s} 用到了挪走的名字，但不是从源文件具名导入的（默认导入、命名空间、动态 import、别名路径），没改", .{ctx.ws.show(a, file)}));
        if (has_star) try warnings.append(a, try a.print("{s} 有 `export *`：要是从源文件 export * 的，挪走的名字不再从这里导出，要的话加上目标文件的 export *", .{ctx.ws.show(a, file)}));
        if (!std.mem.eql(u8, updated.items, original)) try others.append(a, .{ .file = file, .text = if (original_tf.eol == .crlf) try text_mod.convertEol(a, updated.items, .crlf) else updated.items });
    }

    // 攒成改动
    var plan: edit.Plan = .init(a, io);
    const fail = struct {
        fn f(c: *tool.Ctx, p: *edit.Plan, e: anyerror) anyerror {
            return if (e == error.PlanFailed) c.fail("{s}", .{p.why}) else e;
        }
    }.f;
    plan.setText(source, if (decls.crlf) try text_mod.convertEol(a, rest_text, .crlf) else rest_text) catch |e| return fail(ctx, &plan, e);
    plan.setText(target, if (target_crlf) try text_mod.convertEol(a, tgt.items, .crlf) else tgt.items) catch |e| return fail(ctx, &plan, e);
    for (others.items) |o| plan.setText(o.file, o.text) catch |e| return fail(ctx, &plan, e);
    var what: std.ArrayList([]const u8) = .empty;
    for (moved.items) |m| try what.append(a, m.name);
    const head = try a.print("挪 {s} 从 {s} 到 {s}{s}", .{ try std.mem.join(a, "、", what.items), ctx.ws.show(a, source), ctx.ws.show(a, target), if (target_exists) "" else "（新建）" });
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, try finish(ctx, head, &plan, &.{server}, dry_run));
    for (warnings.items) |w| try out.print(a, "注意：{s}\n", .{w});
    if (!dry_run) {
        var files: std.ArrayList([]const u8) = .empty;
        try files.appendSlice(a, &.{ source, target });
        for (others.items) |o| try files.append(a, o.file);
        try out.appendSlice(a, try decl.checkFiles(ctx, server, files.items));
    }
    return out.items;
}

fn collapse(a: Allocator, t: []const u8) ![]const u8 {
    return decl.collapseBlankLines(a, t);
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "move_symbol：真起 TS 7 的 tsc --lsp，挪函数到新文件、引用它的改从新文件导入" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    const a = ctx.arena;
    try f.write("tsconfig.json", "{ \"compilerOptions\": { \"strict\": true, \"module\": \"esnext\", \"target\": \"es2022\", \"moduleResolution\": \"bundler\", \"noEmit\": true }, \"include\": [\"*.ts\"] }\n");
    try f.write("package.json", "{ \"name\": \"x\", \"type\": \"module\" }\n");
    try f.write("a.ts", "const base = 10;\n\n/** 加上 base */\nexport function helper(n: number): number {\n  return n + base;\n}\n\nexport const other = 1;\n");
    try f.write("b.ts", "import { helper, other } from './a';\n\nconsole.log(helper(other));\n");
    const src = try path.join(a, &.{ ctx.ws.root, "a.ts" });
    var why: []const u8 = "";
    const server = ctx.service(lsp.Servers).get(a, .typescript, src, &why) orelse return error.SkipZigTest;
    const out = moveSymbol(ctx, server, src, try path.join(a, &.{ ctx.ws.root, "c.ts" }), &.{"helper"}, false, @import("refactor.zig").finishForTests) catch |e| {
        std.debug.print("{s}\n", .{ctx.message});
        return e;
    };
    errdefer std.debug.print("{s}\n", .{out});
    const b = try f.read("b.ts");
    errdefer std.debug.print("b.ts:\n{s}\n", .{b});
    try testing.expect(std.mem.find(u8, b, "import { other } from './a';") != null);
    try testing.expect(std.mem.find(u8, b, "import { helper } from './c';") != null);
    const c = try f.read("c.ts");
    errdefer std.debug.print("c.ts:\n{s}\n", .{c});
    try testing.expect(std.mem.find(u8, c, "import { base } from './a';") != null);
    try testing.expect(std.mem.find(u8, c, "/** 加上 base */\nexport function helper") != null);
    const a2 = try f.read("a.ts");
    try testing.expect(std.mem.find(u8, a2, "export const base = 10;") != null);
    try testing.expect(std.mem.find(u8, a2, "helper") == null);
}

test "导入语句：解析、合并、相对写法" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "import { a, type B, c as d } from './x';\nexport { a } from \"./x\";\nimport Y from 'y';\n";
    const st = try statements(a, text);
    try testing.expectEqual(@as(usize, 2), st.len);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "a", "type B", "c as d" }), st[0].items);
    try testing.expect(st[1].is_export and st[1].quote == '"');
    try testing.expectEqualStrings("B", itemNames("type B").imported);
    try testing.expectEqualStrings("d", itemNames("c as d").local);
    var t: std.ArrayList(u8) = .empty;
    try t.appendSlice(a, "/** 说明 */\nimport { a } from './x';\n\nconst z = 1;\n");
    try addImport(a, &t, false, false, &.{"b"}, "./x");
    try testing.expectEqualStrings("/** 说明 */\nimport { a, b } from './x';\n\nconst z = 1;\n", t.items);
    try addImport(a, &t, false, true, &.{"type C"}, "./c");
    try testing.expect(std.mem.find(u8, t.items, "import { a, b } from './x';\nimport type { C } from './c';\n") != null);
    try testing.expectEqualStrings("./b", try specFor(a, "C:\\p\\src\\charts\\a.ts", "C:\\p\\src\\charts\\b.tsx", null));
    try testing.expectEqualStrings("../utils/x/c", try specFor(a, "C:\\p\\src\\charts\\a.ts", "C:\\p\\src\\utils\\x\\c.ts", null));
    try testing.expectEqualStrings("./b.js", try specFor(a, "C:\\p\\src\\charts\\a.ts", "C:\\p\\src\\charts\\b.ts", "./old.js"));
}
