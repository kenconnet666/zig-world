//! 数字输入框（WAI-ARIA 的 spinbutton）：外壳同 TextField，右侧带减少 / 增加按钮。对照 vue-tsx-pro input/number/NumberField。
//!
//!   _ = g.numberField("数量", &order.qty, .{ .min = 1, .max = 99 });                 // qty: u32 / f64 / ?i64……
//!   _ = g.numberField("重量", &weight, .{ .min = 0, .step = 0.1, .unit = " kg" });
//!   _ = g.numberField("折扣", &discount, .{ .min = 0, .max = 1, .step = 0.05, .percent = true });   // 存 0.85，显示 85%
//!   _ = g.numberField("年度预算", &yuan, .{ .scale = 10_000, .decimals = 2, .suffix = "万元" });   // 值是元，按万元输入
//!
//! 值是 `*T` 或 `*?T`（整数或浮点）：内部按 f64 算，写回时整数四舍五入；可空时清空写回 null。
//! 输入时是普通文字；失焦或回车时解析、夹到 min–max、对齐到 min + n × step（按步长的小数位取整，没有 0.1 + 0.2 的浮点误差）后写回，
//! 解析不了时恢复原值；没在编辑时按格式显示（千分位、小数位、百分比、单位文字），编辑时是不带千分位和单位的数。
//! 认全角数字和全角句点（中文输入法）；认相对的输入 `+=2`、`-=2`、`*=1.5`、`/=2`（同 Unity、Blender：按当前值算，再夹紧、对齐），
//! 写了 `relative` 时把这次的运算交出去（多选时调用方按各自的值算，同对面 onRelative）。
//! percent / scale 时显示和编辑都按换算后的单位（值 0.85 显示、输入 85；值是元、输入万元），min / max / step 按值本身的单位。
//! 键盘同对面：↑ / ↓ 加减 step，Page Up / Down 加减 big_step（默认 step × 10），Home / End 到 min / max（写了时），Enter 提交。
//! 按钮不在 Tab 顺序里、按下不抢焦点，按住连续加减（先停 0.4 秒，之后每 0.06 秒一步，同 React Aria），到头不可用。
//! stepper_placement = .sides 时减号在左、加号在右、数字居中（购物车的件数）。只读时不显示按钮。
//!
//! 和 vue-tsx-pro 的不同：值是整数或浮点（对面还有 bigint 和 decimal.js 的精确运算）；格式不是 Intl.NumberFormat，
//! 是 decimals / min_decimals / grouping / percent / scale / unit 几个选项；相对输入的运算经 `relative` 交出（对面是 onRelative 回调）。
//! 拖动微调（scrub）期间返回值的 dragging 为真、松手那一帧 committed：属性面板拿它分出 live / commit，撤销只记一步。
//! 未做（记下）：精确小数和大整数、表单提交（name）、按语言切换小数点。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");

pub const Part = enum {
    root,
    icon,
    prefix,
    input,
    suffix,
    clear,
    decrement,
    increment,
    pub const component = "number_field";
};

pub const Variant = text_field.Variant;
pub const Size = text_field.Size;
pub const StepperPlacement = enum { end, sides };
pub const Look = struct { variant: Variant = .surface, size: Size = .inherit, radius: ui.Radius = .md, readonly: bool = false, invalid: bool = false, stepper_placement: StepperPlacement = .end };

pub const Own = struct {
    min: ?f64 = null,
    max: ?f64 = null,
    /// 步长，默认 1；提交时对齐到 min + n × step
    step: ?f64 = null,
    /// Page Up / Page Down 的步长，默认 step × 10
    big_step: ?f64 = null,
    /// 显示时最多几位小数；默认 3（百分比 0）
    decimals: ?u8 = null,
    /// 显示时至少几位小数（金额 2）
    min_decimals: ?u8 = null,
    /// 显示千分位，默认 true
    grouping: ?bool = null,
    /// 值是 0～1 的小数，显示和输入按百分数（显示 85%）
    percent: ?bool = null,
    /// 显示和输入按值 ÷ scale（值是元、按万元输入写 10000）
    scale: ?f64 = null,
    /// 没在编辑时接在数字后的单位文字（“ kg”“°C”，空格自己写）
    unit: ?[]const u8 = null,
    placeholder: ?[]const u8 = null,
    /// 输入区前的固定文字（币种符号）
    prefix: ?[]const u8 = null,
    /// 输入区后的固定文字（单位：“万元”“家”）
    suffix: ?[]const u8 = null,
    icon: ?*const ui.Vector = null,
    /// 显示减少 / 增加按钮，默认 true；只读时不显示
    stepper: ?bool = null,
    stepper_placement: ?StepperPlacement = null,
    /// 有值时显示清空按钮（值是可空类型时）
    clearable: ?bool = null,
    /// 拖动微调（编辑器里的数值，同 Blender / Unity）：没在编辑时按住左右拖改值，只点不拖进入编辑
    scrub: ?bool = null,
    /// 这一帧提交的是相对的输入（`+=2`、`*=1.5`）时把它写在这里：多选时调用方按各自的值套用（同对面 onRelative）
    relative: ?*?Relative = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
    variant: ?Variant = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
};

