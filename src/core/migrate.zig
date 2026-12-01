//! 按字段名搬状态：把旧版本类型的值搬到新版本类型（插件重启保留状态、存档升级、热重载，docs/design/lifecycle.md）。
//! - `migrate`：两个类型编译期都已知；
//! - 运行时版本：跨 DLL 的热重载拿不到旧类型，靠各自生成的运行时类型描述（`TypeDesc.of`）。可空、联合、枚举、指针的布局
//!   不固定，描述里带着读写它们的函数（在生成描述的那个二进制里）。旧值先抄成 `Snapshot`（脱离旧二进制的副本），
//!   再搬进新类型（`migrateFrom`）：Zig 自带链接器出的 DLL 只能装在固定地址，热重载时旧库要先卸掉新库才装得上，
//!   搬的时候旧库已经不在了。`migrateDyn` 是两边都在时的简写（抄副本再搬）。
//! 两套实现按同一套规则，测试里同样的用例两边都跑。
//!
//! 规则（自己定的）：
//! - 同一个类型直接拷贝；结构体按字段名递归，新字段用默认值（没有默认值是编译错误），旧字段丢掉；
//! - 枚举和带标签的联合按成员名；整数放得下才搬，浮点和整数互转；`T` → `?T` 自动包一层；等长数组逐个搬；
//! - 指针：指向的类型形状一样才搬；指到旧 DLL 镜像里的字符串复制一份出来（旧库要卸），其它指到镜像里的搬不了；
//! - 搬不了的字段（类型对不上、枚举成员没了、整数越界、指针类型变了）用新类型的默认值，记进 `Report`。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Report = struct {
    /// 新类型里新加的字段（用了默认值）
    added: u32 = 0,
    /// 旧类型里有、新类型里没有的字段
    dropped: u32 = 0,
    /// 同名但搬不了、退回默认值的字段
    reset: u32 = 0,
};

/// 把 `old` 搬成 `New`。顶层搬不了时返回 null（结构体里的字段搬不了只退回该字段的默认值）。
pub fn migrate(comptime New: type, old: anytype, report: *Report) ?New {
    const Old = @TypeOf(old);
    if (Old == New) return old;
    switch (@typeInfo(New)) {
        .@"struct" => |info| {
            if (@typeInfo(Old) != .@"struct") return null;
            const old_info = @typeInfo(Old).@"struct";
            var out: New = undefined;
            inline for (info.field_names, info.field_types, info.field_attrs) |name, FT, attrs| {
                const default = comptime attrs.defaultValue(FT);
                if (comptime hasField(old_info.field_names, name)) {
                    if (migrate(FT, @field(old, name), report)) |v| {
                        @field(out, name) = v;
                    } else if (default) |d| {
                        @field(out, name) = d;
                        report.reset += 1;
                    } else return null;
                } else if (default) |d| {
                    @field(out, name) = d;
                    report.added += 1;
                } else @compileError("migrate: new field " ++ @typeName(New) ++ "." ++ name ++ " needs a default value");
            }
            inline for (old_info.field_names) |name| if (comptime !hasField(info.field_names, name)) {
                report.dropped += 1;
            };
            return out;
        },
        .@"enum" => return switch (@typeInfo(Old)) {
            .@"enum" => std.meta.stringToEnum(New, @tagName(old)),
            else => null,
        },
        .@"union" => |info| {
            if (@typeInfo(Old) != .@"union" or info.tag_type == null) return null;
            switch (old) {
                inline else => |payload, tag| {
                    inline for (info.field_names, info.field_types) |name, FT| {
                        if (comptime std.mem.eql(u8, name, @tagName(tag))) {
                            if (FT == void) return @unionInit(New, name, {});
                            if (@TypeOf(payload) == void) return null;
                            const v = migrate(FT, payload, report) orelse return null;
                            return @unionInit(New, name, v);
                        }
                    }
                    return null;
                },
            }
        },
        .int => return switch (@typeInfo(Old)) {
            .int => std.math.cast(New, old),
            .float => intFromFloat(New, @floatCast(old)),
            else => null,
        },
        .float => return switch (@typeInfo(Old)) {
            .float => @floatCast(old),
            .int => @floatFromInt(old),
            else => null,
        },
        .optional => |info| return switch (@typeInfo(Old)) {
            .optional => if (old) |v| (if (migrate(info.child, v, report)) |m| @as(New, m) else null) else @as(New, null),
            else => if (migrate(info.child, old, report)) |m| @as(New, m) else null,
        },
        .array => |info| {
            const old_info = switch (@typeInfo(Old)) {
                .array => |a| a,
                else => return null,
            };
            if (old_info.len != info.len) return null;
            var out: New = undefined;
            for (old, &out) |o, *n| n.* = migrate(info.child, o, report) orelse return null;
            return out;
        },
        // 指针、切片和其他：类型完全一致才搬（上面已经处理），否则退回默认值
        else => return null,
    }
}

