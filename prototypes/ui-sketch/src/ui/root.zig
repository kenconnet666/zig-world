//! 界面内核的对外入口：组件文件只 `@import("../ui/root.zig")` 这一个。
const std = @import("std");
const sx = @import("sx.zig");
const recipe = @import("recipe.zig");
const meta = @import("meta.zig");
const tree = @import("tree.zig");

pub const Space = sx.Space;
pub const Size = sx.Size;
pub const Radius = sx.Radius;
pub const Direction = sx.Direction;
pub const Align = sx.Align;
pub const TextSize = sx.TextSize;
pub const Weight = sx.Weight;
pub const Switch = sx.Switch;
pub const Color = sx.Color;
pub const Sx = sx.Sx;
pub const Style = sx.Style;
pub const Flags = sx.Flags;
pub const PartStyles = sx.PartStyles;
pub const PartArray = sx.PartArray;

pub const Recipe = recipe.Recipe;
pub const Partial = recipe.Partial;
pub const resolveLook = recipe.resolveLook;
pub const pickLook = recipe.pickLook;

pub const ComponentTheme = meta.ComponentTheme;
pub const Lang = meta.Lang;
pub const propsDoc = meta.propsDoc;

pub const Ui = tree.Ui;
pub const El = tree.El;
pub const Scope = tree.Scope;
pub const Node = tree.Node;
pub const Input = tree.Input;
pub const Response = tree.Response;
pub const Theme = tree.Theme;
pub const KitLang = tree.KitLang;

/// 档位表：枚举的每个取值把部件 `part` 的 `field` 设成同名取值（对应 vue-tsx-pro 的 `variantOf(fontSizeStyles, 'root')`）
pub fn axisTable(comptime P: type, comptime part: P, comptime field: []const u8, comptime E: type) std.enums.EnumFieldStruct(E, PartStyles(P), .{}) {
    const Target = @FieldType(Sx, field);
    var table: std.enums.EnumFieldStruct(E, PartStyles(P), .{}) = .{};
    @setEvalBranchQuota(10_000);
    for (@typeInfo(E).@"enum".field_names) |name| {
        if (!@hasField(Target, name)) continue; // 样式里没有的取值（如 inherit）：不改
        var ps: PartStyles(P) = .{};
        @field(@field(ps, @tagName(part)).base, field) = @field(Target, name);
        @field(table, name) = ps;
    }
    return table;
}
