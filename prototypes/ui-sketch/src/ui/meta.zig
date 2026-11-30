//! 从类型编译期生成的东西：组件参数（自己的字段 + 透传的分组 + 部件）、主题和 provider 补丁的结构、多语言表、属性文档。
//!
//! 组件模块的约定（kit 里每个组件都这样写）：
//!   pub const Part = enum { root, ...; pub const component = "button"; };
//!   pub const Own = struct { ... };            // 组件自己的参数，每个字段都能表示"没写"
//!   pub const docs = .{ ... };                 // Own 每个字段一句说明
//!   pub const managed = .{ .root = .{ .a11y = .{.role} }, ... };   // 组件自己管、使用方不能改的属性（可选）
//!   pub const sub = .{ .clear = button };      // 哪些部件本身是另一个组件（可选）
//!   pub const Props = ui.PropsOf(@This());
const std = @import("std");
const props = @import("props.zig");

/// 组件声明的、某个部件的受管属性（没声明就是空）
fn spec(comptime C: type, comptime part: []const u8) @TypeOf(if (@hasDecl(C, "managed") and @hasField(@TypeOf(C.managed), part)) @field(C.managed, part) else .{}) {
    return if (@hasDecl(C, "managed") and @hasField(@TypeOf(C.managed), part)) @field(C.managed, part) else .{};
}

/// 部件的覆盖：每个非根部件一个字段。部件本身是组件时（`sub`）就是那个组件的参数，能一路透传下去；
/// 否则是去掉受管属性的 Div。根部件的覆盖就是组件参数里的分组。
pub fn PartProps(comptime C: type) type {
    const names = @typeInfo(C.Part).@"enum".field_names[1..];
    var types: [names.len]type = undefined;
    var attrs: [names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (names, 0..) |name, i| {
        const T = if (@hasDecl(C, "sub") and @hasField(@TypeOf(C.sub), name))
            @field(C.sub, name).Props
        else
            props.Omit(props.Div, spec(C, name));
        types[i] = T;
        attrs[i] = .{ .default_value_ptr = @ptrCast(&T{}) };
    }
    return @Struct(.auto, null, names, &types, &attrs);
}

/// 组件参数 = 自己的字段 + 透传给根的分组（去掉受管的）+ 各部件的覆盖。
/// 部件覆盖放在指针后面（`.parts = &.{ .icon = ... }`）：多数调用不写，判空只看一个指针，参数也小
pub fn PropsOf(comptime C: type) type {
    const Root = props.Omit(props.Div, spec(C, "root"));
    const Parts = PartProps(C);
    return props.Extend(C.Own, props.Extend(Root, struct { parts: ?*const Parts = null }));
}

/// 主题的组件定制：登记表里每个组件一个字段，类型就是那个组件的参数——主题、provider、调用方写的是同一种东西
pub fn ThemeOf(comptime components: anytype) type {
    return Table(components, false);
}

/// provider 的补丁：同上，但每个组件可空（只写要改的组件）
pub fn PatchOf(comptime components: anytype) type {
    return Table(components, true);
}

fn Table(comptime components: anytype, comptime optional: bool) type {
    const n = components.len;
    var names: [n][:0]const u8 = undefined;
    var types: [n]type = undefined;
    var attrs: [n]std.lang.Type.Struct.FieldAttributes = undefined;
    for (components, 0..) |C, i| {
        names[i] = C.Part.component;
        if (optional) {
            types[i] = ?C.Props;
            attrs[i] = .{ .default_value_ptr = @ptrCast(&@as(?C.Props, null)) };
        } else {
            types[i] = C.Props;
            attrs[i] = .{ .default_value_ptr = @ptrCast(&C.Props{}) };
        }
    }
    return @Struct(.auto, null, &names, &types, &attrs);
}

/// 多语言表：消息枚举的每个成员一个字符串字段，没有默认值——哪种语言漏了一条，编译不过
pub fn Lang(comptime Msg: type) type {
    return struct {
        table: std.enums.EnumArray(Msg, []const u8),

        pub fn init(comptime tbl: std.enums.EnumFieldStruct(Msg, []const u8, null)) @This() {
            return .{ .table = .init(tbl) };
        }

        pub fn get(self: *const @This(), m: Msg) []const u8 {
            return self.table.get(m);
        }
    };
}

/// 组件属性表（文档站从这里来）：自己的字段逐个列出（漏写说明编译不过），透传的分组和部件各一行
pub fn propsDoc(comptime C: type) []const u8 {
    return comptime blk: {
        @setEvalBranchQuota(200_000);
        const info = @typeInfo(C.Own).@"struct";
        var out: []const u8 = "";
        for (info.field_names, info.field_types) |name, T| {
            if (!@hasField(@TypeOf(C.docs), name)) @compileError(@typeName(C.Own) ++ "." ++ name ++ " 缺少文档说明");
            out = out ++ std.fmt.comptimePrint("  {s:<10} {s:<12} {s}\n", .{ name, shortTypeName(T), @field(C.docs, name) });
        }
        out = out ++ "  透传给根：";
        for (@typeInfo(props.Omit(props.Div, spec(C, "root"))).@"struct".field_names) |g| out = out ++ g ++ " ";
        if (@hasDecl(C, "managed") and @hasField(@TypeOf(C.managed), "root")) {
            out = out ++ "（组件管的：";
            const m = C.managed.root;
            for (@typeInfo(@TypeOf(m)).@"struct".field_names) |g| {
                for (@field(m, g)) |f| out = out ++ g ++ "." ++ @tagName(f) ++ " ";
            }
            out = out ++ "）";
        }
        out = out ++ "\n  部件：";
        for (@typeInfo(C.Part).@"enum".field_names[1..]) |p| {
            out = out ++ p;
            if (@hasDecl(C, "sub") and @hasField(@TypeOf(C.sub), p)) out = out ++ "（" ++ @field(C.sub, p).Part.component ++ " 组件，参数一路透传）";
            out = out ++ " ";
        }
        const done = out[0..out.len].*;
        break :blk &done;
    };
}

fn shortTypeName(comptime T: type) []const u8 {
    const name = @typeName(T);
    const full = name[0 .. std.mem.indexOfScalar(u8, name, '(') orelse name.len];
    const dot = std.mem.lastIndexOfScalar(u8, full, '.') orelse return full;
    return if (full[0] == '?') "?" ++ full[dot + 1 ..] else full[dot + 1 ..];
}