pub const docs = .{
    .min = "最小值",
    .max = "最大值",
    .step = "步长，默认 1；提交时对齐到 min + n × step",
    .big_step = "Page Up / Page Down 的步长，默认 step × 10",
    .decimals = "显示时最多几位小数；默认 3（百分比 0）",
    .min_decimals = "显示时至少几位小数（金额 2）",
    .grouping = "显示千分位，默认 true",
    .percent = "值是 0～1 的小数，显示和输入按百分数",
    .scale = "显示和输入按值 ÷ scale（值是元、按万元输入写 10000）；min / max / step 仍按值本身的单位",
    .unit = "没在编辑时接在数字后的单位文字（“ kg”“°C”）",
    .placeholder = "空的时候显示的提示",
    .prefix = "输入区前的固定文字（币种符号）",
    .suffix = "输入区后的固定文字（单位）",
    .icon = "前置图标",
    .stepper = "显示减少 / 增加按钮，默认 true；只读时不显示",
    .stepper_placement = "按钮的位置：end 都在结束边（默认），sides 减号在起始边、加号在结束边、数字居中",
    .clearable = "有值时显示清空按钮（值是可空类型时）",
    .scrub = "拖动微调：没在编辑时按住左右拖改值（每 4px 一个 step，Shift 十倍），松手提交；只点不拖进入编辑",
    .relative = "提交的是相对的输入（`+=2`、`-=2`、`*=1.5`、`/=2`）时写在这里（加减的数已换回值的单位）：多选时用 `Relative.apply` 按每个对象自己的值算；没有时不动",

    .disabled = "不可用",
    .readonly = "只读：能聚焦、选中复制，不能改；不显示加减按钮",
    .invalid = "校验未通过",
    .variant = "样式，同 TextField",
    .size = "字号档位",
    .radius = "圆角，默认 md",
};

pub const managed = .{ .input = .{ .a11y = .{ .role, .label, .value_text } } };
/// 清空、减少、增加按钮都是 Button
pub const sub = .{ .clear = button, .decrement = button, .increment = button };
pub const Props = ui.PropsOf(@This());

const tf = text_field.recipe;

/// 框里的小按钮（同清空按钮）：不进 Tab 顺序、按下不抢焦点
const stepper_button = blk: {
    var d = tf.base.clear;
    d.input.tab_stop = .skip;
    d.input.focus_on_press = .off;
    break :blk d;
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = tf.base.root,
        .icon = tf.base.icon,
        .prefix = tf.base.prefix,
        .input = blk: {
            var d = tf.base.input;
            d.a11y.role = .spinbutton;
            break :blk d;
        },
        .suffix = tf.base.suffix,
        .clear = tf.base.clear,
        .decrement = stepper_button,
        .increment = stepper_button,
    },
    .variants = .{
        .variant = .{ .surface = .{}, .soft = .{ .root = tf.variants.variant.soft.root } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .readonly = .{ .true = .{ .root = tf.variants.readonly.true.root } },
        .invalid = .{ .true = .{ .root = tf.variants.invalid.true.root } },
        // 按钮在两边：数字居中
        .stepper_placement = .{ .end = .{}, .sides = .{ .input = .{ .text = .{ .@"align" = .center } } } },
    },
};

/// 相对的输入：运算（+ - * /）和值的单位下的数；按某个当前值算（多选时每个对象各算各的）
pub const Relative = struct {
    op: u8,
    operand: f64,

    pub fn apply(r: Relative, start: f64) f64 {
        return switch (r.op) {
            '+' => start + r.operand,
            '-' => start - r.operand,
            '*' => start * r.operand,
            else => if (r.operand != 0) start / r.operand else start,
        };
    }
};