/// 浮点 → 整数：有限、是整数、放得下才行。在 f64 里按半开区间 [min, max + 1) 比：maxInt 可能不能精确表示（转 f64 时入到 2^n），用 < 不会放过 2^n
fn intFromFloat(comptime T: type, x: f64) ?T {
    const lo: f64 = @floatFromInt(std.math.minInt(T));
    const hi: f64 = @as(f64, @floatFromInt(std.math.maxInt(T))) + 1;
    return if (std.math.isFinite(x) and x == @trunc(x) and x >= lo and x < hi) @as(T, @intFromFloat(x)) else null;
}

fn hasField(comptime names: []const [:0]const u8, comptime name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

// ─── 运行时的类型描述 ───

/// 一个类型的运行时描述：在定义这个类型的二进制（主程序或 DLL）里编译期生成，交给另一边按字段名搬状态
pub const TypeDesc = struct {
    name: []const u8,
    size: usize,
    /// 布局的散列：两边相等就能整块复制（字段名、类型名、大小、偏移、子类型的形状）
    shape: u64,
    info: Info,

    /// has_default：字段有默认值（没有的字段搬不了时整个结构体搬不了，和编译期版本一致）
    pub const Field = struct { name: []const u8, offset: usize, desc: *const TypeDesc, has_default: bool = true };

    pub const Info = union(enum) {
        void_,
        bool_,
        int: struct { get: *const fn (*const anyopaque) i128, set: *const fn (*anyopaque, i128) bool },
        float: struct { get: *const fn (*const anyopaque) f64, set: *const fn (*anyopaque, f64) void },
        enum_: struct { name: *const fn (*const anyopaque) []const u8, set: *const fn (*anyopaque, []const u8) bool },
        struct_: []const Field,
        optional: struct {
            child: *const TypeDesc,
            /// 有值时返回载荷的地址
            payload: *const fn (*const anyopaque) ?*const anyopaque,
            set_null: *const fn (*anyopaque) void,
            /// 设成有值（载荷是结构体时是字段默认值），返回载荷的地址
            set_some: *const fn (*anyopaque) *anyopaque,
        },
        union_: struct {
            /// 每个成员：名字和载荷的描述（offset 不用）
            variants: []const Field,
            active: *const fn (*const anyopaque) []const u8,
            payload: *const fn (*const anyopaque) *const anyopaque,
            /// 切到这个成员，返回载荷的地址；没有这个成员返回 null
            set: *const fn (*anyopaque, []const u8) ?*anyopaque,
        },
        array: struct { child: *const TypeDesc, len: usize },
        /// 指针和切片：读写（地址, 长度）；单个指针长度是 1
        pointer: struct {
            slice: bool,
            /// 元素大小（函数指针是 0）
            elem_size: usize,
            /// 指向的类型的形状（两边一样才搬）
            child_shape: u64,
            get: *const fn (*const anyopaque) [2]usize,
            set: *const fn (*anyopaque, usize, usize) void,
        },
        /// 其他（向量、元组、不带标签的联合……）：形状相同才整块复制
        other,
    };

    /// T 的描述（编译期生成的静态数据）
    pub fn of(comptime T: type) *const TypeDesc {
        return &Gen(T).desc;
    }
};

fn Gen(comptime T: type) type {
    return struct {
        const desc: TypeDesc = .{ .name = @typeName(T), .size = @sizeOf(T), .shape = shapeHash(T), .info = info() };

        fn info() TypeDesc.Info {
            return switch (@typeInfo(T)) {
                .void => .void_,
                .bool => .bool_,
                .int => .{ .int = .{ .get = getInt, .set = setInt } },
                .float => .{ .float = .{ .get = getFloat, .set = setFloat } },
                .@"enum" => .{ .enum_ = .{ .name = enumName, .set = enumSet } },
                .@"struct" => |s| if (s.is_tuple) .other else .{ .struct_ = &fields(s) },
                .optional => |o| .{ .optional = .{ .child = TypeDesc.of(o.child), .payload = optPayload, .set_null = optSetNull, .set_some = optSetSome } },
                .@"union" => |u| if (u.tag_type == null) .other else .{ .union_ = .{ .variants = &variants(u), .active = unionActive, .payload = unionPayload, .set = unionSet } },
                .array => |a| .{ .array = .{ .child = TypeDesc.of(a.child), .len = a.len } },
                .pointer => |p| .{ .pointer = .{
                    .slice = p.size == .slice,
                    .elem_size = if (@typeInfo(p.child) == .@"fn" or @typeInfo(p.child) == .@"opaque") 0 else @sizeOf(p.child),
                    .child_shape = shapeHash(p.child),
                    .get = ptrGet,
                    .set = ptrSet,
                } },
                else => .other,
            };
        }

        fn fields(comptime s: std.lang.Type.Struct) [s.field_names.len]TypeDesc.Field {
            var out: [s.field_names.len]TypeDesc.Field = undefined;
            for (s.field_names, s.field_types, s.field_attrs, 0..) |name, FT, attrs, i| out[i] = .{ .name = name, .offset = @offsetOf(T, name), .desc = TypeDesc.of(FT), .has_default = attrs.default_value_ptr != null };
            return out;
        }

        fn variants(comptime u: std.lang.Type.Union) [u.field_names.len]TypeDesc.Field {
            var out: [u.field_names.len]TypeDesc.Field = undefined;
            for (u.field_names, u.field_types, 0..) |name, FT, i| out[i] = .{ .name = name, .offset = 0, .desc = TypeDesc.of(FT) };
            return out;
        }

        /// 刚切换的载荷：结构体用字段默认值（没有的填零），接下来按字段名搬时旧类型里没有的字段就是默认值；其它类型马上会被整个写掉
        fn fresh(comptime P: type) P {
            return if (@typeInfo(P) == .@"struct" and !@typeInfo(P).@"struct".is_tuple) std.mem.zeroInit(P, .{}) else undefined;
        }

        fn ptr(p: *anyopaque) *T {
            return @ptrCast(@alignCast(p));
        }
        fn cptr(p: *const anyopaque) *const T {
            return @ptrCast(@alignCast(p));
        }

        fn getInt(p: *const anyopaque) i128 {
            return if (@typeInfo(T) == .int) @intCast(cptr(p).*) else unreachable;
        }
        fn setInt(p: *anyopaque, v: i128) bool {
            if (@typeInfo(T) != .int) unreachable;
            ptr(p).* = std.math.cast(T, v) orelse return false;
            return true;
        }
        fn getFloat(p: *const anyopaque) f64 {
            return if (@typeInfo(T) == .float) @floatCast(cptr(p).*) else unreachable;
        }
        fn setFloat(p: *anyopaque, v: f64) void {
            if (@typeInfo(T) == .float) ptr(p).* = @floatCast(v) else unreachable;
        }
        fn enumName(p: *const anyopaque) []const u8 {
            return if (@typeInfo(T) == .@"enum") (std.enums.tagName(T, cptr(p).*) orelse "") else unreachable;
        }
        fn enumSet(p: *anyopaque, name: []const u8) bool {
            if (@typeInfo(T) != .@"enum") unreachable;
            ptr(p).* = std.meta.stringToEnum(T, name) orelse return false;
            return true;
        }
        fn optPayload(p: *const anyopaque) ?*const anyopaque {
            return if (@typeInfo(T) == .optional) (if (cptr(p).*) |*v| @ptrCast(v) else null) else unreachable;
        }
        fn optSetNull(p: *anyopaque) void {
            if (@typeInfo(T) == .optional) ptr(p).* = null else unreachable;
        }
        fn optSetSome(p: *anyopaque) *anyopaque {
            if (@typeInfo(T) != .optional) unreachable;
            ptr(p).* = fresh(@typeInfo(T).optional.child);
            return @ptrCast(&(ptr(p).*.?));
        }
        fn unionActive(p: *const anyopaque) []const u8 {
            return if (@typeInfo(T) == .@"union") @tagName(cptr(p).*) else unreachable;
        }
        fn unionPayload(p: *const anyopaque) *const anyopaque {
            if (@typeInfo(T) != .@"union") unreachable;
            return switch (cptr(p).*) {
                inline else => |*v| @ptrCast(v),
            };
        }
        fn unionSet(p: *anyopaque, name: []const u8) ?*anyopaque {
            const u = switch (@typeInfo(T)) {
                .@"union" => |u| u,
                else => unreachable,
            };
            inline for (u.field_names, u.field_types) |n, FT| if (std.mem.eql(u8, n, name)) {
                ptr(p).* = @unionInit(T, n, fresh(FT));
                return @ptrCast(&@field(ptr(p).*, n));
            };
            return null;
        }
        fn ptrGet(p: *const anyopaque) [2]usize {
            const P = switch (@typeInfo(T)) {
                .pointer => |x| x,
                else => unreachable,
            };
            const v = cptr(p).*;
            return if (P.size == .slice) .{ @intFromPtr(v.ptr), v.len } else .{ @intFromPtr(v), 1 };
        }
        fn ptrSet(p: *anyopaque, addr: usize, len: usize) void {
            const P = switch (@typeInfo(T)) {
                .pointer => |x| x,
                else => unreachable,
            };
            if (P.size == .slice) {
                const Many = @TypeOf(cptr(p).*.ptr);
                ptr(p).* = @as(Many, @ptrFromInt(addr))[0..len];
            } else ptr(p).* = @ptrFromInt(addr);
        }
    };
}

/// 布局的散列：相等就能整块复制。结构体带字段名、偏移和字段的形状；指针带指向的类型的形状。
/// 按 (类型, 指针深度) 记忆（泛型结构体的实例编译器只算一次），大的类型图（如界面的 `kit.Context`）里重复出现的类型不重算；
/// 每穿过一层指针深度加一，超过 `max_pointer_depth` 只带名字（也就截断了自己引用自己的类型）。
/// 四层够覆盖热重载宿主和插件共用的布局（Context → Core → 节点数组 → Div → 字符串），自己定的
pub fn shapeHash(comptime T: type) u64 {
    return Shape(T, 0).value;
}

const max_pointer_depth = 4;

fn Shape(comptime T: type, comptime depth: u8) type {
    return struct {
        const value: u64 = blk: {
            @setEvalBranchQuota(1_000_000);
            break :blk shapeOf(T, depth);
        };
    };
}

/// 跨编译稳定的类型名：匿名类型和 `@Struct` 造的类型的名字里有编译器内部的编号（`Info__struct_1234`），
/// 同样的源码编两次（如热重载的宿主和插件）编号不一样。去掉 `__struct_` `__union_` `__enum_` `__opaque_` 后面的数字
pub fn stableName(comptime T: type) []const u8 {
    return comptime stripIds(@typeName(T));
}

fn stripIds(comptime name: []const u8) []const u8 {
    @setEvalBranchQuota(100_000);
    const markers = [_][]const u8{ "__struct_", "__union_", "__enum_", "__opaque_" };
    var out: [name.len]u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    outer: while (i < name.len) {
        for (markers) |m| if (std.mem.startsWith(u8, name[i..], m)) {
            @memcpy(out[n..][0..m.len], m);
            n += m.len;
            i += m.len;
            while (i < name.len and std.ascii.isDigit(name[i])) i += 1;
            continue :outer;
        };
        out[n] = name[i];
        n += 1;
        i += 1;
    }
    const final = out[0..n].*;
    return &final;
}

fn shapeOf(comptime T: type, comptime depth: u8) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(stableName(T));
    // 函数、opaque 这类没有大小的类型（函数指针、*anyopaque 指向的）只带名字
    const sized = switch (@typeInfo(T)) {
        .@"fn", .@"opaque", .type, .comptime_int, .comptime_float, .enum_literal, .noreturn, .undefined, .null => false,
        else => true,
    };
    if (sized) h.update(std.mem.asBytes(&@as(u64, @sizeOf(T))));
    switch (@typeInfo(T)) {
        .@"struct" => |s| for (s.field_names, s.field_types) |name, FT| {
            h.update(name);
            h.update(std.mem.asBytes(&@as(u64, @offsetOf(T, name))));
            h.update(std.mem.asBytes(&Shape(FT, depth).value));
        },
        .@"union" => |u| for (u.field_names, u.field_types) |name, FT| {
            h.update(name);
            h.update(std.mem.asBytes(&Shape(FT, depth).value));
        },
        .@"enum" => |e| for (e.field_names, e.field_values) |name, v| {
            h.update(name);
            h.update(std.mem.asBytes(&@as(i128, v)));
        },
        .optional => |o| h.update(std.mem.asBytes(&Shape(o.child, depth).value)),
        .array => |a| h.update(std.mem.asBytes(&Shape(a.child, depth).value)),
        .pointer => |p| if (depth < max_pointer_depth) h.update(std.mem.asBytes(&Shape(p.child, depth + 1).value)) else h.update(stableName(p.child)),
        else => {},
    }
    return h.final();
}

