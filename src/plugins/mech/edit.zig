//! 界面上的编辑操作：解析现在的文本 → 改文档 → 写回 jsonc。文档始终是一份文本（agent 和人改的同一份），
//! 工具栏、特征树、属性面板只是产生这些操作。写回时只写和默认值不同的字段；值没变的表达式（"=..."）换回去；
//! 原文里的注释会丢（界面改过的文档）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core");
const cad = @import("physics").cad;
const document = @import("document.zig");
const Document = document.Document;
const Body = document.Body;
const Shape = document.Shape;
const SketchDoc = document.SketchDoc;

/// 新建草图放在哪个基准面上（同 Fusion 360 / Onshape 的三个原点平面）
pub const BasePlane = enum {
    xy,
    xz,
    yz,

    pub fn plane(p: BasePlane) cad.sketch.Plane {
        return switch (p) {
            .xy => .{},
            // 草图 x = 世界 x、草图 y = 世界 z
            .xz => .{ .x = .{ 1, 0, 0 }, .normal = .{ 0, -1, 0 } },
            // 草图 x = 世界 y、草图 y = 世界 z
            .yz => .{ .x = .{ 0, 1, 0 }, .normal = .{ 1, 0, 0 } },
        };
    }
};

pub const Op = union(enum) {
    /// 新建一个体（基本体）
    add_shape: Shape,
    /// 新建一个草图（先放一个 40×20 的矩形，四边水平 / 竖直、一角固定在原点，宽高没定：蓝色，拖或标尺寸）
    add_sketch: BasePlane,
    /// 拉伸 / 旋转一个草图成新的体
    extrude: struct { sketch: []const u8, distance: f64 },
    revolve: struct { sketch: []const u8 },
    /// 整个体换成新的（属性面板改了参数）
    set_body: struct { index: usize, body: Body },
    set_sketch: struct { index: usize, sketch: SketchDoc },
    delete_body: usize,
    delete_sketch: usize,
    /// 参数表换成新的（参数面板）：值是原文，数或 "=表达式"（只能引用前面的参数），照原样写进文本
    set_parameters: []const document.ParamSource,
    /// 整个装配换成新的（属性面板改了零件 / 关节 / 驱动 / 作用器 / 算例，或者加、删了一项）；null 是去掉装配
    set_assembly: ?document.assembly.Assembly,
};

