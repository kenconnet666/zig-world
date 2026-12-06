//! JSON / JSONC 的语言服务（用户 2026-12-04 要求 md、json 等编辑器支持；IDE 的通用编辑器打开 .json / .jsonc 时用）：
//! 按文档里的 `$schema`（相对文档所在目录的路径）做校验、悬停说明和补全。
//!
//!   var svc: json.Service = .{ .gpa = gpa };
//!   const diags = svc.diagnostics(doc_path, text);              // 语法错误、不认识的键、类型不对、不在可选值里、缺必填的键
//!   const hover = svc.hover(a, doc_path, text, at);              // 键或值的说明（schema 的 description，有枚举时列出可选值）
//!   const items = svc.complete(a, doc_path, text, caret, from);  // 键名（还没写的）、枚举值
//!
//! 自己定的：只认 JSON Schema 常用的部分——type、properties、additionalProperties、items、enum、required、description、
//! $ref（文档内的 #/...）、anyOf / oneOf / allOf；pattern、范围、格式不查。schema 文件按路径和修改时间缓存；
//! 文档按文字的散列缓存解析和校验结果（每帧画都要，打字时才重算）。http 的 schema 不下载。
const std = @import("std");
const Allocator = std.mem.Allocator;
const jsonc = @import("core").jsonc;
const kit = @import("kit");
const CE = kit.code_editor;
const Value = jsonc.Value;