// ───────────── 数的格式与解析（纯函数） ─────────────

/// 显示格式
pub const Format = struct {
    decimals: ?u8 = null,
    min_decimals: u8 = 0,
    grouping: bool = true,
    percent: bool = false,
    scale: ?f64 = null,
    unit: ?[]const u8 = null,

    /// 值 → 显示 / 输入的单位（百分数、万元）
    pub fn factor(f: Format) f64 {
        return (if (f.percent) @as(f64, 100) else 1) / (f.scale orelse 1);
    }
};

/// 步长有几位小数（0.1 → 1、0.05 → 2、1 → 0）：对齐后按它取整，去掉浮点误差
pub fn decimalsOf(x: f64) u8 {
    var buf: [64]u8 = undefined;
    const s = std.mem.print(&buf, "{d}", .{@abs(x)}) catch return 0;
    const dot = std.mem.findScalar(u8, s, '.') orelse return 0;
    return @intCast(@min(s.len - dot - 1, 12));
}

fn roundTo(x: f64, places: u8) f64 {
    const p = std.math.pow(f64, 10, @floatFromInt(places));
    const scaled = x * p;
    return if (std.math.isFinite(scaled)) @round(scaled) / p else x;
}

/// 夹到 min–max、对齐到 min + n × step（没有 min 时从 0 起），按步长和起点的小数位取整
pub fn snap(v: f64, step: f64, min: ?f64, max: ?f64) f64 {
    const base = min orelse 0;
    var out = v;
    if (step > 0) {
        const aligned = base + @round((v - base) / step) * step;
        out = roundTo(if (std.math.isFinite(aligned)) aligned else v, @max(decimalsOf(step), decimalsOf(base)));
    }
    if (min) |lo| out = @max(out, lo);
    if (max) |hi| out = @min(out, hi);
    return out;
}

/// 显示的文字：换算单位、最多 decimals 位小数（去掉末尾的 0，至少保留 min_decimals 位）、千分位、百分号、单位
pub fn display(a: std.mem.Allocator, v: f64, f: Format) []const u8 {
    const max_d: u8 = @max(f.decimals orelse (if (f.percent) @as(u8, 0) else 3), f.min_decimals);
    const x = roundTo(v * f.factor(), max_d);
    // double 的整数部分最多 309 位，小数位由 u8 限制到 255 位。
    var buf: [568]u8 = undefined;
    var s: []const u8 = std.mem.print(&buf, "{d:.[1]}", .{ @abs(x), max_d }) catch unreachable;
    // 去掉末尾多余的 0
    if (std.mem.findScalar(u8, s, '.')) |dot| {
        var end = s.len;
        while (end > dot + 1 + f.min_decimals and s[end - 1] == '0') end -= 1;
        if (end == dot + 1) end = dot;
        s = s[0..end];
    }
    var out: std.ArrayList(u8) = .empty;
    if (x < 0) out.append(a, '-') catch {};
    const int_end = std.mem.findScalar(u8, s, '.') orelse s.len;
    for (s[0..int_end], 0..) |c, i| {
        if (f.grouping and i > 0 and (int_end - i) % 3 == 0) out.append(a, ',') catch {};
        out.append(a, c) catch {};
    }
    out.appendSlice(a, s[int_end..]) catch {};
    if (f.percent) out.append(a, '%') catch {};
    if (f.unit) |u| out.appendSlice(a, u) catch {};
    return out.items;
}

/// 编辑时的文字：换算单位后的数，不带千分位和单位
pub fn plain(a: std.mem.Allocator, v: f64, f: Format) []const u8 {
    return display(a, v, .{ .decimals = 10, .grouping = false, .percent = false, .scale = 1 / f.factor() });
}

pub const Parsed = union(enum) {
    empty,
    invalid,
    /// 输入的单位里的数
    number: f64,
    /// 相对的输入：+= -= *= /=
    relative: struct { op: u8, operand: f64 },
};