/// 对 text 做 op，返回新的文本（gpa 分配）；文本解析不了时返回 error.InvalidDocument
pub fn apply(gpa: Allocator, text: []const u8, op: Op) ![]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: core.jsonc.Diagnostic = .{};
    var doc = document.parse(a, if (std.mem.trim(u8, text, " \r\n\t").len == 0) "{}" else text, &diag) catch return error.InvalidDocument;
    switch (op) {
        .add_shape => |s| {
            const name = try a.print("体 {d}", .{doc.bodies.len + 1});
            doc.bodies = try append(Body, a, doc.bodies, .{ .name = name, .shape = s });
        },
        .add_sketch => |p| {
            const name = try a.print("草图 {d}", .{doc.sketches.len + 1});
            doc.sketches = try append(SketchDoc, a, doc.sketches, .{
                .name = name,
                .plane = p.plane(),
                .points = &.{ .{ 0, 0 }, .{ 40, 0 }, .{ 40, 20 }, .{ 0, 20 } },
                .lines = &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 } },
                .constraints = &.{
                    .{ .fixed = .{ .p = @enumFromInt(0), .at = .{ 0, 0 } } },
                    .{ .horizontal = @enumFromInt(0) },
                    .{ .vertical = @enumFromInt(1) },
                    .{ .horizontal = @enumFromInt(2) },
                    .{ .vertical = @enumFromInt(3) },
                },
            });
        },
        .extrude => |e| {
            const name = try a.print("体 {d}", .{doc.bodies.len + 1});
            doc.bodies = try append(Body, a, doc.bodies, .{ .name = name, .shape = .{ .extrude = .{ .sketch = e.sketch, .distance = e.distance } } });
        },
        .revolve => |r| {
            const name = try a.print("体 {d}", .{doc.bodies.len + 1});
            doc.bodies = try append(Body, a, doc.bodies, .{ .name = name, .shape = .{ .revolve = .{ .sketch = r.sketch } } });
        },
        .set_body => |s| {
            if (s.index >= doc.bodies.len) return error.BadIndex;
            const copy = try a.dupe(Body, doc.bodies);
            copy[s.index] = s.body;
            doc.bodies = copy;
        },
        .set_sketch => |s| {
            if (s.index >= doc.sketches.len) return error.BadIndex;
            const copy = try a.dupe(SketchDoc, doc.sketches);
            copy[s.index] = s.sketch;
            doc.sketches = copy;
        },
        .delete_body => |i| doc.bodies = try remove(Body, a, doc.bodies, i),
        .delete_sketch => |i| doc.sketches = try remove(SketchDoc, a, doc.sketches, i),
        .set_assembly => |s| doc.assembly = s,
        .set_parameters => |ps| {
            var which: usize = 0;
            doc.parameters = (try document.evalParameters(a, ps, &which)) orelse return error.BadExpression;
        },
    }
    var out: std.Io.Writer.Allocating = .init(a);
    try core.typed.encode(&out.writer, doc, .{ .skip_defaults = true });
    try out.writer.writeByte('\n');
    var full: std.Io.Writer.Allocating = .init(a);
    try core.typed.encode(&full.writer, doc, .{});
    const kept = try mergeText(gpa, a, text, full.written(), out.written());
    return switch (op) {
        .set_parameters => |ps| blk: {
            defer gpa.free(kept);
            break :blk writeParameterSources(gpa, a, kept, ps);
        },
        else => kept,
    };
}

/// 参数表照原文写：按类型写出的文本里 parameters 的值都是算好的数，整个数组换成原文（表达式写成 "=..." 字符串）
fn writeParameterSources(gpa: Allocator, a: Allocator, text: []const u8, ps: []const document.ParamSource) ![]u8 {
    var diag: core.jsonc.Diagnostic = .{};
    const root = try core.jsonc.parse(a, text, &diag);
    const node = root.get("parameters") orelse return gpa.dupe(u8, text); // 空表：按默认值没写
    const end = valueEnd(text, node.at) orelse return gpa.dupe(u8, text);
    var w: std.Io.Writer.Allocating = .init(a);
    try w.writer.writeAll("[\n");
    for (ps, 0..) |p, i| {
        try w.writer.writeAll("    { \"name\": ");
        try core.jsonc.writeString(&w.writer, p.name);
        try w.writer.writeAll(", \"value\": ");
        const t = std.mem.trim(u8, p.text, " ");
        if (t.len > 0 and t[0] == '=') try core.jsonc.writeString(&w.writer, t) else try w.writer.writeAll(t);
        try w.writer.writeAll(if (i + 1 < ps.len) " },\n" else " }\n");
    }
    try w.writer.writeAll("  ]");
    return std.mem.concat(gpa, u8, &.{ text[0..node.at], w.written(), text[end..] });
}

/// 从 at 开始的一个 JSON 值（数组 / 对象）结束的位置（跳过字符串里的括号）
fn valueEnd(text: []const u8, at: usize) ?usize {
    var depth: usize = 0;
    var i = at;
    var in_string = false;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (in_string) {
            if (c == '\\') i += 1 else if (c == '"') in_string = false;
            continue;
        }
        switch (c) {
            '"' => in_string = true,
            '[', '{' => depth += 1,
            ']', '}' => {
                depth -= 1;
                if (depth == 0) return i + 1;
            },
            else => {},
        }
    }
    return null;
}

