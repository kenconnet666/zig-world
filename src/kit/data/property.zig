//! 属性面板（PropertyGrid）的数据模型（用户 2026-12-03 定：两层）。对照 vue-tsx-pro form/property-types.ts。
//!
//! 底层是运行时的：字段描述（`Field`：名字加 `Type`）是普通数据，能从引擎的组件、着色器参数、脚本生成；值是动态的 `Value`
//!（类似 JSON，加上“没写”`absent` 和多选时不一样的 `mixed`）；修改是“路径加更新”（`Edit`），更新可以是新值，也可以是
//! 按原来的值算的运算（相对输入 `+=1`、只换颜色不动 alpha、删列表的一项、换几种之一的种类），多选时每个对象各算各的。
//! `apply` 把一次修改落到一份值上（不改原值，返回新的根；内存在调用方给的分配器里，常用帧 arena）。
//!
//! 上层是编译期的：`describe(T)` 从结构体生成描述（字段类型决定种类，标签、范围、单位写在 `T.property` 里），
//! `toValue` / `store` 在 `T` 和 `Value` 之间来回，普通结构体一行接上（见 property_grid.zig 的 propertyGridOf）。
//!
//!   const Light = struct {
//!       intensity: f32 = 1,
//!       color: [3]f32 = .{ 1, 1, 1 },
//!       shadows: bool = true,
//!       pub const property = .{ .intensity = .{ .label = "强度", .min = 0, .step = 0.1 }, .color = .{ .color = true } };
//!   };
//!   const fields = property.describe(Light);
//!
//! 和 vue-tsx-pro 的不同：更新是几种写明的运算（对面是任意函数）；enum 叫 `choice`、union 叫 `variant`（避开关键字）；
//! 使用方自己的种类是 `custom`（种类名加任意数据），编辑器由面板的渲染器给。
const std = @import("std");
const number = @import("../input/number_field.zig");

const Allocator = std.mem.Allocator;

/// 一个值。对象里缺的键取出来是 absent（“没写”，可选字段用默认值）；设成 absent 是去掉这个键；
/// mixed 是多选时几个对象不一样的地方（编辑器显示“多个值”）
pub const Value = union(enum) {
    absent,
    null,
    mixed,
    bool: bool,
    number: f64,
    string: []const u8,
    list: []const Value,
    object: []const Entry,

    pub const Entry = struct { key: []const u8, value: Value };

    /// 对象里 key 的值（不是对象或没有这个键时是 absent；整个是 mixed 时各处都是 mixed）
    pub fn get(v: Value, key: []const u8) Value {
        switch (v) {
            .mixed => return .mixed,
            .object => |o| for (o) |e| if (std.mem.eql(u8, e.key, key)) return e.value,
            else => {},
        }
        return .absent;
    }

    /// 列表的第 i 项（超出时是 absent）
    pub fn at(v: Value, i: usize) Value {
        return switch (v) {
            .mixed => .mixed,
            .list => |l| if (i < l.len) l[i] else .absent,
            else => .absent,
        };
    }

    pub fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .absent, .null, .mixed => true,
            .bool => |x| x == b.bool,
            .number => |x| x == b.number,
            .string => |x| std.mem.eql(u8, x, b.string),
            .list => |x| x.len == b.list.len and for (x, b.list) |p, q| {
                if (!p.eql(q)) break false;
            } else true,
            .object => |x| x.len == b.object.len and for (x) |e| {
                if (!e.value.eql(b.get(e.key))) break false;
            } else true,
        };
    }

    /// 深拷贝到 a（字符串、键、列表、对象都复制）
    pub fn clone(v: Value, a: Allocator) Allocator.Error!Value {
        return switch (v) {
            .string => |s| .{ .string = try a.dupe(u8, s) },
            .list => |l| blk: {
                const out = try a.alloc(Value, l.len);
                for (l, out) |x, *y| y.* = try x.clone(a);
                break :blk .{ .list = out };
            },
            .object => |o| blk: {
                const out = try a.alloc(Entry, o.len);
                for (o, out) |e, *y| y.* = .{ .key = try a.dupe(u8, e.key), .value = try e.value.clone(a) };
                break :blk .{ .object = out };
            },
            else => v,
        };
    }

    /// 里面哪里有 mixed（多选时这一处有不一样的）
    pub fn hasMixed(v: Value) bool {
        return switch (v) {
            .mixed => true,
            .list => |l| for (l) |x| {
                if (x.hasMixed()) break true;
            } else false,
            .object => |o| for (o) |e| {
                if (e.value.hasMixed()) break true;
            } else false,
            else => false,
        };
    }

    /// 几个对象的值合成一个（多选）：一样的地方照旧，不一样的是 mixed；对象按键、等长的列表按项合
    pub fn merge(a: Allocator, values: []const Value) Allocator.Error!Value {
        if (values.len == 0) return .absent;
        const first = values[0];
        for (values[1..]) |v| if (std.meta.activeTag(v) != std.meta.activeTag(first)) return .mixed;
        switch (first) {
            .object => {
                // 键取并集（按第一次出现的顺序）
                var keys: std.ArrayList([]const u8) = .empty;
                for (values) |v| for (v.object) |e| {
                    for (keys.items) |k| {
                        if (std.mem.eql(u8, k, e.key)) break;
                    } else try keys.append(a, e.key);
                };
                const out = try a.alloc(Entry, keys.items.len);
                const parts = try a.alloc(Value, values.len);
                for (keys.items, out) |k, *e| {
                    for (values, parts) |v, *p| p.* = v.get(k);
                    e.* = .{ .key = k, .value = try merge(a, parts) };
                }
                return .{ .object = out };
            },
            .list => |l| {
                for (values[1..]) |v| if (v.list.len != l.len) return .mixed;
                const out = try a.alloc(Value, l.len);
                const parts = try a.alloc(Value, values.len);
                for (out, 0..) |*x, i| {
                    for (values, parts) |v, *p| p.* = v.list[i];
                    x.* = try merge(a, parts);
                }
                return .{ .list = out };
            },
            else => {
                for (values[1..]) |v| if (!v.eql(first)) return .mixed;
                return first;
            },
        }
    }
};