/// 解析输入：全角数字和句点、千分位、空格、百分号、单位文字都认；+= -= *= /= 是相对的
pub fn parse(a: std.mem.Allocator, text: []const u8, f: Format) Parsed {
    var clean: std.ArrayList(u8) = .empty;
    var rest = std.mem.trim(u8, text, " \t");
    if (f.unit) |u| {
        const ut = std.mem.trim(u8, u, " ");
        if (ut.len > 0 and std.mem.endsWith(u8, rest, ut)) rest = rest[0 .. rest.len - ut.len];
    }
    var it = (std.unicode.Utf8View.init(rest) catch return .invalid).iterator();
    while (it.nextCodepoint()) |cp| {
        const c: u21 = switch (cp) {
            0xFF10...0xFF19 => cp - 0xFF10 + '0',
            0xFF0E, 0x3002 => '.',
            0xFF0B => '+',
            0xFF0D, 0x2212 => '-',
            0xFF0A => '*',
            0xFF0F => '/',
            0xFF1D => '=',
            else => cp,
        };
        if (c == ',' or c == ' ' or c == '%' or c == 0xFF0C) continue;
        if (c >= 0x80) return .invalid;
        clean.append(a, @intCast(c)) catch return .invalid;
    }
    const s = clean.items;
    if (s.len == 0) return .empty;
    if (s.len >= 2 and s[1] == '=' and std.mem.findScalar(u8, "+-*/", s[0]) != null) {
        const operand = std.fmt.parseFloat(f64, s[2..]) catch return .invalid;
        if (!std.math.isFinite(operand)) return .invalid;
        return .{ .relative = .{ .op = s[0], .operand = operand } };
    }
    const n = std.fmt.parseFloat(f64, s) catch return .invalid;
    if (!std.math.isFinite(n)) return .invalid;
    return .{ .number = n };
}

// ───────────── 组件 ─────────────

fn Child(comptime P: type) type {
    const C = @typeInfo(P).pointer.child;
    return switch (@typeInfo(C)) {
        .optional => |o| o.child,
        else => C,
    };
}

fn get(value: anytype) ?f64 {
    const T = Child(@TypeOf(value));
    const v: ?T = value.*;
    const x = v orelse return null;
    return switch (@typeInfo(T)) {
        .float => @floatCast(x),
        .int => @floatFromInt(x),
        else => @compileError("numberField 的值要是整数或浮点"),
    };
}

fn put(value: anytype, x: ?f64) void {
    const C = @typeInfo(@TypeOf(value)).pointer.child;
    const T = Child(@TypeOf(value));
    const v = x orelse {
        if (@typeInfo(C) == .optional) value.* = null;
        return;
    };
    if (!std.math.isFinite(v)) return;
    value.* = switch (@typeInfo(T)) {
        .float => @floatCast(std.math.clamp(v, -numberLimit(T, true), numberLimit(T, true))),
        .int => std.math.lossyCast(T, @round(v)),
        else => unreachable,
    };
}

/// UIA 的数字接口是 double。未指定边界时取绑定类型可表示的范围。
fn numberLimit(comptime T: type, comptime upper: bool) f64 {
    return switch (@typeInfo(T)) {
        .int => @floatFromInt(if (upper) std.math.maxInt(T) else std.math.minInt(T)),
        .float => if (upper) @min(std.math.floatMax(T), std.math.floatMax(f64)) else -@min(std.math.floatMax(T), std.math.floatMax(f64)),
        else => unreachable,
    };
}

/// 按住步进按钮：先停这么久，之后每隔这么久走一步（秒，同 React Aria）
const hold_delay = 0.4;
const hold_interval = 0.06;

/// 跨帧：输入区的编辑、编辑中的文字（不在编辑时是显示的文字）、在不在编辑、按钮上一帧的 id、按住时下一步的时刻
const State = struct {
    editor: text_field.Editor = .{},
    draft: std.ArrayList(u8) = .empty,
    editing: bool = false,
    last_bound: ?f64 = null,
    clear: u64 = 0,
    dec: u64 = 0,
    inc: u64 = 0,
    hold_next: f64 = 0,
    /// 拖动微调：按下时的值、已经拖起来了（过了 3px）
    scrub_from: ?f64 = null,
    scrubbing: bool = false,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.draft.deinit(gpa);
    }
};

