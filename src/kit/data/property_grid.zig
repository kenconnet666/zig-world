//! 属性面板：按字段描述（property.zig）画一组“名字加编辑器”的行，改了马上交出一次“路径加更新”——编辑器的检查器、设计器的属性栏、
//! 调参面板（同 Unity 的 Inspector、Godot 的 EditorInspector、Tweakpane）。对照 vue-tsx-pro form/PropertyGrid。
//!
//!   // 运行时的描述和值（引擎的组件、着色器参数、脚本）：值由调用方存，返回的修改在这一帧里套上
//!   if (g.propertyGrid("灯光", &light_fields, light, .{})) |e| light = try property.apply(arena, light, e.path, e.update);
//!   // 多选：几个对象的值合成一个（不一样的地方显示“多个值”），修改套到每一个上（相对输入各算各的）
//!   if (g.propertyGrid("灯光", &light_fields, try Value.merge(arena, values), .{})) |e| for (values) |*v| v.* = try property.apply(arena, v.*, e.path, e.update);
//!   // 普通结构体：编译期生成描述，改动写回 *T
//!   if (g.propertyGridOf("灯光", &light, .{})) save();
//!
//! 同对面：
//! - 行：名字在起始边（占 35%、至少 6em）、编辑器在后面；对象、列表、几种之一这类复合的值名字一行、内容在下面缩进一层占满整宽。
//!   没写（可选、用默认值）的名字是次要色，写了的是正文色；必填还没设的是危险色、带 *；写了的可选字段（没有默认值的）、不是 null 的可空字段
//!   后面有 ×；可选字段设回默认值时去掉这个键；没写的可选对象里改一个值时整个写进去（从默认值或空值开始）。悬停名字看说明。
//! - 多选：mixed 显示成“多个值”（数的占位、开关旁的字），相对输入（`+=1`）交出运算，每个对象各算各的。
//! - 种类：数（NumberField，向量的分量不带加减按钮；不分千位、小数最多六位）、开关、文字、枚举（Select）、向量、颜色（ColorField，
//!   线性颜色换算成 sRGB 取色，alpha 另一个数）、列表（逐项编辑、删、加一项）、对象、几种之一（先选种类，换种类时留下共有的字段）、
//!   JSON 文字（写完整才写回）。使用方自己的种类（custom）经 `propertyGridWith` 的 Renderer 给编辑器，也能嵌在列表、对象里。
//!
//! 和 vue-tsx-pro 的不同：修改是返回值（这一帧最多一个，路径在帧 arena 里），对面是 onSet 回调；更新是几种写明的运算（对面是任意函数）；
//! 另有编译期的 propertyGridOf（用户 2026-12-03 定的两层）。字段名、说明的按语言换写在描述里（对面有 getLabel / getDescription）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const property = @import("property.zig");
const number = @import("../input/number_field.zig");

pub const Value = property.Value;
pub const Field = property.Field;
pub const Type = property.Type;
pub const Edit = property.Edit;
pub const Seg = property.Seg;
pub const Update = property.Update;

pub const Part = enum {
    root,
    /// 一个字段（名字与编辑器）
    row,
    label,
    /// 编辑器那一格（也是编辑器与旁边按钮的一行）
    value,
    /// 占满这一格的编辑器
    editor,
    /// 复合值（对象、列表、几种之一）展开的那一块
    nested,
    /// 列表的一项
    item,
    /// 列表项的序号
    index,
    /// 向量的几个分量
    vector,
    /// “多个值”“默认”
    mixed,
    json,
    pub const component = "property_grid";
};

pub const Look = struct {};

pub const Own = struct {
    /// 数显示时最多几位小数
    decimals: ?u8 = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
};