// ─── 副本：脱离原二进制的值 ───

/// 旧 DLL 镜像的地址范围 [lo, hi)
pub const Image = struct {
    lo: usize,
    hi: usize,

    fn contains(i: Image, addr: usize) bool {
        return addr >= i.lo and addr < i.hi;
    }
};

/// 一个值连同它的类型结构抄进自己的 arena：之后旧二进制卸掉也能用来搬状态
pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    root: *const Node,

    pub const Member = struct { name: []const u8, has_default: bool, node: *const Node };

    pub const Node = struct {
        shape: u64,
        size: usize,
        /// 子树里没有指到旧镜像里的指针：形状相同时可以整块复制 `bytes`
        clean: bool,
        bytes: []const u8,
        data: Data,
    };

    pub const Data = union(enum) {
        void_,
        bool_: bool,
        int: i128,
        float: f64,
        enum_: []const u8,
        struct_: []const Member,
        optional: ?*const Node,
        union_: struct { tag: []const u8, payload: *const Node },
        array: []const *const Node,
        pointer: struct {
            addr: usize,
            len: usize,
            slice: bool,
            child_shape: u64,
            /// 指到旧镜像里、搬不了
            gone: bool,
        },
        other,
    };

    /// 抄一份。`image` 是旧 DLL 的镜像范围：指到里面的字符串用 `strings` 复制出来（和新状态同生命周期，
    /// 不随副本释放），其它指到里面的指针标记成搬不了
    pub fn take(gpa: Allocator, desc: *const TypeDesc, src: *const anyopaque, image: ?Image, strings: Allocator) Allocator.Error!Snapshot {
        var s: Snapshot = .{ .arena = .init(gpa), .root = undefined };
        errdefer s.arena.deinit();
        s.root = try s.node(desc, src, image, strings);
        return s;
    }

    pub fn deinit(s: *Snapshot) void {
        s.arena.deinit();
    }

    fn node(s: *Snapshot, desc: *const TypeDesc, src: *const anyopaque, image: ?Image, strings: Allocator) Allocator.Error!*const Node {
        const a = s.arena.allocator();
        const bytes: [*]const u8 = @ptrCast(src);
        const n = try a.create(Node);
        n.* = .{ .shape = desc.shape, .size = desc.size, .clean = true, .bytes = try a.dupe(u8, bytes[0..desc.size]), .data = .other };
        switch (desc.info) {
            .void_ => n.data = .void_,
            .bool_ => n.data = .{ .bool_ = bytes[0] != 0 },
            .int => |i| n.data = .{ .int = i.get(src) },
            .float => |f| n.data = .{ .float = f.get(src) },
            .enum_ => |e| n.data = .{ .enum_ = try a.dupe(u8, e.name(src)) },
            .struct_ => |fs| {
                const members = try a.alloc(Member, fs.len);
                for (fs, members) |f, *m| {
                    m.* = .{ .name = try a.dupe(u8, f.name), .has_default = f.has_default, .node = try s.node(f.desc, bytes + f.offset, image, strings) };
                    n.clean = n.clean and m.node.clean;
                }
                n.data = .{ .struct_ = members };
            },
            .optional => |o| {
                const child = if (o.payload(src)) |p| try s.node(o.child, p, image, strings) else null;
                if (child) |c| n.clean = c.clean;
                n.data = .{ .optional = child };
            },
            .union_ => |u| {
                const tag = u.active(src);
                const v = for (u.variants) |v| {
                    if (std.mem.eql(u8, v.name, tag)) break v;
                } else unreachable;
                const payload = try s.node(v.desc, u.payload(src), image, strings);
                n.clean = payload.clean;
                n.data = .{ .union_ = .{ .tag = try a.dupe(u8, tag), .payload = payload } };
            },
            .array => |arr| {
                const items = try a.alloc(*const Node, arr.len);
                const stride = if (arr.len == 0) 0 else desc.size / arr.len;
                for (items, 0..) |*it, k| {
                    it.* = try s.node(arr.child, bytes + k * stride, image, strings);
                    n.clean = n.clean and it.*.clean;
                }
                n.data = .{ .array = items };
            },
            .pointer => |p| {
                const v = p.get(src);
                var addr = v[0];
                var gone = false;
                if (image) |img| if (img.contains(addr)) {
                    n.clean = false;
                    if (p.slice and v[1] == 0) {
                        // 空切片（如 ArrayList 的 .empty）：新值保持新类型的默认值
                        addr = 0;
                    } else if (p.slice and p.elem_size == 1) {
                        // 字符串常量：复制出来（旧库要卸）
                        const copy = try strings.dupe(u8, @as([*]const u8, @ptrFromInt(addr))[0..v[1]]);
                        addr = @intFromPtr(copy.ptr);
                    } else gone = true;
                };
                n.data = .{ .pointer = .{ .addr = addr, .len = v[1], .slice = p.slice, .child_shape = p.child_shape, .gone = gone } };
            },
            .other => {},
        }
        return n;
    }
};