/// 路径上的一段：对象的键、列表的下标
pub const Seg = union(enum) {
    key: []const u8,
    index: usize,
};

/// 一处的更新：新值，或按原来的值算的运算（多选时每个对象各算各的）
pub const Update = union(enum) {
    /// 新值；absent 是去掉这个键
    set: Value,
    /// 数的相对输入（`+=1`、`*=2`）；integer 时取整
    relative: struct { op: number.Relative, integer: bool = false },
    /// 颜色只换 RGB（有 alpha 的留着原来的）
    rgb: [3]f64,
    /// 删掉列表的第 i 项
    remove_item: usize,
    /// 换几种之一的种类：留下（每个对象自己的）共有字段 keep，这一种自己的必填字段从 fresh 开始
    switch_case: struct { tag: []const u8, name: []const u8, keep: []const []const u8, fresh: []const Value.Entry },

    /// 按原来的值算出新值；更新里带来的值拷贝到 a（修改常在帧 arena 里，结果要活得更久）
    pub fn resolve(u: Update, a: Allocator, current: Value) Allocator.Error!Value {
        switch (u) {
            .set => |v| return v.clone(a),
            .relative => |r| {
                const next = r.op.apply(if (current == .number) current.number else 0);
                return .{ .number = if (r.integer) @round(next) else next };
            },
            .rgb => |c| {
                const alpha = if (current == .list and current.list.len > 3) current.list[3] else null;
                const out = try a.alloc(Value, if (alpha != null) 4 else 3);
                for (out[0..3], c) |*x, ch| x.* = .{ .number = ch };
                if (alpha) |al| out[3] = al;
                return .{ .list = out };
            },
            .remove_item => |i| {
                if (current != .list or i >= current.list.len) return current;
                const out = try a.alloc(Value, current.list.len - 1);
                @memcpy(out[0..i], current.list[0..i]);
                @memcpy(out[i..], current.list[i + 1 ..]);
                return .{ .list = out };
            },
            .switch_case => |s| {
                var out: std.ArrayList(Value.Entry) = .empty;
                try out.append(a, .{ .key = try a.dupe(u8, s.tag), .value = .{ .string = try a.dupe(u8, s.name) } });
                for (s.keep) |k| {
                    const v = current.get(k);
                    if (v != .absent) try out.append(a, .{ .key = try a.dupe(u8, k), .value = v });
                }
                for (s.fresh) |e| try out.append(a, .{ .key = try a.dupe(u8, e.key), .value = try e.value.clone(a) });
                return .{ .object = out.items };
            },
        }
    }
};

/// 修改的阶段（同对面 PropertyGrid 的 Begin / Update / Commit）：live 是拖动中的（数的拖动微调），调用方照常套用、不记撤销；
/// commit 是一次修改完成，记一步。拖动松手时交一个 commit（值和最后一个 live 一样），第一个 live 就是 Begin
pub const Phase = enum { live, commit };

/// 一次修改：相对面板的值的路径和更新
pub const Edit = struct {
    path: []const Seg,
    update: Update,
    phase: Phase = .commit,
};

