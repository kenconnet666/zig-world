//! 样式值。`Sx` 是 128 位的紧凑结构：低 64 位放 16 个 4 位档位，高 64 位放 8 个 8 位颜色；
//! 每个取值的 0 都是 `unset`（不改）。叠加（`then`）用 SWAR 位运算一次处理整个 64 位字，不逐字段判断。
//! `Style` 再按交互状态分五份（常态、悬停、按下、焦点、禁用），每份一个 `Sx`。
const std = @import("std");

// ───────────── 档位：4 位，0 = unset ─────────────
pub const Space = enum(u4) { unset, none, xxs, xs, sm, md, lg, xl, xxl };
pub const Size = enum(u4) { unset, auto, fill, xs, sm, control, lg, xl };
pub const Radius = enum(u4) { unset, none, sm, md, lg, full };
pub const Direction = enum(u4) { unset, row, column };
pub const Align = enum(u4) { unset, start, center, end, stretch, between };
pub const TextSize = enum(u4) { unset, xs, sm, md, lg, xl, xxl };
pub const Weight = enum(u4) { unset, regular, medium, semibold, bold };
pub const Switch = enum(u4) { unset, off, on };
pub const Elevation = enum(u4) { unset, none, sm, md, lg };

// ───────────── 颜色 token：8 位，0 = unset ─────────────
pub const Color = enum(u8) {
    unset,
    transparent,
    background,
    surface,
    surface_alt,
    fill,
    fill_hover,
    border,
    text,
    text_muted,
    inverse_surface,
    inverse_surface_hover,
    inverse_text,
    // 每个色调一组（与 vue-tsx-pro 的 token 同名）：实底、悬停、对比字色、浅底、浅底悬停、文字、描边。
    // 中性色的实底在主题里映射到反色表面（vue-tsx-pro 里是单独手写的组合）
    neutral, neutral_hover, neutral_contrast, neutral_soft, neutral_soft_hover, neutral_text, neutral_border,
    accent, accent_hover, accent_contrast, accent_soft, accent_soft_hover, accent_text, accent_border,
    info, info_hover, info_contrast, info_soft, info_soft_hover, info_text, info_border,
    success, success_hover, success_contrast, success_soft, success_soft_hover, success_text, success_border,
    warning, warning_hover, warning_contrast, warning_soft, warning_soft_hover, warning_text, warning_border,
    danger, danger_hover, danger_contrast, danger_soft, danger_soft_hover, danger_text, danger_border,
    _,
};

pub const Sx = packed struct(u128) {
    // 低 64 位：16 个 4 位档位
    direction: Direction = .unset,
    gap: Space = .unset,
    padding_x: Space = .unset,
    padding_y: Space = .unset,
    width: Size = .unset,
    height: Size = .unset,
    align_items: Align = .unset,
    justify: Align = .unset,
    align_self: Align = .unset,
    radius: Radius = .unset,
    text_size: TextSize = .unset,
    weight: Weight = .unset,
    border_width: Space = .unset,
    elevation: Elevation = .unset,
    hidden: Switch = .unset,
    /// 透明但保留占位（加载中隐藏按钮内容、读屏仍读得到）
    transparent: Switch = .unset,
    // 高 64 位：8 个 8 位颜色
    background: Color = .unset,
    foreground: Color = .unset,
    border: Color = .unset,
    ring: Color = .unset,
    icon: Color = .unset,
    placeholder: Color = .unset,
    selection: Color = .unset,
    shadow: Color = .unset,

    /// 按字段叠加：other 里不是 unset 的字段覆盖 self。整字位运算，没有分支
    pub fn then(self: Sx, other: Sx) Sx {
        const a: u128 = @bitCast(self);
        const b: u128 = @bitCast(other);
        const lo = mergeLanes(4, @truncate(a), @truncate(b));
        const hi = mergeLanes(8, @truncate(a >> 64), @truncate(b >> 64));
        return @bitCast(@as(u128, hi) << 64 | lo);
    }

    /// 逐字段的朴素写法：只给测试和基准对照用
    pub fn thenNaive(self: Sx, other: Sx) Sx {
        var out = self;
        inline for (@typeInfo(Sx).@"struct".field_names) |name| {
            const v = @field(other, name);
            if (@intFromEnum(v) != 0) @field(out, name) = v;
        }
        return out;
    }

    pub fn isEmpty(self: Sx) bool {
        return @as(u128, @bitCast(self)) == 0;
    }
};