pub fn numberField(g: *Gui, label: []const u8, value: anytype, o: Props) ui.Response {
    const optional = @typeInfo(@typeInfo(@TypeOf(value)).pointer.child) == .optional;
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);
    var r = el.response();
    const s = g.state(State, r.id ^ 0x2B3E_8000, .{});
    const in = g.input();
    const a = g.core.arena();
    const now = in.time;
    const editable = !disabled and !readonly;
    const fmt: Format = .{ .decimals = m.decimals, .min_decimals = m.min_decimals orelse 0, .grouping = m.grouping orelse true, .percent = m.percent orelse false, .scale = m.scale, .unit = m.unit };
    const step = m.step orelse 1;
    const before = get(value);

    const Ops = struct {
        fn commit(gg: *Gui, st: *State, v: anytype, f: Format, mm: Props, stp: f64, opt: bool) bool {
            const cur = get(v);
            const text = st.draft.items;
            if (cur) |c| if (std.mem.eql(u8, text, plain(gg.core.arena(), c, f))) return true;
            const next = switch (parse(gg.core.arena(), text, f)) {
                .empty => {
                    if (opt) put(v, null);
                    return opt;
                },
                .invalid => return false,
                .number => |n| n / f.factor(),
                .relative => |rel| blk: {
                    // 加减的数是输入的单位（百分数、万元），换回值的单位；乘除是倍数
                    if (rel.op == '/' and rel.operand == 0) return false;
                    const op: Relative = .{ .op = rel.op, .operand = if (rel.op == '+' or rel.op == '-') rel.operand / f.factor() else rel.operand };
                    if (mm.relative) |out| out.* = op;
                    break :blk op.apply(cur orelse mm.min orelse 0);
                },
            };
            if (!std.math.isFinite(next)) return false;
            put(v, snap(next, stp, mm.min, mm.max));
            return true;
        }
        /// 从当前值（编辑中先解析）加减 delta；没有值时从 min（或 0）开始
        fn stepBy(gg: *Gui, st: *State, v: anytype, f: Format, mm: Props, stp: f64, delta: f64) void {
            var cur = get(v);
            if (st.editing) switch (parse(gg.core.arena(), st.draft.items, f)) {
                .number => |n| cur = n / f.factor(),
                .empty => cur = null,
                else => {},
            };
            put(v, snap(if (cur) |c| c + delta else mm.min orelse 0, stp, mm.min, mm.max));
            if (st.editing) if (get(v)) |nv| st.editor.set(gg, &st.draft, plain(gg.core.arena(), nv, f));
        }
    };

    // 刚拿到焦点：文字换成编辑用的（不带千分位和单位）；不在编辑时显示格式化的值
    const focus_now = in.focused == s.editor.input and s.editor.input != 0 and !disabled;
    if (s.editing and before != s.last_bound) s.editor.set(g, &s.draft, if (before) |v| plain(a, v, fmt) else "");
    if (focus_now and !s.editing) {
        s.editing = true;
        s.editor.set(g, &s.draft, if (before) |v| plain(a, v, fmt) else "");
    } else if (!s.editing) {
        s.editor.set(g, &s.draft, if (before) |v| display(a, v, fmt) else "");
    }
    const f = s.editor.update(g, &s.draft, .{ .disabled = disabled, .readonly = readonly, .home_end = m.min == null and m.max == null });
    // 同一帧失焦、回车或 UIA 文字设值最多提交一次，相对输入也只应用一次。
    const commit_text = (f.lost and s.editing) or (f.focused and f.enter) or (s.editor.input != 0 and in.assign.target == s.editor.input);
    if (f.lost) s.editing = false;
    const T = Child(@TypeOf(value));
    const low = @max(m.min orelse numberLimit(T, false), numberLimit(T, false));
    const high = @min(m.max orelse numberLimit(T, true), numberLimit(T, true));
    if (editable and s.editor.input != 0) {
        if (in.range_assign.forNode(s.editor.input, low, high)) |requested| {
            put(value, snap(requested, step, m.min, m.max));
            if (s.editing) s.editor.set(g, &s.draft, plain(a, get(value).?, fmt));
            r.committed = true;
        } else if (commit_text) {
            r.committed = Ops.commit(g, s, value, fmt, m, step, optional);
            if (s.editing) s.editor.set(g, &s.draft, if (get(value)) |v| plain(a, v, fmt) else "");
        }
    }
    // 键盘：↑↓ 加减 step、Page Up / Down 加减 big_step、Home / End 到 min / max
    if (f.focused and editable) {
        const big = m.big_step orelse (step * 10);
        if (in.arrow[1] != 0) Ops.stepBy(g, s, value, fmt, m, step, -@as(f64, @floatFromInt(in.arrow[1])) * step);
        if (in.page != 0) Ops.stepBy(g, s, value, fmt, m, step, -@as(f64, @floatFromInt(in.page)) * big);
        for (in.edits) |p| switch (p.key) {
            .home => if (m.min) |lo| {
                put(value, lo);
                s.editor.set(g, &s.draft, plain(a, lo, fmt));
            },
            .end => if (m.max) |hi| {
                put(value, hi);
                s.editor.set(g, &s.draft, plain(a, hi, fmt));
            },
            else => {},
        };
    }
    // 按住步进按钮：按下走一步，停 0.4 秒后每 0.06 秒一步
    if (editable) for ([_]struct { u64, f64 }{ .{ s.dec, -step }, .{ s.inc, step } }) |b| {
        if (b[0] == 0 or in.pressed != b[0]) continue;
        if (in.press_started) {
            Ops.stepBy(g, s, value, fmt, m, step, b[1]);
            s.hold_next = now + hold_delay;
        } else if (now >= s.hold_next) {
            Ops.stepBy(g, s, value, fmt, m, step, b[1]);
            s.hold_next = now + hold_interval;
        }
        g.core.wakeAt(s.hold_next);
    };
    if (optional and editable and in.clicked == s.clear and s.clear != 0) {
        put(value, null);
        s.editor.set(g, &s.draft, "");
        if (s.editor.input != 0) g.core.requestFocus(s.editor.input);
    }
    if (r.clicked and !f.focused and s.editor.input != 0) g.core.requestFocus(s.editor.input);
    // 拖动微调（自己定的，对面没有；同 Blender / Unity 的数值框）：没在编辑时按住输入区，左右移过 3px 就是拖，
    // 每 4px 一个 step（Shift 十倍），松手提交；只点不拖就进入编辑
    const scrub = (m.scrub orelse false) and editable and !s.editing;
    if (scrub and s.editor.input != 0) {
        const scale = g.core.media.scale;
        if (in.pressed == s.editor.input) {
            if (in.press_started) {
                s.scrub_from = get(value) orelse m.min orelse 0;
                s.scrubbing = false;
            }
            const dx = (in.pointer[0] - in.press_point[0]) / scale;
            if (@abs(dx) > 3) s.scrubbing = true;
            if (s.scrubbing) if (s.scrub_from) |v0| {
                const k = @round(dx / 4) * (if (in.shift) step * 10 else step);
                put(value, snap(v0 + k, step, m.min, m.max));
                r.dragging = true;
            };
        } else if (s.scrub_from != null) {
            if (s.scrubbing) r.committed = true else g.core.requestFocus(s.editor.input);
            s.scrub_from = null;
            s.scrubbing = false;
        }
    }
    // 不在编辑时文字跟着值（按钮、清空改了值）
    const cur = get(value);
    if (!s.editing) s.editor.set(g, &s.draft, if (cur) |v| display(a, v, fmt) else "");

    // ─── 节点 ───
    const stepping = (m.stepper orelse true) and !readonly;
    const sides = (m.stepper_placement orelse .end) == .sides;
    const at_low = cur != null and m.min != null and cur.? <= m.min.?;
    const at_high = cur != null and m.max != null and cur.? >= m.max.?;
    const L = kit.lucide;
    s.dec = 0;
    s.inc = 0;
    if (stepping and sides) {
        _ = g.core.key(0xDEC);
        s.dec = button.iconButton(g, g.t(.number_decrement), &L.minus, el.sub(.decrement, .{ .size = .sm, .radius = .full, .disabled = !editable or at_low })).id;
    }
    if (m.icon) |v| el.vectorLeaf(.icon, v, null);
    if (m.prefix) |p| el.leaf(.prefix, p);
    // 拖动微调且没在编辑：左右调整的光标，按下不立刻聚焦（松手时没拖才进入编辑）
    const scrub_look: ui.KitDiv = if (scrub) .{ .input = .{ .cursor = .resize_x, .focus_on_press = .off } } else .{};
    s.editor.leaf(g, el, .input, s.draft.items, .{ .placeholder = m.placeholder orelse "", .label = label, .invalid = m.invalid, .value_text = if (cur) |v| display(a, v, fmt) else "", .extra = scrub_look });
    ui.a11y.setRange(&g.core, s.editor.input, .{ .value = cur, .min = low, .max = high, .small = @max(0, step), .large = @max(0, m.big_step orelse (step * 10)), .readonly = !editable });
    if (m.suffix) |sx| el.leaf(.suffix, sx);
    s.clear = 0;
    if (optional and (m.clearable orelse false) and editable and (cur != null or s.draft.items.len > 0)) {
        _ = g.core.key(0xC1EA);
        s.clear = g.clearButton(el.sub(.clear, .{ .size = .sm, .radius = .full })).id;
    }
    if (stepping) {
        if (!sides) {
            _ = g.core.key(0xDEC);
            s.dec = button.iconButton(g, g.t(.number_decrement), &L.minus, el.sub(.decrement, .{ .size = .sm, .radius = .full, .disabled = !editable or at_low })).id;
        }
        _ = g.core.key(0x1AC);
        s.inc = button.iconButton(g, g.t(.number_increment), &L.plus, el.sub(.increment, .{ .size = .sm, .radius = .full, .disabled = !editable or at_high })).id;
    }
    el.reflectChildren();
    const after = get(value);
    s.last_bound = after;
    if ((before == null) != (after == null) or (before != null and before.? != after.?)) r.changed = true;
    return r;
}

