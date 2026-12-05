//! token 的取值：档位换成像素、颜色换成 RGBA。取自 vue-tsx-pro 的亮色主题（packages/ui/src/config/theme/tokens.ts、light.ts）。
//!
//! 和 vue-tsx-pro 一样，间距、控件尺寸、圆角用 em：随节点的字号（从祖先继承的 text.size）等比缩放；
//! 边框宽度、字号是像素（逻辑像素，乘 `scale` 得物理像素）。主题可以整份替换这些表。
const std = @import("std");
const t = @import("tokens.zig");

/// sRGB 的 RGBA（0xRRGGBBAA）
pub const Rgba = u32;

fn rgb(comptime hex: u24) Rgba {
    return (@as(u32, hex) << 8) | 0xFF;
}

/// 两个不透明颜色按比例混合（在 sRGB 里混；vue-tsx-pro 用 oklab 的 color-mix，这里只用于少数悬停色，差别很小）
fn mix(comptime a: u24, comptime b: u24, comptime wa: f32) Rgba {
    var out: u32 = 0xFF;
    inline for (.{ 16, 8, 0 }) |sh| {
        const ca: f32 = @floatFromInt((a >> sh) & 0xFF);
        const cb: f32 = @floatFromInt((b >> sh) & 0xFF);
        out |= @as(u32, @intFromFloat(@round(ca * wa + cb * (1 - wa)))) << (sh + 8);
    }
    return out;
}

pub const Palette = std.enums.EnumArray(t.Color, Rgba);

/// 亮色主题的颜色（vue-tsx-pro light.ts）。中性色调没有自己的一组：实底用反色表面、浅底用填充、文字和描边用正文和普通边框（同 vue-tsx-pro 的 tone-styles）
pub const light_palette: Palette = .init(.{
    .unset = 0,
    .transparent = 0,
    // 绘制时换成节点的文字色，这里的值不用
    .current = 0,
    .background = rgb(0xf9f9fb),
    .surface = rgb(0xffffff),
    .surface_alt = rgb(0xf4f4f7),
    .surface_raised = rgb(0xffffff),
    .surface_translucent = 0xf9f9fbcc,
    .surface_veil = 0xffffffb3,
    .fill = rgb(0xf0f0f3),
    .fill_hover = rgb(0xe8e8ec),
    .border = rgb(0xcdced6),
    .border_muted = rgb(0xd9d9e0),
    .border_strong = rgb(0xb9bbc6),
    // vue-tsx-pro：color-mix(in oklab, borderStrong 85%, text)（开关轨道的悬停）
    .border_strong_hover = mix(0xb9bbc6, 0x1c2024, 0.85),
    .backdrop = 0x0000_0066,
    .selection = rgb(0xd2deff),
    .highlight = rgb(0xffee9c),
    .skeleton = 0x1c20_2417,
    .swatch_ring = 0x1c20_2424,
    .text = rgb(0x1c2024),
    .text_muted = rgb(0x60646c),
    .inverse_surface = rgb(0x1c2024),
    .inverse_text = rgb(0xfcfcfd),
    .neutral = rgb(0x1c2024),
    // vue-tsx-pro：color-mix(in oklab, inverseSurface 85%, background)
    .neutral_hover = mix(0x1c2024, 0xf9f9fb, 0.85),
    .neutral_contrast = rgb(0xfcfcfd),
    .neutral_soft = rgb(0xf0f0f3),
    .neutral_soft_hover = rgb(0xe8e8ec),
    .neutral_text = rgb(0x1c2024),
    .neutral_border = rgb(0xcdced6),
    .accent = rgb(0x3e63dd),
    .accent_hover = rgb(0x3358d4),
    .accent_contrast = rgb(0xffffff),
    .accent_soft = rgb(0xedf2fe),
    .accent_soft_hover = rgb(0xe1e9ff),
    .accent_text = rgb(0x3a5bc7),
    .accent_border = rgb(0xabbdf9),
    .info = rgb(0x0073e0),
    .info_hover = rgb(0x0060bd),
    .info_contrast = rgb(0xffffff),
    .info_soft = rgb(0xe6f4fe),
    .info_soft_hover = rgb(0xd5efff),
    .info_text = rgb(0x0c64b3),
    .info_border = rgb(0x8ec8f6),
    .success = rgb(0x008751),
    .success_hover = rgb(0x007143),
    .success_contrast = rgb(0xffffff),
    .success_soft = rgb(0xe6f6eb),
    .success_soft_hover = rgb(0xd6f1df),
    .success_text = rgb(0x17714a),
    .success_border = rgb(0x8eceaa),
    .warning = rgb(0xffc53d),
    .warning_hover = rgb(0xffcd5f),
    .warning_contrast = rgb(0x4f3422),
    .warning_soft = rgb(0xfff7c2),
    .warning_soft_hover = rgb(0xffee9c),
    .warning_text = rgb(0x8a5300),
    .warning_border = rgb(0xe9c162),
    .danger = rgb(0xce2c31),
    .danger_hover = rgb(0xb8272c),
    .danger_contrast = rgb(0xffffff),
    .danger_soft = rgb(0xfeebec),
    .danger_soft_hover = rgb(0xffdbdc),
    .danger_text = rgb(0xb8272c),
    .danger_border = rgb(0xf4a9aa),
    .code_keyword = rgb(0x3a5bc7),
    .code_string = rgb(0x1c7a51),
    .code_number = rgb(0xbb4500),
    .code_function = rgb(0x6550b9),
    .code_tag = rgb(0xcb1d63),
    .code_attribute = rgb(0x815e46),
    .code_type = rgb(0x007590),
    .code_comment = rgb(0x60646c),
    .code_inserted = rgb(0xe6f6eb),
    .code_deleted = rgb(0xfeebec),
    .code_text = rgb(0x1c2024),
    .code_escape = rgb(0xc2298a),
    .code_constant = rgb(0xbb4500),
    .code_doc_comment = rgb(0x60646c),
    .code_parameter = rgb(0x1c2024),
    .code_local = rgb(0x1c2024),
    .code_field = rgb(0x8e4ec6),
    .code_global = rgb(0x1c2024),
    .code_namespace = rgb(0x007590),
    .code_enum_member = rgb(0xbb4500),
    .code_builtin = rgb(0x6550b9),
    .code_label = rgb(0x3a5bc7),
    .code_operator = rgb(0x1c2024),
    .code_punctuation = rgb(0x60646c),
    .editor_background = rgb(0xffffff),
    .editor_gutter = rgb(0xffffff),
    .editor_line_number = rgb(0x60646c),
    .editor_line_number_current = rgb(0x1c2024),
    .editor_caret_row = rgb(0xf4f4f7),
    .editor_vcs_added = rgb(0x30a46c),
    .editor_vcs_modified = rgb(0x3e63dd),
    .editor_vcs_deleted = rgb(0xce2c31),
    .editor_usage = rgb(0xe1e9ff),
    .editor_usage_write = rgb(0xfce5f3),
    .chart1 = rgb(0x3e63dd),
    .chart2 = rgb(0x0d9b8a),
    .chart3 = rgb(0xef5f00),
    .chart4 = rgb(0xe93d82),
    .chart5 = rgb(0x6e56cf),
    .chart6 = rgb(0x0797b9),
    .chart7 = rgb(0x3e9b4f),
    .chart8 = rgb(0xab6400),
});

