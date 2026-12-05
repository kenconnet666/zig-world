//! 代码辅助（同 IDEA）：ZLS 的参数信息（signatureHelp）、用法高亮（documentHighlight）、意图动作（codeAction）的答复
//! 换成代码编辑器要的样子。都是纯函数：结果放在给的分配器里（文档自己的 arena），文档按版本和光标决定用不用。
//!
//! ZLS 的 codeAction 不管请求的范围，把整个文件里 ast-check 错误的快速修复都给出来（也不带对应的诊断），
//! IDEA 的 Alt+Enter 只列光标处的：这里按修改离光标的行数筛（自己定的：“丢掉这个值”插在声明的下一行，放宽到
//! 上下 near_lines 行）；整理导入哪里都列；“修复全部”只在光标附近有快速修复时列。只带命令、没有修改的动作不列（ZLS 没有这种）。
const std = @import("std");
const lsp = @import("lsp");
const kit = @import("kit");
const text_mod = @import("text.zig");
const CE = kit.code_editor;
const Value = std.json.Value;

/// 参数信息：签名、当前参数在签名里的字节范围、说明（当前参数的，没有就是函数的；去掉了 Markdown 记号）
pub const Signature = struct { text: []const u8, active: ?[2]u32 = null, doc: []const u8 = "" };

/// signatureHelp 的答复；不在调用里（null、没有签名）是 null
pub fn signature(a: std.mem.Allocator, result: Value) ?Signature {
    if (result != .object) return null;
    const sigs = result.object.get("signatures") orelse return null;
    if (sigs != .array or sigs.array.items.len == 0) return null;
    const which: usize = @intCast(@min(intOf(result.object.get("activeSignature")) orelse 0, sigs.array.items.len - 1));
    const sig = sigs.array.items[which];
    if (sig != .object) return null;
    const label = strOf(sig.object.get("label")) orelse return null;
    var out: Signature = .{ .text = a.dupe(u8, label) catch return null };
    const active = intOf(sig.object.get("activeParameter")) orelse intOf(result.object.get("activeParameter"));
    var param_doc: ?Value = null;
    if (sig.object.get("parameters")) |ps| if (ps == .array) if (active) |k| if (k < ps.array.items.len) {
        const p = ps.array.items[@intCast(k)];
        if (p == .object) {
            param_doc = p.object.get("documentation");
            out.active = paramRange(label, p.object.get("label") orelse .null);
        }
    };
    out.doc = plainDoc(a, param_doc) orelse plainDoc(a, sig.object.get("documentation")) orelse "";
    return out;
}

/// 参数在签名里的范围：label 是 [起, 止]（商定了 UTF-8，就是字节）或者字串（在第一个括号后面找）
fn paramRange(sig: []const u8, label: Value) ?[2]u32 {
    switch (label) {
        .array => |arr| if (arr.items.len == 2) {
            const s = intOf(arr.items[0]) orelse return null;
            const e = intOf(arr.items[1]) orelse return null;
            if (s <= e and e <= sig.len) return .{ @intCast(s), @intCast(e) };
        },
        .string => |p| if (p.len > 0) {
            const from = std.mem.findScalar(u8, sig, '(') orelse 0;
            if (std.mem.findPos(u8, sig, from, p)) |at| return .{ @intCast(at), @intCast(at + p.len) };
        },
        else => {},
    }
    return null;
}

/// MarkupContent / 字串的说明去掉 Markdown 记号；没有或空的是 null
fn plainDoc(a: std.mem.Allocator, doc: ?Value) ?[]const u8 {
    const v = doc orelse return null;
    const raw = switch (v) {
        .string => |x| x,
        .object => |o| strOf(o.get("value")) orelse return null,
        else => return null,
    };
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, raw, '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) out.append(a, '\n') catch return null;
        first = false;
        text_mod.appendPlainMarkdown(a, &out, std.mem.trimEnd(u8, line, "\r")) catch return null;
    }
    const t = std.mem.trim(u8, out.items, " \n");
    return if (t.len > 0) t else null;
}

/// 调用的开括号在哪（参数信息浮在那里）：从光标往前找没配上的 `(`（跳过完整的括号对、字串里的不算，
/// 最多往回看 4096 字节）；找不到就是光标
pub fn callStart(t: []const u8, caret: u32) u32 {
    var depth: u32 = 0;
    var i: usize = @min(caret, t.len);
    const stop = i -| 4096;
    while (i > stop) {
        i -= 1;
        switch (t[i]) {
            ')', ']', '}' => depth += 1,
            '(', '[', '{' => {
                if (depth == 0) return if (t[i] == '(') @intCast(i) else caret;
                depth -= 1;
            },
            ';' => if (depth == 0) return caret,
            else => {},
        }
    }
    return caret;
}