/// 从副本搬进 `dst`（新类型，调用前已经是新类型的默认值）。搬不了返回 false，`dst` 保持原样；
/// 结构体里的字段搬不了只让那个字段保持默认值。可空、联合、数组先搬进临时缓冲（从 `gpa` 分配），全部成功才写回
pub fn migrateFrom(gpa: Allocator, new: *const TypeDesc, dst: *anyopaque, old: *const Snapshot.Node, report: *Report) bool {
    const d: [*]u8 = @ptrCast(dst);
    if (new.shape == old.shape and new.size == old.size and old.clean) {
        @memcpy(d[0..new.size], old.bytes);
        return true;
    }
    switch (new.info) {
        .struct_ => |nf| {
            const of = switch (old.data) {
                .struct_ => |x| x,
                else => return false,
            };
            for (nf) |f| {
                const o = for (of) |x| {
                    if (std.mem.eql(u8, x.name, f.name)) break x;
                } else {
                    report.added += 1;
                    continue;
                };
                if (!migrateFrom(gpa, f.desc, d + f.offset, o.node, report)) {
                    if (!f.has_default) return false;
                    report.reset += 1;
                }
            }
            for (of) |x| {
                for (nf) |f| {
                    if (std.mem.eql(u8, x.name, f.name)) break;
                } else report.dropped += 1;
            }
            return true;
        },
        .enum_ => |e| return switch (old.data) {
            .enum_ => |name| e.set(dst, name),
            else => false,
        },
        .int => |i| return switch (old.data) {
            .int => |v| i.set(dst, v),
            .float => |v| if (intFromFloat(i128, v)) |x| i.set(dst, x) else false,
            else => false,
        },
        .float => |f| {
            switch (old.data) {
                .float => |v| f.set(dst, v),
                .int => |v| f.set(dst, @floatFromInt(v)),
                else => return false,
            }
            return true;
        },
        .bool_ => return switch (old.data) {
            .bool_ => |v| blk: {
                d[0] = @intFromBool(v);
                break :blk true;
            },
            else => false,
        },
        .optional => |o| {
            const staged = stage(gpa, d, new.size) orelse return false;
            defer gpa.free(staged);
            switch (old.data) {
                .optional => |child| if (child) |c| {
                    if (!migrateFrom(gpa, o.child, o.set_some(staged.ptr), c, report)) return false;
                } else o.set_null(staged.ptr),
                // T → ?T：包一层
                else => if (!migrateFrom(gpa, o.child, o.set_some(staged.ptr), old, report)) return false,
            }
            @memcpy(d[0..new.size], staged);
            return true;
        },
        .union_ => |u| {
            const ou = switch (old.data) {
                .union_ => |x| x,
                else => return false,
            };
            const nv = for (u.variants) |v| {
                if (std.mem.eql(u8, v.name, ou.tag)) break v;
            } else return false;
            const staged = stage(gpa, d, new.size) orelse return false;
            defer gpa.free(staged);
            const payload = u.set(staged.ptr, ou.tag).?;
            if (nv.desc.info != .void_) {
                if (ou.payload.data == .void_) return false;
                if (!migrateFrom(gpa, nv.desc, payload, ou.payload, report)) return false;
            }
            @memcpy(d[0..new.size], staged);
            return true;
        },
        .array => |a| {
            const items = switch (old.data) {
                .array => |x| x,
                else => return false,
            };
            if (items.len != a.len) return false;
            const staged = stage(gpa, d, new.size) orelse return false;
            defer gpa.free(staged);
            const stride = if (a.len == 0) 0 else new.size / a.len;
            for (items, 0..) |it, k| {
                if (!migrateFrom(gpa, a.child, staged.ptr + k * stride, it, report)) return false;
            }
            @memcpy(d[0..new.size], staged);
            return true;
        },
        .pointer => |p| {
            const o = switch (old.data) {
                .pointer => |x| x,
                else => return false,
            };
            if (o.gone or o.slice != p.slice or o.child_shape != p.child_shape) return false;
            // 空切片：保持新类型的默认值
            if (o.addr == 0 and o.slice) return true;
            p.set(dst, o.addr, o.len);
            return true;
        },
        .void_ => return old.data == .void_,
        .other => return false,
    }
}

