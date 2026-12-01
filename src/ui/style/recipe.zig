//! 配方（对应 vue-tsx-pro 的 `css.recipe`）：部件 × 档位 × 组合档位，每个部件一份 Div 属性，全部是编译期常量。
//!
//!   pub const recipe: Recipe(Part, Look) = .{
//!       .base = .{ .root = .{ .layout = .{ .direction = .row, .gap = .sm } } },
//!       .variants = .{ .variant = .{ .link = .{ .root = .{ .layout = .{ .padding = .{ .x = .none } } } } } },
//!       .compound = &.{ .{ .when = .{ .variant = .solid, .tone = .accent }, .parts = .{ .root = ... } } },
//!   };
//!
//! 配方只依赖"档位选择"，结果按选择缓存（core.zig 的 `Core.recipeParts`）。主题、provider、调用方的覆盖在缓存之后叠。
const std = @import("std");
const props = @import("props.zig");

/// 每个部件一份 Div 属性（组件库里用的，没有逃生舱）
pub fn PartDivs(comptime P: type) type {
    return std.enums.EnumFieldStruct(P, props.KitDiv, .{});
}

/// 把结构体的每个字段变成可空、默认 null
pub fn Partial(comptime T: type) type {
    const info = @typeInfo(T).@"struct";
    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (info.field_types, 0..) |F, i| {
        types[i] = ?F;
        attrs[i] = .{ .default_value_ptr = @ptrCast(&@as(?F, null)) };
    }
    return @Struct(.auto, null, info.field_names, &types, &attrs);
}

/// 布尔档位的档位表按 false / true 两个取值写（同 vue-tsx-pro 的 `arrow: { true: ... }`）
const BoolAxis = enum { @"false", @"true" };

fn AxisEnum(comptime Axis: type) type {
    return if (Axis == bool) BoolAxis else Axis;
}

fn Variants(comptime P: type, comptime Look: type) type {
    const info = @typeInfo(Look).@"struct";
    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (info.field_types, 0..) |Axis, i| {
        const Table = std.enums.EnumFieldStruct(AxisEnum(Axis), PartDivs(P), .{});
        types[i] = Table;
        attrs[i] = .{ .default_value_ptr = @ptrCast(&Table{}) };
    }
    return @Struct(.auto, null, info.field_names, &types, &attrs);
}

pub fn Recipe(comptime P: type, comptime Look: type) type {
    comptime checkPart(P);
    return struct {
        pub const Part = P;
        pub const Selection = Look;
        pub const Compound = struct { when: Partial(Look), parts: PartDivs(P) };

        base: PartDivs(P) = .{},
        variants: Variants(P, Look) = .{},
        compound: []const Compound = &.{},

        const Self = @This();

        /// 档位选择打包成一个整数，作缓存的键（每个档位占 8 位，最多 8 个档位）
        pub fn key(sel: Look) u64 {
            var k: u64 = 0;
            inline for (@typeInfo(Look).@"struct".field_names, 0..) |name, i| {
                const v = @field(sel, name);
                k |= @as(u64, if (@TypeOf(v) == bool) @intFromBool(v) else @backingInt(v)) << (8 * i);
            }
            return k;
        }

        /// 各部件的属性：基础 < 各档位 < 组合档位。慢路径，结果由调用方缓存
        pub fn compose(r: *const Self, sel: Look) std.enums.EnumArray(P, props.Div) {
            var out: std.enums.EnumArray(P, props.Div) = .initFill(.{});
            applyParts(&out, r.base);
            inline for (@typeInfo(Look).@"struct".field_names) |name| {
                const table = @field(r.variants, name);
                const v = @field(sel, name);
                if (@TypeOf(v) == bool) {
                    applyParts(&out, if (v) table.@"true" else table.@"false");
                } else switch (v) {
                    inline else => |e| applyParts(&out, @field(table, @tagName(e))),
                }
            }
            for (r.compound) |c| if (matches(c.when, sel)) applyParts(&out, c.parts);
            return out;
        }

        fn applyParts(out: *std.enums.EnumArray(P, props.Div), parts: PartDivs(P)) void {
            inline for (@typeInfo(P).@"enum".field_names) |name| props.apply(out.getPtr(@field(P, name)), @field(parts, name));
        }

        fn matches(when: Partial(Look), sel: Look) bool {
            inline for (@typeInfo(Look).@"struct".field_names) |name| {
                if (@field(when, name)) |w| if (w != @field(sel, name)) return false;
            }
            return true;
        }
    };
}

/// 部件枚举的约定：第一个成员是 root，并声明 component 名（主题、调试、测试按它找）
pub fn checkPart(comptime P: type) void {
    const info = @typeInfo(P).@"enum";
    if (!std.mem.eql(u8, info.field_names[0], "root")) @compileError(@typeName(P) ++ ": 第一个部件必须是 root");
    if (!@hasDecl(P, "component")) @compileError(@typeName(P) ++ ": 缺少 pub const component");
}

/// 从合并好的组件参数里取出档位选择：参数里的外观字段是可空的，没写的用 Look 的默认值。
/// 参数里没有的档位是组件自己定的（如按钮的 shape：由调的是 Button 还是 IconButton 决定），取默认值、由组件再改
pub fn lookOf(comptime Look: type, merged: anytype) Look {
    var out: Look = .{};
    inline for (@typeInfo(Look).@"struct".field_names) |name| {
        if (@hasField(@TypeOf(merged), name)) {
            if (@field(merged, name)) |v| @field(out, name) = v;
        }
    }
    return out;
}

/// 档位表：枚举的每个取值把部件 `part` 的 `group.field` 设成同名取值（对应 vue-tsx-pro 的 `variantOf`）
pub fn axisTable(comptime P: type, comptime part: P, comptime group: []const u8, comptime field: []const u8, comptime E: type) std.enums.EnumFieldStruct(E, PartDivs(P), .{}) {
    const Field = @FieldType(@FieldType(props.Div, group), field);
    // 组合值（Edges / Corners）设它的 all
    const compound = @typeInfo(Field) == .@"struct";
    const Target = if (compound) @FieldType(Field, "all") else Field;
    var table: std.enums.EnumFieldStruct(E, PartDivs(P), .{}) = .{};
    @setEvalBranchQuota(10_000);
    for (@typeInfo(E).@"enum".field_names) |name| {
        if (!@hasField(Target, name)) continue; // 样式里没有的取值（如 inherit）：不改
        var ps: PartDivs(P) = .{};
        const dst = &@field(@field(@field(ps, @tagName(part)), group), field);
        if (compound) dst.all = @field(Target, name) else dst.* = @field(Target, name);
        @field(table, name) = ps;
    }
    return table;
}
