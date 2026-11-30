//! vk.xml → Zig 绑定的生成器。`zig build gen-vk` 跑它，输出 `src/gpu/vulkan/vk.zig`（生成结果进仓库，docs/third-party.md 第 6 条）。
//! 自己写的（自己定的：plan 原定裁剪 vulkan-zig，但它要从网上克隆；本机有 ash 的生成器（Rust）和规范可以对照，
//! Zig 写一个只覆盖本仓库要的部分并不大）。命名和形状：
//! - 类型去掉 `Vk` 前缀；`FlagBits` 并进 `Flags`（和 ash 一样）；`PFN_vkX` → `PfnX`；
//! - 字段 snake_case（`pNext` → `p_next`）；枚举值去掉类型前缀和类型自己的厂商后缀、小写（`VK_FORMAT_R8_UNORM` → `.r8_unorm`）；
//! - 位掩码是 `packed struct(u32/u64)` 的 bool 字段（去掉 `_BIT`），多位的组合值是声明；
//! - 句柄是 `enum(usize/u64) { null_handle = 0, _ }`；结构体 `s_type` 有默认值、`p_next` 和 optional 的成员默认空 / 零；
//! - 命令按第一个参数分进三张函数表（全局 / 实例 / 设备），扩展的命令是可空字段；`load` 按字段名拼出 C 名字去取。
const std = @import("std");
const xml = @import("xml.zig");
const registry = @import("registry.zig");
const Registry = registry.Registry;
const Selection = registry.Selection;
const Writer = std.Io.Writer;

/// 生成哪个版本以内的核心
const max_version = "1.4";

/// 要的扩展（只实现本机这一档，见 plan.md Z3；要新扩展加在这里重新生成）
const extensions = [_][]const u8{
    "VK_KHR_surface",
    "VK_KHR_win32_surface",
    "VK_KHR_get_surface_capabilities2",
    "VK_KHR_swapchain",
    "VK_KHR_surface_maintenance1",
    "VK_KHR_swapchain_maintenance1",
    "VK_KHR_present_mode_fifo_latest_ready",
    "VK_KHR_present_id2",
    "VK_KHR_present_wait2",
    "VK_EXT_debug_utils",
    "VK_EXT_layer_settings",
    "VK_EXT_memory_budget",
    "VK_EXT_memory_priority",
    "VK_EXT_pageable_device_local_memory",
    "VK_KHR_deferred_host_operations",
    "VK_KHR_acceleration_structure",
    "VK_KHR_ray_query",
    "VK_EXT_mesh_shader",
    "VK_EXT_descriptor_buffer",
    "VK_EXT_descriptor_heap",
    "VK_KHR_calibrated_timestamps",
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.log.err("用法：gen-vk <vk.xml> <输出 vk.zig>", .{});
        return error.InvalidArguments;
    }
    const src = try std.Io.Dir.cwd().readFileAlloc(io, args[1], arena, .limited(64 << 20));
    var reg = try Registry.load(arena, src);
    var sel = try Selection.init(&reg, max_version, &extensions);

    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    var g: Gen = .{ .reg = &reg, .sel = &sel, .w = &out.writer, .arena = arena };
    try g.render();

    // 用标准库的格式化器排一遍版（顺便确认生成的是合法的 Zig）
    const source = try arena.dupeSentinel(u8, out.written(), 0);
    var tree = try std.zig.Ast.parse(gpa, source, .{});
    defer tree.deinit(gpa);
    if (tree.errors.len > 0) {
        for (tree.errors[0..@min(tree.errors.len, 10)]) |e| {
            const loc = tree.tokenLocation(0, e.token);
            std.log.err("生成的代码第 {d} 行第 {d} 列：{t}", .{ loc.line + 1, loc.column + 1, e.tag });
        }
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[2], .data = source });
        return error.GeneratedInvalidZig;
    }
    const formatted = try tree.renderAlloc(gpa);
    defer gpa.free(formatted);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[2], .data = formatted });
}

const c_types = [_]struct { []const u8, []const u8 }{
    .{ "void", "anyopaque" },  .{ "char", "u8" },        .{ "float", "f32" },       .{ "double", "f64" },
    .{ "int8_t", "i8" },       .{ "uint8_t", "u8" },     .{ "int16_t", "i16" },     .{ "uint16_t", "u16" },
    .{ "int32_t", "i32" },     .{ "uint32_t", "u32" },   .{ "int64_t", "i64" },     .{ "uint64_t", "u64" },
    .{ "size_t", "usize" },    .{ "int", "c_int" },
    // 平台类型（只有 Windows）
    .{ "HINSTANCE", "*anyopaque" }, .{ "HWND", "*anyopaque" }, .{ "HMONITOR", "*anyopaque" }, .{ "HANDLE", "*anyopaque" },
    .{ "DWORD", "u32" },       .{ "LPCWSTR", "[*:0]const u16" }, .{ "SECURITY_ATTRIBUTES", "anyopaque" },
};