/// 两边的类型描述都在时直接搬：抄成副本再搬（不涉及卸库，没有镜像范围）
pub fn migrateDyn(gpa: Allocator, new: *const TypeDesc, dst: *anyopaque, old: *const TypeDesc, src: *const anyopaque, report: *Report) bool {
    var snap = Snapshot.take(gpa, old, src, null, gpa) catch return false;
    defer snap.deinit();
    return migrateFrom(gpa, new, dst, snap.root, report);
}

/// 临时缓冲：先抄一份 dst 现在的值（默认值），按 16 字节对齐（够放任何字段）
fn stage(gpa: Allocator, dst: [*]const u8, size: usize) ?[]align(16) u8 {
    const buf = gpa.alignedAlloc(u8, .@"16", size) catch return null;
    @memcpy(buf, dst[0..size]);
    return buf;
}

/// 编译期两个类型都已知时也可以走运行时描述（测试两套实现一致用）
fn migrateViaDesc(comptime New: type, old: anytype, report: *Report) ?New {
    var out: New = .{};
    const o = old;
    if (!migrateDyn(testing.allocator, TypeDesc.of(New), &out, TypeDesc.of(@TypeOf(old)), &o, report)) return null;
    return out;
}

const testing = std.testing;

test "搬状态：同名字段递归搬，新字段用默认值，旧字段丢掉，搬不了的退回默认值（编译期和运行时描述两套实现一致）" {
    const ToolV1 = enum { select, move, scale, rotate };
    const ToolV2 = enum { select, move, rotate }; // scale 删了
    const PanelV1 = struct { width: u32, visible: bool };
    const PanelV2 = struct { width: u16 = 300, visible: bool = true, pinned: bool = false };
    const V1 = struct {
        zoom: f64,
        tool: ToolV1,
        other_tool: ToolV1,
        panel: PanelV1,
        history: [3]i32,
        selected: u32,
        obsolete: u8,
    };
    const V2 = struct {
        zoom: f32 = 1,
        tool: ToolV2 = .select,
        other_tool: ToolV2 = .select,
        panel: PanelV2 = .{},
        history: [3]i64 = .{ 0, 0, 0 },
        selected: ?u32 = null,
        grid: bool = true,
    };

    const old: V1 = .{ .zoom = 2.5, .tool = .move, .other_tool = .scale, .panel = .{ .width = 99_999, .visible = false }, .history = .{ 1, -2, 3 }, .selected = 7, .obsolete = 1 };
    inline for (.{ migrate, migrateViaDesc }) |m| {
        var report: Report = .{};
        const new = m(V2, old, &report).?;
        try testing.expectEqual(2.5, new.zoom);
        try testing.expectEqual(.move, new.tool);
        try testing.expectEqual(.select, new.other_tool); // scale 没了，退回默认值
        try testing.expectEqual(300, new.panel.width); // 99999 放不进 u16，退回默认值
        try testing.expectEqual(false, new.panel.visible);
        try testing.expectEqual([3]i64{ 1, -2, 3 }, new.history);
        try testing.expectEqual(7, new.selected.?);
        try testing.expectEqual(true, new.grid);
        try testing.expectEqual(Report{ .added = 2, .dropped = 1, .reset = 2 }, report); // added：grid、pinned
    }
}