/// 暗色主题的颜色（vue-tsx-pro dark.ts，Radix Colors 暗色色阶）。中性色调的换法同亮色
pub const dark_palette: Palette = .init(.{
    .unset = 0,
    .transparent = 0,
    .current = 0,
    .background = rgb(0x111113),
    .surface = rgb(0x18191b),
    .surface_alt = rgb(0x18191b),
    .surface_raised = rgb(0x18191b),
    .surface_translucent = 0x111113cc,
    .surface_veil = 0x18191bb3,
    .fill = rgb(0x212225),
    .fill_hover = rgb(0x272a2d),
    .border = rgb(0x43484e),
    .border_muted = rgb(0x363a3f),
    .border_strong = rgb(0x5a6169),
    .border_strong_hover = mix(0x5a6169, 0xedeef0, 0.85),
    .backdrop = 0x0000_0099,
    .selection = rgb(0x253974),
    .highlight = rgb(0x3f2700),
    .skeleton = 0xedee_f017,
    .swatch_ring = 0xedee_f024,
    .text = rgb(0xedeef0),
    .text_muted = rgb(0xb0b4ba),
    .inverse_surface = rgb(0xedeef0),
    .inverse_text = rgb(0x111113),
    .neutral = rgb(0xedeef0),
    // vue-tsx-pro：color-mix(in oklab, inverseSurface 85%, background)
    .neutral_hover = mix(0xedeef0, 0x111113, 0.85),
    .neutral_contrast = rgb(0x111113),
    .neutral_soft = rgb(0x212225),
    .neutral_soft_hover = rgb(0x272a2d),
    .neutral_text = rgb(0xedeef0),
    .neutral_border = rgb(0x43484e),
    .accent = rgb(0x3e63dd),
    .accent_hover = rgb(0x4a6ddf),
    .accent_contrast = rgb(0xffffff),
    .accent_soft = rgb(0x182449),
    .accent_soft_hover = rgb(0x1d2e62),
    .accent_text = rgb(0x9eb1ff),
    .accent_border = rgb(0x3a4f97),
    .info = rgb(0x0090ff),
    .info_hover = rgb(0x3d9fff),
    .info_contrast = rgb(0x111113),
    .info_soft = rgb(0x0d2847),
    .info_soft_hover = rgb(0x003362),
    .info_text = rgb(0x70b8ff),
    .info_border = rgb(0x205d9e),
    .success = rgb(0x30a46c),
    .success_hover = rgb(0x52af7d),
    .success_contrast = rgb(0x111113),
    .success_soft = rgb(0x132d21),
    .success_soft_hover = rgb(0x113b29),
    .success_text = rgb(0x3dd68c),
    .success_border = rgb(0x28684a),
    .warning = rgb(0xffc53d),
    .warning_hover = rgb(0xffcd5f),
    .warning_contrast = rgb(0x111113),
    .warning_soft = rgb(0x302008),
    .warning_soft_hover = rgb(0x3f2700),
    .warning_text = rgb(0xffca16),
    .warning_border = rgb(0x714f19),
    .danger = rgb(0xb54548),
    .danger_hover = rgb(0xbd5356),
    .danger_contrast = rgb(0xffffff),
    .danger_soft = rgb(0x3b1219),
    .danger_soft_hover = rgb(0x500f1c),
    .danger_text = rgb(0xff9592),
    .danger_border = rgb(0x8c333a),
    .code_keyword = rgb(0x9eb1ff),
    .code_string = rgb(0x3dd68c),
    .code_number = rgb(0xffa057),
    .code_function = rgb(0xbaa7ff),
    .code_tag = rgb(0xff92ad),
    .code_attribute = rgb(0xdbb594),
    .code_type = rgb(0x4ccce6),
    .code_comment = rgb(0xb0b4ba),
    .code_inserted = rgb(0x132d21),
    .code_deleted = rgb(0x3b1219),
    .code_text = rgb(0xedeef0),
    .code_escape = rgb(0xff8dcc),
    .code_constant = rgb(0xffa057),
    .code_doc_comment = rgb(0xb0b4ba),
    .code_parameter = rgb(0xedeef0),
    .code_local = rgb(0xedeef0),
    .code_field = rgb(0xd19dff),
    .code_global = rgb(0xedeef0),
    .code_namespace = rgb(0x4ccce6),
    .code_enum_member = rgb(0xffa057),
    .code_builtin = rgb(0xbaa7ff),
    .code_label = rgb(0x9eb1ff),
    .code_operator = rgb(0xedeef0),
    .code_punctuation = rgb(0xb0b4ba),
    .editor_background = rgb(0x18191b),
    .editor_gutter = rgb(0x18191b),
    .editor_line_number = rgb(0xb0b4ba),
    .editor_line_number_current = rgb(0xedeef0),
    .editor_caret_row = rgb(0x18191b),
    .editor_vcs_added = rgb(0x30a46c),
    .editor_vcs_modified = rgb(0x3e63dd),
    .editor_vcs_deleted = rgb(0xb54548),
    .editor_usage = rgb(0x232e46),
    .editor_usage_write = rgb(0x40332b),
    .chart1 = rgb(0x3e63dd),
    .chart2 = rgb(0x12a594),
    .chart3 = rgb(0xf76b15),
    .chart4 = rgb(0xe93d82),
    .chart5 = rgb(0x6e56cf),
    .chart6 = rgb(0x00a2c7),
    .chart7 = rgb(0x46a758),
    .chart8 = rgb(0xffc53d),
});

