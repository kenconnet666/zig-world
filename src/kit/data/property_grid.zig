//! 属性面板：编译期遍历结构体字段，按字段类型选控件（对应 vue-tsx-pro 的 PropertyGrid / SchemaForm）。
//!
//!   _ = ui.propertyGrid("材质", &material, .{});
const std = @import("std");
const ui = @import("ui");
const Context = @import("../root.zig").Context;

pub const Part = enum {
    root,
    row,
    pub const component = "property_grid";
};

pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .layout = .{ .direction = .column, .gap = .xs }, .a11y = .{ .role = .group } }, .row = .{ .layout = .{ .direction = .row, .gap = .sm } } },
};

pub fn propertyGrid(u: *Context, title: []const u8, value: anytype, o: Props) ui.Response {
    const T = @typeInfo(@TypeOf(value)).pointer.child;
    const m = u.resolve(@This(), o);
    const el = u.open(@This(), title, &m, u.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    var changed = false;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, F| {
        const field = &@field(value, name);
        // 字段的显示名：T 里有 `labels` 声明就用它，否则用字段名
        const label = if (@hasDecl(T, "labels") and @hasField(@TypeOf(T.labels), name)) @field(T.labels, name) else name;
        switch (@typeInfo(F)) {
            .bool => el.leaf(.row, u.fmt("{s}: 开关 {}", .{ label, field.* })),
            .float, .int => el.leaf(.row, u.fmt("{s}: 数字框 {d}", .{ label, field.* })),
            .@"enum" => el.leaf(.row, u.fmt("{s}: 下拉 {t}", .{ label, field.* })),
            else => if (F == std.ArrayList(u8)) {
                changed = u.textField(label, field, .{}).changed or changed;
            } else @compileError("属性面板不支持字段 " ++ name ++ ": " ++ @typeName(F)),
        }
    }
    var r = el.response();
    r.changed = changed;
    return r;
}