/// 界面改完以后写回的文本：以旧原文为底只打补丁（自己定的）。按 JSON 路径（对象按键、数组按下标）和新文档比：
/// 值没变的留着原文（注释、格式、"=表达式" 都在），标量变了只换那个值，数组在末尾加一项 / 删一项只动那一项，
/// 对象的键增减了、数组变得更多时只替换那一层。原来整份重新编码，界面改一个数整份文档的注释就没了。
/// full 是新文档不省默认值的编码（比较用：旧原文里显式写着默认值的也对得上），skip 是省掉默认值的（替换进去的文字用它）
fn mergeText(gpa: Allocator, a: Allocator, old_text: []const u8, full_text: []const u8, skip_text: []const u8) ![]u8 {
    var diag: core.jsonc.Diagnostic = .{};
    const raw = core.jsonc.parse(a, old_text, &diag) catch return gpa.dupe(u8, skip_text);
    const evaluated = document.substitute(a, old_text, raw, &diag) catch return gpa.dupe(u8, skip_text);
    const full = try core.jsonc.parse(a, full_text, &diag);
    const skip = try core.jsonc.parse(a, skip_text, &diag);
    var m: Merger = .{ .a = a, .old = old_text, .full = full_text, .skip = skip_text };
    try m.merge(raw, evaluated, full, skip);
    std.mem.sort(Patch, m.patches.items, {}, struct {
        fn lt(_: void, x: Patch, y: Patch) bool {
            return x.at < y.at;
        }
    }.lt);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var last: usize = 0;
    for (m.patches.items) |p| {
        try out.appendSlice(gpa, old_text[last..p.at]);
        try out.appendSlice(gpa, p.text);
        last = p.at + p.len;
    }
    try out.appendSlice(gpa, old_text[last..]);
    return out.toOwnedSlice(gpa);
}

const Value = core.jsonc.Value;
/// 旧原文里 [at, at + len) 换成 text
const Patch = struct { at: usize, len: usize, text: []const u8 };