/// 不改原值，把 root 里 path 上的值按 update 更新，返回新的根（同对面 setPropertyPath）：更新成 absent 时去掉这个键；
/// 路径上缺的对象、列表按下一段补上（列表中间缺的项是 null）。没动的部分和原值共用，新写进去的（更新里的值、新键）都在 a 里
pub fn apply(a: Allocator, root: Value, path: []const Seg, update: Update) Allocator.Error!Value {
    if (path.len == 0) return update.resolve(a, root);
    switch (path[0]) {
        .key => |k| {
            const entries: []const Value.Entry = if (root == .object) root.object else &.{};
            const next = try apply(a, root.get(k), path[1..], update);
            var out: std.ArrayList(Value.Entry) = try .initCapacity(a, entries.len + 1);
            var found = false;
            for (entries) |e| {
                if (!std.mem.eql(u8, e.key, k)) {
                    out.appendAssumeCapacity(e);
                    continue;
                }
                found = true;
                if (next != .absent) out.appendAssumeCapacity(.{ .key = k, .value = next });
            }
            if (!found and next != .absent) out.appendAssumeCapacity(.{ .key = try a.dupe(u8, k), .value = next });
            return .{ .object = out.items };
        },
        .index => |i| {
            const items: []const Value = if (root == .list) root.list else &.{};
            const out = try a.alloc(Value, @max(items.len, i + 1));
            @memcpy(out[0..items.len], items);
            for (out[items.len..]) |*x| x.* = .null;
            out[i] = try apply(a, if (i < items.len) items[i] else .absent, path[1..], update);
            return .{ .list = out };
        },
    }
}

// ───────────── 字段描述 ─────────────

/// 值的类型
pub const Type = union(enum) {
    number: Number,
    bool,
    string,
    /// 几个可选的值（字符串）
    choice: Choice,
    /// 几个数（位置、缩放）
    vector: Vector,
    /// 颜色：3 或 4 个 0～1 的数
    color: Color,
    list: List,
    /// 对象：一组字段
    object: []const Field,
    /// 几种形状之一：tag 那个字段的值说是哪种
    variant: Variant,
    /// 还没有描述的值：按 JSON 文字改
    json,
    /// 使用方自己的种类（资源、实体、旋转）：编辑器由面板的渲染器给
    custom: Custom,

    pub const Number = struct {
        min: ?f64 = null,
        max: ?f64 = null,
        /// 加减、方向键一步，默认 0.1（整数是 1）
        step: ?f64 = null,
        /// 单位，写在输入框后面
        unit: ?[]const u8 = null,
        integer: bool = false,
        /// 显示和输入按值 ÷ scale（值存 kg/mm³、按 g/cm³ 看写 1e-6）；step、min、max 仍是值的单位
        scale: ?f64 = null,
    };
    pub const Choice = struct {
        values: []const []const u8,
        /// 选项显示的文字（和 values 一一对应）；空的显示值本身
        labels: []const []const u8 = &.{},
    };
    pub const Vector = struct { size: u8, unit: ?[]const u8 = null, step: ?f64 = null };
    pub const Space = enum { srgb, linear };
    pub const Color = struct {
        /// 有 alpha：值是 4 个数，第 4 个另有输入框
        alpha: bool = false,
        /// 值里存的是哪种（取色器是 sRGB 的）；渲染用的线性颜色写 linear
        space: Space = .srgb,
    };
    pub const List = struct {
        item: *const Type,
        /// 项可以是 null（显示“默认”）
        nullable_items: bool = false,
    };
    pub const Variant = struct {
        tag: []const u8,
        cases: []const Case,
        /// 每种都有的字段
        common: []const Field = &.{},
    };
    pub const Case = struct { name: []const u8, fields: []const Field };
    pub const Custom = struct {
        kind: []const u8,
        /// 复合的：名字一行，编辑器在下面占满整宽
        stacked: bool = false,
        data: ?*const anyopaque = null,
    };

    /// 复合的值：名字一行、内容在下面缩进一层
    pub fn compound(t: Type) bool {
        return switch (t) {
            .object, .list, .variant => true,
            .custom => |c| c.stacked,
            else => false,
        };
    }
};

/// 一个字段
pub const Field = struct {
    /// 在对象里的键
    name: []const u8,
    type: Type,
    /// 可以不写；不写时用 default（没有 default 的就是“没设”）
    optional: bool = false,
    /// 可以是 null（没指定）
    nullable: bool = false,
    /// 不写时的值
    default: ?Value = null,
    /// 显示的名字，默认是 name
    label: ?[]const u8 = null,
    /// 说明：悬停在名字上显示
    description: ?[]const u8 = null,
};

/// 新加一个值（列表里加一项、换了种类、给可空的设上值）从什么开始（同对面 emptyPropertyValue）：数是 0（有正的下限时是下限），
/// 向量全 0，颜色白色，对象是必填字段的初值；使用方的种类是 null（面板的渲染器可以给）
pub fn empty(a: Allocator, t: Type) Allocator.Error!Value {
    return switch (t) {
        .number => |n| .{ .number = if (n.min) |m| (if (m > 0) m else 0) else 0 },
        .bool => .{ .bool = false },
        .string => .{ .string = "" },
        .choice => |c| .{ .string = if (c.values.len > 0) c.values[0] else "" },
        .vector => |v| blk: {
            const out = try a.alloc(Value, v.size);
            @memset(out, .{ .number = 0 });
            break :blk .{ .list = out };
        },
        .color => |c| blk: {
            const out = try a.alloc(Value, if (c.alpha) 4 else 3);
            @memset(out, .{ .number = 1 });
            break :blk .{ .list = out };
        },
        .list => .{ .list = &.{} },
        .json, .custom => .null,
        .object => |fields| try required(a, fields, &.{}, null),
        .variant => |v| blk: {
            const first: Type.Case = if (v.cases.len > 0) v.cases[0] else .{ .name = "", .fields = &.{} };
            break :blk try required(a, v.common, first.fields, .{ .key = v.tag, .value = .{ .string = first.name } });
        },
    };
}

