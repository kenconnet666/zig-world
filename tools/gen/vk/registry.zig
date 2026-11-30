//! vk.xml 的选取：哪些版本、哪些扩展要，它们要求的类型、命令、枚举值，再把类型用到的类型补全（传递闭包）。
//! 只认 api 里有 "vulkan" 的元素（vulkansc 的分支丢掉）。
const std = @import("std");
const xml = @import("xml.zig");
const Allocator = std.mem.Allocator;

/// 扩展加到某个枚举上的值
pub const Value = union(enum) {
    int: i64,
    bitpos: u6,
    alias: []const u8,
};

pub const EnumValue = struct { name: []const u8, value: Value };

/// 扩展自己的常量（`VK_KHR_SURFACE_EXTENSION_NAME`、`..._SPEC_VERSION`）和用到的 API 常量
pub const Constant = struct { name: []const u8, value: []const u8, type: ?[]const u8 = null };

pub const Registry = struct {
    arena: Allocator,
    root: *xml.Element,
    /// 类型按文档顺序；名字 → 元素
    type_order: std.ArrayList(*xml.Element) = .empty,
    types: std.StringHashMapUnmanaged(*xml.Element) = .empty,
    enums: std.StringHashMapUnmanaged(*xml.Element) = .empty,
    commands: std.StringHashMapUnmanaged(*xml.Element) = .empty,
    command_order: std.ArrayList([]const u8) = .empty,
    api_constants: std.StringHashMapUnmanaged(*xml.Element) = .empty,
    extensions: std.StringHashMapUnmanaged(*xml.Element) = .empty,
    features: std.ArrayList(*xml.Element) = .empty,
    /// 所有版本和扩展加到枚举上的值（名字 → 目标枚举和值）：闭包带进来的结构体要用它们的 sType
    enum_defs: std.StringHashMapUnmanaged(struct { target: []const u8, value: Value }) = .empty,

    pub fn load(arena: Allocator, src: []const u8) !Registry {
        const root = try xml.parse(arena, src);
        var r: Registry = .{ .arena = arena, .root = root };
        var it = root.elements(null);
        while (it.next()) |sec| {
            if (std.mem.eql(u8, sec.tag, "types")) {
                var ti = sec.elements("type");
                while (ti.next()) |t| {
                    if (!forVulkan(t)) continue;
                    const n = typeName(t) orelse continue;
                    try r.type_order.append(arena, t);
                    try r.types.put(arena, n, t);
                }
            } else if (std.mem.eql(u8, sec.tag, "enums")) {
                const n = sec.attr("name") orelse continue;
                if (std.mem.eql(u8, n, "API Constants")) {
                    var ei = sec.elements("enum");
                    while (ei.next()) |e| try r.api_constants.put(arena, e.attr("name").?, e);
                } else try r.enums.put(arena, n, sec);
            } else if (std.mem.eql(u8, sec.tag, "commands")) {
                var ci = sec.elements("command");
                while (ci.next()) |c| {
                    if (!forVulkan(c)) continue;
                    const n = c.attr("name") orelse (c.child("proto") orelse continue).childText("name").?;
                    try r.commands.put(arena, n, c);
                    try r.command_order.append(arena, n);
                }
            } else if (std.mem.eql(u8, sec.tag, "feature")) {
                if (forVulkan(sec)) try r.features.append(arena, sec);
            } else if (std.mem.eql(u8, sec.tag, "extensions")) {
                var ei = sec.elements("extension");
                while (ei.next()) |e| try r.extensions.put(arena, e.attr("name").?, e);
            }
        }
        for (r.features.items) |f| try r.indexEnums(f, null);
        var xi = r.extensions.valueIterator();
        while (xi.next()) |e| if (forVulkan(e.*)) try r.indexEnums(e.*, if (e.*.attr("number")) |n| try std.fmt.parseInt(i64, n, 10) else null);
        return r;
    }

    fn indexEnums(r: *Registry, owner: *const xml.Element, ext_number: ?i64) !void {
        var ri = owner.elements("require");
        while (ri.next()) |req| {
            if (!forVulkan(req)) continue;
            var it = req.elements("enum");
            while (it.next()) |item| {
                if (!forVulkan(item)) continue;
                const target = item.attr("extends") orelse continue;
                const v = try enumValue(item, ext_number) orelse continue;
                const gop = try r.enum_defs.getOrPut(r.arena, item.attr("name").?);
                if (!gop.found_existing) gop.value_ptr.* = .{ .target = target, .value = v };
            }
        }
    }

    pub fn typeName(t: *const xml.Element) ?[]const u8 {
        return t.attr("name") orelse t.childText("name") orelse if (t.child("proto")) |p| p.childText("name") else null;
    }
};