const Merger = struct {
    a: Allocator,
    old: []const u8,
    full: []const u8,
    skip: []const u8,
    patches: std.ArrayList(Patch) = .empty,

    fn patch(m: *Merger, at: usize, end: usize, text: []const u8) !void {
        try m.patches.append(m.a, .{ .at = at, .len = end - at, .text = text });
    }

    /// 新文档里这个值的文字（有省默认值的用它）
    fn chunk(m: *const Merger, full: Value, skip: ?Value) []const u8 {
        if (skip) |s| return m.skip[s.at..spanEnd(m.skip, s)];
        return m.full[full.at..spanEnd(m.full, full)];
    }

    /// 旧的算好的值和新的一样（对象只比旧文里写了的键；省默认值的编码里有、旧文没写的键算变了）
    fn eq(m: *const Merger, old: Value, full: Value, skip: ?Value) bool {
        switch (old.data) {
            .object => |members| {
                if (full.data != .object) return false;
                for (members) |mm| {
                    const f = full.get(mm.key) orelse return false;
                    const s = if (skip) |x| x.get(mm.key) else null;
                    if (!m.eq(mm.value, f.*, if (s) |y| y.* else null)) return false;
                }
                if (skip) |x| if (x.data == .object) for (x.data.object) |sm| if (old.get(sm.key) == null) return false;
                return true;
            },
            .array => |items| {
                if (full.data != .array or full.data.array.len != items.len) return false;
                const sk = if (skip) |x| (if (x.data == .array and x.data.array.len == items.len) x.data.array else null) else null;
                for (items, full.data.array, 0..) |o, f, i| if (!m.eq(o, f, if (sk) |s| s[i] else null)) return false;
                return true;
            },
            else => return eqScalar(old, full),
        }
    }

    fn merge(m: *Merger, raw: Value, old: Value, full: Value, skip: ?Value) !void {
        const whole = struct {
            fn f(mg: *Merger, r: Value, fu: Value, sk: ?Value) !void {
                try mg.patch(r.at, spanEnd(mg.old, r), mg.chunk(fu, sk));
            }
        }.f;
        switch (old.data) {
            .object => |members| {
                if (full.data != .object) return whole(m, raw, full, skip);
                const rms = raw.data.object;
                const added = if (skip) |x| (if (x.data == .object) x.data.object else &.{}) else &.{};
                var n_added: usize = 0;
                for (added) |sm| {
                    if (old.get(sm.key) == null) n_added += 1;
                }
                // 去掉的键：新文档里没有了，或变成了默认值（省默认值的编码里没有、值又变了：删掉最后一个倒圆角）
                const gone = struct {
                    fn f(mg: *const Merger, om: core.jsonc.Member, fu: Value, sk: ?Value) bool {
                        const fv = fu.get(om.key) orelse return true;
                        const s = sk orelse return false;
                        if (s.data != .object or s.get(om.key) != null) return false;
                        return !mg.eq(om.value, fv.*, null);
                    }
                }.f;
                var n_removed: usize = 0;
                for (members) |mm| {
                    if (gone(m, mm, full, skip)) n_removed += 1;
                }
                // 同时增删、或旧对象是空的 / 全删光：只替换这一层（补丁的位置会叠在一起）
                if (n_added > 0 and (n_removed > 0 or rms.len == 0)) return whole(m, raw, full, skip);
                if (n_removed > 0 and n_removed == rms.len) return whole(m, raw, full, skip);
                // 删掉的键：只删这个成员的原文。开头连着删的带走它后面的逗号，其余的从上一个成员的值后面删起（连带它前面的逗号和注释）
                var leading = true;
                for (rms, members, 0..) |rm, om, k| {
                    if (gone(m, om, full, skip)) {
                        if (leading) try m.patch(rm.key_at, afterComma(m.old, spanEnd(m.old, rm.value)), "") else try m.patch(spanEnd(m.old, rms[k - 1].value), spanEnd(m.old, rm.value), "");
                        continue;
                    }
                    leading = false;
                    const s = if (skip) |x| x.get(om.key) else null;
                    try m.merge(rm.value, om.value, full.get(om.key).?.*, if (s) |y| y.* else null);
                }
                // 新加的键：接在最后一个成员后面（多行的对象另起一行、缩进和它一样，一行的对象接在同一行）
                if (n_added > 0) {
                    const last = rms[rms.len - 1];
                    const multiline = std.mem.indexOfScalar(u8, m.old[raw.at..last.key_at], '\n') != null;
                    var text: std.ArrayList(u8) = .empty;
                    for (added) |sm| if (old.get(sm.key) == null) {
                        if (multiline) try text.print(m.a, ",\n{s}", .{indentOf(m.old, last.key_at)}) else try text.appendSlice(m.a, ", ");
                        const piece = m.skip[sm.key_at..spanEnd(m.skip, sm.value)];
                        try text.appendSlice(m.a, if (multiline) piece else try oneLine(m.a, piece));
                    };
                    const end = spanEnd(m.old, last.value);
                    try m.patch(end, end, text.items);
                }
            },
            .array => |items| {
                if (full.data != .array) return whole(m, raw, full, skip);
                const fi = full.data.array;
                const si = if (skip) |x| (if (x.data == .array and x.data.array.len == fi.len) x.data.array else null) else null;
                const ri = raw.data.array;
                if (fi.len == items.len) {
                    for (ri, items, fi, 0..) |r, o, f, i| try m.merge(r, o, f, if (si) |s| s[i] else null);
                } else if (fi.len == items.len + 1 and items.len > 0 and m.prefixEq(items, fi, si)) {
                    // 末尾加了一项：接在最后一项后面（缩进和它一样）
                    const last = ri[ri.len - 1];
                    const end = spanEnd(m.old, last);
                    const text = try std.fmt.allocPrint(m.a, ",\n{s}{s}", .{ indentOf(m.old, last.at), m.chunk(fi[fi.len - 1], if (si) |s| s[s.len - 1] else null) });
                    try m.patch(end, end, text);
                } else if (fi.len + 1 == items.len) {
                    // 删了一项：找出是哪一项，前后都对得上就只删它的原文（连带一个逗号）
                    const gone = m.removedIndex(items, fi, si) orelse return whole(m, raw, full, skip);
                    if (gone + 1 < ri.len) {
                        try m.patch(ri[gone].at, ri[gone + 1].at, "");
                    } else if (gone > 0) {
                        try m.patch(spanEnd(m.old, ri[gone - 1]), spanEnd(m.old, ri[gone]), "");
                    } else return whole(m, raw, full, skip);
                } else return whole(m, raw, full, skip);
            },
            else => if (!eqScalar(old, full)) try whole(m, raw, full, skip),
        }
    }

    fn prefixEq(m: *const Merger, old: []const Value, full: []const Value, skip: ?[]const Value) bool {
        for (old, 0..) |o, i| if (!m.eq(o, full[i], if (skip) |s| s[i] else null)) return false;
        return true;
    }

    /// 新数组是旧数组删掉第 i 项：返回 i
    fn removedIndex(m: *const Merger, old: []const Value, full: []const Value, skip: ?[]const Value) ?usize {
        var i: usize = 0;
        while (i < full.len and m.eq(old[i], full[i], if (skip) |s| s[i] else null)) i += 1;
        for (i..full.len) |k| if (!m.eq(old[k + 1], full[k], if (skip) |s| s[k] else null)) return null;
        return i;
    }
};

