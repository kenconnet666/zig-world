//! 配方（对应 vue-tsx-pro 的 `css.recipe`）：部件 × 档位 × 组合档位，全部是编译期常量。
//!
//!   pub const recipe: Recipe(Part, Look) = .{
//!       .base = .{ .root = .{ .base = .{ .direction = .row, .gap = .sm } } },
//!       .variants = .{ .variant = .{ .link = .{ .root = .{ .base = .{ .padding_x = .none } } } } },
//!       .compound = &.{ .{ .when = .{ .variant = .solid, .tone = .accent }, .styles = .{ .root = ... } } },
//!   };
//!
//! 合并顺序：基础 < 各档位（按 Look 的字段顺序）< 组合档位 < 主题定制 < 调用方的 sx / parts。
//! 前四层只依赖"档位选择 + 主题"，结果按选择缓存（见 tree.zig 的 `Ui.recipeParts`），同样的按钮第二次起只查一次表。
const std = @import("std");
const sx = @import("sx.zig");

/// 把结构体的每个字段变成可空、默认 null（"没写"）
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

/// 档位：Look 的每个字段（枚举）一张"取值 → 各部件样式"的表
fn Variants(comptime P: type, comptime Look: type) type {
    const info = @typeInfo(Look).@"struct";
    const Parts = sx.PartStyles(P);
    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (info.field_types, 0..) |Axis, i| {
        const Table = std.enums.EnumFieldStruct(Axis, Parts, .{});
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
        pub const Match = Partial(Look);
        pub const Compound = struct { when: Match, styles: sx.PartStyles(P) };

        base: sx.PartStyles(P) = .{},
        variants: Variants(P, Look) = .{},
        compound: []const Compound = &.{},

        const Self = @This();

        /// 档位选择打包成一个整数，作缓存的键（每个档位占 8 位，最多 8 个档位）
        pub fn key(sel: Look) u64 {
            var k: u64 = 0;
            inline for (@typeInfo(Look).@"struct".field_names, 0..) |name, i| {
                k |= @as(u64, @intFromEnum(@field(sel, name))) << (8 * i);
            }
            return k;
        }

        /// 算出各部件的样式（不含主题和调用方的覆盖）。慢路径，结果由调用方缓存
        pub fn compose(r: *const Self, sel: Look) sx.PartArray(P) {
            var out = sx.toArray(P, r.base);
            inline for (@typeInfo(Look).@"struct".field_names) |name| {
                const table = @field(r.variants, name);
                switch (@field(sel, name)) {
                    inline else => |v| sx.applyParts(P, &out, @field(table, @tagName(v))),
                }
            }
            for (r.compound) |c| if (matches(c.when, sel)) sx.applyParts(P, &out, c.styles);
            return out;
        }

        fn matches(when: Match, sel: Look) bool {
            inline for (@typeInfo(Look).@"struct".field_names) |name| {
                if (@field(when, name)) |w| if (w != @field(sel, name)) return false;
            }
            return true;
        }
    };
}

/// 部件枚举的约定：第一个成员是 root，并声明 component 名（主题文件、调试、测试按它找）
pub fn checkPart(comptime P: type) void {
    const info = @typeInfo(P).@"enum";
    if (!std.mem.eql(u8, info.field_names[0], "root")) @compileError(@typeName(P) ++ ": 第一个部件必须是 root");
    if (!@hasDecl(P, "component")) @compileError(@typeName(P) ++ ": 缺少 pub const component");
}

/// 外观选项逐项合并：显式写的 > 上下文（如 ButtonGroup）> 主题默认值 > Look 里的默认值。
/// `explicit` 是组件参数（外观字段写成可空），`layers` 从近到远。
pub fn resolveLook(comptime Look: type, explicit: anytype, layers: []const Partial(Look)) Look {
    var out: Look = .{};
    inline for (@typeInfo(Look).@"struct".field_names) |name| {
        const own = @field(explicit, name);
        if (@TypeOf(own) != ?@FieldType(Look, name)) @compileError("参数里的外观字段 " ++ name ++ " 要写成可空、默认 null");
        if (own) |v| {
            @field(out, name) = v;
        } else for (layers) |l| {
            if (@field(l, name)) |v| {
                @field(out, name) = v;
                break;
            }
        }
    }
    return out;
}

/// 从组件参数里取出外观字段，组成 Partial(Look)（ButtonGroup 把自己的外观交给组里的按钮时用）
pub fn pickLook(comptime Look: type, from: anytype) Partial(Look) {
    var out: Partial(Look) = .{};
    inline for (@typeInfo(Look).@"struct".field_names) |name| @field(out, name) = @field(from, name);
    return out;
}