/// 元素的 api / supported 属性里有没有 "vulkan"（没有这个属性就算有）
pub fn forVulkan(e: *const xml.Element) bool {
    const list = e.attr("api") orelse e.attr("supported") orelse return true;
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |a| if (std.mem.eql(u8, a, "vulkan")) return true;
    return false;
}

pub const Selection = struct {
    reg: *const Registry,
    /// 选中的版本和扩展名（给 depends 表达式求值）
    enabled: std.StringHashMapUnmanaged(void) = .empty,
    types: std.StringHashMapUnmanaged(void) = .empty,
    commands: std.StringHashMapUnmanaged(void) = .empty,
    /// 枚举类型名 → 扩展加的值（按出现顺序、按名字去重）
    enum_ext: std.StringHashMapUnmanaged(std.ArrayList(EnumValue)) = .empty,
    enum_ext_names: std.StringHashMapUnmanaged(void) = .empty,
    constants: std.ArrayList(Constant) = .empty,
    constant_names: std.StringHashMapUnmanaged(void) = .empty,
    /// 命令名 → 来自哪个扩展（核心命令没有）
    command_extension: std.StringHashMapUnmanaged([]const u8) = .empty,

    pub fn init(reg: *const Registry, max_version: []const u8, extension_names: []const []const u8) !Selection {
        const a = reg.arena;
        var s: Selection = .{ .reg = reg };
        for (reg.features.items) |f| {
            const num = f.attr("number") orelse continue;
            if (std.mem.order(u8, num, max_version) == .gt) continue;
            try s.enabled.put(a, f.attr("name").?, {});
        }
        for (extension_names) |n| {
            const e = reg.extensions.get(n) orelse {
                std.log.err("vk.xml 里没有扩展 {s}", .{n});
                return error.UnknownExtension;
            };
            if (!forVulkan(e)) {
                std.log.err("扩展 {s} 不支持 vulkan", .{n});
                return error.UnknownExtension;
            }
            try s.enabled.put(a, n, {});
        }
        // 扩展依赖的都得在
        for (extension_names) |n| {
            const e = reg.extensions.get(n).?;
            if (e.attr("depends")) |d| if (!s.satisfied(d)) {
                std.log.err("扩展 {s} 依赖 {s}，没选全", .{ n, d });
                return error.MissingDependency;
            };
        }
        for (reg.features.items) |f| if (s.enabled.contains(f.attr("name").?)) try s.require(f, null);
        for (extension_names) |n| try s.require(reg.extensions.get(n).?, n);
        try s.closure();
        try s.structureTypes();
        return s;
    }

    /// depends 表达式：`+` 是且、`,` 是或、括号；名字里带 `::` 的（特性位）看前面的版本 / 扩展
    pub fn satisfied(s: *const Selection, expr: []const u8) bool {
        var p: DependsParser = .{ .s = s, .src = expr };
        return p.orExpr();
    }

    fn require(s: *Selection, owner: *const xml.Element, ext_name: ?[]const u8) !void {
        const a = s.reg.arena;
        const ext_number: ?i64 = if (owner.attr("number")) |n| (if (ext_name != null) std.fmt.parseInt(i64, n, 10) catch null else null) else null;
        var ri = owner.elements("require");
        while (ri.next()) |req| {
            if (!forVulkan(req)) continue;
            if (req.attr("depends")) |d| if (!s.satisfied(d)) continue;
            var it = req.elements(null);
            while (it.next()) |item| {
                if (!forVulkan(item)) continue;
                const n = item.attr("name") orelse continue;
                if (std.mem.eql(u8, item.tag, "type")) {
                    try s.types.put(a, n, {});
                } else if (std.mem.eql(u8, item.tag, "command")) {
                    try s.commands.put(a, n, {});
                    if (ext_name) |e| try s.command_extension.put(a, n, e);
                } else if (std.mem.eql(u8, item.tag, "enum")) {
                    if (item.attr("extends")) |target| {
                        const v = try enumValue(item, ext_number) orelse continue;
                        try s.addEnumValue(target, n, v);
                    } else if (item.attr("value")) |val| {
                        try s.addConstant(.{ .name = n, .value = val, .type = item.attr("type") });
                    } else if (item.attr("alias")) |al| {
                        try s.addConstant(.{ .name = n, .value = al });
                    } else if (s.reg.api_constants.get(n)) |c| {
                        try s.addConstant(.{ .name = n, .value = c.attr("value") orelse c.attr("alias").?, .type = c.attr("type") });
                    }
                }
            }
        }
    }

    fn addEnumValue(s: *Selection, target: []const u8, name: []const u8, v: Value) !void {
        const a = s.reg.arena;
        if (s.enum_ext_names.contains(name)) return;
        try s.enum_ext_names.put(a, name, {});
        const gop = try s.enum_ext.getOrPut(a, target);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(a, .{ .name = name, .value = v });
    }

    /// 闭包带进来的结构体（比如联合里指向别的扩展的结构体）的 sType 值可能来自没选的扩展：补上
    fn structureTypes(s: *Selection) !void {
        const core = s.reg.enums.get("VkStructureType").?;
        var ti = s.types.keyIterator();
        while (ti.next()) |k| {
            const t = s.reg.types.get(k.*) orelse continue;
            var mi = t.elements("member");
            while (mi.next()) |m| {
                const v = m.attr("values") orelse continue;
                if (s.enum_ext_names.contains(v)) continue;
                const in_core = blk: {
                    var ei = core.elements("enum");
                    while (ei.next()) |e| if (std.mem.eql(u8, e.attr("name").?, v)) break :blk true;
                    break :blk false;
                };
                if (in_core) continue;
                const def = s.reg.enum_defs.get(v) orelse continue;
                try s.addEnumValue(def.target, v, def.value);
            }
        }
    }

    fn addConstant(s: *Selection, c: Constant) !void {
        if (s.constant_names.contains(c.name)) return;
        try s.constant_names.put(s.reg.arena, c.name, {});
        try s.constants.append(s.reg.arena, c);
    }

    /// 把选中的类型、命令用到的类型都补进来；数组长度用到的 API 常量也补上
    fn closure(s: *Selection) !void {
        const a = s.reg.arena;
        var work: std.ArrayList([]const u8) = .empty;
        var ti = s.types.keyIterator();
        while (ti.next()) |k| try work.append(a, k.*);
        var ci = s.commands.keyIterator();
        while (ci.next()) |k| {
            var cmd = s.reg.commands.get(k.*) orelse continue;
            if (cmd.attr("alias")) |al| {
                try s.commands.put(a, al, {});
                cmd = s.reg.commands.get(al) orelse continue;
            }
            try s.collectFrom(cmd, &work);
        }
        while (work.pop()) |n| {
            const t = s.reg.types.get(n) orelse continue;
            if (!s.types.contains(n)) try s.types.put(a, n, {});
            if (t.attr("alias")) |al| try s.add(al, &work);
            if (t.attr("requires")) |rq| try s.add(rq, &work);
            if (t.attr("bitvalues")) |bv| try s.add(bv, &work);
            try s.collectFrom(t, &work);
        }
    }

    fn add(s: *Selection, n: []const u8, work: *std.ArrayList([]const u8)) !void {
        if (s.types.contains(n)) return;
        try s.types.put(s.reg.arena, n, {});
        try work.append(s.reg.arena, n);
    }

    /// 元素里 `<type>` 子元素提到的类型（成员、参数、函数指针、基础类型）、`<enum>` 提到的常量
    fn collectFrom(s: *Selection, e: *const xml.Element, work: *std.ArrayList([]const u8)) !void {
        for (e.children) |c| switch (c) {
            .element => |x| {
                if (!forVulkan(x)) continue;
                if (std.mem.eql(u8, x.tag, "type")) {
                    try s.add(x.text(), work);
                } else if (std.mem.eql(u8, x.tag, "enum")) {
                    if (s.reg.api_constants.get(x.text())) |ac| try s.addConstant(.{ .name = x.text(), .value = ac.attr("value") orelse ac.attr("alias").?, .type = ac.attr("type") });
                } else if (std.mem.eql(u8, x.tag, "member") or std.mem.eql(u8, x.tag, "param") or std.mem.eql(u8, x.tag, "proto")) {
                    try s.collectFrom(x, work);
                }
            },
            .text => {},
        };
    }
};