pub const docs = .{
    .decimals = "数显示时最多几位小数，默认 6（坐标、强度这类值不是金额，不分千位）",
    .disabled = "整个面板不可用",
    .readonly = "只读：能看、能聚焦，不能改",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xxs, .min_width = .none, .width = .fill }, .a11y = .{ .role = .group } },
        // 一行：名字占 35%（至少 6em），编辑器占剩下的（同对面 minmax(6em, 35%) minmax(0, 1fr)）
        .row = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs }, .raw = .{ .min_height_em = 1.9 } },
        .label = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .text }, .text = .{ .wrap = .off, .truncate = .on }, .raw = .{ .width_pct = 35, .min_width_em = 6 } },
        .value = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .grow = .on, .min_width = .none } },
        .editor = .{ .layout = .{ .direction = .column, .align_items = .stretch, .grow = .on, .min_width = .none } },
        .nested = .{ .layout = .{ .direction = .column, .gap = .xxs, .padding = .{ .left = .sm } }, .look = .{ .border = .{ .width = .xs, .color = .border, .sides = .left } } },
        .item = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs } },
        .index = .{ .look = .{ .foreground = .text_muted }, .raw = .{ .min_width_em = 1.2 } },
        .vector = .{ .layout = .{ .direction = .row, .wrap = .on, .gap = .xxs, .grow = .on, .min_width = .none } },
        .mixed = .{ .look = .{ .foreground = .text_muted }, .text = .{ .italic = .on } },
        .json = .{ .text = .{ .family = .mono } },
    },
};

/// 复合的值：名字一行，内容在下面占满整宽（不然每嵌一层都按比例切一刀，嵌深了输入框就没有宽度）
const stacked_row: ui.KitDiv = .{ .layout = .{ .direction = .column, .align_items = .stretch, .gap = .xxs } };
const stacked_label: ui.KitDiv = .{ .raw = .{ .width_pct = 100, .min_width_em = 0 } };

const Self = @This();
const axes = [_][]const u8{ "X", "Y", "Z", "W" };

/// 使用方自己的种类（custom）的编辑器：edit 画编辑器、返回这一帧的修改（路径相对这个值）；empty 是新加一个时的值（默认 null）
pub const Renderer = struct {
    ctx: *anyopaque = undefined,
    edit: ?*const fn (ctx: *anyopaque, g: *Gui, t: Type.Custom, value: Value, label: []const u8) ?Edit = null,
    empty: ?*const fn (ctx: *anyopaque, t: Type.Custom) Value = null,
};

/// 画编辑器要的东西
const Ctx = struct {
    g: *Gui,
    a: std.mem.Allocator,
    renderer: Renderer,
    decimals: u8,
    disabled: bool,
    readonly: bool,

    fn emptyOf(c: Ctx, t: Type) Value {
        if (t == .custom) if (c.renderer.empty) |f| return f(c.renderer.ctx, t.custom);
        return property.empty(c.a, t) catch @panic("OOM");
    }

    /// 路径前面加一段
    fn under(c: Ctx, seg: Seg, e: Edit) Edit {
        const path = c.a.alloc(Seg, e.path.len + 1) catch @panic("OOM");
        path[0] = seg;
        @memcpy(path[1..], e.path);
        return .{ .path = path, .update = e.update, .phase = e.phase };
    }

};

fn hashKey(s: []const u8) u64 {
    return std.hash.Wyhash.hash(0x9709, s);
}