// ───────────── 测试 ─────────────

test "数字框 scrub：没在编辑时按住左右拖改值（每 4px 一步、夹在范围里），松手 committed 不聚焦；只点不拖进入编辑" {
    const D = struct {
        value: f64 = 10,
        committed: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            if (g.numberField("宽度", &d.value, .{ .scrub = true, .min = 0, .max = 30 }).committed) d.committed += 1;
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 200 });
    try h.frame();
    try h.frame();
    const input = try h.get(.{ .component = "number_field", .part = "input" });
    try t.expectEqual(ui.Cursor.resize_x, input.node.props.input.cursor);
    h.pointer.x = input.box.x + input.box.w / 2;
    h.pointer.y = input.box.y + input.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += 20;
    try h.frame();
    try t.expectEqual(@as(f64, 15), d.value);
    // 拖过头：夹在 max
    h.pointer.x += 200;
    try h.frame();
    try t.expectEqual(@as(f64, 30), d.value);
    h.pointer.down = false;
    try h.frame();
    try t.expectEqual(@as(u32, 1), d.committed);
    try t.expect(h.input.focused != input.id());
    // 只点不拖：进入编辑
    try h.click(.{ .component = "number_field", .part = "input" });
    try h.frame();
    try t.expectEqual(input.id(), h.input.focused);
}