pub const Service = struct {
    gpa: Allocator,
    /// 读过的 schema：路径 → 内容（各自的 arena）
    schemas: std.StringHashMapUnmanaged(*Schema) = .empty,
    /// 上次分析的文档：路径和文字的散列、解析结果、诊断（都在 doc_arena 里）
    doc_hash: ?u64 = null,
    doc_arena: ?std.heap.ArenaAllocator = null,
    doc: ?Value = null,
    schema: ?*Schema = null,
    diags: []const CE.Diagnostic = &.{},

    const Schema = struct { arena: std.heap.ArenaAllocator, root: Value, mtime: i96 };

    pub fn deinit(s: *Service) void {
        var it = s.schemas.iterator();
        while (it.next()) |e| {
            s.gpa.free(e.key_ptr.*);
            e.value_ptr.*.arena.deinit();
            s.gpa.destroy(e.value_ptr.*);
        }
        s.schemas.deinit(s.gpa);
        if (s.doc_arena) |*a| a.deinit();
    }

    fn io() std.Io {
        return std.Io.Threaded.global_single_threaded.io();
    }

    /// 解析文档、找 schema、校验（文字没变就用上次的）
    fn analyze(s: *Service, path: []const u8, text: []const u8) void {
        var h = std.hash.Wyhash.init(0);
        h.update(path);
        h.update(text);
        const hash = h.final();
        if (s.doc_hash == hash) return;
        s.doc_hash = hash;
        if (s.doc_arena) |*a| a.deinit();
        s.doc_arena = .init(s.gpa);
        const a = s.doc_arena.?.allocator();
        s.doc = null;
        s.schema = null;
        var out: std.ArrayList(CE.Diagnostic) = .empty;
        var diag: jsonc.Diagnostic = .{};
        s.doc = jsonc.parse(a, text, &diag) catch |e| {
            if (e == error.SyntaxError) {
                const at = offsetOf(text, diag.line, diag.column);
                out.append(a, .{ .start = at, .end = at, .message = a.dupe(u8, diag.message()) catch "语法错误" }) catch {};
            }
            s.diags = out.items;
            return;
        };
        if (s.doc.?.get("$schema")) |ref| if (ref.data == .string) {
            s.schema = s.load(path, ref.data.string);
        };
        if (s.schema) |sc| {
            var v: Validator = .{ .a = a, .root = &sc.root, .text = text, .out = &out };
            v.check(&sc.root, &s.doc.?);
        }
        s.diags = out.items;
    }

    /// 读 schema 文件（相对文档所在的目录）；改过了重读
    fn load(s: *Service, doc_path: []const u8, ref: []const u8) ?*Schema {
        if (std.mem.startsWith(u8, ref, "http://") or std.mem.startsWith(u8, ref, "https://")) return null;
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&buf);
        const dir = std.Io.Dir.path.dirname(doc_path) orelse ".";
        const path = std.Io.Dir.path.resolveAlloc(fba.allocator(), &.{ dir, ref }) catch return null;
        const st = std.Io.Dir.cwd().statFile(io(), path, .{}) catch |e| {
            std.log.warn("json schema {s}: {t}", .{ path, e });
            return null;
        };
        if (s.schemas.get(path)) |sc| {
            if (sc.mtime == st.mtime.nanoseconds) return sc;
            _ = s.schemas.remove(path);
        }
        const sc = s.gpa.create(Schema) catch return null;
        sc.* = .{ .arena = .init(s.gpa), .root = undefined, .mtime = st.mtime.nanoseconds };
        const a = sc.arena.allocator();
        const text = std.Io.Dir.cwd().readFileAlloc(io(), path, a, .limited(64 << 20)) catch |e| {
            std.log.warn("json schema {s}: {t}", .{ path, e });
            sc.arena.deinit();
            s.gpa.destroy(sc);
            return null;
        };
        var diag: jsonc.Diagnostic = .{};
        sc.root = jsonc.parse(a, text, &diag) catch {
            std.log.warn("json schema {s}:{f}", .{ path, diag });
            sc.arena.deinit();
            s.gpa.destroy(sc);
            return null;
        };
        const key = s.gpa.dupe(u8, path) catch return null;
        s.schemas.put(s.gpa, key, sc) catch {
            s.gpa.free(key);
            return null;
        };
        return sc;
    }

    /// 文档的诊断（结果归 Service，下一次调用前有效）
    pub fn diagnostics(s: *Service, path: []const u8, text: []const u8) []const CE.Diagnostic {
        s.analyze(path, text);
        return s.diags;
    }

    /// at 处的键或值的说明
    pub fn hover(s: *Service, a: Allocator, path: []const u8, text: []const u8, at: u32) ?CE.Hover {
        s.analyze(path, text);
        const sc = s.schema orelse return null;
        const doc = &(s.doc orelse return null);
        const hit = find(&sc.root, &sc.root, doc, text, at) orelse return null;
        const schema = hit.schema orelse return null;
        const desc = description(&sc.root, schema) orelse "";
        var doc_text: std.ArrayList(u8) = .empty;
        doc_text.appendSlice(a, desc) catch {};
        if (enumValues(&sc.root, schema)) |values| {
            doc_text.appendSlice(a, if (desc.len > 0) "\n\n可选值：" else "可选值：") catch {};
            for (values, 0..) |ev, i| {
                if (i > 0) doc_text.appendSlice(a, "、") catch {};
                doc_text.appendSlice(a, literal(ev)) catch {};
            }
        }
        if (doc_text.items.len == 0) return null;
        return .{ .at = at, .text = hit.key orelse "", .doc = doc_text.items };
    }

    /// 补全：光标在对象的键的位置时是还没写的键名，在值的位置时是枚举值；from 是光标前那个词的起点
    pub fn complete(s: *Service, a: Allocator, path: []const u8, text: []const u8, caret: u32, from: u32) []const CE.Completion.Item {
        s.analyze(path, text);
        const sc = s.schema orelse return &.{};
        const doc = &(s.doc orelse return &.{});
        const quoted = from > 0 and text[from - 1] == '"';
        var out: std.ArrayList(CE.Completion.Item) = .empty;
        const spot = completionSpot(&sc.root, &sc.root, doc, text, caret) orelse return &.{};
        switch (spot) {
            .keys => |k| {
                const sch = k.schema orelse return &.{};
                var it: Variants = .init(&sc.root, sch);
                while (it.next()) |variant| {
                    const props = variant.get("properties") orelse continue;
                    if (props.data != .object) continue;
                    for (props.data.object) |m| {
                        if (k.object.get(m.key) != null) continue;
                        const desc = description(&sc.root, &m.value);
                        out.append(a, .{
                            .label = m.key,
                            .insert = if (quoted) a.print("{s}\": ", .{m.key}) catch m.key else a.print("\"{s}\": ", .{m.key}) catch m.key,
                            .detail = if (desc) |d| firstLine(d) else null,
                            .kind = .property,
                        }) catch break;
                    }
                }
            },
            .value => |sch| {
                const values = enumValues(&sc.root, sch) orelse return &.{};
                for (values) |ev| {
                    const bare = literal(ev);
                    // 字符串在引号里补全时不再加引号
                    const insert = if (ev.data == .string and !quoted) a.print("\"{s}\"", .{bare}) catch bare else bare;
                    out.append(a, .{ .label = bare, .insert = insert, .kind = .constant }) catch break;
                }
            },
        }
        return out.items;
    }
};