/// 一行：名字加编辑器；返回的修改相对所在的对象（路径以字段名开头）
fn row(c: Ctx, parent: ui.El(Self), field: Field, value: Value) ?Edit {
    const g = c.g;
    const label = field.label orelse field.name;
    const missing = value == .absent;
    const shown = if (missing) field.default orelse Value.absent else value;
    const clearable = (field.optional and field.default == null and !missing) or (field.nullable and value != .null and !missing);
    const unset_required = !field.optional and (missing or (value == .null and !field.nullable));
    const compound = field.type.compound();

    _ = g.core.key(hashKey(field.name));
    const r = parent.childWith(.row, "", if (compound) &stacked_row else null);
    defer r.close();
    var lab: ui.KitDiv = if (compound) stacked_label else .{};
    lab.look.foreground = if (unset_required) .danger_text else if (missing) .text_muted else .unset;
    const label_id = r.leafId(.label, if (unset_required) g.core.fmt("{s} *", .{label}) else label, &lab);
    const tip = if (unset_required) g.tf(.property_required, &.{label}) else field.description;
    if (tip) |t| g.tooltip(.{ .id = label_id }, t, .{});

    const cell = r.child(.value, "");
    defer cell.close();
    const editor = cell.child(.editor, "");
    var inner: ?Edit = null;
    {
        defer editor.close();
        const locked = c.disabled or c.readonly;
        if (field.nullable and shown == .null) {
            // 可空且是 null：先设上值
            if (g.button(g.t(.property_set_value), .{ .size = .sm, .variant = .soft, .tone = .neutral, .icon = &kit.lucide.plus, .disabled = locked }).clicked)
                return .{ .path = &.{.{ .key = field.name }}, .update = .{ .set = c.emptyOf(field.type) } };
            return null;
        }
        if (missing and field.default == null and (field.type == .object or field.type == .variant)) {
            // 没写的可选对象（写了就是开着的一组设置）：先加上再改里面的值
            if (g.button(g.t(.property_add), .{ .size = .sm, .variant = .soft, .tone = .neutral, .icon = &kit.lucide.plus, .disabled = locked }).clicked)
                return .{ .path = &.{.{ .key = field.name }}, .update = .{ .set = c.emptyOf(field.type) } };
            return null;
        }
        inner = editValue(c, editor, field.type, shown, label);
    }
    if (clearable) {
        const name = if (field.nullable) g.tf(.property_set_null, &.{label}) else g.tf(.property_clear, &.{label});
        _ = g.core.key(0xC1EA2);
        const b = g.iconButton(name, &kit.lucide.x, .{ .size = .sm, .variant = .ghost, .tone = .neutral, .disabled = c.disabled or c.readonly });
        g.tooltip(b, name, .{});
        if (b.clicked) return .{ .path = &.{.{ .key = field.name }}, .update = .{ .set = if (field.nullable) .null else .absent } };
    }
    const e = inner orelse return null;
    const seg: Seg = .{ .key = field.name };
    // 没写的值里改一处：从默认值（或空值）开始整个写进去
    if (e.path.len > 0 and missing) {
        const base = field.default orelse c.emptyOf(field.type);
        const next = property.apply(c.a, base, e.path, e.update) catch @panic("OOM");
        return c.under(seg, .{ .path = &.{}, .update = .{ .set = next } });
    }
    // 可选字段设回默认值：去掉这个键（不写和写默认值一样）
    if (e.path.len == 0 and e.update == .set and field.optional) if (field.default) |d| if (e.update.set.eql(d))
        return c.under(seg, .{ .path = &.{}, .update = .{ .set = .absent } });
    return c.under(seg, e);
}

/// 一组字段的行；返回第一个修改（相对这个对象）
fn rows(c: Ctx, parent: ui.El(Self), fields: []const Field, object: Value) ?Edit {
    var out: ?Edit = null;
    for (fields) |f| {
        const e = row(c, parent, f, object.get(f.name));
        if (out == null) out = e;
    }
    return out;
}

/// 一个数的编辑器：相对的输入（`+=1`）交成运算（多选时每个对象按自己的值算），integer 时取整。
/// 按住左右拖微调：拖动中的修改是 live，松手时交一个 commit（路径为空，相对这个值）
fn numberEditor(c: Ctx, current: Value, name: []const u8, t: Type.Number, compact: bool) ?Edit {
    const g = c.g;
    const original: ?f64 = if (current == .number) current.number else null;
    var v = original;
    var rel: ?number.Relative = null;
    const r = g.numberField(name, &v, .{
        .size = .sm,
        .scrub = true,
        .stepper = !compact,
        .grouping = false,
        .decimals = c.decimals,
        .min = t.min,
        .max = t.max,
        // 默认步长是显示单位下的 0.1
        .step = t.step orelse (if (t.integer) @as(f64, 1) else 0.1 * (t.scale orelse 1)),
        .scale = t.scale,
        .suffix = t.unit,
        .placeholder = if (current == .mixed) (if (compact) "—" else g.t(.property_mixed)) else null,
        .relative = &rel,
        .disabled = c.disabled,
        .readonly = c.readonly,
        .layout = .{ .width = .fill, .min_width = .none },
    });
    if (rel) |op| return .{ .path = &.{}, .update = .{ .relative = .{ .op = op, .integer = t.integer } } };
    if (v) |x| if (original == null or original.? != x) return .{ .path = &.{}, .update = .{ .set = .{ .number = if (t.integer) @round(x) else x } }, .phase = if (r.dragging) .live else .commit };
    // 拖完松手：值在拖动中已经写进去了，再交一次 commit，调用方在这里记一步
    if (r.committed) if (original) |x| return .{ .path = &.{}, .update = .{ .set = .{ .number = x } } };
    return null;
}

