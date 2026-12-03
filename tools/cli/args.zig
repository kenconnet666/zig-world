//! 命令行参数：命令的 `Args` 结构体在编译期生成解析和帮助（字段默认值就是参数的默认值，`docs` 漏写一项编译不过）。
//!
//!   pub const Args = struct { page: Page = .material, depth: u16 = 64, crop: ?[]const u8 = null, json: bool = false };
//!   pub const positional = .{"page"};            // 按位置给的参数（顺序就是位置），其余写成 --名字 值
//!   pub const docs = .{ .page = "……", .depth = "……", .crop = "……", .json = "……" };
//!
//! 取值类型：字符串、整数、浮点、布尔（`--json` 为真，`--json=false` 为假）、枚举（按名字）、可空（不写是 null）、
//! `[2]f32`（写成 `x,y`）。字段名里的下划线在命令行上写成短横线（`--fixed-text`）。
const std = @import("std");

pub const Error = error{ BadArgs, Help };

/// 解析 argv（命令名之后的部分）。出错时往 err 写一句说明，返回 error.BadArgs；有 --help / -h 时返回 error.Help
pub fn parse(comptime C: type, arena: std.mem.Allocator, argv: []const []const u8, err: *std.Io.Writer) Error!C.Args {
    const A = C.Args;
    const info = @typeInfo(A).@"struct";
    comptime {
        for (info.field_names) |name| _ = docOf(C, name);
    }
    const positional: []const []const u8 = if (@hasDecl(C, "positional")) &C.positional else &.{};
    var out: A = .{};
    var given: [info.field_names.len]bool = @splat(false);
    var pos: usize = 0;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return error.Help;
        if (std.mem.startsWith(u8, arg, "--")) {
            const body = arg[2..];
            const eq = std.mem.findScalar(u8, body, '=');
            const key = if (eq) |e| body[0..e] else body;
            var matched = false;
            inline for (info.field_names, info.field_types, 0..) |name, T, k| if (sameName(name, key)) {
                matched = true;
                if (T == bool and eq == null) {
                    // 开关可以只写名字，也可以跟着写 true / false（帮助里就是这么写的）
                    const next: ?[]const u8 = if (i + 1 < argv.len) argv[i + 1] else null;
                    if (next != null and (std.mem.eql(u8, next.?, "true") or std.mem.eql(u8, next.?, "false"))) {
                        @field(out, name) = std.mem.eql(u8, next.?, "true");
                        i += 1;
                    } else @field(out, name) = true;
                } else {
                    const text = if (eq) |e| body[e + 1 ..] else blk: {
                        i += 1;
                        if (i >= argv.len) return fail(err, "--{s} 后面要给一个值", .{key});
                        break :blk argv[i];
                    };
                    @field(out, name) = value(T, arena, text) catch return fail(err, "--{s} 的值不对：{s}（要{s}）", .{ key, text, comptime typeHint(T) });
                }
                given[k] = true;
            };
            if (!matched) return fail(err, "不认识的参数 --{s}（--help 看这个命令认哪些）", .{key});
        } else {
            if (pos >= positional.len) return fail(err, "多给了位置参数：{s}", .{arg});
            var matched = false;
            inline for (info.field_names, info.field_types, 0..) |name, T, k| if (std.mem.eql(u8, name, positional[pos])) {
                matched = true;
                @field(out, name) = value(T, arena, arg) catch return fail(err, "{s} 的值不对：{s}（要{s}）", .{ name, arg, comptime typeHint(T) });
                given[k] = true;
            };
            std.debug.assert(matched);
            pos += 1;
        }
    }
    // 没有默认值的位置参数是必填的（Args 里用 `required` 列出）
    if (@hasDecl(C, "required")) inline for (C.required) |req| {
        inline for (info.field_names, 0..) |name, k| if (comptime std.mem.eql(u8, name, req)) {
            if (!given[k]) return fail(err, "缺少参数 {s}", .{req});
        };
    };
    return out;
}

fn fail(err: *std.Io.Writer, comptime f: []const u8, args: anytype) Error {
    err.print(f ++ "\n", args) catch {};
    return error.BadArgs;
}

/// 字段名和命令行上的名字比较：下划线 = 短横线
fn sameName(field: []const u8, key: []const u8) bool {
    if (field.len != key.len) return false;
    for (field, key) |a, b| if (a != b and !(a == '_' and b == '-')) return false;
    return true;
}

fn value(comptime T: type, arena: std.mem.Allocator, text: []const u8) !T {
    switch (@typeInfo(T)) {
        .optional => |o| return try value(o.child, arena, text),
        .bool => return if (std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "1")) true else if (std.mem.eql(u8, text, "false") or std.mem.eql(u8, text, "0")) false else error.Bad,
        .int => return std.fmt.parseInt(T, text, 0),
        .float => return std.fmt.parseFloat(T, text),
        .@"enum" => return std.meta.stringToEnum(T, text) orelse error.Bad,
        .array => |a| {
            var out: T = undefined;
            var it = std.mem.splitScalar(u8, text, ',');
            for (&out) |*o| o.* = try value(a.child, arena, std.mem.trim(u8, it.next() orelse return error.Bad, " "));
            if (it.next() != null) return error.Bad;
            return out;
        },
        .pointer => |p| {
            if (p.child != u8) @compileError("参数类型不支持：" ++ @typeName(T));
            return try arena.dupe(u8, text);
        },
        else => @compileError("参数类型不支持：" ++ @typeName(T)),
    }
}

