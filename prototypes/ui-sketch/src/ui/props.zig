//! 属性分组和属性的类型运算：所有组件都从 Div 搭起来，组件把 Div 的属性"透传"给使用方覆盖。
//!
//! - **分组**（对应 Rust 版的 `el.space()`、`el.paint()`……）：Div 的属性按用途分成十组，每组一个结构体，
//!   写成 `.space = .{ .padding_x = .lg }`；补全时先选组、再在组里选属性。
//! - **类型运算**（对应 TypeScript 的 Omit / Pick / 交叉类型）：`Omit(Div, .{ .a11y = .{.role} })` 去掉组件自己管的属性，
//!   `Extend(Own, 透传)` 把组件自己的参数和透传的分组合成一个参数结构体。受管属性写了就是编译错误。
//! - **合并**：`apply(&div, o)` 按字段名递归，把 o 里写了的值盖到 div 上；一个函数处理所有分组，不需要按字段手写。
//!
//! 约定：每个属性要么是"0 表示没写"的枚举（`unset`），要么是可空（null = 没写），要么是分组。
const std = @import("std");
const sx = @import("sx.zig");
const Type = std.lang.Type;

// ───────────── 分组 ─────────────

/// 盒子自己多大
pub const Size = struct { width: sx.Size = .unset, height: sx.Size = .unset, min_width: sx.Size = .unset, min_height: sx.Size = .unset, max_width: sx.Size = .unset, max_height: sx.Size = .unset };
/// 盒子内外的空白
pub const Space = struct { padding_x: sx.Space = .unset, padding_y: sx.Space = .unset, margin_x: sx.Space = .unset, margin_y: sx.Space = .unset, gap: sx.Space = .unset };
/// 盒子的边缘
pub const Shape = struct { radius: sx.Radius = .unset, border_width: sx.Space = .unset };
/// 怎么排子元素
pub const Arrange = struct { direction: sx.Direction = .unset, align_items: sx.Align = .unset, justify: sx.Align = .unset, wrap: sx.Switch = .unset };
/// 自己在父元素里怎么放
pub const Place = struct { align_self: sx.Align = .unset, grow: sx.Switch = .unset, shrink: sx.Switch = .unset, position: Position = .unset, layer: Layer = .unset };
/// 颜色和绘制（也是状态样式能改的那部分）
pub const Paint = struct { background: sx.Color = .unset, foreground: sx.Color = .unset, border: sx.Color = .unset, ring: sx.Color = .unset, shadow: sx.Elevation = .unset, transparent: sx.Switch = .unset };
/// 文字
pub const Text = struct { size: sx.TextSize = .unset, weight: sx.Weight = .unset, truncate: sx.Switch = .unset, wrap: sx.Switch = .unset, selectable: sx.Switch = .unset };
/// 怎么接受输入（事件结果在返回值里）
pub const Interact = struct { focusable: sx.Switch = .unset, disabled: sx.Switch = .unset, tab_index: ?i16 = null, cursor: Cursor = .unset, passthrough: sx.Switch = .unset, autofocus: sx.Switch = .unset };
/// 无障碍（读屏和 agent 用）
pub const A11y = struct { role: Role = .unset, label: ?[]const u8 = null, description: ?[]const u8 = null, live: Live = .unset, hidden: sx.Switch = .unset };
/// 状态样式：只有绘制，不影响排版
pub const States = struct { hover: Paint = .{}, pressed: Paint = .{}, focus: Paint = .{}, disabled: Paint = .{} };

pub const Position = enum(u4) { unset, flow, absolute };
pub const Layer = enum(u4) { unset, base, raised, overlay, top };
pub const Cursor = enum(u8) { unset, default, pointer, text, grab, grabbing, resize_x, resize_y, not_allowed, busy };
pub const Role = enum(u8) { unset, none, group, button, link, checkbox, radio, switch_, textbox, slider, listbox, option, menu, menuitem, dialog, tab, tabpanel, tree, treeitem, grid, row, cell, heading, image, status, alert, progressbar, tooltip };
pub const Live = enum(u4) { unset, off, polite, assertive };

/// 所有组件的根：一个盒子能有的全部属性，按分组放
pub const Div = struct {
    size: Size = .{},
    space: Space = .{},
    shape: Shape = .{},
    arrange: Arrange = .{},
    place: Place = .{},
    paint: Paint = .{},
    text: Text = .{},
    interact: Interact = .{},
    a11y: A11y = .{},
    states: States = .{},
};

// ───────────── 类型运算 ─────────────

/// 去掉组件自己管的属性：`Omit(Div, .{ .a11y = .{ .role }, .interact = .{ .disabled } })`。
/// 某个分组整个都管就写 `.paint = .all`。
pub fn Omit(comptime T: type, comptime spec: anytype) type {
    const info = @typeInfo(T).@"struct";
    var names: [info.field_names.len][:0]const u8 = undefined;
    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]Type.Struct.FieldAttributes = undefined;
    var n = 0;
    for (info.field_names, info.field_types, info.field_attrs) |name, F, a| {
        if (@hasField(@TypeOf(spec), name)) {
            const sub = @field(spec, name);
            if (@TypeOf(sub) == @TypeOf(.enum_literal) and sub == .all) continue; // 整组去掉
            const G = OmitFields(F, sub);
            names[n] = name;
            types[n] = G;
            attrs[n] = .{ .default_value_ptr = @ptrCast(&G{}) };
        } else {
            names[n] = name;
            types[n] = F;
            attrs[n] = a;
        }
        n += 1;
    }
    // 写了 spec 里不存在的分组名：多半是拼错了
    for (@typeInfo(@TypeOf(spec)).@"struct".field_names) |s| if (!@hasField(T, s)) @compileError("Omit：" ++ @typeName(T) ++ " 没有分组 " ++ s);
    return @Struct(.auto, null, names[0..n], types[0..n], attrs[0..n]);
}

