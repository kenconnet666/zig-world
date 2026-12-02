//! 从 Unicode 18 的官方属性文件生成扩展字素簇查询表。同一页 256 个码点，属性完全一样的页共用。
const std = @import("std");

const Break = enum(u4) { Other, CR, LF, Control, Extend, ZWJ, Regional_Indicator, Prepend, SpacingMark, L, V, T, LV, LVT };
const Indic = enum(u2) { None, Consonant, Extend, Linker };
const Property = packed struct(u8) { kind: Break = .Other, indic: Indic = .None, pictographic: bool = false, padding: u1 = 0 };

fn load(init: std.process.Init, table: []Property, file: []const u8, kind: enum { grapheme, indic, emoji }) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, file, init.gpa, .limited(4 << 20));
    defer init.gpa.free(bytes);
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        const content = std.mem.trim(u8, line[0 .. std.mem.findScalar(u8, line, '#') orelse line.len], " \r\t");
        if (content.len == 0) continue;
        var fields = std.mem.tokenizeAny(u8, content, "; \t\r");
        const span = fields.next() orelse return error.MissingRange;
        const name = fields.next() orelse return error.MissingProperty;
        if (kind == .indic and !std.mem.eql(u8, name, "InCB")) continue;
        if (kind == .emoji and !std.mem.eql(u8, name, "Extended_Pictographic")) continue;
        var bounds = std.mem.splitSequence(u8, span, "..");
        const first = try std.fmt.parseInt(u32, bounds.next().?, 16);
        const last = if (bounds.next()) |end| try std.fmt.parseInt(u32, end, 16) else first;
        if (last < first or last >= table.len) return error.InvalidRange;
        const affected = table[first .. last + 1];
        switch (kind) {
            .grapheme => {
                const value = std.meta.stringToEnum(Break, name) orelse return error.UnknownProperty;
                for (affected) |*p| p.kind = value;
            },
            .indic => {
                const value = std.meta.stringToEnum(Indic, fields.next() orelse return error.MissingProperty) orelse return error.UnknownProperty;
                for (affected) |*p| p.indic = value;
            },
            .emoji => for (affected) |*p| {
                p.pictographic = true;
            },
        }
    }
}

fn enumDecl(w: *std.Io.Writer, comptime E: type, label: []const u8) !void {
    try w.print("pub const {s} = enum(u{d}) {{ ", .{ label, @bitSizeOf(E) });
    for (@typeInfo(E).@"enum".field_names) |name| try w.print("{s}, ", .{name});
    try w.writeAll("};\n");
}

fn row(w: *std.Io.Writer, values: anytype) !void {
    for (values, 0..) |v, i| {
        if (i % 32 == 0) try w.writeAll("\n    ");
        try w.print("{d},", .{v});
    }
    try w.writeByte('\n');
}

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const all = try a.alloc(Property, 0x110000);
    defer a.free(all);
    @memset(all, .{});
    try load(init, all, "third_party/unicode/GraphemeBreakProperty.txt", .grapheme);
    try load(init, all, "third_party/unicode/DerivedCoreProperties.txt", .indic);
    try load(init, all, "third_party/unicode/emoji-data.txt", .emoji);
    var pages: std.array_hash_map.Auto([256]u8, void) = .empty;
    defer pages.deinit(a);
    var indices: [0x1100]u16 = undefined;
    for (&indices, 0..) |*index, i| {
        const key: [256]u8 = std.mem.sliceAsBytes(all[i * 256 ..][0..256])[0..256].*;
        const entry = try pages.getOrPut(a, key);
        index.* = @intCast(entry.index);
    }
    var output: std.Io.Writer.Allocating = .init(a);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! 生成自 Unicode 18.0.0。不要手改，运行 zig build gen-unicode。数据许可见 third_party/unicode/LICENSE.txt。\n// zig fmt: off\n");
    try enumDecl(w, Break, "Break");
    try enumDecl(w, Indic, "Indic");
    const index_bits: usize = if (pages.count() <= 256) 8 else 16;
    try w.print("pub const index = [_]u{d}{{", .{index_bits});
    try row(w, &indices);
    try w.writeAll("};\npub const pages = [_][256]u8{\n");
    for (pages.keys()) |page| {
        try w.writeAll(".{");
        try row(w, &page);
        try w.writeAll("},\n");
    }
    try w.writeAll("};\n");
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "src/text/grapheme_data.zig", .data = output.written() });
    std.debug.print("{d} pages, {d} bytes\n", .{ pages.count(), pages.count() * 256 + indices.len * (index_bits / 8) });
}