/// documentHighlight 的答复换成字节范围（kind 3 是写入）
pub fn usages(a: std.mem.Allocator, t: []const u8, result: Value) []const CE.Usage {
    const H = struct { range: lsp.Range, kind: ?u8 = null };
    const list = std.json.parseFromValueLeaky([]const H, a, result, .{ .ignore_unknown_fields = true }) catch return &.{};
    const out = a.alloc(CE.Usage, list.len) catch return &.{};
    for (list, out) |h, *u| u.* = .{ .start = text_mod.offsetOf(t, h.range.start), .end = text_mod.offsetOf(t, h.range.end), .write = h.kind == 3 };
    return out;
}

/// 一个动作：给人看的名字（ZLS 的英文名字认得的翻成中文）、要套的 WorkspaceEdit（JSON 文字，选了再解析）
pub const Action = struct { title: []const u8, edit: []const u8 };

/// 修改离光标不超过这么多行的快速修复算“光标处的”
const near_lines = 2;

/// codeAction 的答复筛成光标处能做的（见文件开头），首选的排前面
pub fn actions(a: std.mem.Allocator, t: []const u8, caret: u32, result: Value) []const Action {
    if (result != .array) return &.{};
    const line = text_mod.positionOf(t, caret).line;
    var near: std.ArrayList(Action) = .empty;
    var preferred: usize = 0;
    var anywhere: std.ArrayList(Action) = .empty;
    var fix_all: ?Action = null;
    for (result.array.items) |v| {
        if (v != .object) continue;
        const title = strOf(v.object.get("title")) orelse continue;
        const edit = v.object.get("edit") orelse continue;
        const kind = strOf(v.object.get("kind")) orelse "";
        const act: Action = .{ .title = titleOf(title), .edit = std.json.Stringify.valueAlloc(a, edit, .{}) catch continue };
        if (std.mem.eql(u8, title, "apply fixall")) {
            fix_all = act;
        } else if (std.mem.startsWith(u8, kind, "source.organizeImports")) {
            anywhere.append(a, act) catch return &.{};
        } else if (editNear(edit, line)) {
            // 首选的（isPreferred）排在前面，同 IDEA 把最可能的放第一个
            const pref = if (v.object.get("isPreferred")) |p| p == .bool and p.bool else false;
            near.insert(a, if (pref) preferred else near.items.len, act) catch return &.{};
            if (pref) preferred += 1;
        }
    }
    if (near.items.len > 0) if (fix_all) |f| near.append(a, f) catch {};
    near.appendSlice(a, anywhere.items) catch {};
    return near.items;
}

/// WorkspaceEdit 里有没有一处修改离 line 不超过 near_lines 行（changes 或 documentChanges）
fn editNear(edit: Value, line: u32) bool {
    if (edit != .object) return false;
    if (edit.object.get("changes")) |c| if (c == .object) {
        var it = c.object.iterator();
        while (it.next()) |e| if (editsNear(e.value_ptr.*, line)) return true;
    };
    if (edit.object.get("documentChanges")) |dc| if (dc == .array) for (dc.array.items) |ch| {
        if (ch != .object) continue;
        if (ch.object.get("edits")) |l| if (editsNear(l, line)) return true;
    };
    return false;
}

fn editsNear(edits: Value, line: u32) bool {
    if (edits != .array) return false;
    for (edits.array.items) |e| {
        const range = if (e == .object) e.object.get("range") orelse continue else continue;
        if (range != .object) continue;
        const s = if (range.object.get("start")) |p| (if (p == .object) intOf(p.object.get("line")) else null) else null;
        const en = if (range.object.get("end")) |p| (if (p == .object) intOf(p.object.get("line")) else null) else null;
        const lo = s orelse continue;
        const hi = en orelse lo;
        if (lo <= @as(i64, line) + near_lines and hi + near_lines >= line) return true;
    }
    return false;
}

/// ZLS 动作的英文名字 → 中文（认不得的照原样）
fn titleOf(title: []const u8) []const u8 {
    const table = [_]struct { []const u8, []const u8 }{
        .{ "discard value", "丢掉这个值（_ = x;）" },
        .{ "discard capture name", "捕获名改成 _" },
        .{ "remove capture", "去掉捕获" },
        .{ "remove function parameter", "去掉这个参数" },
        .{ "make function name camelCase", "函数名改成 camelCase" },
        .{ "remove pointless discard", "去掉多余的丢弃" },
        .{ "use 'const'", "改成 const" },
        .{ "organize @import", "整理 @import" },
        .{ "apply fixall", "修复文件里全部能自动修的问题" },
        .{ "convert to a multiline string literal", "改成多行字符串" },
        .{ "convert to a string literal", "改成普通字符串" },
    };
    for (table) |p| if (std.mem.eql(u8, title, p[0])) return p[1];
    return title;
}