test "数字的格式与解析：千分位、小数位、百分比、缩放、单位；全角、相对输入；对齐步长没有浮点误差" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = std.testing;
    try t.expectEqualStrings("12,345.6", display(a, 12345.6, .{}));
    try t.expectEqualStrings("-4°C", display(a, -4, .{ .unit = "°C" }));
    try t.expectEqualStrings("85%", display(a, 0.85, .{ .percent = true }));
    try t.expectEqualStrings("15.54", display(a, 155353.2, .{ .scale = 10000, .decimals = 2 }));
    try t.expectEqualStrings("12.50", display(a, 12.5, .{ .min_decimals = 2 }));
    try t.expectEqualStrings("85", plain(a, 0.85, .{ .percent = true }));
    try t.expectEqualStrings("15.53532", plain(a, 155353.2, .{ .scale = 10000 }));
    try t.expectEqual(Parsed{ .number = 1234.5 }, parse(a, "１，２３４．５", .{}));
    try t.expectEqual(Parsed{ .number = 1.5 }, parse(a, "1.5 kg", .{ .unit = " kg" }));
    try t.expectEqual(Parsed.empty, parse(a, "  ", .{}));
    try t.expectEqual(Parsed.invalid, parse(a, "abc", .{}));
    try t.expectEqual(@as(u8, '*'), parse(a, "*=1.1", .{}).relative.op);
    // 0.1 + 0.2：对齐到 0.1 的步长后就是 0.3
    try t.expectEqual(@as(f64, 0.3), snap(0.1 + 0.2, 0.1, 0, null));
    try t.expectEqual(@as(f64, 99), snap(120, 1, 1, 99));
    const largest = std.math.floatMax(f64);
    try t.expectEqual(largest, snap(largest, 0.01, null, null));
    const large_text = display(a, largest, .{ .grouping = false });
    try t.expect(large_text.len >= 309 and large_text[0] == '1');
    var big: u64 = 0;
    put(&big, @as(f64, @floatFromInt(std.math.maxInt(u64))));
    try t.expectEqual(std.math.maxInt(u64), big);
    put(&big, std.math.nan(f64));
    try t.expectEqual(std.math.maxInt(u64), big);
    try t.expectEqual(@as(f64, 1.5), snap(1.46, 0.5, null, null));
}