test "搬状态：联合按成员名，可空和浮点整数互转（两套实现一致）" {
    const A = union(enum) { idle, drag: struct { x: f32 } };
    const B = union(enum) { idle, drag: struct { x: i32, y: i32 = 0 } };
    var report: Report = .{};
    try testing.expectEqual(B{ .drag = .{ .x = 3 } }, migrate(B, A{ .drag = .{ .x = 3 } }, &report).?);
    try testing.expectEqual(null, migrate(B, A{ .drag = .{ .x = 3.5 } }, &report)); // 不是整数，搬不了
    // `A.idle` 传给 anytype 时是标签枚举，不是联合，要写成 @as(A, .idle)
    try testing.expectEqual(B.idle, migrate(B, @as(A, .idle), &report).?);
    try testing.expectEqual(@as(?u8, null), migrate(?u8, @as(?u32, null), &report).?);
    try testing.expectEqual(@as(?u8, 5), migrate(?u8, @as(u32, 5), &report).?);

    // 运行时描述：同样的用例包在结构体里（目标要有默认值）
    const SA = struct { s: A, n: ?u32, m: u32 };
    const SB = struct { s: B = .idle, n: ?u8 = 9, m: ?u8 = null };
    var r2: Report = .{};
    const got = migrateViaDesc(SB, SA{ .s = .{ .drag = .{ .x = 3 } }, .n = null, .m = 5 }, &r2).?;
    try testing.expectEqual(B{ .drag = .{ .x = 3 } }, got.s);
    try testing.expectEqual(@as(?u8, null), got.n);
    try testing.expectEqual(@as(?u8, 5), got.m);
    // 不是整数的浮点：联合搬不了，保持默认值 idle
    const bad = migrateViaDesc(SB, SA{ .s = .{ .drag = .{ .x = 3.5 } }, .n = 300, .m = 1 }, &r2).?;
    try testing.expectEqual(B.idle, bad.s);
    try testing.expectEqual(@as(?u8, 9), bad.n); // 300 放不进 u8
}

