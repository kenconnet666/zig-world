//! 按字段名搬状态：把旧版本类型的值搬到新版本类型（插件重启保留状态、存档升级、热重载，docs/design/lifecycle.md）。
//! - `migrate`：两个类型编译期都已知；
//! - `migrateDyn`：跨 DLL 的热重载拿不到旧类型，靠各自生成的运行时类型描述（`TypeDesc.of`）。可空、联合、枚举的布局不固定，
//!   描述里带着读写它们的函数（在生成描述的那个 DLL 里，旧库不卸所以一直能调）；形状散列相同的部分整块复制。
//! 两套实现按同一套规则，测试里同样的用例两边都跑。
//!
//! 规则（自己定的）：
//! - 同一个类型直接拷贝；结构体按字段名递归，新字段用默认值（没有默认值是编译错误），旧字段丢掉；
//! - 枚举和带标签的联合按成员名；整数放得下才搬，浮点和整数互转；`T` → `?T` 自动包一层；等长数组逐个搬；
//! - 搬不了的字段（类型对不上、枚举成员没了、整数越界、指针类型变了）用新类型的默认值，记进 `Report`。
const std = @import("std");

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
            /// 设成有值（载荷是未定义的），返回载荷的地址
            set_some: *const fn (*anyopaque) *anyopaque,
        },
        union_: struct {
            /// 每个成员：名字和载荷的描述（offset 不用）
            variants: []const Field,
            active: *const fn (*const anyopaque) []const u8,
            payload: *const fn (*const anyopaque) *const anyopaque,
            /// 切到这个成员（载荷是未定义的），返回载荷的地址；没有这个成员返回 null
            set: *const fn (*anyopaque, []const u8) ?*anyopaque,
        },
        array: struct { child: *const TypeDesc, len: usize },
        /// 指针、切片和其他：形状相同才整块复制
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
    };
}

/// 布局的散列：相等就能整块复制。结构体带字段名、偏移和字段的形状；指针带指向的类型的形状（自己引用自己时只带名字）
pub fn shapeHash(comptime T: type) u64 {
    return comptime blk: {
        @setEvalBranchQuota(100_000);
        break :blk shapeOf(T, &.{});
    };
}

fn shapeOf(comptime T: type, comptime visiting: []const type) u64 {
    for (visiting) |v| if (v == T) return std.hash.Wyhash.hash(1, @typeName(T));
    const inner = visiting ++ &[_]type{T};
    var h = std.hash.Wyhash.init(0);
    h.update(@typeName(T));
    h.update(std.mem.asBytes(&@as(u64, @sizeOf(T))));
    switch (@typeInfo(T)) {
        .@"struct" => |s| for (s.field_names, s.field_types) |name, FT| {
            h.update(name);
            h.update(std.mem.asBytes(&@as(u64, @offsetOf(T, name))));
            h.update(std.mem.asBytes(&shapeOf(FT, inner)));
        },
        .@"union" => |u| for (u.field_names, u.field_types) |name, FT| {
            h.update(name);
            h.update(std.mem.asBytes(&shapeOf(FT, inner)));
        },
        .@"enum" => |e| for (e.field_names, e.field_values) |name, v| {
            h.update(name);
            h.update(std.mem.asBytes(&@as(i128, v)));
        },
        .optional => |o| h.update(std.mem.asBytes(&shapeOf(o.child, inner))),
        .array => |a| h.update(std.mem.asBytes(&shapeOf(a.child, inner))),
        .pointer => |p| h.update(std.mem.asBytes(&shapeOf(p.child, inner))),
        else => {},
    }
    return h.final();
}