/// 文字编辑框的缓冲：值从外面变了（换了对象、撤销）且和框里的不一样时换成新值
const TextState = struct {
    buf: std.ArrayList(u8) = .empty,
    shown: u64 = 0,
    init: bool = false,

    fn sync(s: *TextState, gpa: std.mem.Allocator, value: []const u8) void {
        const h = std.hash.Wyhash.hash(0, value);
        if (s.init and h == s.shown) return;
        s.init = true;
        s.shown = h;
        if (!std.mem.eql(u8, s.buf.items, value)) {
            s.buf.clearRetainingCapacity();
            s.buf.appendSlice(gpa, value) catch @panic("OOM");
        }
    }

    pub fn deinit(s: *TextState, gpa: std.mem.Allocator) void {
        s.buf.deinit(gpa);
    }
};

/// 按类型画一个值的编辑器；返回的修改相对这个值
fn editValue(c: Ctx, parent: ui.El(Self), t: Type, value: Value, label: []const u8) ?Edit {
    const g = c.g;
    const a = c.a;
    const mixed = value == .mixed;
    const here = struct {
        fn of(u: ?Update) ?Edit {
            return if (u) |x| .{ .path = &.{}, .update = x } else null;
        }
    }.of;
    // 多选时整个列表、对象不一样（长短不同、有的没写）：不逐项改
    if (mixed and (t == .list or t == .object or t == .json)) {
        parent.leaf(.mixed, g.t(.property_mixed));
        return null;
    }
    switch (t) {
        .number => |n| return numberEditor(c, value, label, n, false),
        .bool => {
            const row_el = parent.child(.value, "");
            defer row_el.close();
            var on = value == .bool and value.bool;
            const before = on;
            _ = g.switch_("", &on, .{ .a11y = .{ .label = label }, .disabled = c.disabled, .readonly = c.readonly });
            if (mixed) row_el.leaf(.mixed, g.t(.property_mixed));
            return if (on != before) here(.{ .set = .{ .bool = on } }) else null;
        },
        .string => {
            const s = g.state(TextState, g.core.scopeId(0x57C1), .{});
            s.sync(g.core.gpa, if (value == .string) value.string else "");
            if (g.textField(label, &s.buf, .{ .size = .sm, .placeholder = if (mixed) g.t(.property_mixed) else null, .disabled = c.disabled, .readonly = c.readonly, .layout = .{ .width = .fill, .min_width = .none } }).changed)
                return here(.{ .set = .{ .string = a.dupe(u8, s.buf.items) catch @panic("OOM") } });
            return null;
        },
        .choice => |ch| {
            const opts = a.alloc(kit.ListOption(usize), ch.values.len) catch @panic("OOM");
            var sel: ?usize = null;
            for (ch.values, opts, 0..) |v, *o, i| {
                o.* = .{ .value = i, .label = if (i < ch.labels.len) ch.labels[i] else v };
                if (value == .string and std.mem.eql(u8, value.string, v)) sel = i;
            }
            const before = sel;
            _ = g.select(label, &sel, opts, .{ .size = .sm, .placeholder = g.t(.property_mixed), .disabled = c.disabled, .readonly = c.readonly, .layout = .{ .width = .fill, .min_width = .none } });
            if (sel) |i| if (before == null or before.? != i) return here(.{ .set = .{ .string = ch.values[i] } });
            return null;
        },
        .vector => |v| {
            const vec = parent.child(.vector, "");
            defer vec.close();
            var out: ?Edit = null;
            for (0..v.size) |i| {
                _ = g.core.key(0xEC70 + @as(u64, i));
                const name = g.core.fmt("{s} {s}", .{ label, if (i < axes.len) axes[i] else g.core.fmt("{d}", .{i + 1}) });
                const cell = vec.childWith(.editor, "", &.{ .raw = .{ .min_width_em = 3.5 } });
                defer cell.close();
                const u = numberEditor(c, if (mixed) .mixed else value.at(i), name, .{ .step = v.step, .unit = v.unit }, true);
                if (out == null) if (u) |x| {
                    out = c.under(.{ .index = i }, x);
                };
            }
            return out;
        },
        .color => |col| {
            const row_el = parent.child(.value, "");
            defer row_el.close();
            const rgb_mixed = mixed or value.at(0) == .mixed or value.at(1) == .mixed or value.at(2) == .mixed;
            var rgba: u32 = if (rgb_mixed) 0x000000ff else property.colorToRgba(value, col.space);
            const before = rgba;
            var out: ?Edit = null;
            // 宽度同对面：原生 input 默认 size=20 撑出的 224px（同 GradientField）
            if (g.colorField(label, &rgba, .{ .size = .sm, .alpha = false, .disabled = c.disabled, .readonly = c.readonly, .raw = .{ .width_em = 17.25 } }).changed and rgba != before)
                out = here(.{ .rgb = property.rgbaToColor(rgba, col.space) });
            if (rgb_mixed) row_el.leaf(.mixed, g.t(.property_mixed));
            if (col.alpha) {
                _ = g.core.key(0xA1FA);
                if (numberEditor(c, if (mixed) .mixed else value.at(3), g.core.fmt("{s} A", .{label}), .{ .min = 0, .max = 1, .step = 0.01 }, false)) |u| {
                    if (out == null) out = c.under(.{ .index = 3 }, u);
                }
            }
            return out;
        },
        .json => {
            const s = g.state(TextState, g.core.scopeId(0x750A), .{});
            var w: std.Io.Writer.Allocating = .init(a);
            property.writeJson(&w.writer, value) catch @panic("OOM");
            s.sync(g.core.gpa, w.written());
            if (g.textarea(label, &s.buf, .{ .size = .sm, .rows = 3, .disabled = c.disabled, .readonly = c.readonly, .text = .{ .family = .mono } }).changed) {
                // 写到一半的 JSON 不认，等写完整
                if (property.parseJson(a, a.dupe(u8, s.buf.items) catch @panic("OOM"))) |v| return here(.{ .set = v });
            }
            return null;
        },
        .list => |l| {
            const nest = parent.child(.nested, "");
            defer nest.close();
            const items: []const Value = if (value == .list) value.list else &.{};
            var out: ?Edit = null;
            for (items, 0..) |item, i| {
                _ = g.core.key(0x17E0_0000 + @as(u64, i));
                const it = nest.child(.item, "");
                defer it.close();
                it.leaf(.index, g.core.fmt("{d}", .{i}));
                const cell = it.child(.editor, "");
                var inner: ?Edit = null;
                if (item == .null and l.nullable_items) cell.leaf(.mixed, g.t(.property_default_item)) else inner = editValue(c, cell, l.item.*, item, g.core.fmt("{s} {d}", .{ label, i }));
                cell.close();
                const name = g.tf(.property_remove_item, &.{ label, g.core.fmt("{d}", .{i + 1}) });
                const b = g.iconButton(name, &kit.lucide.x, .{ .size = .sm, .variant = .ghost, .tone = .neutral, .disabled = c.disabled or c.readonly });
                g.tooltip(b, name, .{});
                if (out == null) {
                    if (b.clicked) out = .{ .path = &.{}, .update = .{ .remove_item = i } } else if (inner) |e| out = c.under(.{ .index = i }, e);
                }
            }
            _ = g.core.key(0xADD);
            const add = nest.child(.item, "");
            defer add.close();
            if (g.button(g.t(.property_add), .{ .size = .sm, .variant = .soft, .tone = .neutral, .icon = &kit.lucide.plus, .disabled = c.disabled or c.readonly }).clicked and out == null)
                out = .{ .path = &.{.{ .index = items.len }}, .update = .{ .set = c.emptyOf(l.item.*) } };
            return out;
        },
        .object => |fields| {
            const nest = parent.child(.nested, "");
            defer nest.close();
            return rows(c, nest, fields, value);
        },
        .variant => |v| {
            const nest = parent.child(.nested, "");
            defer nest.close();
            // 多选时种类不一样：只显示共有的字段
            const tag = value.get(v.tag);
            var current: ?usize = null;
            const opts = a.alloc(kit.ListOption(usize), v.cases.len) catch @panic("OOM");
            for (v.cases, opts, 0..) |cs, *o, i| {
                o.* = .{ .value = i, .label = cs.name };
                if (tag == .string and std.mem.eql(u8, tag.string, cs.name)) current = i;
            }
            var sel = current;
            _ = g.core.key(0x7A6);
            _ = g.select(label, &sel, opts, .{ .size = .sm, .placeholder = g.t(.property_mixed), .disabled = c.disabled, .readonly = c.readonly, .layout = .{ .width = .fill, .min_width = .none } });
            if (sel) |i| if (current == null or current.? != i) {
                // 换了种类：留下（每个对象自己的）共有字段，这一种自己的必填字段从空值开始
                const keep = a.alloc([]const u8, v.common.len) catch @panic("OOM");
                for (v.common, keep) |f, *k| k.* = f.name;
                return here(.{ .switch_case = .{ .tag = v.tag, .name = v.cases[i].name, .keep = keep, .fresh = property.requiredEntries(a, v.cases[i].fields) catch @panic("OOM") } });
            };
            const own: []const Field = if (current) |i| v.cases[i].fields else &.{};
            const all = std.mem.concat(a, Field, &.{ v.common, own }) catch @panic("OOM");
            return rows(c, nest, all, if (mixed) Value.mixed else value);
        },
        .custom => |cu| {
            const f = c.renderer.edit orelse @panic("PropertyGrid: no editor for a custom property kind (pass a Renderer to propertyGridWith)");
            return f(c.renderer.ctx, g, cu, value, label);
        },
    }
}

