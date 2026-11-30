//! 从类型编译期生成的东西：主题的结构（按组件登记表）、多语言表、组件属性文档。
const std = @import("std");
const sx = @import("sx.zig");
const recipe = @import("recipe.zig");

/// 一个组件在主题里能改的：外观默认值（对应 vue-tsx-pro 的 components.X.defaults）、部件样式（components.X.styles）
pub fn ComponentTheme(comptime C: type) type {
    return struct {
        defaults: recipe.Partial(C.Look) = .{},
        styles: sx.PartStyles(C.Part) = .{},
    };
}

/// 主题的组件定制：登记表里每个组件一个字段，字段名是部件枚举声明的 component 名。
/// 写错组件名、部件名、档位取值都是编译错误；读 jsonc 时按这个类型逐字段解析。
pub fn ThemeOf(comptime components: anytype) type {
    const n = components.len;
    var names: [n][:0]const u8 = undefined;
    var types: [n]type = undefined;
    var attrs: [n]std.lang.Type.Struct.FieldAttributes = undefined;
    for (components, 0..) |C, i| {
        names[i] = C.Part.component;
        types[i] = ComponentTheme(C);
        attrs[i] = .{ .default_value_ptr = @ptrCast(&ComponentTheme(C){}) };
    }
    return @Struct(.auto, null, &names, &types, &attrs);
}

/// 多语言表：消息枚举的每个成员一个字符串字段，没有默认值——哪种语言漏了一条，编译不过
pub fn Lang(comptime Msg: type) type {
    return struct {
        table: std.enums.EnumArray(Msg, []const u8),

        pub fn init(comptime t: std.enums.EnumFieldStruct(Msg, []const u8, null)) @This() {
            return .{ .table = .init(t) };
        }

        pub fn get(self: *const @This(), m: Msg) []const u8 {
            return self.table.get(m);
        }
    };
}

/// 组件属性表（文档站、主题 schema 从这里来）。参数结构体的每个字段都要在 `docs` 里有说明，漏了编译不过。
pub fn propsDoc(comptime O: type) []const u8 {
    return comptime blk: {
        @setEvalBranchQuota(100_000);
        const info = @typeInfo(O).@"struct";
        var out: []const u8 = "";
        for (info.field_names, info.field_types, info.field_attrs) |name, T, attrs| {
            if (!@hasField(@TypeOf(O.docs), name)) @compileError(@typeName(O) ++ "." ++ name ++ " 缺少文档说明");
            const default = if (attrs.defaultValue(T)) |d|
                (if (@typeInfo(T) == .@"struct") ".{}" else std.fmt.comptimePrint("{any}", .{d}))
            else
                "（必填）";
            out = out ++ std.fmt.comptimePrint("  {s:<10} {s:<16} 默认 {s:<10} {s}\n", .{ name, shortTypeName(T), default, @field(O.docs, name) });
        }
        // comptime 的 var 不能逃出编译期，复制成常量数组再返回它的指针
        const done = out[0..out.len].*;
        break :blk &done;
    };
}

fn shortTypeName(comptime T: type) []const u8 {
    const name = @typeName(T);
    // 泛型类型只留函数名："enums.EnumFieldStruct(kit.button.Part, …)" → "EnumFieldStruct"
    const full = name[0 .. std.mem.indexOfScalar(u8, name, '(') orelse name.len];
    const dot = std.mem.lastIndexOfScalar(u8, full, '.') orelse return full;
    return if (full[0] == '?') "?" ++ full[dot + 1 ..] else full[dot + 1 ..];
}