// ───────────── schema 的查找 ─────────────

/// 跟着 $ref（文档内的 #/a/b）走到底
fn deref(root: *const Value, s: *const Value) *const Value {
    var cur = s;
    for (0..32) |_| {
        const r = cur.get("$ref") orelse return cur;
        if (r.data != .string) return cur;
        cur = pointer(root, r.data.string) orelse return cur;
    }
    return cur;
}

fn pointer(root: *const Value, ref: []const u8) ?*const Value {
    if (!std.mem.startsWith(u8, ref, "#")) return null;
    var cur = root;
    var it = std.mem.tokenizeScalar(u8, ref[1..], '/');
    while (it.next()) |part| cur = cur.get(part) orelse return null;
    return cur;
}

/// 一个 schema 自己和它 anyOf / oneOf / allOf 里的各个分支（都跟过 $ref）
const Variants = struct {
    root: *const Value,
    /// 联合类型的分支数（机械文档的形状有 17 种）加上嵌套的几层；原来 16 格，满了就悄悄丢掉分支（box 对不上：实际碰到）
    stack: [128]*const Value = undefined,
    len: usize = 0,

    fn init(root: *const Value, s: *const Value) Variants {
        var v: Variants = .{ .root = root };
        v.push(s);
        return v;
    }

    fn push(v: *Variants, s: *const Value) void {
        if (v.len < v.stack.len) {
            v.stack[v.len] = deref(v.root, s);
            v.len += 1;
        }
    }

    fn next(v: *Variants) ?*const Value {
        if (v.len == 0) return null;
        v.len -= 1;
        const s = v.stack[v.len];
        // 倒着压栈，取出来是写的顺序
        for ([_][]const u8{ "allOf", "oneOf", "anyOf" }) |k| if (s.get(k)) |list| if (list.data == .array) {
            var i = list.data.array.len;
            while (i > 0) {
                i -= 1;
                v.push(&list.data.array[i]);
            }
        };
        return s;
    }
};

/// 对象里键 key 的 schema：properties 里的，或 additionalProperties 是 schema 时用它
fn propSchema(root: *const Value, s: *const Value, key: []const u8) ?*const Value {
    var it: Variants = .init(root, s);
    var extra: ?*const Value = null;
    while (it.next()) |variant| {
        if (variant.get("properties")) |props| if (props.get(key)) |p| return p;
        if (variant.get("additionalProperties")) |ap| if (ap.data == .object) {
            extra = ap;
        };
    }
    return extra;
}

/// 有没有哪个分支写了 additionalProperties: false（不认识的键报错）
fn closed(root: *const Value, s: *const Value) bool {
    var it: Variants = .init(root, s);
    var any_props = false;
    var open = false;
    while (it.next()) |variant| {
        if (variant.get("properties") != null) any_props = true;
        const ap = variant.get("additionalProperties") orelse {
            if (variant.get("properties") != null) open = true;
            continue;
        };
        if (!(ap.data == .bool and !ap.data.bool)) open = true;
    }
    return any_props and !open;
}

fn itemSchema(root: *const Value, s: *const Value) ?*const Value {
    var it: Variants = .init(root, s);
    while (it.next()) |variant| if (variant.get("items")) |i| return i;
    return null;
}

fn description(root: *const Value, s: *const Value) ?[]const u8 {
    if (s.get("description")) |d| if (d.data == .string) return d.data.string;
    const r = deref(root, s);
    if (r.get("description")) |d| if (d.data == .string) return d.data.string;
    return null;
}

fn enumValues(root: *const Value, s: *const Value) ?[]const Value {
    var it: Variants = .init(root, s);
    while (it.next()) |variant| if (variant.get("enum")) |e| if (e.data == .array) return e.data.array;
    return null;
}

