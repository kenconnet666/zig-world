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
    const kept = try keepExpressions(gpa, a, text, out.written());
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

/// 重新写出的文本里，原来写成表达式（"=..."）、值没变的数字换回表达式：不然界面上改一个体，整份文档的表达式都变成数。
/// 按 JSON 路径（对象按键、数组按下标）对应旧的原文、旧的算好的值和新文本；界面改了这个数（值不同）就用新的数。
/// 删了中间的一项时后面的下标错位，值对不上就不换（丢了表达式，但不会换错）
fn keepExpressions(gpa: Allocator, a: Allocator, old_text: []const u8, new_text: []const u8) ![]u8 {
    var diag: core.jsonc.Diagnostic = .{};
    const raw = core.jsonc.parse(a, old_text, &diag) catch return gpa.dupe(u8, new_text);
    const evaluated = document.substitute(a, old_text, raw, &diag) catch return gpa.dupe(u8, new_text);
    const fresh = try core.jsonc.parse(a, new_text, &diag);
    var subs: std.ArrayList(Sub) = .empty;
    try collectExpressions(a, raw, evaluated, fresh, &subs);
    // 从后往前接（前面的偏移不变）
    std.mem.sort(Sub, subs.items, {}, struct {
        fn lt(_: void, x: Sub, y: Sub) bool {
            return x.at < y.at;
        }
    }.lt);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var last: usize = 0;
    for (subs.items) |s| {
        try out.appendSlice(gpa, new_text[last..s.at]);
        var w: std.Io.Writer.Allocating = .init(a);
        try core.jsonc.writeString(&w.writer, s.expr);
        try out.appendSlice(gpa, w.written());
        last = s.at + s.len;
    }
    try out.appendSlice(gpa, new_text[last..]);
    return out.toOwnedSlice(gpa);
}

const Sub = struct { at: usize, len: usize, expr: []const u8 };
const Value = core.jsonc.Value;

fn collectExpressions(a: Allocator, raw: Value, evaluated: Value, fresh: Value, out: *std.ArrayList(Sub)) !void {
    switch (raw.data) {
        .string => |s| if (s.len > 0 and s[0] == '=' and evaluated.data == .number and fresh.data == .number) {
            const x = std.fmt.parseFloat(f64, evaluated.data.number) catch return;
            const y = std.fmt.parseFloat(f64, fresh.data.number) catch return;
            if (@abs(x - y) <= 1e-9 * @max(1, @abs(x))) try out.append(a, .{ .at = fresh.at, .len = fresh.data.number.len, .expr = s });
        },
        .array => |items| if (evaluated.data == .array and fresh.data == .array) {
            const n = @min(items.len, fresh.data.array.len);
            for (items[0..n], evaluated.data.array[0..n], fresh.data.array[0..n]) |r, e, f| try collectExpressions(a, r, e, f, out);
        },
        .object => |members| if (evaluated.data == .object and fresh.data == .object) {
            for (members, evaluated.data.object) |r, e| {
                const f = fresh.get(r.key) orelse continue;
                try collectExpressions(a, r.value, e.value, f.*, out);
            }
        },
        else => {},
    }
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
