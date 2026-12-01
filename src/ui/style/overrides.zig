//! 主题文件里的 token 覆盖：在一套基础取值（`light_palette`、`Metrics{}`）上改其中几个，没写的沿用基础主题
//! （同 vue-tsx-pro 的 `defineTheme(base, { colors: { accent: '#e5484d' } })`）。
//!
//! jsonc 里的写法（键名同 token 档位名；单位：字号、边框、焦点环是逻辑像素，间距、圆角、控件尺寸是 em）：
//! ```jsonc
//! "tokens": {
//!   "colors": { "accent": "#e5484d", "accent_hover": "#dc3e42" },
//!   "font_size": { "md": 15 },
//!   "radius": { "md": 0.5 },
//!   "shadows": { "md": [{ "y": 8, "blur": 24, "color": "#0000001a" }] }
//! }
//! ```
//! 类型由档位枚举编译期生成：加了档位，主题文件和它的 JSON Schema 自动多出这个键。
const std = @import("std");
const core = @import("core");
const typed = core.typed;
const jsonc = core.jsonc;
const t = @import("tokens.zig");
const values = @import("values.zig");

/// 颜色写成 `"#rrggbb"` 或 `"#rrggbbaa"`
pub const Hex = enum(u32) {
    _,

    pub const description = "sRGB 颜色：\"#rrggbb\" 或带透明度的 \"#rrggbbaa\"";

    pub fn rgba(h: Hex) values.Rgba {
        return @intFromEnum(h);
    }

    pub fn parse(s: []const u8) ?Hex {
        if (s.len < 1 or s[0] != '#') return null;
        const digits = s[1..];
        const v = std.fmt.parseInt(u32, digits, 16) catch return null;
        return switch (digits.len) {
            6 => @enumFromInt((v << 8) | 0xFF),
            8 => @enumFromInt(v),
            else => null,
        };
    }

    pub fn jsoncDecode(d: *typed.Decoder, v: jsonc.Value) typed.DecodeError!Hex {
        if (v.data == .string) if (parse(v.data.string)) |h| return h;
        return d.fail(v, "expected a color \"#rrggbb\" or \"#rrggbbaa\"", .{});
    }

    pub fn jsoncEncode(h: Hex, e: *typed.Encoder) typed.Encoder.Error!void {
        const v = @intFromEnum(h);
        if (v & 0xFF == 0xFF) try e.s.print("\"#{x:0>6}\"", .{v >> 8}) else try e.s.print("\"#{x:0>8}\"", .{v});
    }

    pub fn jsoncSchema(sw: *typed.SchemaWriter) typed.SchemaWriter.Error!void {
        try sw.s.objectField("type");
        try sw.s.write("string");
        try sw.s.objectField("pattern");
        try sw.s.write("^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$");
    }
};

/// 一层阴影（同 CSS box-shadow 的一项，逻辑像素）
pub const Shadow = struct {
    x: f32 = 0,
    y: f32 = 0,
    blur: f32 = 0,
    spread: f32 = 0,
    color: Hex,
};