fn firstLine(s: []const u8) []const u8 {
    return s[0 .. std.mem.findScalar(u8, s, '\n') orelse s.len];
}

/// 枚举值显示的写法（字符串不带引号）
fn literal(v: Value) []const u8 {
    return switch (v.data) {
        .string => |x| x,
        .number => |x| x,
        .bool => |b| if (b) "true" else "false",
        .null => "null",
        else => "…",
    };
}

/// 值的类型名在 schema 的 type 里吗（没写 type 的都行）
fn typeAllows(t: *const Value, v: *const Value) bool {
    const kind: []const u8 = switch (v.data) {
        .null => "null",
        .bool => "boolean",
        .number => |n| if (std.mem.findAny(u8, n, ".eE") == null) "integer" else "number",
        .string => "string",
        .array => "array",
        .object => "object",
    };
    const ok = struct {
        fn one(name: []const u8, k: []const u8) bool {
            return std.mem.eql(u8, name, k) or (std.mem.eql(u8, name, "number") and std.mem.eql(u8, k, "integer"));
        }
    }.one;
    return switch (t.data) {
        .string => |name| ok(name, kind),
        .array => |list| for (list) |x| {
            if (x.data == .string and ok(x.data.string, kind)) break true;
        } else false,
        else => true,
    };
}

/// 有分支接受这个值吗（看 type、enum、const）；接受的分支里挑最合的：对象值优先选必填的键都在、
/// 没有不认识的键的分支（联合类型写成好几个只有一个键的对象分支，`{ "box": … }` 要对上 box 那支，不是第一支）
fn acceptingVariant(root: *const Value, s: *const Value, v: *const Value) ?*const Value {
    var it: Variants = .init(root, s);
    var saw_constraint = false;
    var fallback: ?*const Value = null;
    var best: ?*const Value = null;
    var best_fit: u2 = 0;
    while (it.next()) |variant| {
        const t = variant.get("type");
        const e = variant.get("enum");
        const c = variant.get("const");
        if (t == null and e == null and c == null) {
            if (fallback == null) fallback = variant;
            continue;
        }
        saw_constraint = true;
        if (t) |tt| if (!typeAllows(tt, v)) continue;
        if (e) |ee| if (ee.data == .array) {
            const hit = for (ee.data.array) |*x| {
                if (sameValue(x, v)) break true;
            } else false;
            if (!hit) continue;
        };
        if (c) |cc| if (!sameValue(cc, v)) continue;
        const fit = objectFit(root, variant, v);
        if (best == null or fit > best_fit) {
            best = variant;
            best_fit = fit;
        }
        if (fit == 3) break;
    }
    if (best) |b| return b;
    return if (saw_constraint) null else fallback orelse deref(root, s);
}

/// 对象值和分支合得多好：1 = 必填的键都在，2 = 没有不认识的键，3 = 都满足（不是对象时算 3）
fn objectFit(root: *const Value, variant: *const Value, v: *const Value) u2 {
    if (v.data != .object) return 3;
    var fit: u2 = 0;
    const has_required = if (variant.get("required")) |req| (if (req.data == .array) for (req.data.array) |r| {
        if (r.data == .string and v.get(r.data.string) == null) break false;
    } else true else true) else true;
    if (has_required) fit += 1;
    const known = !closed(root, variant) or for (v.data.object) |m| {
        if (propSchema(root, variant, m.key) == null and !std.mem.eql(u8, m.key, "$schema")) break false;
    } else true;
    if (known) fit += 2;
    return fit;
}

fn sameValue(a: *const Value, b: *const Value) bool {
    return switch (a.data) {
        .string => |x| b.data == .string and std.mem.eql(u8, x, b.data.string),
        .number => |x| b.data == .number and std.mem.eql(u8, x, b.data.number),
        .bool => |x| b.data == .bool and x == b.data.bool,
        .null => b.data == .null,
        else => false,
    };
}

// ───────────── 校验 ─────────────