/// 亮 / 暗：主题以哪一套为底（颜色和阴影不同，尺寸一样）
pub const Scheme = enum {
    light,
    dark,

    pub fn palette(s: Scheme) Palette {
        return switch (s) {
            .light => light_palette,
            .dark => dark_palette,
        };
    }

    pub fn metrics(s: Scheme) Metrics {
        var m: Metrics = .{};
        if (s == .dark) m.shadows = dark_shadows;
        return m;
    }
};

/// 暗色主题的阴影（vue-tsx-pro dark.ts：深色背景上阴影要更重才看得出层次）
const dark_shadows: std.enums.EnumArray(t.Elevation, []const ShadowLayer) = .init(.{
    .unset = &.{},
    .none = &.{},
    .sm = &.{ .{ .y = 2, .blur = 3, .spread = -2, .rgba = 0x00000026 }, .{ .y = 3, .blur = 8, .spread = -2, .rgba = 0x00000066 }, .{ .y = 4, .blur = 12, .spread = -4, .rgba = 0x00000080 } },
    .md = &.{ .{ .y = 8, .blur = 40, .rgba = 0x00000026 }, .{ .y = 12, .blur = 32, .spread = -16, .rgba = 0x0000004d } },
    .lg = &.{ .{ .y = 12, .blur = 60, .rgba = 0x0000004d }, .{ .y = 12, .blur = 32, .spread = -16, .rgba = 0x00000080 } },
});