test "读屏设值：数字按绑定单位，文字按显示单位，相对输入与失焦同时到达只提交一次" {
    const Demo = struct {
        value: ?f64 = null,
        committed: bool = false,
        relative: ?Relative = null,
        fn build(g: *Gui, d: *@This()) void {
            d.committed = g.numberField("折扣", &d.value, .{ .min = 0, .max = 1, .percent = true, .step = 0.05, .relative = &d.relative }).committed;
            _ = g.button("下一项", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    const id = (try h.get(.{ .role = .spinbutton })).id();
    const next = (try h.get(.{ .role = .button, .text = "下一项" })).id();
    try h.frameWith(.{ .range_assign = .{ .target = id, .value = 0.73 } });
    try std.testing.expectEqual(@as(?f64, 0.75), d.value);
    try std.testing.expect(d.committed and h.interaction.focused == 0);
    try h.frameWith(.{ .focus = id });
    try h.frameWith(.{ .focus = next, .assign = .{ .target = id, .text = "-=10%" } });
    try std.testing.expectEqual(@as(?f64, 0.65), d.value);
    try std.testing.expect(d.committed);
    // 相对输入交出运算：百分数换回值的单位（0.1）
    try std.testing.expectEqual(@as(u8, '-'), d.relative.?.op);
    try std.testing.expectApproxEqAbs(@as(f64, 0.1), d.relative.?.operand, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.4), d.relative.?.apply(0.5), 1e-9);
    try h.frameWith(.{ .assign = .{ .target = id, .text = "无效" } });
    try std.testing.expect(!d.committed);
    try h.frameWith(.{ .range_assign = .{ .target = id, .value = 1.5 } });
    try std.testing.expectEqual(@as(?f64, 0.65), d.value);
    try std.testing.expect(!d.committed);
}

test "数字框：↑↓ 加减、Page 加减 10、Home / End 到两端；输入后回车夹紧对齐；相对输入；按住 + 连续加；不在编辑时显示格式" {
    const D = struct {
        qty: u32 = 2,
        price: ?f64 = 1200,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            _ = g.numberField("数量", &d.qty, .{ .min = 1, .max = 99 });
            _ = g.numberField("单价", &d.price, .{ .min = 0, .step = 0.01, .clearable = true });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 300 });
    const t = std.testing;
    try h.frame();
    const price = try h.get(.{ .component = "number_field", .part = "input", .nth = 1 });
    try t.expectEqualStrings("1,200", price.node.text);
    try t.expectEqual(ui.Role.spinbutton, price.node.props.a11y.role);
    try h.press(.tab);
    try h.press(.up);
    try t.expectEqual(@as(u32, 3), d.qty);
    try h.press(.page_up);
    try t.expectEqual(@as(u32, 13), d.qty);
    try h.press(.end);
    try t.expectEqual(@as(u32, 99), d.qty);
    try h.press(.home);
    try t.expectEqual(@as(u32, 1), d.qty);
    // 键盘进来是全选：打字替换，回车夹到 99
    try h.press(.tab);
    try h.press(.shift_tab);
    try h.frame();
    try h.typeText("120");
    try h.press(.enter);
    try t.expectEqual(@as(u32, 99), d.qty);
    // 相对输入：全选后输入 -=9
    try h.press(.select_all);
    try h.typeText("-=9");
    try h.press(.enter);
    try t.expectEqual(@as(u32, 90), d.qty);
    // 按住 +：按下一步、停 0.4 秒后每 0.06 秒一步
    try h.pressAt(.{ .component = "button", .text = "增加" });
    try t.expectEqual(@as(u32, 91), d.qty);
    try h.advance(0.41);
    try t.expectEqual(@as(u32, 92), d.qty);
    try h.advance(0.061);
    try t.expectEqual(@as(u32, 93), d.qty);
    try h.release();
    try h.advance(0.5);
    try t.expectEqual(@as(u32, 93), d.qty);
    // 清空：可空的值写回 null
    try h.click(.{ .component = "button", .text = "清空" });
    try t.expect(d.price == null);
}