test "形状散列：同样的布局相等（可以整块复制），改了字段就不等；自己引用自己的类型能算" {
    const A = struct { x: u32 = 0, list: std.ArrayList(u8) = .empty };
    const B = struct { x: u32 = 0, list: std.ArrayList(u8) = .empty };
    const C = struct { x: u64 = 0, list: std.ArrayList(u8) = .empty };
    const Node = struct { next: ?*@This() = null, v: i32 = 0 };
    // 名字不同的类型散列不同（名字也进散列，避免两个碰巧同布局的类型互相整块复制）
    try testing.expect(shapeHash(A) != shapeHash(B));
    try testing.expect(shapeHash(A) != shapeHash(C));
    try testing.expectEqual(shapeHash(A), shapeHash(A));
    _ = shapeHash(Node);
    _ = TypeDesc.of(Node);
    // ArrayList 的字段形状一样：整块复制，指针原样带过去
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(testing.allocator);
    try list.appendSlice(testing.allocator, "abc");
    const S1 = struct { list: std.ArrayList(u8) = .empty, n: u8 = 0 };
    const S2 = struct { n: u16 = 0, list: std.ArrayList(u8) = .empty };
    var r: Report = .{};
    const moved = migrateViaDesc(S2, S1{ .list = list, .n = 4 }, &r).?;
    try testing.expectEqualStrings("abc", moved.list.items);
    try testing.expectEqual(@as(u16, 4), moved.n);
}