/// 档位枚举每个成员（除了 0 号的 unset）一个可空字段：只写要改的档位
fn Partial(comptime E: type, comptime V: type) type {
    const names = @typeInfo(E).@"enum".field_names[1..];
    var types: [names.len]type = undefined;
    var attrs: [names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (0..names.len) |i| {
        types[i] = ?V;
        attrs[i] = .{ .default_value_ptr = @ptrCast(&@as(?V, null)) };
    }
    return @Struct(.auto, null, names, &types, &attrs);
}

pub const TokenOverrides = struct {
    colors: Partial(t.Color, Hex) = .{},
    font_size: Partial(t.TextSize, f32) = .{},
    space: Partial(t.Space, f32) = .{},
    border: Partial(t.Space, f32) = .{},
    radius: Partial(t.Radius, f32) = .{},
    size: Partial(t.Size, f32) = .{},
    /// 页面级尺寸（rem）
    size_rem: Partial(t.Size, f32) = .{},
    control: Partial(t.TextSize, f32) = .{},
    min_target: ?f32 = null,
    opacity: Partial(t.Opacity, f32) = .{},
    shadows: Partial(t.Elevation, []const Shadow) = .{},
    focus_ring_width: ?f32 = null,
    focus_ring_offset: ?f32 = null,

    pub const description = "在基础主题的 token 取值上改其中几个；没写的沿用基础主题";
    pub const docs = .{
        .colors = "颜色",
        .font_size = "字号（逻辑像素）",
        .space = "间距（em，随字号缩放）",
        .border = "边框宽度（逻辑像素；边框的宽度档位借用间距的档位名）",
        .radius = "圆角（em）",
        .size = "控件尺寸（em；control 不在这里改，见 control）",
        .control = "各字号档的控件高度：字号的几倍（再取整到 4 像素）",
        .min_target = "可点击区域的最小尺寸（逻辑像素），控件高度不小于它",
        .opacity = "不透明度（0～1）",
        .shadows = "阴影：每档一组阴影层",
        .focus_ring_width = "焦点环宽（逻辑像素）",
        .focus_ring_offset = "焦点环离边框的距离（逻辑像素）",
    };

    /// 把覆盖写进一套取值。阴影层要换算颜色，分配在 `arena`（和主题文件同生命周期）
    pub fn apply(o: *const TokenOverrides, arena: std.mem.Allocator, palette: *values.Palette, metrics: *values.Metrics) error{OutOfMemory}!void {
        applyTable(t.Color, Hex, &o.colors, palette, Hex.rgba);
        applyTable(t.TextSize, f32, &o.font_size, &metrics.font_size, same);
        applyTable(t.Space, f32, &o.space, &metrics.space_em, same);
        applyTable(t.Space, f32, &o.border, &metrics.border_px, same);
        applyTable(t.Radius, f32, &o.radius, &metrics.radius_em, same);
        applyTable(t.Size, f32, &o.size, &metrics.size_em, same);
        applyTable(t.Size, f32, &o.size_rem, &metrics.size_rem, same);
        applyTable(t.TextSize, f32, &o.control, &metrics.control_em, same);
        if (o.min_target) |v| metrics.min_target = v;
        applyTable(t.Opacity, f32, &o.opacity, &metrics.opacity, same);
        inline for (@typeInfo(t.Elevation).@"enum".field_names[1..]) |name| if (@field(o.shadows, name)) |layers| {
            const out = try arena.alloc(values.ShadowLayer, layers.len);
            for (layers, out) |s, *l| l.* = .{ .x = s.x, .y = s.y, .blur = s.blur, .spread = s.spread, .rgba = s.color.rgba() };
            metrics.shadows.set(@field(t.Elevation, name), out);
        };
        if (o.focus_ring_width) |w| metrics.focus_ring_width = w;
        if (o.focus_ring_offset) |w| metrics.focus_ring_offset = w;
    }

    fn same(v: f32) f32 {
        return v;
    }

    fn applyTable(comptime E: type, comptime V: type, partial: *const Partial(E, V), table: anytype, comptime convert: anytype) void {
        inline for (@typeInfo(E).@"enum".field_names[1..]) |name| if (@field(partial.*, name)) |v| table.set(@field(E, name), convert(v));
    }
};

test "token 覆盖：只改写了的档位，阴影换算颜色；不认识的档位报错并指出路径" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: jsonc.Diagnostic = .{};
    const o = try typed.parseAs(TokenOverrides, a,
        \\{ // 注释
        \\  "colors": { "accent": "#e5484d", "border": "#00000020" },
        \\  "font_size": { "md": 15 },
        \\  "shadows": { "md": [{ "y": 8, "blur": 24, "color": "#0000001a" }] },
        \\  "focus_ring_width": 3,
        \\}
    , &diag);
    var palette = values.light_palette;
    var metrics: values.Metrics = .{};
    try o.apply(a, &palette, &metrics);
    try std.testing.expectEqual(@as(values.Rgba, 0xe5484dff), palette.get(.accent));
    try std.testing.expectEqual(@as(values.Rgba, 0x00000020), palette.get(.border));
    try std.testing.expectEqual(values.light_palette.get(.accent_hover), palette.get(.accent_hover));
    try std.testing.expectEqual(@as(f32, 15), metrics.font_size.get(.md));
    try std.testing.expectEqual(@as(f32, 13), metrics.font_size.get(.sm));
    try std.testing.expectEqual(@as(f32, 24), metrics.shadows.get(.md)[0].blur);
    try std.testing.expectEqual(@as(values.Rgba, 0x0000001a), metrics.shadows.get(.md)[0].rgba);
    try std.testing.expectEqual(@as(f32, 3), metrics.focus_ring_width);

    try std.testing.expectError(error.InvalidValue, typed.parseAs(TokenOverrides, a, "{ \"colors\": { \"acent\": \"#fff\" } }", &diag));
    try std.testing.expect(std.mem.indexOf(u8, diag.message(), "colors") != null);
    try std.testing.expectError(error.InvalidValue, typed.parseAs(TokenOverrides, a, "{ \"colors\": { \"accent\": \"red\" } }", &diag));
}
