//! 属性面板：编译期遍历结构体字段，按字段类型选控件（对应 vue-tsx-pro 的 PropertyGrid / SchemaForm）。
//! Rust 里要 `#[derive(Reflect)]` 过程宏，这里是普通代码。
//!
//!   _ = ui.propertyGrid("材质", &material);
const std = @import("std");
const ui = @import("../ui/root.zig");

pub const Part = enum {
    root,
    row,
    pub const component = "property_grid";
};

pub const Look = struct {};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .base = .{ .direction = .column, .gap = .xs } }, .row = .{ .base = .{ .direction = .row, .gap = .sm } } },
};

pub fn propertyGrid(u: *ui.Ui, title: []const u8, value: anytype) ui.Response {
    const T = @typeInfo(@TypeOf(value)).pointer.child;
    const el = u.open(Part, title, u.recipeParts(@TypeOf(recipe), &recipe, .{}), .{}, .{});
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