/// 属性面板：一组字段，名字加编辑器；返回这一帧的修改（路径相对 value，在帧 arena 里）
pub fn propertyGrid(g: *Gui, label: []const u8, fields: []const Field, value: Value, o: Props) ?Edit {
    return propertyGridWith(g, label, fields, value, o, .{});
}

/// 同 propertyGrid，使用方自己的种类（custom）由 renderer 画
pub fn propertyGridWith(g: *Gui, label: []const u8, fields: []const Field, value: Value, o: Props, renderer: Renderer) ?Edit {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const c: Ctx = .{ .g = g, .a = g.core.arena(), .renderer = renderer, .decimals = m.decimals orelse 6, .disabled = m.disabled orelse false, .readonly = m.readonly orelse false };
    return rows(c, el, fields, if (value == .null) Value{ .object = &.{} } else value);
}

/// 一个值的编辑器（按类型）：属性面板之外单独放一个值；返回的修改相对这个值
pub fn propertyEditor(g: *Gui, label: []const u8, t: Type, value: Value, o: Props) ?Edit {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const c: Ctx = .{ .g = g, .a = g.core.arena(), .renderer = .{}, .decimals = m.decimals orelse 6, .disabled = m.disabled orelse false, .readonly = m.readonly orelse false };
    return editValue(c, el, t, value, label);
}