/// 必填字段的初值（可空的是 null）；head 放在最前面
fn required(a: Allocator, fields: []const Field, more: []const Field, head: ?Value.Entry) Allocator.Error!Value {
    var out: std.ArrayList(Value.Entry) = .empty;
    if (head) |h| try out.append(a, h);
    for ([_][]const Field{ fields, more }) |list| for (list) |f| {
        if (f.optional) continue;
        try out.append(a, .{ .key = f.name, .value = if (f.nullable) .null else try empty(a, f.type) });
    };
    return .{ .object = out.items };
}

/// 一种的必填字段的初值（换种类时的 fresh）
pub fn requiredEntries(a: Allocator, fields: []const Field) Allocator.Error![]const Value.Entry {
    return (try required(a, fields, &.{}, null)).object;
}

// ───────────── 颜色、JSON ─────────────

fn toSrgb(linear: f64) f64 {
    return if (linear <= 0.0031308) linear * 12.92 else 1.055 * std.math.pow(f64, linear, 1.0 / 2.4) - 0.055;
}

fn toLinear(srgb: f64) f64 {
    return if (srgb <= 0.04045) srgb / 12.92 else std.math.pow(f64, (srgb + 0.055) / 1.055, 2.4);
}

/// 颜色的通道（0～1，space 是哪种）→ 取色器的 0xRRGGBBFF（同对面 propertyColorToHex；不是数的通道当 0）
pub fn colorToRgba(v: Value, space: Type.Space) u32 {
    var out: u32 = 0xff;
    for (0..3) |i| {
        const x = v.at(i);
        const c = std.math.clamp(if (x == .number) x.number else 0, 0, 1);
        const s = if (space == .linear) toSrgb(c) else c;
        out |= @as(u32, @intFromFloat(@round(s * 255))) << @intCast(24 - 8 * i);
    }
    return out;
}

/// 取色器的 0xRRGGBBAA → 颜色的三个通道（space 是哪种，留五位小数；同对面 hexToPropertyColor）
pub fn rgbaToColor(rgba: u32, space: Type.Space) [3]f64 {
    var out: [3]f64 = undefined;
    for (&out, 0..) |*c, i| {
        const s = @as(f64, @floatFromInt((rgba >> @intCast(24 - 8 * i)) & 0xff)) / 255;
        c.* = @round((if (space == .linear) toLinear(s) else s) * 1e5) / 1e5;
    }
    return out;
}