const Gen = struct {
    reg: *const Registry,
    sel: *const Selection,
    w: *Writer,
    arena: std.mem.Allocator,
    /// 已经输出过的 Zig 类型名（FlagBits 和 Flags 并成一个）
    emitted: std.StringHashMapUnmanaged(void) = .empty,

    fn print(g: *Gen, comptime fmt: []const u8, args: anytype) !void {
        try g.w.print(fmt, args);
    }

    fn render(g: *Gen) !void {
        try g.print(
            \\//! 生成的，不要手改。生成：`zig build gen-vk`（tools/gen/vk，输入 third_party/vulkan/vk.xml）。
            \\//! 核心 {s} 以内，扩展见生成器里的清单。
            \\const std = @import("std");
            \\
            \\pub fn makeApiVersion(variant: u32, major: u32, minor: u32, patch: u32) u32 {{
            \\    return (variant << 29) | (major << 22) | (minor << 12) | patch;
            \\}}
            \\pub const api_version_1_4 = makeApiVersion(0, 1, 4, 0);
            \\pub const TRUE: Bool32 = 1;
            \\pub const FALSE: Bool32 = 0;
            \\
            \\/// 位掩码的方法（每个 Flags 类型都有）
            \\pub fn FlagsMixin(comptime F: type) type {{
            \\    const Int = @typeInfo(F).@"struct".backing_integer.?;
            \\    return struct {{
            \\        pub fn toInt(f: F) Int {{ return @bitCast(f); }}
            \\        pub fn fromInt(i: Int) F {{ return @bitCast(i); }}
            \\        pub fn merge(a: F, b: F) F {{ return fromInt(toInt(a) | toInt(b)); }}
            \\        pub fn intersect(a: F, b: F) F {{ return fromInt(toInt(a) & toInt(b)); }}
            \\        pub fn subtract(a: F, b: F) F {{ return fromInt(toInt(a) & ~toInt(b)); }}
            \\        pub fn contains(a: F, b: F) bool {{ return toInt(a) & toInt(b) == toInt(b); }}
            \\        pub fn isEmpty(a: F) bool {{ return toInt(a) == 0; }}
            \\    }};
            \\}}
            \\
            \\
        , .{max_version});
        try g.constants();
        for (g.reg.type_order.items) |t| {
            const name = Registry.typeName(t).?;
            if (!g.sel.types.contains(name)) continue;
            try g.typeDecl(t, name);
        }
        try g.commands();
    }

    // ─── 名字 ───

    fn typeIdent(g: *Gen, c: []const u8) ![]const u8 {
        for (c_types) |m| if (std.mem.eql(u8, c, m[0])) return m[1];
        if (std.mem.startsWith(u8, c, "PFN_vk")) return std.fmt.allocPrint(g.arena, "Pfn{s}", .{c[6..]});
        const base = if (std.mem.startsWith(u8, c, "Vk")) c[2..] else c;
        if (std.mem.indexOf(u8, base, "FlagBits")) |i| return std.fmt.allocPrint(g.arena, "{s}Flags{s}", .{ base[0..i], base[i + 8 ..] });
        return base;
    }

    /// camelCase → snake_case（连续大写当缩写：`deviceID` → `device_id`）
    fn snake(g: *Gen, s: []const u8) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (s, 0..) |c, i| {
            if (std.ascii.isUpper(c) and i > 0) {
                const prev = s[i - 1];
                const next_lower = i + 1 < s.len and std.ascii.isLower(s[i + 1]);
                if (std.ascii.isLower(prev) or std.ascii.isDigit(prev) or (std.ascii.isUpper(prev) and next_lower)) try out.append(g.arena, '_');
            }
            try out.append(g.arena, std.ascii.toLower(c));
        }
        return out.items;
    }

    /// 类型名 → 枚举值的前缀和类型自己的厂商后缀：`VkPresentModeKHR` → ("VK_PRESENT_MODE_", "KHR")，
    /// `VkPipelineStageFlagBits2` → ("VK_PIPELINE_STAGE_2_", "")
    fn enumPrefix(g: *Gen, type_name: []const u8) !struct { prefix: []const u8, tag: []const u8 } {
        var base = type_name[2..];
        var tag: []const u8 = "";
        var ti = g.reg.root.child("tags").?.elements("tag");
        while (ti.next()) |t| {
            const n = t.attr("name").?;
            if (std.mem.endsWith(u8, base, n) and n.len > tag.len) tag = n;
        }
        base = base[0 .. base.len - tag.len];
        var digits: []const u8 = "";
        if (std.mem.indexOf(u8, base, "FlagBits")) |i| {
            digits = base[i + 8 ..];
            base = base[0..i];
        }
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(g.arena, "VK_");
        for (base, 0..) |c, i| {
            if (std.ascii.isUpper(c) and i > 0 and (std.ascii.isLower(base[i - 1]) or std.ascii.isDigit(base[i - 1]))) try out.append(g.arena, '_');
            try out.append(g.arena, std.ascii.toUpper(c));
        }
        try out.append(g.arena, '_');
        if (digits.len > 0) {
            try out.appendSlice(g.arena, digits);
            try out.append(g.arena, '_');
        }
        return .{ .prefix = out.items, .tag = tag };
    }

    /// 枚举值名 → 字段名
    fn valueIdent(g: *Gen, type_name: []const u8, value_name: []const u8, bitmask: bool) ![]const u8 {
        const p = try g.enumPrefix(type_name);
        var v = value_name;
        if (std.mem.startsWith(u8, v, p.prefix)) v = v[p.prefix.len..] else if (std.mem.startsWith(u8, v, "VK_")) v = v[3..];
        if (p.tag.len > 0 and v.len > p.tag.len + 1 and std.mem.endsWith(u8, v, p.tag) and v[v.len - p.tag.len - 1] == '_') v = v[0 .. v.len - p.tag.len - 1];
        if (bitmask) {
            if (std.mem.endsWith(u8, v, "_BIT")) {
                v = v[0 .. v.len - 4];
            } else if (std.mem.lastIndexOf(u8, v, "_BIT_")) |k| {
                // `_BIT_EXT` 这种：去掉 _BIT 留下厂商后缀
                if (std.mem.indexOfScalar(u8, v[k + 5 ..], '_') == null) v = try std.fmt.allocPrint(g.arena, "{s}{s}", .{ v[0..k], v[k + 4 ..] });
            }
        }
        return std.ascii.allocLowerString(g.arena, v);
    }

    fn constIdent(g: *Gen, c_name: []const u8) ![]const u8 {
        return std.ascii.allocLowerString(g.arena, if (std.mem.startsWith(u8, c_name, "VK_")) c_name[3..] else c_name);
    }

    // ─── 常量 ───

    fn constants(g: *Gen) !void {
        for (g.sel.constants.items) |c| {
            // VK_TRUE / VK_FALSE 在文件头写成 TRUE / FALSE（true、false 是关键字）
            if (std.mem.eql(u8, c.name, "VK_TRUE") or std.mem.eql(u8, c.name, "VK_FALSE")) continue;
            const id = try g.constIdent(c.name);
            const v = c.value;
            if (std.mem.startsWith(u8, v, "\"")) {
                try g.print("pub const {f}: [:0]const u8 = {s};\n", .{ std.zig.fmtId(id), v });
            } else if (std.mem.startsWith(u8, v, "VK_")) {
                try g.print("pub const {f} = {f};\n", .{ std.zig.fmtId(id), std.zig.fmtId(try g.constIdent(v)) });
            } else if (std.mem.startsWith(u8, v, "(~")) {
                // (~0U)、(~0ULL)、(~1U)
                const inner = v[2 .. v.len - 1];
                const is64 = std.mem.endsWith(u8, inner, "ULL");
                const digits = std.mem.trimEnd(u8, inner, "UL");
                try g.print("pub const {f}: {s} = ~@as({s}, {s});\n", .{ std.zig.fmtId(id), if (is64) "u64" else "u32", if (is64) "u64" else "u32", digits });
            } else if (std.mem.endsWith(u8, v, "F")) {
                try g.print("pub const {f}: f32 = {s};\n", .{ std.zig.fmtId(id), v[0 .. v.len - 1] });
            } else {
                const t: []const u8 = if (c.type) |ct| try g.typeIdent(ct) else "comptime_int";
                try g.print("pub const {f}: {s} = {s};\n", .{ std.zig.fmtId(id), t, v });
            }
        }
        try g.print("\n", .{});
    }

    // ─── 类型 ───

    fn typeDecl(g: *Gen, t: *const xml.Element, name: []const u8) !void {
        const cat = t.attr("category") orelse {
            // 平台类型（requires="windows.h"）：用映射表，不单独输出
            return;
        };
        const zig_name = try g.typeIdent(name);
        if (g.emitted.contains(zig_name)) return;
        if (t.attr("alias")) |al| {
            try g.emitted.put(g.arena, zig_name, {});
            return g.print("pub const {s} = {s};\n", .{ zig_name, try g.typeIdent(al) });
        }
        if (std.mem.eql(u8, cat, "basetype")) {
            try g.emitted.put(g.arena, zig_name, {});
            if (t.childText("type")) |base| {
                const ptr = std.mem.indexOfScalar(u8, textAfter(t, "type"), '*') != null;
                try g.print("pub const {s} = {s}{s};\n", .{ zig_name, if (ptr) "?*" else "", try g.typeIdent(base) });
            } else try g.print("pub const {s} = opaque {{}};\n", .{zig_name});
        } else if (std.mem.eql(u8, cat, "handle")) {
            try g.emitted.put(g.arena, zig_name, {});
            const dispatchable = std.mem.eql(u8, t.childText("type") orelse "", "VK_DEFINE_HANDLE");
            try g.print("pub const {s} = enum({s}) {{ null_handle = 0, _ }};\n", .{ zig_name, if (dispatchable) "usize" else "u64" });
        } else if (std.mem.eql(u8, cat, "bitmask")) {
            const bits = t.attr("requires") orelse t.attr("bitvalues");
            const wide = std.mem.eql(u8, t.childText("type") orelse "", "VkFlags64");
            try g.flags(zig_name, bits, wide);
        } else if (std.mem.eql(u8, cat, "enum")) {
            const block = g.reg.enums.get(name) orelse return g.print("pub const {s} = enum(i32) {{ _ }};\n", .{zig_name});
            if (std.mem.eql(u8, block.attr("type") orelse "", "bitmask")) {
                try g.flags(zig_name, name, std.mem.eql(u8, block.attr("bitwidth") orelse "", "64"));
            } else try g.enumDecl(zig_name, name, block);
        } else if (std.mem.eql(u8, cat, "struct") or std.mem.eql(u8, cat, "union")) {
            try g.emitted.put(g.arena, zig_name, {});
            try g.structDecl(t, zig_name, std.mem.eql(u8, cat, "union"));
        } else if (std.mem.eql(u8, cat, "funcpointer")) {
            try g.emitted.put(g.arena, zig_name, {});
            const proto = t.child("proto").?;
            try g.print("pub const {s} = *const fn (", .{zig_name});
            var pi = t.elements("param");
            var first = true;
            while (pi.next()) |p| {
                if (!first) try g.print(", ", .{});
                first = false;
                try g.print("{f}: {s}", .{ std.zig.fmtId(try g.snake(p.childText("name").?)), try g.memberType(p, true) });
            }
            try g.print(") callconv(.c) {s};\n", .{try g.returnType(proto)});
        }
        // include、define：不输出（版本宏换成 makeApiVersion）
    }

    fn flags(g: *Gen, zig_name: []const u8, bits_type: ?[]const u8, wide: bool) !void {
        if (g.emitted.contains(zig_name)) return;
        try g.emitted.put(g.arena, zig_name, {});
        const width: u7 = if (wide) 64 else 32;
        var names: [64]?[]const u8 = @splat(null);
        var multi: std.ArrayList(struct { name: []const u8, value: i64 }) = .empty;
        var aliases: std.ArrayList(struct { name: []const u8, target: []const u8 }) = .empty;
        if (bits_type) |bt| {
            if (g.reg.enums.get(bt)) |block| {
                var ei = block.elements("enum");
                while (ei.next()) |e| {
                    if (!registry.forVulkan(e)) continue;
                    const id = try g.valueIdent(bt, e.attr("name").?, true);
                    if (e.attr("bitpos")) |bp| {
                        const pos = try std.fmt.parseInt(u6, bp, 10);
                        if (names[pos] == null) names[pos] = id;
                    } else if (e.attr("value")) |v| {
                        try multi.append(g.arena, .{ .name = id, .value = try registry.parseCInt(v) });
                    } else if (e.attr("alias")) |al| try aliases.append(g.arena, .{ .name = id, .target = try g.valueIdent(bt, al, true) });
                }
            }
            if (g.sel.enum_ext.get(bt)) |ext| for (ext.items) |e| {
                const id = try g.valueIdent(bt, e.name, true);
                switch (e.value) {
                    .bitpos => |pos| if (names[pos] == null) {
                        names[pos] = id;
                    },
                    .int => |v| try multi.append(g.arena, .{ .name = id, .value = v }),
                    .alias => |al| try aliases.append(g.arena, .{ .name = id, .target = try g.valueIdent(bt, al, true) }),
                }
            };
        }
        try g.print("pub const {s} = packed struct(u{d}) {{\n", .{ zig_name, width });
        for (0..width) |i| {
            if (names[i]) |n| try g.print("    {f}: bool = false,\n", .{std.zig.fmtId(n)}) else try g.print("    _reserved_bit_{d}: bool = false,\n", .{i});
        }
        try g.print("    const M = FlagsMixin(@This());\n    pub const toInt = M.toInt;\n    pub const fromInt = M.fromInt;\n    pub const merge = M.merge;\n    pub const intersect = M.intersect;\n    pub const subtract = M.subtract;\n    pub const contains = M.contains;\n    pub const isEmpty = M.isEmpty;\n", .{});
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (names) |n| if (n) |x| try seen.put(g.arena, x, {});
        for (multi.items) |m| {
            if (seen.contains(m.name)) continue;
            try seen.put(g.arena, m.name, {});
            const v: u64 = @bitCast(m.value);
            try g.print("    pub const {f}: @This() = @bitCast(@as(u{d}, 0x{x}));\n", .{ std.zig.fmtId(m.name), width, if (wide) v else v & 0xFFFFFFFF });
        }
        for (aliases.items) |a| {
            if (seen.contains(a.name)) continue;
            // 别名指向单个位：给出只有那一位的值
            const pos = for (names, 0..) |n, i| {
                if (n != null and std.mem.eql(u8, n.?, a.target)) break i;
            } else {
                // 指向组合值
                if (seen.contains(a.target)) {
                    try seen.put(g.arena, a.name, {});
                    try g.print("    pub const {f}: @This() = {f};\n", .{ std.zig.fmtId(a.name), std.zig.fmtId(a.target) });
                }
                continue;
            };
            try seen.put(g.arena, a.name, {});
            try g.print("    pub const {f}: @This() = .{{ .{f} = true }};\n", .{ std.zig.fmtId(a.name), std.zig.fmtId(names[pos].?) });
        }
        try g.print("}};\n", .{});
    }

    fn enumDecl(g: *Gen, zig_name: []const u8, c_name: []const u8, block: *const xml.Element) !void {
        try g.emitted.put(g.arena, zig_name, {});
        const Field = struct { name: []const u8, value: i64 };
        var fields: std.ArrayList(Field) = .empty;
        var aliases: std.ArrayList(struct { name: []const u8, target: []const u8 }) = .empty;
        var ei = block.elements("enum");
        while (ei.next()) |e| {
            if (!registry.forVulkan(e)) continue;
            const id = try g.valueIdent(c_name, e.attr("name").?, false);
            if (e.attr("value")) |v| try fields.append(g.arena, .{ .name = id, .value = try registry.parseCInt(v) }) else if (e.attr("alias")) |al| try aliases.append(g.arena, .{ .name = id, .target = try g.valueIdent(c_name, al, false) });
        }
        if (g.sel.enum_ext.get(c_name)) |ext| for (ext.items) |e| {
            const id = try g.valueIdent(c_name, e.name, false);
            switch (e.value) {
                .int => |v| try fields.append(g.arena, .{ .name = id, .value = v }),
                .alias => |al| try aliases.append(g.arena, .{ .name = id, .target = try g.valueIdent(c_name, al, false) }),
                .bitpos => {},
            }
        };
        try g.print("pub const {s} = enum(i32) {{\n", .{zig_name});
        var by_value: std.AutoHashMapUnmanaged(i64, []const u8) = .empty;
        var names: std.StringHashMapUnmanaged([]const u8) = .empty;
        for (fields.items) |f| {
            if (names.contains(f.name)) continue;
            if (by_value.get(f.value)) |first| {
                // 同值不同名：当别名
                try aliases.append(g.arena, .{ .name = f.name, .target = first });
                continue;
            }
            try by_value.put(g.arena, f.value, f.name);
            try names.put(g.arena, f.name, f.name);
            try g.print("    {f} = {d},\n", .{ std.zig.fmtId(f.name), f.value });
        }
        try g.print("    _,\n", .{});
        // 别名可能指向别名：解到真正的字段
        var progress = true;
        var pending = aliases.items;
        while (progress and pending.len > 0) {
            progress = false;
            var rest: std.ArrayList(@TypeOf(pending[0])) = .empty;
            for (pending) |a| {
                if (names.contains(a.name)) continue;
                if (names.get(a.target)) |field| {
                    try names.put(g.arena, a.name, field);
                    try g.print("    pub const {f}: @This() = .{f};\n", .{ std.zig.fmtId(a.name), std.zig.fmtId(field) });
                    progress = true;
                } else try rest.append(g.arena, a);
            }
            pending = rest.items;
        }
        try g.print("}};\n", .{});
    }

    fn structDecl(g: *Gen, t: *const xml.Element, zig_name: []const u8, is_union: bool) !void {
        try g.print("pub const {s} = extern {s} {{\n", .{ zig_name, if (is_union) "union" else "struct" });
        const returned = std.mem.eql(u8, t.attr("returnedonly") orelse "", "true");
        var members: std.ArrayList(*xml.Element) = .empty;
        var mi = t.elements("member");
        while (mi.next()) |m| if (registry.forVulkan(m)) try members.append(g.arena, m);
        var i: usize = 0;
        while (i < members.items.len) : (i += 1) {
            const m = members.items[i];
            const name = m.childText("name").?;
            const after = textAfter(m, "name");
            if (std.mem.startsWith(u8, std.mem.trim(u8, after, " "), ":")) {
                // 位域：连着的几个并成一个 packed struct(u32)
                var parts: std.ArrayList(u8) = .empty;
                var body: std.ArrayList(u8) = .empty;
                var bits: u32 = 0;
                while (i < members.items.len) : (i += 1) {
                    const b = members.items[i];
                    const tail = std.mem.trim(u8, textAfter(b, "name"), " ");
                    if (!std.mem.startsWith(u8, tail, ":")) break;
                    const n = try std.fmt.parseInt(u32, std.mem.trim(u8, tail[1..], " "), 10);
                    const fname = try g.snake(b.childText("name").?);
                    if (parts.items.len > 0) try parts.appendSlice(g.arena, "_and_");
                    try parts.appendSlice(g.arena, fname);
                    try body.print(g.arena, "{f}: u{d}, ", .{ std.zig.fmtId(fname), n });
                    bits += n;
                    if (bits == 32) break;
                }
                try g.print("    {f}: packed struct(u32) {{ {s}}},\n", .{ std.zig.fmtId(parts.items), body.items });
                continue;
            }
            const field = try g.snake(name);
            const ty = try g.memberType(m, false);
            try g.print("    {f}: {s}", .{ std.zig.fmtId(field), ty });
            if (!is_union) {
                if (m.attr("values")) |v| {
                    try g.print(" = .{f}", .{std.zig.fmtId(try g.valueIdent("VkStructureType", v, false))});
                } else if (std.mem.eql(u8, name, "pNext") or ty[0] == '?') {
                    // 结构体里的指针都是可空类型，默认空（配合默认为 0 的计数）
                    try g.print(" = null", .{});
                } else if (std.mem.eql(u8, m.attr("optional") orelse "", "true") or returned) {
                    // 只输出的结构体要能写 `.{}`：给不出零值的（数组、枚举、结构体）用 std.mem.zeroes
                    if (try g.zeroValue(m, ty)) |z| try g.print(" = {s}", .{z}) else if (returned) try g.print(" = std.mem.zeroes({s})", .{ty});
                } else if (std.mem.eql(u8, m.childText("type").?, "VkBool32") and ty[0] != '[') {
                    // 特性结构体里几十个开关：默认关，只写要开的
                    try g.print(" = FALSE", .{});
                }
            }
            try g.print(",\n", .{});
        }
        try g.print("}};\n", .{});
    }

    /// optional 的成员的零值；不好给的（枚举、数组、结构体）返回 null
    fn zeroValue(g: *Gen, m: *const xml.Element, ty: []const u8) !?[]const u8 {
        if (ty[0] == '?') return "null";
        if (ty[0] == '[') return null;
        const c = m.childText("type").?;
        for (c_types) |ct| if (std.mem.eql(u8, ct[0], c)) return if (std.mem.eql(u8, ct[1], "f32") or std.mem.eql(u8, ct[1], "f64")) "0" else if (ct[1][0] == '*' or ct[1][0] == '[') null else "0";
        const t = g.reg.types.get(c) orelse return null;
        var resolved = t;
        while (resolved.attr("alias")) |al| resolved = g.reg.types.get(al) orelse return null;
        const cat = resolved.attr("category") orelse return null;
        if (std.mem.eql(u8, cat, "bitmask")) return ".{}";
        if (std.mem.eql(u8, cat, "handle")) return ".null_handle";
        if (std.mem.eql(u8, cat, "basetype") and resolved.child("type") != null) return if (std.mem.indexOfScalar(u8, textAfter(resolved, "type"), '*') != null) "null" else "0";
        if (std.mem.eql(u8, cat, "enum")) {
            const block = g.reg.enums.get(c) orelse return null;
            if (std.mem.eql(u8, block.attr("type") orelse "", "bitmask")) return ".{}";
        }
        return null;
    }

    /// 成员或参数的 Zig 类型（数组、指针、const、len、optional）
    fn memberType(g: *Gen, m: *const xml.Element, is_param: bool) ![]const u8 {
        const c = m.childText("type").?;
        const before = textBefore(m, "type");
        const between = textAfter(m, "type");
        const after_name = textAfter(m, "name");
        const is_const = std.mem.indexOf(u8, before, "const") != null;
        const stars = std.mem.count(u8, between, "*");
        // 第二级是不是 const：`const char* const*`
        const inner_const = stars == 2 and std.mem.indexOf(u8, between, "const") != null;
        var base = try g.typeIdent(c);
        // 函数指针：成员总可空，参数看 optional
        const is_pfn = std.mem.startsWith(u8, c, "PFN_");
        var lens: [2][]const u8 = .{ "", "" };
        if (m.attr("len")) |l| {
            var it = std.mem.splitScalar(u8, l, ',');
            lens[0] = it.next() orelse "";
            lens[1] = it.next() orelse "";
        }
        const optional = m.attr("optional") orelse "";
        // 数组参数（有 len，不是以 0 结尾的串）：计数为 0 时可以传空，vk.xml 不总是标 optional
        const is_array_param = is_param and lens[0].len > 0 and !std.mem.eql(u8, lens[0], "null-terminated");
        const opt_outer = !is_param or is_array_param or std.mem.startsWith(u8, optional, "true");
        var ty: []const u8 = base;
        if (stars == 0) {
            if (is_pfn) ty = try std.fmt.allocPrint(g.arena, "{s}{s}", .{ if (opt_outer) "?" else "", base });
        } else {
            if (std.mem.eql(u8, base, "anyopaque") and stars == 1) {
                ty = try std.fmt.allocPrint(g.arena, "{s}*{s}anyopaque", .{ if (opt_outer) "?" else "", if (is_const) "const " else "" });
            } else if (stars == 1) {
                const kind = ptrKind(lens[0], c);
                ty = try std.fmt.allocPrint(g.arena, "{s}{s}{s}{s}", .{ if (opt_outer) "?" else "", kind, if (is_const) "const " else "", base });
            } else {
                // 两级：外层按 len[0]，内层按 len[1]
                const inner_kind = ptrKind(lens[1], c);
                if (std.mem.eql(u8, base, "anyopaque")) base = "anyopaque";
                // 第二级不是 const 的是输出（`void** ppData`）：驱动写进来的指针可能是空的
                const inner = try std.fmt.allocPrint(g.arena, "{s}{s}{s}{s}", .{ if (inner_const) "" else "?", inner_kind, if (is_const) "const " else "", base });
                const outer_kind = ptrKind(lens[0], "");
                ty = try std.fmt.allocPrint(g.arena, "{s}{s}{s}{s}", .{ if (opt_outer) "?" else "", outer_kind, if (inner_const) "const " else "", inner });
            }
        }
        // 数组：`[N]`、`[<enum>X</enum>]`、`[3][4]`
        if (std.mem.indexOfScalar(u8, after_name, '[') != null or m.child("enum") != null) {
            var dims: std.ArrayList([]const u8) = .empty;
            if (m.childText("enum")) |e| try dims.append(g.arena, try g.constIdent(e));
            var rest = after_name;
            while (std.mem.indexOfScalar(u8, rest, '[')) |open| {
                const close = std.mem.indexOfScalarPos(u8, rest, open, ']') orelse break;
                const d = std.mem.trim(u8, rest[open + 1 .. close], " ");
                if (d.len > 0) try dims.append(g.arena, d);
                rest = rest[close + 1 ..];
            }
            var arr: std.ArrayList(u8) = .empty;
            for (dims.items) |d| try arr.print(g.arena, "[{s}]", .{d});
            try arr.appendSlice(g.arena, ty);
            return arr.items;
        }
        return ty;
    }

    fn returnType(g: *Gen, proto: *const xml.Element) ![]const u8 {
        const c = proto.childText("type").?;
        const stars = std.mem.count(u8, textAfter(proto, "type"), "*");
        if (std.mem.eql(u8, c, "void") and stars == 0) return "void";
        const base = try g.typeIdent(c);
        if (stars > 0) return std.fmt.allocPrint(g.arena, "?*{s}", .{base});
        if (std.mem.startsWith(u8, c, "PFN_")) return std.fmt.allocPrint(g.arena, "?{s}", .{base});
        return base;
    }

    // ─── 命令 ───

    fn commands(g: *Gen) !void {
        const Level = enum { base, instance, device };
        var tables: [3]std.ArrayList(u8) = .{ .empty, .empty, .empty };
        for (g.reg.command_order.items) |name| {
            if (!g.sel.commands.contains(name)) continue;
            var cmd = g.reg.commands.get(name).?;
            if (cmd.attr("alias")) |al| {
                // 核心版本也选了就只留核心的名字
                if (g.sel.commands.contains(al) and g.sel.command_extension.get(al) == null) continue;
                cmd = g.reg.commands.get(al).?;
            }
            if (std.mem.eql(u8, name, "vkGetInstanceProcAddr")) {
                try g.pfn(name, cmd);
                continue;
            }
            const proto = cmd.child("proto").?;
            var pi = cmd.elements("param");
            var params: std.ArrayList(*xml.Element) = .empty;
            while (pi.next()) |p| if (registry.forVulkan(p)) try params.append(g.arena, p);
            const first = if (params.items.len > 0) params.items[0].childText("type").? else "";
            const level: Level = if (std.mem.eql(u8, name, "vkGetDeviceProcAddr")) .instance else if (std.mem.eql(u8, first, "VkInstance") or std.mem.eql(u8, first, "VkPhysicalDevice")) .instance else if (std.mem.eql(u8, first, "VkDevice") or std.mem.eql(u8, first, "VkQueue") or std.mem.eql(u8, first, "VkCommandBuffer")) .device else .base;
            _ = proto;
            try g.pfn(name, cmd);
            const field = try std.fmt.allocPrint(g.arena, "{c}{s}", .{ std.ascii.toLower(name[2]), name[3..] });
            const optional = g.sel.command_extension.contains(name);
            try tables[@intFromEnum(level)].print(g.arena, "    {s}: {s}Pfn{s}{s},\n", .{ field, if (optional) "?" else "", name[2..], if (optional) " = null" else "" });
        }
        const names = [_][]const u8{ "BaseDispatch", "InstanceDispatch", "DeviceDispatch" };
        const docs = [_][]const u8{ "不需要实例的命令（建实例、查实例扩展和层）", "实例和物理设备的命令", "设备、队列、命令缓冲的命令" };
        for (names, docs, tables) |n, d, t| try g.print("\n/// {s}；扩展的命令是可空的（没开那个扩展时为 null）\npub const {s} = struct {{\n{s}}};\n", .{ d, n, t.items });
        try g.print(
            \\
            \\pub const LoadError = error{{CommandLoadFailure}};
            \\
            \\/// 取全局命令（`get` 是 vkGetInstanceProcAddr）
            \\pub fn loadBase(get: PfnGetInstanceProcAddr) LoadError!BaseDispatch {{
            \\    return load(BaseDispatch, Instance.null_handle, get);
            \\}}
            \\pub fn loadInstance(instance: Instance, get: PfnGetInstanceProcAddr) LoadError!InstanceDispatch {{
            \\    return load(InstanceDispatch, instance, get);
            \\}}
            \\/// `get` 是 vkGetDeviceProcAddr（直接取设备的函数，不经过实例那层分发）
            \\pub fn loadDevice(device: Device, get: PfnGetDeviceProcAddr) LoadError!DeviceDispatch {{
            \\    return load(DeviceDispatch, device, get);
            \\}}
            \\
            \\/// 按字段名拼 C 名字（`createBuffer` → `vkCreateBuffer`）去取；必需的取不到就报错
            \\fn load(comptime T: type, handle: anytype, get: anytype) LoadError!T {{
            \\    var t: T = undefined;
            \\    const info = @typeInfo(T).@"struct";
            \\    inline for (info.field_names, info.field_types) |name, F| {{
            \\        const c_name = comptime "vk" ++ [_]u8{{std.ascii.toUpper(name[0])}} ++ name[1..] ++ "\x00";
            \\        const p = get(handle, c_name[0 .. c_name.len - 1 :0]);
            \\        if (@typeInfo(F) == .optional) {{
            \\            @field(t, name) = if (p) |q| @ptrCast(q) else null;
            \\        }} else {{
            \\            @field(t, name) = @ptrCast(p orelse {{
            \\                std.log.err("Vulkan command missing: {{s}}", .{{c_name}});
            \\                return error.CommandLoadFailure;
            \\            }});
            \\        }}
            \\    }}
            \\    return t;
            \\}}
            \\
        , .{});
    }

    fn pfn(g: *Gen, name: []const u8, cmd: *const xml.Element) !void {
        try g.print("pub const Pfn{s} = *const fn (", .{name[2..]});
        var pi = cmd.elements("param");
        var first = true;
        while (pi.next()) |p| {
            if (!registry.forVulkan(p)) continue;
            if (!first) try g.print(", ", .{});
            first = false;
            try g.print("{f}: {s}", .{ std.zig.fmtId(try g.snake(p.childText("name").?)), try g.memberType(p, true) });
        }
        try g.print(") callconv(.c) {s};\n", .{try g.returnType(cmd.child("proto").?)});
    }
};

/// 指针的种类：以 0 结尾的串、有长度的数组、单个
fn ptrKind(len: []const u8, c_type: []const u8) []const u8 {
    if (std.mem.eql(u8, len, "null-terminated")) return "[*:0]";
    if (len.len > 0 and !std.mem.eql(u8, c_type, "void")) return "[*]";
    return "*";
}

/// 某个子元素前面那段文字（比如 `<type>` 前的 "const "）
fn textBefore(e: *const xml.Element, tag: []const u8) []const u8 {
    var last: []const u8 = "";
    for (e.children) |c| switch (c) {
        .text => |t| last = t,
        .element => |x| if (std.mem.eql(u8, x.tag, tag)) return last else {
            last = "";
        },
    };
    return "";
}

/// 某个子元素后面紧跟的文字（比如 `</type>` 后的 "* const*"、`</name>` 后的 "[4]"、":24"）
fn textAfter(e: *const xml.Element, tag: []const u8) []const u8 {
    var found = false;
    for (e.children) |c| switch (c) {
        .element => |x| {
            if (found) return "";
            if (std.mem.eql(u8, x.tag, tag)) found = true;
        },
        .text => |t| if (found) return t,
    };
    return "";
}

test {
    _ = xml;
}