/// 每条 `bits` 位宽的通道：b 里非 0 的通道取 b，否则取 a
fn mergeLanes(comptime bits: comptime_int, a: u64, b: u64) u64 {
    const lane_low: u64 = comptime blk: {
        var m: u64 = 0;
        var i = 0;
        while (i < 64) : (i += bits) m |= @as(u64, 1) << i;
        break :blk m;
    };
    // 把每条通道的位或到通道最低位（右移会把高一条通道的位带进本通道的高位，但最后只取最低位，不受影响）
    var y = b;
    comptime var s = 1;
    inline while (s < bits) : (s *= 2) y |= y >> s;
    // 通道最低位乘以全 1 的通道值：每条通道只有一个位，乘法不会进位到相邻通道
    const present = (y & lane_low) * ((1 << bits) - 1);
    return (a & ~present) | (b & present);
}

pub const Flags = packed struct(u8) {
    hovered: bool = false,
    pressed: bool = false,
    focus_visible: bool = false,
    disabled: bool = false,
    _pad: u4 = 0,
};

/// 一个部件按状态分的样式（80 字节）
pub const Style = struct {
    base: Sx = .{},
    hover: Sx = .{},
    pressed: Sx = .{},
    focus: Sx = .{},
    disabled: Sx = .{},

    pub fn then(a: Style, b: Style) Style {
        return .{
            .base = a.base.then(b.base),
            .hover = a.hover.then(b.hover),
            .pressed = a.pressed.then(b.pressed),
            .focus = a.focus.then(b.focus),
            .disabled = a.disabled.then(b.disabled),
        };
    }

    /// 绘制时按状态求出最终的值；悬停、按下只影响绘制，不触发重建
    pub fn resolve(s: Style, f: Flags) Sx {
        var out = s.base;
        if (f.disabled) return out.then(s.disabled);
        if (f.hovered) out = out.then(s.hover);
        if (f.pressed) out = out.then(s.pressed);
        if (f.focus_visible) out = out.then(s.focus);
        return out;
    }
};

/// 调用方写的部件覆盖：每个部件一个 `Style` 字段，`.parts = .{ .icon = .{ .base = .{ .height = .lg } } }`
pub fn PartStyles(comptime P: type) type {
    return std.enums.EnumFieldStruct(P, Style, .{});
}

/// 运行时按部件下标取的形式
pub fn PartArray(comptime P: type) type {
    return std.enums.EnumArray(P, Style);
}

pub fn toArray(comptime P: type, parts: PartStyles(P)) PartArray(P) {
    var out: PartArray(P) = .initFill(.{});
    inline for (@typeInfo(P).@"enum".field_names) |name| out.set(@field(P, name), @field(parts, name));
    return out;
}

pub fn applyParts(comptime P: type, out: *PartArray(P), parts: PartStyles(P)) void {
    inline for (@typeInfo(P).@"enum".field_names) |name| {
        const p = @field(P, name);
        out.set(p, out.get(p).then(@field(parts, name)));
    }
}

/// 每个字段取合法的随机档位（枚举不能装越界的值）
pub fn randomSx(r: std.Random, sparse: bool) Sx {
    var s: Sx = .{};
    inline for (@typeInfo(Sx).@"struct".field_names, @typeInfo(Sx).@"struct".field_types) |name, T| {
        const n = @typeInfo(T).@"enum".field_names.len;
        if (!(sparse and r.boolean())) @field(s, name) = @enumFromInt(r.uintLessThan(u8, n));
    }
    return s;
}

test "SWAR 叠加与逐字段叠加结果一致" {
    var prng = std.Random.DefaultPrng.init(42);
    const r = prng.random();
    for (0..100_000) |_| {
        const a = randomSx(r, false);
        const b = randomSx(r, true); // 一半字段是 unset，模拟稀疏覆盖
        try std.testing.expectEqual(@as(u128, @bitCast(a.thenNaive(b))), @as(u128, @bitCast(a.then(b))));
    }
}
