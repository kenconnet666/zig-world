//! 界面内核的对外入口：组件文件只 `@import("../ui/root.zig")` 这一个。
const tokens = @import("tokens.zig");
const props = @import("props.zig");
const recipe = @import("recipe.zig");
const meta = @import("meta.zig");
const tree = @import("tree.zig");

// 取值
pub const Space = tokens.Space;
pub const Size = tokens.Size;
pub const Radius = tokens.Radius;
pub const Direction = tokens.Direction;
pub const Align = tokens.Align;
pub const Switch = tokens.Switch;
pub const TextSize = tokens.TextSize;
pub const Weight = tokens.Weight;
pub const Color = tokens.Color;
pub const Role = tokens.Role;
pub const Cursor = tokens.Cursor;
pub const Tri = tokens.Tri;

// 属性模型
pub const Div = props.Div;
pub const KitDiv = props.KitDiv;
pub const Look = props.Look;
pub const Flags = props.Flags;
pub const Omit = props.Omit;
pub const Extend = props.Extend;
pub const apply = props.apply;
pub const isEmpty = props.isEmpty;

// 配方和组件参数
pub const Recipe = recipe.Recipe;
pub const Partial = recipe.Partial;
pub const lookOf = recipe.lookOf;
pub const axisTable = recipe.axisTable;
pub const PropsOf = meta.PropsOf;
pub const Lang = meta.Lang;
pub const propsDoc = meta.propsDoc;

// 内核
pub const Ui = tree.Ui;
pub const El = tree.El;
pub const Scope = tree.Scope;
pub const Node = tree.Node;
pub const Input = tree.Input;
pub const Response = tree.Response;
pub const Theme = tree.Theme;
pub const Patch = tree.Patch;
pub const KitLang = tree.KitLang;