fn eqScalar(old: Value, full: Value) bool {
    return switch (old.data) {
        .null => full.data == .null,
        .bool => |b| full.data == .bool and full.data.bool == b,
        .string => |s| full.data == .string and std.mem.eql(u8, s, full.data.string),
        .number => |n| full.data == .number and blk: {
            const x = std.fmt.parseFloat(f64, n) catch break :blk false;
            const y = std.fmt.parseFloat(f64, full.data.number) catch break :blk false;
            break :blk @abs(x - y) <= 1e-9 * @max(1, @abs(x));
        },
        else => false,
    };
}

/// 值在原文里结束的位置
fn spanEnd(text: []const u8, v: Value) usize {
    const at = v.at;
    return switch (v.data) {
        .object, .array => valueEnd(text, at) orelse text.len,
        .string => blk: {
            var i = at + 1;
            while (i < text.len) : (i += 1) {
                if (text[i] == '\\') i += 1 else if (text[i] == '"') break :blk i + 1;
            }
            break :blk text.len;
        },
        .number => |n| at + n.len,
        .bool => |b| at + @as(usize, if (b) 4 else 5),
        .null => at + 4,
    };
}

/// 编码出的多行 JSON 压成一行：换行和缩进变一个空格，紧跟 [ { 的和 ] } 前面的不要（字符串里的不动）
fn oneLine(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var in_string = false;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (in_string) {
            try out.append(a, c);
            if (c == '\\' and i + 1 < text.len) {
                i += 1;
                try out.append(a, text[i]);
            } else if (c == '"') in_string = false;
            continue;
        }
        if (c == '\n') {
            while (i + 1 < text.len and (text[i + 1] == ' ' or text[i + 1] == '\t')) i += 1;
            const next: u8 = if (i + 1 < text.len) text[i + 1] else 0;
            const prev: u8 = if (out.items.len > 0) out.items[out.items.len - 1] else 0;
            // 同文档的写法：[1, 2]、{ "a": 1 }
            if (prev == '{' or next == '}' or (prev != '[' and next != ']')) try out.append(a, ' ');
            continue;
        }
        if (c == '"') in_string = true;
        try out.append(a, c);
    }
    return out.items;
}

/// 值结束的位置 end 之后的逗号之后（再跳过同一行的空白）；后面没有逗号就是 end
fn afterComma(text: []const u8, end: usize) usize {
    var i = end;
    while (i < text.len and std.ascii.isWhitespace(text[i])) i += 1;
    if (i >= text.len or text[i] != ',') return end;
    i += 1;
    while (i < text.len and (text[i] == ' ' or text[i] == '\t')) i += 1;
    return i;
}