fn typeHint(comptime T: type) []const u8 {
    return switch (@typeInfo(T)) {
        .optional => |o| typeHint(o.child),
        .bool => "true / false",
        .int => "整数",
        .float => "数字",
        .@"enum" => |e| blk: {
            var s: []const u8 = "";
            for (e.field_names, 0..) |n, k| s = s ++ (if (k == 0) "" else " / ") ++ n;
            break :blk s;
        },
        .array => |a| std.fmt.comptimePrint("{d} 个数字，逗号分开", .{a.len}),
        else => "文字",
    };
}

/// 一个命令的帮助：用法一行、说明、每个参数（类型、默认值、说明）
pub fn help(comptime C: type, comptime group: []const u8, w: *std.Io.Writer) !void {
    const info = @typeInfo(C.Args).@"struct";
    const positional: []const []const u8 = if (@hasDecl(C, "positional")) &C.positional else &.{};
    try w.print("zw {s} {s}", .{ group, C.name });
    inline for (positional) |p| try w.print(" <{s}>", .{p});
    try w.writeAll(" [参数]\n  ");
    try w.writeAll(C.summary);
    try w.writeAll("\n\n");
    if (@hasDecl(C, "details")) try w.print("{s}\n\n", .{C.details});
    inline for (info.field_names, info.field_types, info.field_attrs) |name, T, attrs| {
        const is_pos = comptime for (positional) |p| {
            if (std.mem.eql(u8, p, name)) break true;
        } else false;
        var name_buf: [64]u8 = undefined;
        const shown = dashed(&name_buf, name);
        if (is_pos) try w.print("  <{s}>", .{shown}) else try w.print("  --{s}", .{shown});
        try w.print("  （{s}", .{comptime typeHint(T)});
        const def = comptime attrs.defaultValue(T).?;
        try writeDefault(w, T, def);
        try w.print("）\n      {s}\n", .{comptime docOf(C, name)});
    }
}

/// 参数的说明：先找命令自己的 `docs`，再找组里公共参数的 `common_docs`；都没有编译不过
fn docOf(comptime C: type, comptime name: []const u8) []const u8 {
    if (@hasField(@TypeOf(C.docs), name)) return @field(C.docs, name);
    if (@hasDecl(C, "common_docs") and @hasField(@TypeOf(C.common_docs), name)) return @field(C.common_docs, name);
    @compileError(@typeName(C) ++ ".Args." ++ name ++ " 缺少文档说明");
}

/// 把公共参数和命令自己的参数拼成一个 Args（字段顺序：自己的在前）
pub fn Merge(comptime Own: type, comptime Common: type) type {
    const a = @typeInfo(Own).@"struct";
    const b = @typeInfo(Common).@"struct";
    return @Struct(.auto, null, a.field_names ++ b.field_names, a.field_types ++ b.field_types, a.field_attrs ++ b.field_attrs);
}

fn dashed(buf: []u8, name: []const u8) []const u8 {
    const s = buf[0..name.len];
    for (name, s) |c, *o| o.* = if (c == '_') '-' else c;
    return s;
}

fn writeDefault(w: *std.Io.Writer, comptime T: type, v: T) !void {
    switch (@typeInfo(T)) {
        .optional => if (v) |x| try writeDefault(w, @TypeOf(x), x),
        .bool => if (v) try w.writeAll("，默认 true"),
        .int, .float => try w.print("，默认 {d}", .{v}),
        .@"enum" => try w.print("，默认 {t}", .{v}),
        .array => try w.print("，默认 {any}", .{v}),
        .pointer => if (v.len > 0) try w.print("，默认 {s}", .{v}),
        else => {},
    }
}

test "参数：位置参数、--名字 值、--名字=值、布尔开关、枚举、x,y、可空、短横线" {
    const C = struct {
        pub const name = "t";
        pub const summary = "测试";
        pub const Args = struct { page: enum { a, b } = .a, depth: u16 = 64, fixed_text: bool = false, at: ?[2]f32 = null, query: ?[]const u8 = null };
        pub const positional = .{ "page", "query" };
        pub const docs = .{ .page = "页", .depth = "深", .fixed_text = "定宽", .at = "位置", .query = "查询" };
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var sink: std.Io.Writer.Discarding = .init(&.{});
    const a = try parse(C, arena.allocator(), &.{ "b", "button:保存", "--depth=3", "--fixed-text", "--at", "10, 20.5" }, &sink.writer);
    try std.testing.expectEqual(.b, a.page);
    try std.testing.expectEqualStrings("button:保存", a.query.?);
    try std.testing.expectEqual(@as(u16, 3), a.depth);
    try std.testing.expect(a.fixed_text);
    try std.testing.expectEqual([2]f32{ 10, 20.5 }, a.at.?);
    try std.testing.expectError(error.BadArgs, parse(C, arena.allocator(), &.{"--nope"}, &sink.writer));
    try std.testing.expectError(error.BadArgs, parse(C, arena.allocator(), &.{ "a", "q", "extra" }, &sink.writer));
    try std.testing.expectError(error.Help, parse(C, arena.allocator(), &.{"--help"}, &sink.writer));
    // 开关后面可以跟 true / false（不当位置参数）
    try std.testing.expect((try parse(C, arena.allocator(), &.{ "--fixed-text", "true", "b" }, &sink.writer)).fixed_text);
    const off = try parse(C, arena.allocator(), &.{ "--fixed-text", "false" }, &sink.writer);
    try std.testing.expect(!off.fixed_text);
}