/// 值写成 JSON（absent / mixed 写成 null）
pub fn writeJson(w: *std.Io.Writer, v: Value) std.Io.Writer.Error!void {
    switch (v) {
        .absent, .null, .mixed => try w.writeAll("null"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .number => |n| try w.print("{d}", .{n}),
        .string => |s| try std.json.Stringify.encodeJsonString(s, .{}, w),
        .list => |l| {
            try w.writeByte('[');
            for (l, 0..) |x, i| {
                if (i > 0) try w.writeAll(", ");
                try writeJson(w, x);
            }
            try w.writeByte(']');
        },
        .object => |o| {
            try w.writeByte('{');
            for (o, 0..) |e, i| {
                if (i > 0) try w.writeAll(", ");
                try std.json.Stringify.encodeJsonString(e.key, .{}, w);
                try w.writeAll(": ");
                try writeJson(w, e.value);
            }
            try w.writeByte('}');
        },
    }
}

/// 值写成分行缩进的 JSON（同 JSON.stringify(v, null, 2)：空列表 []、空对象 {}）
pub fn writeJsonPretty(w: *std.Io.Writer, v: Value, depth: usize) std.Io.Writer.Error!void {
    switch (v) {
        .list => |l| {
            if (l.len == 0) return w.writeAll("[]");
            try w.writeByte('[');
            for (l, 0..) |x, i| {
                try w.writeAll(if (i > 0) ",\n" else "\n");
                try w.splatByteAll(' ', (depth + 1) * 2);
                try writeJsonPretty(w, x, depth + 1);
            }
            try w.writeByte('\n');
            try w.splatByteAll(' ', depth * 2);
            try w.writeByte(']');
        },
        .object => |o| {
            if (o.len == 0) return w.writeAll("{}");
            try w.writeByte('{');
            for (o, 0..) |e, i| {
                try w.writeAll(if (i > 0) ",\n" else "\n");
                try w.splatByteAll(' ', (depth + 1) * 2);
                try std.json.Stringify.encodeJsonString(e.key, .{}, w);
                try w.writeAll(": ");
                try writeJsonPretty(w, e.value, depth + 1);
            }
            try w.writeByte('\n');
            try w.splatByteAll(' ', depth * 2);
            try w.writeByte('}');
        },
        else => try writeJson(w, v),
    }
}

/// 自己存一份值（演示、简单的工具）：每次修改后整个复制进另一块 arena、清掉旧的，内存不随修改次数涨。
/// 引擎里值存在场景 / 资源里，不用它
pub const Owned = struct {
    arenas: [2]std.heap.ArenaAllocator,
    which: u1 = 0,
    value: Value = .null,

    pub fn init(gpa: Allocator, start: Value) Allocator.Error!Owned {
        var o: Owned = .{ .arenas = .{ .init(gpa), .init(gpa) } };
        o.value = try start.clone(o.arenas[0].allocator());
        return o;
    }

    pub fn deinit(o: *Owned) void {
        for (&o.arenas) |*x| x.deinit();
    }

    /// 套上一次修改（临时的在 scratch 里，常用帧 arena）
    pub fn change(o: *Owned, scratch: Allocator, e: Edit) Allocator.Error!void {
        const next = try apply(scratch, o.value, e.path, e.update);
        const other = &o.arenas[1 - o.which];
        _ = other.reset(.retain_capacity);
        o.value = try next.clone(other.allocator());
        o.which = 1 - o.which;
    }

    /// 整个换掉（加删组件这类不走面板的修改）
    pub fn set(o: *Owned, v: Value) Allocator.Error!void {
        const other = &o.arenas[1 - o.which];
        _ = other.reset(.retain_capacity);
        o.value = try v.clone(other.allocator());
        o.which = 1 - o.which;
    }
};

/// 解析 JSON 文字（写到一半、不合法的返回 null）
pub fn parseJson(a: Allocator, text: []const u8) ?Value {
    const j = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch return null;
    return fromJson(a, j) catch null;
}

fn fromJson(a: Allocator, j: std.json.Value) Allocator.Error!Value {
    return switch (j) {
        .null => .null,
        .bool => |b| .{ .bool = b },
        .integer => |i| .{ .number = @floatFromInt(i) },
        .float => |f| .{ .number = f },
        .number_string => |s| .{ .number = std.fmt.parseFloat(f64, s) catch 0 },
        .string => |s| .{ .string = s },
        .array => |arr| blk: {
            const out = try a.alloc(Value, arr.items.len);
            for (arr.items, out) |x, *y| y.* = try fromJson(a, x);
            break :blk .{ .list = out };
        },
        .object => |obj| blk: {
            const out = try a.alloc(Value.Entry, obj.count());
            for (obj.keys(), obj.values(), out) |k, x, *e| e.* = .{ .key = k, .value = try fromJson(a, x) };
            break :blk .{ .object = out };
        },
    };
}

// ───────────── 编译期的一层：结构体 ↔ 描述和值 ─────────────

/// T 各字段的描述：bool 是开关、整数和浮点是数、枚举是 choice（值是标签名）、`[N]f32` 之类是向量（元数据写 `.color = true` 时是颜色）、
/// 结构体是对象、`?X` 可空、`std.ArrayList(u8)` 是文字（`[]const u8` 也是文字，但写回时只指向修改里的字符串、不复制，
/// 适合改完马上用掉的副本）、其他 `std.ArrayList(X)` 是列表。
/// 元数据写在 `pub const property = .{ .字段 = .{ .label, .description, .min, .max, .step, .unit, .color, .alpha, .linear, .labels } }`（labels 是枚举各值的显示文字）；
/// 没写 description 时用 `pub const docs = .{ .字段 = "说明" }`
pub fn describe(comptime T: type) []const Field {
    comptime {
        const info = @typeInfo(T).@"struct";
        @setEvalBranchQuota(20_000);
        var fields: [info.field_names.len]Field = undefined;
        for (info.field_names, info.field_types, &fields) |name, F, *f| {
            const meta = if (@hasDecl(T, "property") and @hasField(@TypeOf(T.property), name)) @field(T.property, name) else .{};
            const nullable = @typeInfo(F) == .optional;
            const Inner = if (nullable) @typeInfo(F).optional.child else F;
            f.* = .{
                .name = name,
                .type = typeOf(Inner, meta),
                .nullable = nullable,
                .label = if (@hasField(@TypeOf(meta), "label")) meta.label else null,
                // 没写说明的用类型的 docs（文档格式、配置类型本来就写了字段说明，不用再写一遍）
                .description = if (@hasField(@TypeOf(meta), "description")) meta.description else if (@hasDecl(T, "docs") and @hasField(@TypeOf(T.docs), name)) @field(T.docs, name) else null,
            };
        }
        const out = fields;
        return &out;
    }
}

fn metaOr(comptime meta: anytype, comptime name: []const u8, comptime T: type, comptime default: T) T {
    return if (@hasField(@TypeOf(meta), name)) @field(meta, name) else default;
}

fn isArrayList(comptime F: type) bool {
    return @typeInfo(F) == .@"struct" and @hasField(F, "items") and @hasField(F, "capacity") and @typeInfo(@FieldType(F, "items")) == .pointer;
}

fn ItemOf(comptime F: type) type {
    return @typeInfo(@FieldType(F, "items")).pointer.child;
}

fn typeOf(comptime F: type, comptime meta: anytype) Type {
    comptime {
        const num: Type.Number = .{
            .min = metaOr(meta, "min", ?f64, null),
            .max = metaOr(meta, "max", ?f64, null),
            .step = metaOr(meta, "step", ?f64, null),
            .unit = metaOr(meta, "unit", ?[]const u8, null),
            .scale = metaOr(meta, "scale", ?f64, null),
        };
        switch (@typeInfo(F)) {
            .bool => return .bool,
            .int => {
                var n = num;
                n.integer = true;
                return .{ .number = n };
            },
            .float => return .{ .number = num },
            .@"enum" => |e| {
                var values: [e.field_names.len][]const u8 = undefined;
                var labels: [e.field_names.len][]const u8 = undefined;
                for (e.field_names, &values, &labels) |n, *v, *l| {
                    v.* = n;
                    l.* = if (@hasField(@TypeOf(meta), "labels") and @hasField(@TypeOf(meta.labels), n)) @field(meta.labels, n) else n;
                }
                const vs = values;
                const ls = labels;
                return .{ .choice = .{ .values = &vs, .labels = &ls } };
            },
            .array => |arr| {
                if (metaOr(meta, "color", bool, false)) return .{ .color = .{ .alpha = arr.len == 4, .space = if (metaOr(meta, "linear", bool, false)) .linear else .srgb } };
                return .{ .vector = .{ .size = arr.len, .unit = num.unit, .step = num.step } };
            },
            .pointer => |p| {
                if (F == []const u8) return .string;
                // 别的切片（[]const [4]f64 这类）是列表
                if (p.size == .slice and p.attrs.@"const") {
                    const item = typeOf(p.child, .{});
                    return .{ .list = .{ .item = &item } };
                }
                @compileError("属性面板不支持字段类型 " ++ @typeName(F));
            },
            .@"struct" => {
                if (F == std.ArrayList(u8)) return .string;
                if (isArrayList(F)) {
                    const item = typeOf(ItemOf(F), .{});
                    return .{ .list = .{ .item = &item } };
                }
                return .{ .object = describe(F) };
            },
            else => @compileError("属性面板不支持字段类型 " ++ @typeName(F)),
        }
    }
}

/// T 的值 → Value（字符串不复制，引用 v 里的）
pub fn toValue(a: Allocator, v: anytype) Allocator.Error!Value {
    const F = @TypeOf(v);
    switch (@typeInfo(F)) {
        .bool => return .{ .bool = v },
        .int => return .{ .number = @floatFromInt(v) },
        .float => return .{ .number = @floatCast(v) },
        .@"enum" => return .{ .string = @tagName(v) },
        .optional => return if (v) |x| try toValue(a, x) else .null,
        .pointer => |p| {
            if (F == []const u8) return .{ .string = v };
            if (p.size != .slice) @compileError("属性面板不支持字段类型 " ++ @typeName(F));
            const out = try a.alloc(Value, v.len);
            for (v, out) |x, *y| y.* = try toValue(a, x);
            return .{ .list = out };
        },
        .array => {
            const out = try a.alloc(Value, v.len);
            for (v, out) |x, *y| y.* = try toValue(a, x);
            return .{ .list = out };
        },
        .@"struct" => |info| {
            if (F == std.ArrayList(u8)) return .{ .string = v.items };
            if (comptime isArrayList(F)) {
                const out = try a.alloc(Value, v.items.len);
                for (v.items, out) |x, *y| y.* = try toValue(a, x);
                return .{ .list = out };
            }
            const out = try a.alloc(Value.Entry, info.field_names.len);
            inline for (info.field_names, 0..) |name, i| out[i] = .{ .key = name, .value = try toValue(a, @field(v, name)) };
            return .{ .object = out };
        },
        else => @compileError("属性面板不支持字段类型 " ++ @typeName(F)),
    }
}

/// Value 写回 T（ptr 是 *T）：文字和 ArrayList 用 gpa 改长度；`[]const T` 切片换成在 a 里新分配的（同 []const u8 的字符串：
/// 指向修改用的临时内存，适合改完马上用掉的副本）；类型对不上、absent / mixed 的地方不动
pub fn store(gpa: Allocator, a: Allocator, ptr: anytype, v: Value) Allocator.Error!void {
    const F = @typeInfo(@TypeOf(ptr)).pointer.child;
    switch (@typeInfo(F)) {
        .bool => if (v == .bool) {
            ptr.* = v.bool;
        },
        .int => if (v == .number and std.math.isFinite(v.number)) {
            ptr.* = std.math.lossyCast(F, @round(v.number));
        },
        .float => if (v == .number) {
            ptr.* = @floatCast(v.number);
        },
        .@"enum" => if (v == .string) {
            if (std.meta.stringToEnum(F, v.string)) |e| ptr.* = e;
        },
        .optional => |o| switch (v) {
            .null => ptr.* = null,
            .absent, .mixed => {},
            else => {
                if (ptr.* == null) ptr.* = initial(o.child);
                try store(gpa, a, &ptr.*.?, v);
            },
        },
        .array => if (v == .list) {
            for (ptr, 0..) |*x, i| try store(gpa, a, x, v.at(i));
        },
        // 不复制：指向 v 里的字符串（修改常在帧 arena 里），要活得更久的用 std.ArrayList(u8)
        .pointer => |p| if (F == []const u8) {
            if (v == .string) ptr.* = v.string;
        } else if (p.size == .slice) {
            if (v != .list) return;
            const out = try a.alloc(p.child, v.list.len);
            for (out, 0..) |*x, i| {
                x.* = if (i < ptr.len) ptr.*[i] else initial(p.child);
                try store(gpa, a, x, v.list[i]);
            }
            ptr.* = out;
        } else @compileError("属性面板不支持字段类型 " ++ @typeName(F)),
        .@"struct" => |info| {
            if (F == std.ArrayList(u8)) {
                if (v == .string and !std.mem.eql(u8, ptr.items, v.string)) {
                    ptr.clearRetainingCapacity();
                    try ptr.appendSlice(gpa, v.string);
                }
                return;
            }
            if (comptime isArrayList(F)) {
                if (v != .list) return;
                const old = ptr.items.len;
                if (v.list.len < old) ptr.shrinkRetainingCapacity(v.list.len) else try ptr.appendNTimes(gpa, std.mem.zeroes(ItemOf(F)), v.list.len - old);
                for (ptr.items, v.list) |*x, y| try store(gpa, a, x, y);
                return;
            }
            if (v != .object) return;
            inline for (info.field_names) |name| try store(gpa, a, &@field(ptr.*, name), v.get(name));
        },
        else => @compileError("属性面板不支持字段类型 " ++ @typeName(F)),
    }
}

/// 可空字段从 null 设上值时的初值：结构体的字段都有默认值时用它们，否则全 0
fn initial(comptime T: type) T {
    if (@typeInfo(T) == .@"struct") {
        const info = @typeInfo(T).@"struct";
        const all = comptime for (info.field_attrs, info.field_types) |attrs, F| {
            if (attrs.defaultValue(F) == null) break false;
        } else true;
        if (all) return .{};
    }
    return std.mem.zeroes(T);
}

/// 把一次修改写回 *T：转成 Value、套上修改、写回（临时的在 a 里）
pub fn applyTo(gpa: Allocator, a: Allocator, ptr: anytype, edit: Edit) Allocator.Error!void {
    const next = try apply(a, try toValue(a, ptr.*), edit.path, edit.update);
    try store(gpa, a, ptr, next);
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "属性的值：按路径更新不改原值、absent 去掉键、缺的对象和列表补上；相对输入、只换 RGB、删一项、换种类留共有字段；多选合成 mixed" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const light: Value = .{ .object = &.{
        .{ .key = "intensity", .value = .{ .number = 1 } },
        .{ .key = "color", .value = .{ .list = &.{ .{ .number = 1 }, .{ .number = 0.5 }, .{ .number = 0 }, .{ .number = 0.8 } } } },
    } };
    const brighter = try apply(a, light, &.{.{ .key = "intensity" }}, .{ .relative = .{ .op = .{ .op = '+', .operand = 2 } } });
    try testing.expectEqual(@as(f64, 3), brighter.get("intensity").number);
    try testing.expectEqual(@as(f64, 1), light.get("intensity").number);
    const removed = try apply(a, light, &.{.{ .key = "intensity" }}, .{ .set = .absent });
    try testing.expectEqual(Value.absent, removed.get("intensity"));
    const deep = try apply(a, light, &.{ .{ .key = "shadow" }, .{ .key = "bias" } }, .{ .set = .{ .number = 0.1 } });
    try testing.expectEqual(@as(f64, 0.1), deep.get("shadow").get("bias").number);
    const grown = try apply(a, .absent, &.{.{ .index = 2 }}, .{ .set = .{ .bool = true } });
    try testing.expectEqual(@as(usize, 3), grown.list.len);
    try testing.expectEqual(Value.null, grown.list[0]);
    const recolor = try apply(a, light, &.{.{ .key = "color" }}, .{ .rgb = .{ 0, 0, 1 } });
    try testing.expectEqual(@as(f64, 0.8), recolor.get("color").at(3).number);
    try testing.expectEqual(@as(f64, 1), recolor.get("color").at(2).number);
    const fewer = try apply(a, light, &.{.{ .key = "color" }}, .{ .remove_item = 0 });
    try testing.expectEqual(@as(usize, 3), fewer.get("color").list.len);
    const shape: Value = .{ .object = &.{ .{ .key = "kind", .value = .{ .string = "box" } }, .{ .key = "name", .value = .{ .string = "a" } }, .{ .key = "size", .value = .{ .number = 2 } } } };
    const sphere = try apply(a, shape, &.{}, .{ .switch_case = .{ .tag = "kind", .name = "sphere", .keep = &.{"name"}, .fresh = &.{.{ .key = "radius", .value = .{ .number = 0 } }} } });
    try testing.expectEqualStrings("sphere", sphere.get("kind").string);
    try testing.expectEqualStrings("a", sphere.get("name").string);
    try testing.expectEqual(Value.absent, sphere.get("size"));
    const merged = try Value.merge(a, &.{ light, brighter });
    try testing.expectEqual(Value.mixed, merged.get("intensity"));
    try testing.expectEqual(@as(f64, 0.5), merged.get("color").at(1).number);
    try testing.expect(merged.hasMixed() and !light.hasMixed());
    // JSON 来回
    var buf: std.Io.Writer.Allocating = .init(a);
    try writeJson(&buf.writer, light);
    const back = parseJson(a, buf.written()).?;
    try testing.expect(back.eql(light));
    try testing.expect(parseJson(a, "{\"a\": ") == null);
    // 线性颜色↔取色器：0.5 的线性是 sRGB 188
    try testing.expectEqual(@as(u32, 0xbcbcbcff), colorToRgba(.{ .list = &.{ .{ .number = 0.5 }, .{ .number = 0.5 }, .{ .number = 0.5 } } }, .linear));
    try testing.expectApproxEqAbs(@as(f64, 0.50289), rgbaToColor(0xbcbcbcff, .linear)[0], 1e-5);
}

test "属性的描述：从结构体生成（元数据、枚举、颜色、可空、嵌套、文字、列表），值来回并把修改写回结构体" {
    const Mode = enum { point, spot };
    const Shadow = struct { bias: f32 = 0.005, soft: bool = true };
    const Light = struct {
        mode: Mode = .point,
        intensity: f32 = 1,
        samples: u8 = 4,
        color: [3]f32 = .{ 1, 1, 1 },
        shadow: ?Shadow = null,
        name: std.ArrayList(u8) = .empty,
        tags: std.ArrayList(f32) = .empty,
        pub const property = .{ .intensity = .{ .label = "强度", .min = 0, .step = 0.1 }, .color = .{ .color = true, .linear = true }, .mode = .{ .labels = .{ .point = "点光源", .spot = "聚光灯" } } };
    };
    const fields = comptime describe(Light);
    try testing.expectEqual(@as(usize, 7), fields.len);
    try testing.expectEqualStrings("聚光灯", fields[0].type.choice.labels[1]);
    try testing.expectEqualStrings("强度", fields[1].label.?);
    try testing.expectEqual(@as(?f64, 0), fields[1].type.number.min);
    try testing.expect(fields[2].type.number.integer);
    try testing.expectEqual(Type.Space.linear, fields[3].type.color.space);
    try testing.expect(fields[4].nullable and fields[4].type == .object);
    try testing.expect(fields[5].type == .string and fields[6].type == .list);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var light: Light = .{};
    defer light.name.deinit(testing.allocator);
    defer light.tags.deinit(testing.allocator);
    try applyTo(testing.allocator, a, &light, .{ .path = &.{.{ .key = "mode" }}, .update = .{ .set = .{ .string = "spot" } } });
    try applyTo(testing.allocator, a, &light, .{ .path = &.{.{ .key = "samples" }}, .update = .{ .relative = .{ .op = .{ .op = '*', .operand = 2.6 }, .integer = true } } });
    try applyTo(testing.allocator, a, &light, .{ .path = &.{ .{ .key = "shadow" }, .{ .key = "bias" } }, .update = .{ .set = .{ .number = 0.01 } } });
    try applyTo(testing.allocator, a, &light, .{ .path = &.{.{ .key = "name" }}, .update = .{ .set = .{ .string = "主光" } } });
    try applyTo(testing.allocator, a, &light, .{ .path = &.{ .{ .key = "tags" }, .{ .index = 1 } }, .update = .{ .set = .{ .number = 5 } } });
    try testing.expectEqual(Mode.spot, light.mode);
    try testing.expectEqual(@as(u8, 10), light.samples);
    try testing.expectEqual(@as(f32, 0.01), light.shadow.?.bias);
    try testing.expectEqualStrings("主光", light.name.items);
    try testing.expectEqualSlices(f32, &.{ 0, 5 }, light.tags.items);
    try applyTo(testing.allocator, a, &light, .{ .path = &.{.{ .key = "shadow" }}, .update = .{ .set = .null } });
    try testing.expect(light.shadow == null);
}