/// at 所在行开头的缩进
fn indentOf(text: []const u8, at: usize) []const u8 {
    var s = at;
    while (s > 0 and text[s - 1] != '\n') s -= 1;
    var e = s;
    while (e < at and (text[e] == ' ' or text[e] == '\t')) e += 1;
    return text[s..e];
}

fn append(comptime T: type, a: Allocator, items: []const T, x: T) ![]const T {
    const out = try a.alloc(T, items.len + 1);
    @memcpy(out[0..items.len], items);
    out[items.len] = x;
    return out;
}

fn remove(comptime T: type, a: Allocator, items: []const T, i: usize) ![]const T {
    if (i >= items.len) return error.BadIndex;
    const out = try a.alloc(T, items.len - 1);
    @memcpy(out[0..i], items[0..i]);
    @memcpy(out[i..], items[i + 1 ..]);
    return out;
}

/// 新建零件的文本
pub const template =
    \\{
    \\  // 新建的机械零件：用上面的工具栏加草图、拉伸、基本体，或者直接改这份文本（格式见 src/plugins/mech/document.zig）
    \\  "units": "mm",
    \\  "tessellation": 0.1
    \\}
    \\
;

const testing = std.testing;

test "编辑操作：界面修改只打补丁——改一个数、末尾加一个体、删中间一个体，其余的注释和格式都留着" {
    const gpa = testing.allocator;
    const text =
        \\{
        \\  // 开头的注释
        \\  "units": "mm",
        \\  "tessellation": 0.05,
        \\  "bodies": [
        \\    // 第一个体
        \\    { "name": "块", "shape": { "box": { "min": [0, 0, 0], "max": [10, 10, 10] } } },
        \\    { "name": "球", "shape": { "sphere": { "radius": 3 } } }, // 球后面的注释
        \\    { "name": "柱", "shape": { "cylinder": { "center": [0, 0, 0], "radius": 2, "height": 5 } } }
        \\  ]
        \\}
        \\
    ;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: core.jsonc.Diagnostic = .{};
    // 改球的半径：只有那个数变了
    var doc = try document.parse(a, text, &diag);
    var ball = doc.bodies[1];
    ball.shape.sphere.radius = 4;
    const t1 = try apply(gpa, text, .{ .set_body = .{ .index = 1, .body = ball } });
    defer gpa.free(t1);
    try testing.expectEqualStrings(try std.mem.replaceOwned(u8, a, text, "\"radius\": 3", "\"radius\": 4"), t1);
    // 末尾加一个体：注释都在、新体接在最后
    const t2 = try apply(gpa, t1, .{ .add_shape = .{ .sphere = .{ .radius = 1 } } });
    defer gpa.free(t2);
    for ([_][]const u8{ "// 开头的注释", "// 第一个体", "// 球后面的注释", "\"tessellation\": 0.05" }) |s| try testing.expect(std.mem.find(u8, t2, s) != null);
    doc = try document.parse(a, t2, &diag);
    try testing.expectEqual(@as(usize, 4), doc.bodies.len);
    try testing.expectEqualStrings("体 4", doc.bodies[3].name);
    // 删中间的球：别的注释还在
    const t3 = try apply(gpa, t2, .{ .delete_body = 1 });
    defer gpa.free(t3);
    try testing.expect(std.mem.find(u8, t3, "// 开头的注释") != null);
    try testing.expect(std.mem.find(u8, t3, "// 第一个体") != null);
    try testing.expect(std.mem.find(u8, t3, "球") == null);
    doc = try document.parse(a, t3, &diag);
    try testing.expectEqual(@as(usize, 3), doc.bodies.len);
    try testing.expectEqualStrings("柱", doc.bodies[1].name);
}