/// 普通结构体的属性面板：描述在编译期由 `property.describe` 生成（元数据写在 `T.property`），改动直接写回 *T；返回这一帧改没改
pub fn propertyGridOf(g: *Gui, label: []const u8, ptr: anytype, o: Props) bool {
    const T = @typeInfo(@TypeOf(ptr)).pointer.child;
    const fields = comptime property.describe(T);
    const a = g.core.arena();
    const value = property.toValue(a, ptr.*) catch @panic("OOM");
    const e = propertyGrid(g, label, fields, value, o) orelse return false;
    property.applyTo(g.core.gpa, a, ptr, e) catch @panic("OOM");
    return true;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const shadow_fields = [_]Field{
    .{ .name = "bias", .type = .{ .number = .{ .step = 0.001 } } },
    .{ .name = "soft", .type = .bool },
};
const light_fields = [_]Field{
    .{ .name = "intensity", .label = "强度", .type = .{ .number = .{ .min = 0 } }, .optional = true, .default = .{ .number = 1 } },
    .{ .name = "mode", .label = "类型", .type = .{ .choice = .{ .values = &.{ "point", "spot" }, .labels = &.{ "点光源", "聚光灯" } } } },
    .{ .name = "position", .label = "位置", .type = .{ .vector = .{ .size = 3 } } },
    .{ .name = "color", .label = "颜色", .type = .{ .color = .{ .space = .linear } } },
    .{ .name = "shadow", .label = "阴影", .type = .{ .object = &shadow_fields }, .optional = true },
    .{ .name = "target", .label = "目标", .type = .string, .nullable = true },
    .{ .name = "cookie", .label = "遮罩", .type = .string },
};

const Inspector = struct {
    value: Value = .{ .object = &.{
        .{ .key = "mode", .value = .{ .string = "point" } },
        .{ .key = "position", .value = .{ .list = &.{ .{ .number = 1 }, .{ .number = 2 }, .{ .number = 3 } } } },
        .{ .key = "color", .value = .{ .list = &.{ .{ .number = 1 }, .{ .number = 1 }, .{ .number = 1 } } } },
        .{ .key = "target", .value = .null },
    } },
    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    edits: u32 = 0,
    fn build(g: *Gui, d: *@This()) void {
        if (g.propertyGrid("灯光", &light_fields, d.value, .{ .raw = .{ .width_px = 360 } })) |e| {
            d.value = property.apply(d.arena.allocator(), d.value, e.path, e.update) catch unreachable;
            d.edits += 1;
        }
    }
};

test "属性面板：按住数左右拖是 live 修改（照常套用），松手交一个 commit；接上撤销只记一步，撤销回到拖之前" {
    const D = struct {
        inner: Inspector = .{},
        history: ?kit.History(Value) = null,
        lives: u32 = 0,
        commits: u32 = 0,
        fn same(a: Value, b: Value) bool {
            return a.eql(b);
        }
        fn build(g: *Gui, d: *@This()) void {
            if (d.history == null) d.history = kit.History(Value).init(testing.allocator, d.inner.value, .{ .eql = same }) catch unreachable;
            const e = g.propertyGrid("灯光", &light_fields, d.inner.value, .{ .raw = .{ .width_px = 360 } }) orelse return;
            d.inner.value = property.apply(d.inner.arena.allocator(), d.inner.value, e.path, e.update) catch unreachable;
            switch (e.phase) {
                .live => d.lives += 1,
                .commit => {
                    d.commits += 1;
                    d.history.?.commit(d.inner.value, "改位置", .{ .now = g.input().time }) catch unreachable;
                },
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.inner.arena.deinit();
    defer if (d.history) |*hh| hh.deinit();
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 600 });
    for (0..2) |_| try h.frame();
    // 拖“位置 X”：每 4px 一个 step（0.1），右移 20px 是 +0.5
    const x = try h.get(.{ .component = "number_field", .text = "位置 X" });
    h.pointer.x, h.pointer.y = x.center();
    h.pointer.down = true;
    try h.frame();
    for (1..5) |i| {
        h.pointer.x += 5;
        _ = i;
        try h.frame();
    }
    try testing.expect(d.lives >= 2);
    try testing.expectEqual(@as(u32, 0), d.commits);
    try testing.expectApproxEqAbs(@as(f64, 1.5), d.inner.value.get("position").at(0).number, 1e-9);
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(u32, 1), d.commits);
    try testing.expectEqual(@as(usize, 1), d.history.?.current);
    // 撤销：回到拖之前
    d.inner.value = d.history.?.undo().?;
    try testing.expectApproxEqAbs(@as(f64, 1), d.inner.value.get("position").at(0).number, 1e-9);
}

test "属性面板：名字占 35%、没写的是次要色、必填没设的危险色带 *；复合值名字一行内容缩进；改数、选枚举、加上可选对象、可空设值与清空都交出路径修改" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Inspector = .{};
    defer d.arena.deinit();
    var h = ui.Harness(Gui, *Inspector).init(&g, &d, Inspector.build, .{ .width = 500, .height = 600 });
    for (0..2) |_| try h.frame();
    const labels = try h.all(.{ .component = "property_grid", .part = "label" });
    try testing.expectEqualStrings("强度", labels[0].node.text);
    try testing.expectEqual(ui.Color.text_muted, labels[0].node.props.look.foreground);
    try testing.expectApproxEqAbs(@as(f32, 360 * 0.35), labels[0].box.w, 0.6);
    // 遮罩必填、没写
    const cookie = try h.get(.{ .component = "property_grid", .part = "label", .text = "遮罩 *" });
    try testing.expectEqual(ui.Color.danger_text, cookie.node.props.look.foreground);
    // 位置三个分量、没有加减按钮
    _ = try h.get(.{ .component = "number_field", .text = "位置 Y" });
    // 改强度：输入 2 回车
    try h.frameWith(.{ .focus = (try h.get(.{ .role = .spinbutton })).id() });
    try h.press(.select_all);
    try h.typeText("2");
    try h.press(.enter);
    try h.frame();
    try testing.expect(d.value.get("intensity").eql(.{ .number = 2 }));
    // 改回 1（默认值）：去掉这个键
    try h.press(.select_all);
    try h.typeText("1");
    try h.press(.enter);
    try h.frame();
    try testing.expectEqual(Value.absent, d.value.get("intensity"));
    // 阴影没写：“添加”把必填字段的初值写进去
    try h.click(.{ .component = "button", .part = "root", .text = "添加" });
    try h.frame();
    try testing.expect(d.value.get("shadow").get("bias").eql(.{ .number = 0 }));
    try testing.expect(d.value.get("shadow").get("soft").eql(.{ .bool = false }));
    // 目标是 null：“设置”给它空字符串；之后 × 设回 null
    try h.click(.{ .component = "button", .part = "root", .text = "设置" });
    try h.frame();
    try testing.expectEqualStrings("", d.value.get("target").string);
    try h.click(.{ .component = "button", .part = "root", .text = "目标设为空" });
    try h.frame();
    try testing.expectEqual(Value.null, d.value.get("target"));
}