const DependsParser = struct {
    s: *const Selection,
    src: []const u8,
    i: usize = 0,

    fn orExpr(p: *DependsParser) bool {
        var v = p.andExpr();
        while (p.i < p.src.len and p.src[p.i] == ',') {
            p.i += 1;
            const r = p.andExpr();
            v = v or r;
        }
        return v;
    }
    fn andExpr(p: *DependsParser) bool {
        var v = p.atom();
        while (p.i < p.src.len and p.src[p.i] == '+') {
            p.i += 1;
            const r = p.atom();
            v = v and r;
        }
        return v;
    }
    fn atom(p: *DependsParser) bool {
        if (p.i < p.src.len and p.src[p.i] == '(') {
            p.i += 1;
            const v = p.orExpr();
            if (p.i < p.src.len and p.src[p.i] == ')') p.i += 1;
            return v;
        }
        const start = p.i;
        while (p.i < p.src.len and p.src[p.i] != ',' and p.src[p.i] != '+' and p.src[p.i] != ')') p.i += 1;
        var n = p.src[start..p.i];
        if (std.mem.indexOf(u8, n, "::")) |k| n = n[0..k];
        return p.s.enabled.contains(n);
    }
};

/// `<enum extends=...>` 的值：别名、位、扩展偏移（1000000000 + (扩展号 - 1) * 1000 + 偏移，dir="-" 取负）、直接的值
fn enumValue(item: *const xml.Element, ext_number: ?i64) !?Value {
    if (item.attr("alias")) |al| return .{ .alias = al };
    if (item.attr("bitpos")) |bp| return .{ .bitpos = try std.fmt.parseInt(u6, bp, 10) };
    if (item.attr("offset")) |off| {
        const extnumber = if (item.attr("extnumber")) |x| try std.fmt.parseInt(i64, x, 10) else ext_number orelse return error.MissingExtNumber;
        const v = 1_000_000_000 + (extnumber - 1) * 1000 + try std.fmt.parseInt(i64, off, 10);
        const neg = if (item.attr("dir")) |dir| std.mem.eql(u8, dir, "-") else false;
        return .{ .int = if (neg) -v else v };
    }
    if (item.attr("value")) |val| return .{ .int = try parseCInt(val) };
    return null;
}

/// C 的整数字面量（vk.xml 的枚举值）：十进制、0x 十六进制、负数
pub fn parseCInt(s: []const u8) !i64 {
    if (std.mem.startsWith(u8, s, "0x")) return @bitCast(try std.fmt.parseInt(u64, s[2..], 16));
    return std.fmt.parseInt(i64, s, 10);
}