fn strOf(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

fn intOf(v: ?Value) ?i64 {
    const x = v orelse return null;
    return if (x == .integer and x.integer >= 0) x.integer else null;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

fn parse(a: std.mem.Allocator, json: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, json, .{});
}

test "参数信息：当前参数按字串或偏移找到范围、说明用参数的（没有用函数的）、不在调用里是 null；调用的开括号" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sig = signature(a, try parse(a,
        \\{"signatures":[{"label":"fn eql(a: u8, b: u8) bool","documentation":{"kind":"markdown","value":"比较 `a` 和 `b`"},
        \\"parameters":[{"label":"a: u8"},{"label":"b: u8","documentation":"第二个"}],"activeParameter":1}],"activeSignature":0}
    )).?;
    try testing.expectEqualStrings("b: u8", sig.text[sig.active.?[0]..sig.active.?[1]]);
    try testing.expectEqualStrings("第二个", sig.doc);
    const first = signature(a, try parse(a,
        \\{"signatures":[{"label":"fn f(x: u8) void","documentation":"比较 `a`","parameters":[{"label":[5,10]}]}],"activeParameter":0}
    )).?;
    try testing.expectEqual([2]u32{ 5, 10 }, first.active.?);
    try testing.expectEqualStrings("比较 a", first.doc);
    try testing.expectEqual(@as(?Signature, null), signature(a, .null));
    try testing.expectEqual(@as(?Signature, null), signature(a, try parse(a, "{\"signatures\":[]}")));
    // 调用的开括号：跳过完整的括号对；语句开头、花括号里不在调用里时是光标
    const t = "x = f(g(1), 2";
    try testing.expectEqual(@as(u32, 5), callStart(t, t.len));
    try testing.expectEqual(@as(u32, 3), callStart("a; b", 3));
    try testing.expectEqual(@as(u32, 4), callStart("{ a ", 4));
}

test "用法高亮：行列换成字节、kind 3 是写入" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const us = usages(a, "var x = 1;\nx = 2;\n", try parse(a,
        \\[{"range":{"start":{"line":0,"character":4},"end":{"line":0,"character":5}},"kind":2},
        \\ {"range":{"start":{"line":1,"character":0},"end":{"line":1,"character":1}},"kind":3}]
    ));
    try testing.expectEqual(@as(usize, 2), us.len);
    try testing.expectEqual(CE.Usage{ .start = 4, .end = 5 }, us[0]);
    try testing.expectEqual(CE.Usage{ .start = 11, .end = 12, .write = true }, us[1]);
}

test "意图动作：只留修改在光标附近的快速修复（首选的在前），整理导入哪里都列，修复全部只在附近有修复时列；名字翻成中文" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const edit = struct {
        fn at(comptime line: u32) []const u8 {
            const l = std.fmt.comptimePrint("{d}", .{line});
            return "{\"changes\":{\"file:///a.zig\":[{\"range\":{\"start\":{\"line\":" ++ l ++ ",\"character\":0},\"end\":{\"line\":" ++ l ++ ",\"character\":0}},\"newText\":\"x\"}]}}";
        }
    }.at;
    const json = comptime "[" ++
        "{\"title\":\"remove capture\",\"kind\":\"quickfix\",\"edit\":" ++ edit(10) ++ "}," ++
        "{\"title\":\"discard value\",\"kind\":\"quickfix\",\"isPreferred\":true,\"edit\":" ++ edit(11) ++ "}," ++
        "{\"title\":\"use 'const'\",\"kind\":\"quickfix\",\"edit\":" ++ edit(40) ++ "}," ++
        "{\"title\":\"organize @import\",\"kind\":\"source.organizeImports\",\"edit\":" ++ edit(0) ++ "}," ++
        "{\"title\":\"apply fixall\",\"kind\":\"source.fixAll\",\"edit\":" ++ edit(40) ++ "}]";
    var t: std.ArrayList(u8) = .empty;
    for (0..50) |_| try t.appendSlice(a, "line\n");
    const at_10 = text_mod.offsetOf(t.items, .{ .line = 10, .character = 0 });
    const near = actions(a, t.items, at_10, try parse(a, json));
    try testing.expectEqual(@as(usize, 4), near.len);
    try testing.expectEqualStrings("丢掉这个值（_ = x;）", near[0].title);
    try testing.expectEqualStrings("去掉捕获", near[1].title);
    try testing.expectEqualStrings("修复文件里全部能自动修的问题", near[2].title);
    try testing.expectEqualStrings("整理 @import", near[3].title);
    // 修改是原样的 JSON，选了再解析
    const back = try parse(a, near[0].edit);
    try testing.expect(back.object.get("changes") != null);
    // 离哪个修复都远：只有整理导入
    const far = actions(a, t.items, text_mod.offsetOf(t.items, .{ .line = 25, .character = 0 }), try parse(a, json));
    try testing.expectEqual(@as(usize, 1), far.len);
    try testing.expectEqualStrings("整理 @import", far[0].title);
}