const Validator = struct {
    a: Allocator,
    root: *const Value,
    text: []const u8,
    out: *std.ArrayList(CE.Diagnostic),

    fn report(v: *Validator, start: u32, end: u32, comptime fmt: []const u8, args: anytype) void {
        const msg = v.a.print(fmt, args) catch return;
        v.out.append(v.a, .{ .start = start, .end = end, .severity = .warning, .message = msg }) catch {};
    }

    fn check(v: *Validator, s: *const Value, val: *const Value) void {
        const variant = acceptingVariant(v.root, s, val) orelse {
            v.report(val.at, valueEnd(v.text, val), "值不符合 schema：{s}", .{expected(v.a, v.root, s)});
            return;
        };
        switch (val.data) {
            .object => |members| {
                const is_closed = closed(v.root, variant);
                for (members) |*m| {
                    if (propSchema(v.root, variant, m.key)) |ps| {
                        v.check(ps, &m.value);
                    } else if (is_closed and !std.mem.eql(u8, m.key, "$schema")) {
                        v.report(m.key_at, m.key_at + @as(u32, @intCast(m.key.len)) + 2, "不认识的键 \"{s}\"", .{m.key});
                    }
                }
                var it: Variants = .init(v.root, variant);
                while (it.next()) |sub| if (sub.get("required")) |req| if (req.data == .array) for (req.data.array) |r| {
                    if (r.data == .string and val.get(r.data.string) == null) v.report(val.at, val.at + 1, "缺少必填的键 \"{s}\"", .{r.data.string});
                };
            },
            .array => |items| if (itemSchema(v.root, variant)) |is| for (items) |*x| v.check(is, x),
            else => {},
        }
    }
};

/// 说明应该是什么：类型或可选值
fn expected(a: Allocator, root: *const Value, s: *const Value) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (enumValues(root, s)) |values| {
        out.appendSlice(a, "可选值 ") catch {};
        for (values[0..@min(values.len, 8)], 0..) |x, i| {
            if (i > 0) out.appendSlice(a, "、") catch {};
            out.appendSlice(a, literal(x)) catch {};
        }
        if (values.len > 8) out.appendSlice(a, "……") catch {};
        return out.items;
    }
    var it: Variants = .init(root, s);
    while (it.next()) |variant| if (variant.get("type")) |t| {
        if (out.items.len > 0) out.appendSlice(a, " 或 ") catch {};
        switch (t.data) {
            .string => |name| out.appendSlice(a, name) catch {},
            .array => |list| for (list, 0..) |x, i| if (x.data == .string) {
                if (i > 0) out.appendSlice(a, " / ") catch {};
                out.appendSlice(a, x.data.string) catch {};
            },
            else => {},
        }
    };
    return if (out.items.len > 0) out.items else "别的类型";
}

// ───────────── 位置 ─────────────

/// 值在原文里的结尾（不含）：字符串到右引号，对象 / 数组到配对的括号（跳过字符串和注释）
fn valueEnd(text: []const u8, v: *const Value) u32 {
    var i: usize = v.at;
    if (i >= text.len) return @intCast(text.len);
    switch (text[i]) {
        '"' => {
            i += 1;
            while (i < text.len and text[i] != '"') : (i += 1) {
                if (text[i] == '\\') i += 1;
            }
            return @intCast(@min(i + 1, text.len));
        },
        '{', '[' => {
            var depth: usize = 0;
            while (i < text.len) : (i += 1) {
                const c = text[i];
                if (c == '"') {
                    i += 1;
                    while (i < text.len and text[i] != '"') : (i += 1) {
                        if (text[i] == '\\') i += 1;
                    }
                } else if (c == '/' and i + 1 < text.len and text[i + 1] == '/') {
                    i = std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
                } else if (c == '/' and i + 1 < text.len and text[i + 1] == '*') {
                    i = (std.mem.findPos(u8, text, i + 2, "*/") orelse text.len) + 1;
                } else if (c == '{' or c == '[') {
                    depth += 1;
                } else if (c == '}' or c == ']') {
                    depth -= 1;
                    if (depth == 0) return @intCast(i + 1);
                }
            }
            return @intCast(text.len);
        },
        else => {
            while (i < text.len and std.mem.findScalar(u8, ",}] \t\r\n/", text[i]) == null) i += 1;
            return @intCast(i);
        },
    }
}

const Hit = struct { schema: ?*const Value, key: ?[]const u8 = null };