/// 按两边的运行时描述把 `src`（旧类型）搬进 `dst`（新类型，调用前已经是新类型的默认值）。
/// 搬不了返回 false，`dst` 保持原样；结构体里的字段搬不了只让那个字段保持默认值。
/// 可空、联合、数组先搬进临时缓冲（从 `gpa` 分配），全部成功才写回，免得搬到一半留下半新半旧的值
pub fn migrateDyn(gpa: std.mem.Allocator, new: *const TypeDesc, dst: *anyopaque, old: *const TypeDesc, src: *const anyopaque, report: *Report) bool {
    const d: [*]u8 = @ptrCast(dst);
    const s: [*]const u8 = @ptrCast(src);
    if (new.shape == old.shape and new.size == old.size) {
        @memcpy(d[0..new.size], s[0..old.size]);
        return true;
    }
    switch (new.info) {
        .struct_ => |nf| {
            const of = switch (old.info) {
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
                if (!migrateDyn(gpa, f.desc, d + f.offset, o.desc, s + o.offset, report)) {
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
        .enum_ => |e| return switch (old.info) {
            .enum_ => |oe| e.set(dst, oe.name(src)),
            else => false,
        },
        .int => |i| return switch (old.info) {
            .int => |oi| i.set(dst, oi.get(src)),
            .float => |of| if (intFromFloat(i128, of.get(src))) |v| i.set(dst, v) else false,
            else => false,
        },
        .float => |f| {
            switch (old.info) {
                .float => |of| f.set(dst, of.get(src)),
                .int => |oi| f.set(dst, @floatFromInt(oi.get(src))),
                else => return false,
            }
            return true;
        },
        .bool_ => return switch (old.info) {
            .bool_ => blk: {
                d[0] = s[0];
                break :blk true;
            },
            else => false,
        },
        .optional => |o| {
            const staged = stage(gpa, d, new.size) orelse return false;
            defer gpa.free(staged);
            switch (old.info) {
                .optional => |oo| if (oo.payload(src)) |p| {
                    if (!migrateDyn(gpa, o.child, o.set_some(staged.ptr), oo.child, p, report)) return false;
                } else o.set_null(staged.ptr),
                // T → ?T：包一层
                else => if (!migrateDyn(gpa, o.child, o.set_some(staged.ptr), old, src, report)) return false,
            }
            @memcpy(d[0..new.size], staged);
            return true;
        },
        .union_ => |u| {
            const ou = switch (old.info) {
                .union_ => |x| x,
                else => return false,
            };
            const name = ou.active(src);
            const nv = for (u.variants) |v| {
                if (std.mem.eql(u8, v.name, name)) break v;
            } else return false;
            const ov = for (ou.variants) |v| {
                if (std.mem.eql(u8, v.name, name)) break v;
            } else return false;
            const staged = stage(gpa, d, new.size) orelse return false;
            defer gpa.free(staged);
            const payload = u.set(staged.ptr, name).?;
            if (nv.desc.info != .void_) {
                if (ov.desc.info == .void_) return false;
                if (!migrateDyn(gpa, nv.desc, payload, ov.desc, ou.payload(src), report)) return false;
            }
            @memcpy(d[0..new.size], staged);
            return true;
        },
        .array => |a| {
            const oa = switch (old.info) {
                .array => |x| x,
                else => return false,
            };
            if (oa.len != a.len) return false;
            const staged = stage(gpa, d, new.size) orelse return false;
            defer gpa.free(staged);
            const nstride = if (a.len == 0) 0 else new.size / a.len;
            const ostride = if (oa.len == 0) 0 else old.size / oa.len;
            for (0..a.len) |k| {
                if (!migrateDyn(gpa, a.child, staged.ptr + k * nstride, oa.child, s + k * ostride, report)) return false;
            }
            @memcpy(d[0..new.size], staged);
            return true;
        },
        .void_ => return old.info == .void_,
        .other => return false,
    }
}

/// 临时缓冲：先抄一份 dst 现在的值（默认值），按 16 字节对齐（够放任何字段）
fn stage(gpa: std.mem.Allocator, dst: [*]const u8, size: usize) ?[]align(16) u8 {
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