test "稳定的类型名：去掉匿名类型里编译器的编号" {
    try testing.expectEqualStrings("a.B__struct_.c__union___x", comptime stripIds("a.B__struct_123.c__union_45__x"));
    try testing.expectEqualStrings("plain.Name", comptime stripIds("plain.Name"));
}

test "副本：指到旧镜像里的字符串复制出来、其它指针搬不了，堆上的指针原样带过去" {
    // 假装的旧镜像：两个静态变量（堆上的分配不会夹在它们中间；以前用栈变量 + 字符串常量的包络范围，
    // 地址布局不巧时会把堆也圈进去，测试偶尔失败）
    const FakeImage = struct {
        var name: [9]u8 = "玄武岩".*;
        var number: u32 = 7;
    };
    const name_literal: []const u8 = &FakeImage.name;
    var heap: std.ArrayList(u8) = .empty;
    defer heap.deinit(testing.allocator);
    try heap.appendSlice(testing.allocator, "abc");
    const Old = struct { name: []const u8, list: std.ArrayList(u8), counter: *u32, empty: std.ArrayList(u16) };
    const New = struct { name: []const u8 = "", list: std.ArrayList(u8) = .empty, counter: ?*u32 = null, empty: std.ArrayList(u16) = .empty };
    const old: Old = .{ .name = name_literal, .list = heap, .counter = &FakeImage.number, .empty = .empty };
    const lo = @min(@intFromPtr(&FakeImage.name), @intFromPtr(&FakeImage.number));
    const hi = @max(@intFromPtr(&FakeImage.name) + FakeImage.name.len, @intFromPtr(&FakeImage.number) + 4);
    var strings: std.heap.ArenaAllocator = .init(testing.allocator);
    defer strings.deinit();
    var snap = try Snapshot.take(testing.allocator, TypeDesc.of(Old), &old, .{ .lo = lo, .hi = hi }, strings.allocator());
    defer snap.deinit();
    var out: New = .{};
    var r: Report = .{};
    try testing.expect(migrateFrom(testing.allocator, TypeDesc.of(New), &out, snap.root, &r));
    try testing.expectEqualStrings("玄武岩", out.name);
    try testing.expect(out.name.ptr != name_literal.ptr); // 复制出来了
    try testing.expectEqualStrings("abc", out.list.items);
    try testing.expectEqual(heap.items.ptr, out.list.items.ptr); // 堆上的原样带过去
    try testing.expectEqual(@as(?*u32, null), out.counter); // 指到镜像里的指针搬不了，保持默认
    try testing.expectEqual(@as(usize, 0), out.empty.items.len);
}