/// at 落在哪个键或值上，连同它的 schema
fn find(root: *const Value, s: ?*const Value, v: *const Value, text: []const u8, at: u32) ?Hit {
    switch (v.data) {
        .object => |members| for (members) |*m| {
            const ps = if (s) |sch| propSchema(root, sch, m.key) else null;
            const key_end = m.key_at + @as(u32, @intCast(m.key.len)) + 2;
            if (at >= m.key_at and at < key_end) return .{ .schema = ps, .key = m.key };
            if (at >= m.value.at and at < valueEnd(text, &m.value)) return find(root, ps, &m.value, text, at) orelse .{ .schema = ps, .key = m.key };
        },
        .array => |items| for (items) |*x| {
            const is = if (s) |sch| itemSchema(root, sch) else null;
            if (at >= x.at and at < valueEnd(text, x)) return find(root, is, x, text, at) orelse .{ .schema = is };
        },
        else => return .{ .schema = s },
    }
    return null;
}

const Spot = union(enum) {
    keys: struct { object: *const Value, schema: ?*const Value },
    value: *const Value,
};

/// 补全的位置：光标在哪个对象的键的位置（不在任何值里），或者在哪个标量值里
fn completionSpot(root: *const Value, s: ?*const Value, v: *const Value, text: []const u8, caret: u32) ?Spot {
    switch (v.data) {
        .object => |members| {
            if (caret <= v.at or caret >= valueEnd(text, v)) return null;
            for (members) |*m| {
                const ps = if (s) |sch| propSchema(root, sch, m.key) else null;
                const end = valueEnd(text, &m.value);
                if (caret >= m.value.at and caret <= end) {
                    if (m.value.data == .object or m.value.data == .array) return completionSpot(root, ps, &m.value, text, caret);
                    return if (ps) |p| .{ .value = p } else null;
                }
            }
            return .{ .keys = .{ .object = v, .schema = s } };
        },
        .array => |items| {
            if (caret <= v.at or caret >= valueEnd(text, v)) return null;
            const is = if (s) |sch| itemSchema(root, sch) else null;
            for (items) |*x| if (caret >= x.at and caret <= valueEnd(text, x)) return completionSpot(root, is, x, text, caret);
            return null;
        },
        else => return null,
    }
}

/// 行列号（从 1 起，列按码点数）→ 字节偏移
fn offsetOf(text: []const u8, line: u32, column: u32) u32 {
    var i: usize = 0;
    var l: u32 = 1;
    while (l < line) : (l += 1) i = (std.mem.findScalarPos(u8, text, i, '\n') orelse return @intCast(text.len)) + 1;
    var it: std.unicode.Utf8Iterator = .{ .bytes = text[i..], .i = 0 };
    var c: u32 = 1;
    while (c < column) : (c += 1) _ = it.nextCodepoint() orelse break;
    return @intCast(i + it.i);
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "JSON 语言服务：按 schema 报不认识的键、类型不对、不在可选值里、缺必填；悬停说明；补全键名和枚举值" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const schema =
        \\{ "type": "object", "additionalProperties": false, "required": ["name"],
        \\  "properties": {
        \\    "$schema": { "type": "string" },
        \\    "name": { "type": "string", "description": "名字" },
        \\    "mode": { "$ref": "#/$defs/Mode", "description": "模式" },
        \\    "size": { "anyOf": [ { "type": "integer" }, { "type": "null" } ] },
        \\    "list": { "type": "array", "items": { "type": "string" } }
        \\  },
        \\  "$defs": { "Mode": { "enum": ["light", "dark"] } } }
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = "s.json", .data = schema });
    const base = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(base);
    const doc_path = try std.Io.Dir.path.join(testing.allocator, &.{ base, "doc.json" });
    defer testing.allocator.free(doc_path);
    var svc: Service = .{ .gpa = testing.allocator };
    defer svc.deinit();
    const text = "{ \"$schema\": \"s.json\", \"mode\": \"blue\", \"size\": \"x\", \"list\": [1], \"oops\": 1, }";
    const diags = svc.diagnostics(doc_path, text);
    var msgs: std.ArrayList(u8) = .empty;
    defer msgs.deinit(testing.allocator);
    for (diags) |d| {
        try msgs.appendSlice(testing.allocator, d.message);
        try msgs.append(testing.allocator, '|');
    }
    try testing.expectEqual(@as(usize, 5), diags.len);
    try testing.expect(std.mem.find(u8, msgs.items, "可选值 light、dark") != null);
    try testing.expect(std.mem.find(u8, msgs.items, "不认识的键 \"oops\"") != null);
    try testing.expect(std.mem.find(u8, msgs.items, "缺少必填的键 \"name\"") != null);
    try testing.expect(std.mem.find(u8, msgs.items, "integer 或 null") != null);
    // 悬停在 "mode" 上：说明和可选值
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const at: u32 = @intCast(std.mem.find(u8, text, "\"mode\"").? + 2);
    const h = svc.hover(a, doc_path, text, at).?;
    try testing.expect(std.mem.startsWith(u8, h.doc, "模式"));
    try testing.expect(std.mem.find(u8, h.doc, "light、dark") != null);
    // 补全：对象的键的位置给还没写的键；"mode" 的值里给枚举
    const t2 = "{ \"$schema\": \"s.json\", \"mode\": \"\", }";
    const key_spot: u32 = @intCast(t2.len - 2);
    const keys = svc.complete(a, doc_path, t2, key_spot, key_spot);
    var has_name = false;
    for (keys) |k| if (std.mem.eql(u8, k.label, "name")) {
        has_name = true;
    };
    try testing.expect(has_name);
    const val_spot: u32 = @intCast(std.mem.find(u8, t2, "\"\"").? + 1);
    const vals = svc.complete(a, doc_path, t2, val_spot, val_spot);
    try testing.expectEqual(@as(usize, 2), vals.len);
    try testing.expectEqualStrings("light", vals[0].insert.?);
    // 语法错误：报在出错的位置
    const bad = svc.diagnostics(doc_path, "{ \"a\": }");
    try testing.expectEqual(@as(usize, 1), bad.len);
}