test "属性面板：多选时不一样的显示“多个值”，相对输入按各自的值算；编译期的 propertyGridOf 改动写回结构体" {
    const D = struct {
        values: [2]Value = .{
            .{ .object = &.{ .{ .key = "intensity", .value = .{ .number = 1 } }, .{ .key = "mode", .value = .{ .string = "point" } } } },
            .{ .object = &.{ .{ .key = "intensity", .value = .{ .number = 3 } }, .{ .key = "mode", .value = .{ .string = "point" } } } },
        },
        arena: std.heap.ArenaAllocator = .init(testing.allocator),
        light: struct {
            on: bool = true,
            power: f32 = 2,
            pub const property = .{ .power = .{ .label = "功率", .unit = "W" } };
        } = .{},
        changed: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const a = d.arena.allocator();
            const merged = Value.merge(a, &d.values) catch unreachable;
            if (g.propertyGrid("多选", light_fields[0..2], merged, .{})) |e| for (&d.values) |*v| {
                v.* = property.apply(a, v.*, e.path, e.update) catch unreachable;
            };
            if (g.propertyGridOf("结构体", &d.light, .{})) d.changed = true;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.arena.deinit();
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 600 });
    for (0..2) |_| try h.frame();
    const fields = try h.all(.{ .role = .spinbutton });
    // 强度不一样：空的输入框，占位是“多个值”；+=1 各加各的
    try h.frameWith(.{ .focus = fields[0].id() });
    try h.typeText("+=1");
    try h.press(.enter);
    try h.frame();
    try testing.expectEqual(@as(f64, 2), d.values[0].get("intensity").number);
    try testing.expectEqual(@as(f64, 4), d.values[1].get("intensity").number);
    // 结构体：开关和功率两行，关掉开关写回
    _ = try h.get(.{ .component = "property_grid", .part = "label", .text = "功率" });
    try h.click(.{ .role = .@"switch" });
    try h.frame();
    try testing.expect(!d.light.on and d.changed);
}