test "编辑操作：对象加一个键只插这一个（一行的对象接在同一行），删到默认值的键只删这一个，别的注释和格式都留着" {
    const gpa = testing.allocator;
    const text =
        \\{ "bodies": [
        \\  { "name": "块", "shape": { "box": { "min": [0, 0, 0], "max": [10, 10, 10] } } },
        \\  {
        \\    "name": "壳",
        \\    // 抽壳的注释
        \\    "shell": { "thickness": 1 },
        \\    // 形状的注释
        \\    "shape": { "sphere": { "radius": 3 } }
        \\  }
        \\] }
        \\
    ;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try document.parse(a, text, &diag);
    // 一行的块加一个倒圆角：接在同一行
    var b = doc.bodies[0];
    b.fillets = &.{.{ .edge = .{ "shape.+x", "shape.+z" }, .radius = 2 }};
    const t1 = try apply(gpa, text, .{ .set_body = .{ .index = 0, .body = b } });
    defer gpa.free(t1);
    try testing.expectEqualStrings(try std.mem.replaceOwned(u8, a, text, "[10, 10, 10] } } }", "[10, 10, 10] } }, \"fillets\": [{ \"edge\": [\"shape.+x\", \"shape.+z\"], \"radius\": 2 }] }"), t1);
    // 再删掉：回到原文
    b.fillets = &.{};
    const t2 = try apply(gpa, t1, .{ .set_body = .{ .index = 0, .body = b } });
    defer gpa.free(t2);
    try testing.expectEqualStrings(text, t2);
    // 多行的壳去掉抽壳：只删那一项（连同它的注释），形状的注释还在
    var s = doc.bodies[1];
    s.shell = null;
    const t3 = try apply(gpa, text, .{ .set_body = .{ .index = 1, .body = s } });
    defer gpa.free(t3);
    try testing.expectEqualStrings(try std.mem.replaceOwned(u8, a, text, ",\n    // 抽壳的注释\n    \"shell\": { \"thickness\": 1 }", ""), t3);
    // 加一个颜色：另起一行、缩进和上一项一样
    s = doc.bodies[1];
    s.color = .{ 1, 0, 0 };
    const t4 = try apply(gpa, text, .{ .set_body = .{ .index = 1, .body = s } });
    defer gpa.free(t4);
    try testing.expect(std.mem.find(u8, t4, "\"radius\": 3 } },\n    \"color\": [") != null);
    try testing.expect(std.mem.find(u8, t4, "// 抽壳的注释") != null);
}

test "编辑操作：界面改了别的体，参数和尺寸里的表达式留着；界面改了写成表达式的那个数，就用新的数" {
    const gpa = testing.allocator;
    const text =
        \\{ "parameters": [ { "name": "w", "value": 40 }, { "name": "h", "value": "=w / 2" } ],
        \\  "bodies": [ { "name": "块", "shape": { "box": { "min": [0, 0, 0], "max": ["=w", "=h", 5] } } },
        \\              { "name": "球", "shape": { "sphere": { "radius": "=h / 4" } } } ] }
    ;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var diag: core.jsonc.Diagnostic = .{};
    var doc = try document.parse(arena.allocator(), text, &diag);
    // 改球的半径（覆盖表达式），块不动
    var ball = doc.bodies[1];
    ball.shape.sphere.radius = 7;
    const next = try apply(gpa, text, .{ .set_body = .{ .index = 1, .body = ball } });
    defer gpa.free(next);
    try testing.expect(std.mem.find(u8, next, "\"=w / 2\"") != null);
    try testing.expect(std.mem.find(u8, next, "\"=w\"") != null);
    try testing.expect(std.mem.find(u8, next, "\"=h\"") != null);
    try testing.expect(std.mem.find(u8, next, "=h / 4") == null);
    doc = try document.parse(arena.allocator(), next, &diag);
    try testing.expectEqual(@as(f64, 7), doc.bodies[1].shape.sphere.radius);
    try testing.expectEqual(@as(f64, 20), doc.bodies[0].shape.box.max[1]);
}