fn OmitFields(comptime G: type, comptime drop: anytype) type {
    const info = @typeInfo(G).@"struct";
    var names: [info.field_names.len][:0]const u8 = undefined;
    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]Type.Struct.FieldAttributes = undefined;
    var n = 0;
    outer: for (info.field_names, info.field_types, info.field_attrs) |name, F, a| {
        for (drop) |d| if (std.mem.eql(u8, @tagName(d), name)) continue :outer;
        names[n] = name;
        types[n] = F;
        attrs[n] = a;
        n += 1;
    }
    for (drop) |d| if (!@hasField(G, @tagName(d))) @compileError("Omit：" ++ @typeName(G) ++ " 没有属性 " ++ @tagName(d));
    return @Struct(.auto, null, names[0..n], types[0..n], attrs[0..n]);
}

/// 组件参数 = 组件自己的字段 + 透传的分组。字段重名是编译错误
pub fn Extend(comptime Own: type, comptime Base: type) type {
    const a = @typeInfo(Own).@"struct";
    const b = @typeInfo(Base).@"struct";
    for (a.field_names) |name| if (@hasField(Base, name)) @compileError("Extend：组件参数 " ++ name ++ " 和透传的分组重名");
    return @Struct(.auto, null, a.field_names ++ b.field_names, a.field_types ++ b.field_types, a.field_attrs ++ b.field_attrs);
}

// ───────────── 合并 ─────────────

/// 把 `over` 里写了的值按字段名递归盖到 `out` 上。`over` 可以是 Div 的子集（Omit 之后的类型），
/// 也可以是组件参数（Extend 之后的类型，只取和 `out` 同名的字段，组件自己的字段跳过）
pub fn apply(out: anytype, over: anytype) void {
    const T = @typeInfo(@TypeOf(out)).pointer.child;
    inline for (@typeInfo(@TypeOf(over)).@"struct".field_names) |name| {
        if (!@hasField(T, name)) continue;
        const o = @field(over, name);
        const dst = &@field(out, name);
        switch (@typeInfo(@TypeOf(o))) {
            .@"struct" => apply(dst, o),
            .optional => if (o) |v| {
                dst.* = v;
            },
            .@"enum" => if (@intFromEnum(o) != 0) {
                dst.* = o;
            },
            else => @compileError("属性 " ++ name ++ " 要么是分组、可空，要么是 0 表示没写的枚举"),
        }
    }
}

// ───────────── 示范：按钮的参数和根 ─────────────

const Tone = enum { accent, danger };

/// 按钮自己管的：角色、禁用（由 disabled / loading 推出）、可聚焦。写了这些就编译不过
const managed = .{ .a11y = .{.role}, .interact = .{ .disabled, .focusable } };

const ButtonOwn = struct { tone: ?Tone = null, loading: bool = false, disabled: bool = false };
const ButtonOptions = Extend(ButtonOwn, Omit(Div, managed));

/// 组件的根：先写组件的默认，再盖上使用方透传的
fn buttonRoot(o: ButtonOptions) Div {
    var d: Div = .{
        .space = .{ .padding_x = .md, .gap = .sm },
        .arrange = .{ .direction = .row, .align_items = .center },
        .a11y = .{ .role = .button },
        .interact = .{ .focusable = .on, .cursor = .pointer },
        .states = .{ .hover = .{ .background = .accent_hover } },
    };
    d.interact.disabled = if (o.disabled or o.loading) .on else .off;
    apply(&d, o);
    return d;
}

test "透传的属性按分组盖到组件的根上，组件管的保留" {
    const d = buttonRoot(.{
        .tone = .danger,
        .space = .{ .padding_x = .lg },
        .a11y = .{ .label = "保存文件" },
        .interact = .{ .cursor = .busy },
        .states = .{ .hover = .{ .background = .danger_hover } },
        .loading = true,
    });
    try std.testing.expectEqual(sx.Space.lg, d.space.padding_x); // 使用方改的
    try std.testing.expectEqual(sx.Space.sm, d.space.gap); // 组件的默认还在
    try std.testing.expectEqual(Role.button, d.a11y.role); // 受管：使用方写不了
    try std.testing.expectEqualStrings("保存文件", d.a11y.label.?);
    try std.testing.expectEqual(Cursor.busy, d.interact.cursor);
    try std.testing.expectEqual(sx.Switch.on, d.interact.disabled);
    try std.testing.expectEqual(sx.Color.danger_hover, d.states.hover.background);
}

test "受管属性从参数类型里去掉了" {
    try std.testing.expect(!@hasField(@FieldType(ButtonOptions, "a11y"), "role"));
    try std.testing.expect(@hasField(@FieldType(ButtonOptions, "a11y"), "label"));
    try std.testing.expect(!@hasField(@FieldType(ButtonOptions, "interact"), "disabled"));
    try std.testing.expect(@hasField(ButtonOptions, "tone"));
    std.debug.print("\nDiv {d} 字节，按钮参数 {d} 字节\n", .{ @sizeOf(Div), @sizeOf(ButtonOptions) });
}