test "JSON 语言服务：机械文档的示例按生成的 docs/mech.schema.json 校验没有问题；写错的键、数字位置写了不是表达式的字符串会报" {
    const io = testing.io;
    const gpa = testing.allocator;
    var svc: Service = .{ .gpa = gpa };
    defer svc.deinit();
    var dir = try std.Io.Dir.cwd().openDir(io, "docs/examples/mech", .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    var n: usize = 0;
    while (try it.next(io)) |e| {
        if (!std.mem.endsWith(u8, e.name, ".mech")) continue;
        const path = try std.fmt.allocPrint(gpa, "docs/examples/mech/{s}", .{e.name});
        defer gpa.free(path);
        const text = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20));
        defer gpa.free(text);
        const diags = svc.diagnostics(path, text);
        for (diags) |d| std.debug.print("{s}:{d}: {s}\n", .{ path, d.start, d.message });
        try testing.expect(svc.schema != null);
        try testing.expectEqual(@as(usize, 0), diags.len);
        n += 1;
    }
    try testing.expect(n >= 5);
    // 写错的：不认识的键、半径写成普通字符串、类型对的表达式不报
    const bad =
        \\{ "$schema": "../../mech.schema.json", "bodies": [ { "shape": { "sphere": { "radius": "=r * 2" } }, "colour": [1, 0, 0] } ] }
    ;
    const diags = svc.diagnostics("docs/examples/mech/bad.mech", bad);
    try testing.expectEqual(@as(usize, 1), diags.len);
    try testing.expect(std.mem.find(u8, diags[0].message, "colour") != null);
    // 悬停在 "shape" 上是体的字段说明；体里补全给还没写的键（subtract、fillets……）
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const h = svc.hover(a, "docs/examples/mech/bad.mech", bad, @intCast(std.mem.find(u8, bad, "\"shape\"").? + 2)).?;
    try testing.expect(std.mem.startsWith(u8, h.doc, "基本形状"));
    const t2 =
        \\{ "$schema": "../../mech.schema.json", "bodies": [ { "shape": { "sphere": { "radius": 2 } },  } ] }
    ;
    const spot: u32 = @intCast(std.mem.find(u8, t2, "},  }").? + 3);
    const keys = svc.complete(a, "docs/examples/mech/t2.mech", t2, spot, spot);
    var saw_fillets = false;
    for (keys) |k| if (std.mem.eql(u8, k.label, "fillets")) {
        saw_fillets = true;
    };
    try testing.expect(saw_fillets);
}