test "编辑操作：参数面板写表达式——原文照写进文本（\"=...\"），后面的参数和尺寸跟着变；算不了的报 BadExpression、文本不动" {
    const gpa = testing.allocator;
    const text =
        \\{ "parameters": [ { "name": "w", "value": 40 }, { "name": "h", "value": "=w / 2" } ],
        \\  "bodies": [ { "name": "块", "shape": { "box": { "min": [0, 0, 0], "max": ["=w", "=h", 5] } } } ] }
    ;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const src = document.parameterSources(a, text);
    try testing.expectEqual(@as(usize, 2), src.len);
    try testing.expectEqualStrings("=w / 2", src[1].text);
    // w 改成 50、h 改成 w / 4、加一个引用 h 的 d
    const next = try apply(gpa, text, .{ .set_parameters = &.{ .{ .name = "w", .text = "50" }, .{ .name = "h", .text = "=w / 4" }, .{ .name = "d", .text = "=h + 1" } } });
    defer gpa.free(next);
    try testing.expect(std.mem.find(u8, next, "\"=w / 4\"") != null);
    try testing.expect(std.mem.find(u8, next, "\"=h + 1\"") != null);
    try testing.expect(std.mem.find(u8, next, "\"=h\"") != null); // 尺寸里的表达式留着
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try document.parse(a, next, &diag);
    try testing.expectEqual(@as(f64, 12.5), doc.parameters[1].value);
    try testing.expectEqual(@as(f64, 13.5), doc.parameters[2].value);
    try testing.expectEqual(@as(f64, 50), doc.bodies[0].shape.box.max[0]);
    try testing.expectEqual(@as(f64, 12.5), doc.bodies[0].shape.box.max[1]);
    // 引用后面的参数、写错的数：算不了
    try testing.expectError(error.BadExpression, apply(gpa, text, .{ .set_parameters = &.{ .{ .name = "w", .text = "=h" }, .{ .name = "h", .text = "1" } } }));
    try testing.expectError(error.BadExpression, apply(gpa, text, .{ .set_parameters = &.{.{ .name = "w", .text = "4o" }} }));
}

test "编辑操作：新建草图 → 拉伸 → 改距离 → 删除，每一步写回的文本都能再解析、建模" {
    const gpa = testing.allocator;
    var text = try gpa.dupe(u8, template);
    defer gpa.free(text);
    const steps = [_]Op{
        .{ .add_sketch = .xy },
        .{ .extrude = .{ .sketch = "草图 1", .distance = 10 } },
        .{ .add_shape = .{ .cylinder = .{ .center = .{ 10, 10, -1 }, .radius = 4, .height = 12 } } },
    };
    for (steps) |op| {
        const next = try apply(gpa, text, op);
        gpa.free(text);
        text = next;
    }
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var diag: core.jsonc.Diagnostic = .{};
    var doc = try document.parse(arena.allocator(), text, &diag);
    try testing.expectEqual(@as(usize, 1), doc.sketches.len);
    try testing.expectEqual(@as(usize, 2), doc.bodies.len);
    try testing.expectEqualStrings("草图 1", doc.bodies[0].shape.extrude.sketch);
    // 改拉伸距离、给体 1 加一个减去的圆柱（属性面板就是这样改的）
    var b = doc.bodies[0];
    b.shape.extrude.distance = 15;
    b.subtract = &.{doc.bodies[1].shape};
    const next = try apply(gpa, text, .{ .set_body = .{ .index = 0, .body = b } });
    gpa.free(text);
    text = next;
    const next2 = try apply(gpa, text, .{ .delete_body = 1 });
    gpa.free(text);
    text = next2;
    doc = try document.parse(arena.allocator(), text, &diag);
    var built = try document.build(gpa, &doc);
    defer built.deinit();
    // 40×20 的矩形（草图里宽高没定，按初值）拉伸 15，减一个 r=4 的圆柱（只到 z = 11：盲孔）
    const v = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, 0.05)).?;
    try testing.expectApproxEqRel(40 * 20 * 15 - std.math.pi * 16 * 11, v, 3e-3);
    try testing.expectEqual(@as(usize, 2), built.sketches.items[0].dof);
}