/// 一层阴影（同 CSS box-shadow 的一项：x y blur spread color）
pub const ShadowLayer = struct { x: f32 = 0, y: f32 = 0, blur: f32 = 0, spread: f32 = 0, rgba: Rgba };

/// 尺寸类 token 的取值
pub const Metrics = struct {
    /// 字号（逻辑像素）：vue-tsx-pro fontSizes（xs 12、sm 13、md 14、lg 16、xl 18、xxl 24、xxxl 30）
    font_size: std.enums.EnumArray(t.TextSize, f32) = .init(.{ .unset = 14, .xs = 12, .sm = 13, .md = 14, .lg = 16, .xl = 18, .xxl = 24, .xxxl = 30, .code = 0 }),
    /// 相对字号档 code 是父级字号的几倍（vue-tsx-pro 代码块的 0.9em）
    code_scale: f32 = 0.9,
    /// 间距（em）：vue-tsx-pro space（xxs 0.125、xs 0.25、sm 0.5、md 0.75、lg 1、xl 1.5）；xxl 2 是这里加的
    space_em: std.enums.EnumArray(t.Space, f32) = .init(.{ .unset = 0, .none = 0, .xxs = 0.125, .xs = 0.25, .sm = 0.5, .md = 0.75, .lg = 1, .xl = 1.5, .xxl = 2 }),
    /// 边框宽度（逻辑像素，不随字号缩放）：边框的 width 档位借用 Space（xxs 1、xs 2、sm 3、md 4，同 vue-tsx-pro borderWidths 的 xs～lg）
    border_px: std.enums.EnumArray(t.Space, f32) = .init(.{ .unset = 0, .none = 0, .xxs = 1, .xs = 2, .sm = 3, .md = 4, .lg = 6, .xl = 6, .xxl = 6 }),
    /// 圆角（em）：vue-tsx-pro radii（sm 0.25、md 0.4、lg 0.7）；full 是全圆
    radius_em: std.enums.EnumArray(t.Radius, f32) = .init(.{ .unset = 0, .none = 0, .xs = 0.15, .sm = 0.25, .md = 0.4, .lg = 0.7, .xl = 1, .full = 0 }),
    /// 随字号缩放的尺寸（em）：xxs 0.5 圆点（vue-tsx-pro Badge 的 dot）、xs 1 图标（Icon）、sm 1.5 行内小按钮（Tag 的移除按钮）、
    /// md 1.75 一行标记的高（Badge、Tag 的 minHeight）；lg / xl 大控件是自己定的，用到的组件对照时再核对。
    /// control 不在这张表里：按字号档位取（`control_em`、`control`）；页面级的在 size_rem
    size_em: std.enums.EnumArray(t.Size, f32) = .initDefault(0, .{ .xxs = 0.5, .xs = 1, .sm = 1.5, .md = 1.75, .lg = 2.75, .xl = 3.5 }),
    /// 根节点的基准字号档（rem）：lg 是 16px，同浏览器默认，和 vue-tsx-pro 的页面尺寸对得上；子树用 `text.rem` 换
    rem: t.TextSize = .lg,
    /// 页面级的尺寸（rem 的倍数；rem 是所在子树的基准字号，默认 16 逻辑像素）：vue-tsx-pro AppShell 的 HEADER_HEIGHT 3、RAIL_WIDTH 3.5、右栏 14、SIDEBAR_WIDTH 16，
    /// sizes 的 xs 30、sm 40、md 48、lg 64、xl 80、xxl 96（Container 的最大宽、响应式的宽度档）
    size_rem: std.enums.EnumArray(t.Size, f32) = .initDefault(0, .{ .bar = 3, .rail = 3.5, .aside = 14, .sidebar = 16, .page_xs = 30, .page_sm = 40, .page_md = 48, .page_lg = 64, .page_xl = 80, .page_xxl = 96, .item_sm = 9, .item_md = 14, .item_lg = 16 }),
    /// 各字号档的控件高度是字号的几倍（再取整到 4 像素）：vue-tsx-pro fontSizeStyles，xs 是 2 倍（12px → 24px，不和 sm 的 28px 同高），其余 2.25 倍
    control_em: std.enums.EnumArray(t.TextSize, f32) = .init(.{ .unset = 2.25, .xs = 2, .sm = 2.25, .md = 2.25, .lg = 2.25, .xl = 2.25, .xxl = 2.25, .xxxl = 2.25, .code = 2.25 }),
    /// 行高（字号的倍数，vue-tsx-pro lineHeights）；整棵树都没写时是 tight（界面以单行控件为主，自己定的），
    /// 整窗的外壳（AppShell）写了 normal，同网页里 body 的行高
    line_height: std.enums.EnumArray(t.LineHeight, f32) = .init(.{ .unset = 1.25, .none = 1, .tight = 1.25, .snug = 1.375, .normal = 1.5, .relaxed = 1.75 }),
    /// 可点击区域的最小尺寸（逻辑像素，vue-tsx-pro sizes.minTarget，WCAG 2.2 目标尺寸）：控件高度取和它的较大值
    min_target: f32 = 24,
    /// 矢量图标的线宽（图标画布的单位）：vue-tsx-pro strokeWidths（xs 1、sm 1.5、md 2 即 lucide 默认、lg 2.5、xl 3）；没写是 md
    stroke: std.enums.EnumArray(t.Stroke, f32) = .init(.{ .unset = 2, .xs = 1, .sm = 1.5, .md = 2, .lg = 2.5, .xl = 3 }),
    /// 不透明度：disabled 0.5 同 vue-tsx-pro；muted 0.7 是自己定的
    opacity: std.enums.EnumArray(t.Opacity, f32) = .init(.{ .unset = 1, .full = 1, .muted = 0.7, .disabled = 0.5, .hidden = 0 }),
    /// 焦点环：宽 2、离边框 2（逻辑像素，vue-tsx-pro focusRingStyles.visible）
    focus_ring_width: f32 = 2,
    focus_ring_offset: f32 = 2,
    /// 阴影（逻辑像素）：vue-tsx-pro 亮色主题的多层阴影
    shadows: std.enums.EnumArray(t.Elevation, []const ShadowLayer) = .init(.{
        .unset = &.{},
        .none = &.{},
        .sm = &.{ .{ .y = 2, .blur = 3, .spread = -2, .rgba = 0x0000330f }, .{ .y = 3, .blur = 12, .spread = -4, .rgba = 0x0000001a }, .{ .y = 4, .blur = 16, .spread = -8, .rgba = 0x0000001a } },
        .md = &.{ .{ .y = 8, .blur = 40, .rgba = 0x0000000d }, .{ .y = 12, .blur = 32, .spread = -16, .rgba = 0x0000330f } },
        .lg = &.{ .{ .y = 12, .blur = 60, .rgba = 0x00000026 }, .{ .y = 12, .blur = 32, .spread = -16, .rgba = 0x0009321f } },
    }),
    /// 逻辑像素 → 物理像素（DPI / 96）
    scale: f32 = 1,

    /// 字号档 size 的控件高度（逻辑像素）：max(round(字号 × 倍数 到 4 像素), 最小目标)，同 vue-tsx-pro 的 `max(sizes.control, sizes.minTarget)`
    pub fn control(m: *const Metrics, size: t.TextSize) f32 {
        const px = if (size == .unset) m.font_size.get(.md) else m.font_size.get(size);
        return @max(@round(px * m.control_em.get(size) / 4) * 4, m.min_target);
    }
};

test "取值：控件高度按 vue-tsx-pro 的规则（xs 2 倍、其余 2.25 倍，取整到 4 像素）" {
    const m: Metrics = .{};
    // 和 vue-tsx-pro 文档站量到的一致（docs/vue-ref/button/size_xs、solid、size_lg）
    try std.testing.expectEqual(@as(f32, 24), m.control(.xs));
    try std.testing.expectEqual(@as(f32, 28), m.control(.sm));
    try std.testing.expectEqual(@as(f32, 32), m.control(.md));
    try std.testing.expectEqual(@as(f32, 36), m.control(.lg));
    try std.testing.expectEqual(@as(f32, 40), m.control(.xl));
    try std.testing.expectEqual(@as(Rgba, 0x3e63ddff), light_palette.get(.accent));
}
