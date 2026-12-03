//! 按钮家族：Button（有文字）和 IconButton（只有图标，宽高相等）。对照 vue-tsx-pro base/Button、IconButton、button-core
//!（各状态的计算样式和属性导出在 docs/vue-ref/button/）。
//!
//!   if (g.button("保存", .{ .icon = &kit.lucide.check }).clicked) save();
//!   _ = g.button("删除", .{ .tone = .danger, .variant = .soft });
//!   _ = g.iconButton("设置", &kit.lucide.settings, .{});            // 读屏名称必填
//!
//!   _ = g.linkButton("文档", "https://ziglang.org", .{ .variant = .outline });   // 外观是按钮的链接（读屏念“链接”）
//!   _ = g.iconLinkButton("使用手册", &kit.lucide.book_open, "https://ziglang.org/learn/", .{});
//!
//!   const b = g.buttonScope("搜索", .{ .icon = &kit.lucide.search });   // 文字旁放快捷键、角标：内容写在作用域里
//!   defer b.end();
//!   _ = g.text("搜索", .{});
//!   g.kbd("Ctrl K", .{});
//!   if (b.clicked) ...
//!
//! 外观 = variant（样式）× tone（色调）× size（字号档，内部尺寸按 em 跟着缩放）× radius（圆角）× shape（有文字 / 方形）。
//! 参数叠的顺序：主题的 button → provider（含 ButtonGroup）→ 调用方写的；角色、忙碌、不可用由按钮自己管。
//!
//! 行为（和网页的原生按钮一致，内核实现）：Enter 按下就触发、空格松开才触发；键盘移来的焦点才画焦点环；
//! 不可用时光标是 not-allowed。按钮自己管的：
//! - disabled：不可用，不能聚焦（原生 disabled）；focusable_when_disabled 时仍可聚焦、点击无效（aria-disabled）
//! - loading：点击无效、焦点保留、读屏得知忙碌（立即）；转圈延迟 0.2 秒出现、出现后至少 0.5 秒（防闪），
//!   转圈时内容透明但保留宽度和读屏名称
//!
//! 和 vue-tsx-pro 的不同（写法）：只有作用域写法有包住内容的 content 部件（g.button 加载时直接把各部件设成透明）；
//! 关波纹写 `.motion = .{ .ripple = .off }`（不另设 ripple）。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const icon_mod = @import("icon.zig");
const delayed_loading = @import("../feedback/delayed_loading.zig");
const lucide = @import("lucide.zig");
const link_mod = @import("link.zig");

pub const Part = enum {
    root,
    icon,
    label,
    icon_end,
    /// 作用域写法里包住自定义内容的一层（横排、间距同按钮；加载时整层透明）
    content,
    /// 转圈的容器（盖满按钮、居中）
    spinner,
    spinner_icon,
    pub const component = "button";
};

pub const Variant = enum { solid, soft, surface, outline, ghost, link };
pub const Tone = enum { neutral, accent, info, success, warning, danger };
/// 字号档位；inherit 表示跟着上下文
pub const Size = enum { inherit, xs, sm, md, lg, xl };
/// 有文字的按钮 / 只有图标的方形按钮
pub const Shape = enum { text, square };

/// 档位（配方的选择）：字段的默认值就是 Button 的默认外观（IconButton 另给 ghost + neutral）
pub const Look = struct {
    variant: Variant = .solid,
    tone: Tone = .accent,
    size: Size = .inherit,
    radius: ui.Radius = .md,
    shape: Shape = .text,
};

pub const Own = struct {
    variant: ?Variant = null,
    tone: ?Tone = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 文字前的图标
    icon: ?*const ui.Vector = null,
    /// 文字后的图标
    icon_end: ?*const ui.Vector = null,
    disabled: ?bool = null,
    focusable_when_disabled: ?bool = null,
    loading: ?bool = null,
    full_width: ?bool = null,
};

pub const docs = .{
    .variant = "样式：solid 实底（一组里最多一个）、soft 浅底、surface 浅底加描边、outline 描边、ghost 悬停才有底、link 像链接",
    .tone = "色调，与 Badge、Alert 同一套",
    .size = "字号档位，内部尺寸随之缩放；不写时跟上下文",
    .radius = "圆角",
    .icon = "文字前的图标（`&kit.lucide.plus`）",
    .icon_end = "文字后的图标",
    .disabled = "不可用：不能聚焦、点击无效",
    .focusable_when_disabled = "不可用时仍可聚焦（点击无效）：要用 Tooltip 说明为什么不能点，或者在一组键盘导航里不希望焦点跳过它",
    .loading = "加载中：点击无效、焦点保留、读屏得知忙碌；转圈延迟出现，内容透明但保留宽度",
    .full_width = "占满容器宽度（宽 100%）：竖排里撑满，横排里并排的几个平分",
};

/// 按钮自己管的：角色、忙碌（跟着 loading）、读屏名称、不可用（跟着 disabled）
pub const managed = .{ .root = .{ .a11y = .{ .role, .busy, .label }, .input = .{ .disabled, .focus_when_disabled } } };

pub const Props = ui.PropsOf(@This());

/// ButtonGroup 提供的标记：组里的按钮外观要一致，IconButton 在组里也用 Button 的默认色调（拆分按钮的两半同色）
pub const InGroup = struct {};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            // 高度：控件高度（和最小可点区域取大）；上下 0.25em、左右 1em；超出圆角的部分裁掉（波纹）
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .gap = .sm, .min_height = .control, .padding = .{ .y = .xs, .x = .lg }, .overflow = .clip },
            .look = .{ .border = .{ .width = .xxs, .color = .transparent } },
            .text = .{ .weight = .medium, .line_height = .tight, .wrap = .off },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .button },
            // 按下的波纹默认开（同 vue-tsx-pro）；全站关掉在主题里写 button.motion.ripple = off，单个按钮同样写在参数里
            .motion = .{ .transition = .colors, .duration = .fast, .ripple = .on },
            .states = .{ .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
        },
        // 图标是装饰：读屏只念文字
        .icon = icon_mod.box,
        .icon_end = icon_mod.box,
        .content = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm } },
        .spinner = .{ .layout = .{ .position = .absolute, .inset = .{ .all = .none }, .direction = .row, .align_items = .center, .justify = .center }, .a11y = .{ .hidden = .on } },
        .spinner_icon = spin: {
            var d = icon_mod.box;
            d.motion.spin = .on;
            break :spin d;
        },
    },
    .variants = .{
        .variant = .{ .link = .{ .root = .{ .layout = .{ .min_height = .auto, .padding = .{ .x = .none } }, .states = .{ .hover = .{ .decoration = .underline } } } } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .shape = .{ .square = .{ .root = .{ .layout = .{ .width = .control, .padding = .{ .x = .none }, .shrink = .off } } } },
    },
    .compound = &tone_compounds,
};

/// 样式 × 色调 36 条：按 token 命名规律编译期生成（vue-tsx-pro 里手写 36 条）；少一个 token 编译不过。
/// 中性色调没有自己的一组：实底用反色表面、浅底用填充；surface 的底是表面色，outline / ghost 悬停用填充的悬停色
pub const tone_compounds = blk: {
    const C = ui.Recipe(Part, Look).Compound;
    var list: [@typeInfo(Variant).@"enum".field_names.len * @typeInfo(Tone).@"enum".field_names.len]C = undefined;
    var i = 0;
    for (@typeInfo(Variant).@"enum".field_names) |v| for (@typeInfo(Tone).@"enum".field_names) |t| {
        const tok = struct {
            fn c(comptime suffix: []const u8) ui.Color {
                return @field(ui.Color, t ++ suffix);
            }
        }.c;
        const neutral = @field(Tone, t) == .neutral;
        const hover_over_nothing: ui.Color = if (neutral) .fill_hover else tok("_soft");
        const root: ui.KitDiv = switch (@field(Variant, v)) {
            .solid => .{ .look = .{ .background = tok(""), .foreground = tok("_contrast") }, .states = .{ .hover = .{ .background = tok("_hover") } } },
            .soft => .{ .look = .{ .background = tok("_soft"), .foreground = tok("_text") }, .states = .{ .hover = .{ .background = tok("_soft_hover") } } },
            .surface => .{ .look = .{ .background = if (neutral) .surface else tok("_soft"), .foreground = tok("_text"), .border = .{ .color = tok("_border") } }, .states = .{ .hover = .{ .background = tok("_soft_hover") } } },
            .outline => .{ .look = .{ .background = .transparent, .foreground = tok("_text"), .border = .{ .color = tok("_border") } }, .states = .{ .hover = .{ .background = hover_over_nothing } } },
            .ghost => .{ .look = .{ .background = .transparent, .foreground = tok("_text") }, .states = .{ .hover = .{ .background = hover_over_nothing } } },
            .link => .{ .look = .{ .foreground = tok("_text") } },
        };
        list[i] = .{ .when = .{ .variant = @field(Variant, v), .tone = @field(Tone, t) }, .parts = .{ .root = root } };
        i += 1;
    };
    break :blk list;
};

/// 转圈时内容透明但保留占位和读屏名称（不用"隐藏"，那样读屏也读不到）
const hidden: ui.KitDiv = .{ .look = .{ .opacity = .hidden } };

/// 有文字的按钮
pub fn button(g: *Gui, label: []const u8, o: Props) ui.Response {
    var merged: Props = undefined;
    const m = g.resolveRef(@This(), &o, &merged);
    return render(g, label, m, ui.lookOf(Look, m.*), m.icon, label, m.icon_end);
}

/// 只有图标的按钮：方形，`label` 是读屏念的名称（必填）。默认 ghost + 中性色（工具栏、卡片角上的次要操作：
/// 一排图标不会满屏品牌色）；在 ButtonGroup 里用 Button 的默认色调
pub fn iconButton(g: *Gui, label: []const u8, v: *const ui.Vector, o: Props) ui.Response {
    var merged: Props = undefined;
    const m = g.resolveRef(@This(), &o, &merged);
    return render(g, label, m, iconLook(g, m), v, null, null);
}

/// 只有图标时的外观：方形，没写时 ghost + 中性色（在 ButtonGroup 里用 Button 的默认色调）
fn iconLook(g: *Gui, m: *const Props) Look {
    var look = ui.lookOf(Look, m.*);
    look.shape = .square;
    if (m.variant == null) look.variant = .ghost;
    if (m.tone == null and g.core.inject(InGroup) == null) look.tone = .neutral;
    return look;
}

const link_role: ui.KitDiv = .{ .a11y = .{ .role = .link } };

/// 外观是按钮的链接（对照 vue-tsx-pro base/LinkButton）：样式、图标、加载中、波纹同 Button，读屏念“链接”。
/// 去别处（另一页、网页）的按钮用它。url 是外部地址：点了用系统浏览器打开、文字后加外链图标（没写 icon_end 时）、
/// 读屏提示、右键复制地址（同 Link）；null 时是站内链接，看返回值的 clicked。不可用时不能聚焦（对面去掉 href 的 a）
pub fn linkButton(g: *Gui, label: []const u8, url: ?[]const u8, o: Props) ui.Response {
    var merged: Props = undefined;
    const m = g.resolveRef(@This(), &o, &merged);
    const trail = m.icon_end orelse if (url != null and link_mod.opensBrowser(url.?)) &lucide.arrow_up_right else null;
    const b = begin(g, link_mod.externalName(g, label, url), m, ui.lookOf(Look, m.*), m.icon, label, url != null);
    b.el.patchRoot(&link_role);
    const r = finish(b, trail);
    if (url) |u| link_mod.external(g, r, u);
    return r;
}

/// 只有图标的链接（对照 vue-tsx-pro base/IconLinkButton）：外观同 iconButton，行为同 linkButton；label 是读屏名称（必填）
pub fn iconLinkButton(g: *Gui, label: []const u8, v: *const ui.Vector, url: ?[]const u8, o: Props) ui.Response {
    var merged: Props = undefined;
    const m = g.resolveRef(@This(), &o, &merged);
    const b = begin(g, link_mod.externalName(g, label, url), m, iconLook(g, m), v, null, true);
    b.el.patchRoot(&link_role);
    const r = finish(b, null);
    if (url) |u| link_mod.external(g, r, u);
    return r;
}

/// 内容自己写的按钮：`label` 是读屏念的名称，内容（文字、Kbd、Badge……）写在返回的作用域里；
/// icon / icon_end 照常放在内容两侧。点击结果在返回值的 clicked（按上一帧的输入，建内容前就知道）
pub fn buttonScope(g: *Gui, label: []const u8, o: Props) ButtonScope {
    var merged: Props = undefined;
    const m = g.resolveRef(@This(), &o, &merged);
    const b = begin(g, label, m, ui.lookOf(Look, m.*), m.icon, null, true);
    const content = b.el.child(.content, "");
    if (b.spinning) content.patchRoot(&hidden);
    var r = b.el.response();
    if (b.loading) r.clicked = false;
    return .{ .b = b, .content = content, .trail = m.icon_end, .clicked = r.clicked, .hovered = r.hovered, .id = r.id };
}

pub const ButtonScope = struct {
    b: Begun,
    content: ui.El(Self),
    trail: ?*const ui.Vector,
    clicked: bool,
    hovered: bool,
    id: u64,

    pub fn end(s: ButtonScope) void {
        s.content.close();
        _ = finish(s.b, s.trail);
    }
};

const Self = @This();

/// 开了根、放了前置图标和文字的按钮（还没放后置图标和转圈）
const Begun = struct { el: ui.El(Self), spinning: bool, loading: bool, content: ?*const ui.KitDiv };

fn render(g: *Gui, name: []const u8, m: *const Props, look: Look, lead: ?*const ui.Vector, text: ?[]const u8, trail: ?*const ui.Vector) ui.Response {
    return finish(begin(g, name, m, look, lead, text, text == null), trail);
}

/// 开根、设好受管的属性（labelled：读屏名称用 name，只有图标或内容自己写时），放前置图标和文字
fn begin(g: *Gui, name: []const u8, m: *const Props, look: Look, lead: ?*const ui.Vector, text: ?[]const u8, labelled: bool) Begun {
    const el = g.open(@This(), name, m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    const disabled = m.disabled orelse false;
    const loading = m.loading orelse false;
    const soft_disabled = disabled and (m.focusable_when_disabled orelse false);
    // 受管的根属性：忙碌（立即）、读屏名称（只有图标时）、不可用但可聚焦
    const full = m.full_width orelse false;
    if (loading or soft_disabled or labelled or full) {
        var d: ui.KitDiv = .{};
        if (full) d.layout.width = .fill;
        if (loading) d.a11y.busy = .on;
        if (soft_disabled) d.input.focus_when_disabled = .on;
        if (labelled) d.a11y.label = name;
        el.setDisabled(disabled);
        el.patchRoot(&d);
    } else el.setDisabled(disabled);
    const spinning = delayed_loading.shown(g, el.id(), loading);
    const content: ?*const ui.KitDiv = if (spinning) &hidden else null;
    if (lead) |v| el.vectorLeaf(.icon, v, content);
    if (text) |t| el.leafWith(.label, t, content);
    return .{ .el = el, .spinning = spinning, .loading = loading, .content = content };
}

/// 放后置图标、转圈，关根
fn finish(b: Begun, trail: ?*const ui.Vector) ui.Response {
    const el = b.el;
    defer el.close();
    if (trail) |v| el.vectorLeaf(.icon_end, v, b.content);
    if (b.spinning) {
        const s = el.child(.spinner, "");
        defer s.close();
        s.vectorLeaf(.spinner_icon, &lucide.loader_circle, null);
    }
    var r = el.response();
    // 加载中：点击无效（焦点保留、悬停照常）
    if (b.loading) r.clicked = false;
    return r;
}

// ───────────── 测试（数字和 vue-tsx-pro 文档站量到的对照：docs/vue-ref/button/*.json） ─────────────

const std = @import("std");
const kit = @import("../root.zig");
const testing = std.testing;

const Demo = struct {
    clicks: u32 = 0,
    blocked: u32 = 0,
    loading: bool = false,

    fn build(g: *Gui, d: *Demo) void {
        // 横排，不拉伸（无头工具的根是纵向弹性盒，直接放在根下的按钮会被拉满宽，同 CSS 的 flex 项）
        const row_props: Row.Props = .{};
        const row = g.open(Row, "", &row_props, g.recipeParts(@TypeOf(Row.recipe), &Row.recipe, .{}));
        defer row.close();
        if (g.button("取消", .{ .variant = .outline, .tone = .neutral }).clicked) d.clicks += 1;
        if (g.button("提交", .{ .disabled = true }).clicked) d.blocked += 1;
        if (g.button("注销", .{ .disabled = true, .focusable_when_disabled = true }).clicked) d.blocked += 1;
        if (g.button("保存", .{ .loading = d.loading, .icon = &lucide.check }).clicked) d.clicks += 1;
        _ = g.button("link", .{ .variant = .link });
        _ = g.button("xs", .{ .size = .xs });
        _ = g.button("lg", .{ .size = .lg });
        _ = g.iconButton("设置", &lucide.settings, .{});
        const group = g.buttonGroup(.{});
        defer group.end();
        _ = g.iconButton("更多", &lucide.ellipsis, .{});
    }
};

const test_theme: kit.Theme = .{};

test "属性合并：无覆盖时借用实参，超过十六层的 provider 仍遵循内层优先并合并部件" {
    var g = kit.testGui();
    defer g.deinit();
    g.beginFrame(.{});
    defer g.endFrame();
    const explicit: Props = .{ .variant = .outline, .parts = &.{ .label = .{ .text = .{ .weight = .semibold } } } };
    var merged: Props = undefined;
    try testing.expect(g.resolveRef(@This(), &explicit, &merged) == &explicit);
    const scope = g.core.providerScope();
    defer scope.end();
    g.provide(Props, .{ .tone = .danger, .parts = &.{ .icon = .{ .look = .{ .foreground = .danger } } } });
    for (0..18) |_| g.provide(Props, .{ .size = .xs });
    g.provide(Props, .{ .size = .xl, .tone = .success, .parts = &.{ .label = .{ .look = .{ .foreground = .accent_text } } } });
    const resolved = g.resolveRef(@This(), &explicit, &merged);
    try testing.expect(resolved == &merged);
    try testing.expectEqual(Size.xl, resolved.size.?);
    try testing.expectEqual(Tone.success, resolved.tone.?);
    try testing.expectEqual(Variant.outline, resolved.variant.?);
    try testing.expectEqual(ui.Color.danger, resolved.parts.?.icon.look.foreground);
    try testing.expectEqual(ui.Color.accent_text, resolved.parts.?.label.look.foreground);
    try testing.expectEqual(ui.Weight.semibold, resolved.parts.?.label.text.weight);
}

const Row = struct {
    pub const Part = enum {
        root,
        pub const component = "test_row";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{ .base = .{ .root = .{ .layout = .{ .direction = .row, .align_items = .start, .gap = .sm } } } };
};

fn q(text: []const u8) ui.Query {
    return .{ .component = "button", .part = "root", .text = text };
}

test "按钮：尺寸和 vue-tsx-pro 一致（md 32 高、内边距 3.5 / 14、xs 24、lg 36、链接不撑高、图标按钮方形）" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    // 无头工具的字：中文 1em 宽、行高 1.25em；"取消" 28 + 左右内边距 14 × 2 + 边框 1 × 2 = 58（文档站量到 58×32）
    const cancel = try h.get(q("取消"));
    try testing.expectEqual(@as(f32, 58), cancel.box.w);
    try testing.expectEqual(@as(f32, 32), cancel.box.h);
    try testing.expectEqual(@as(f32, 24), (try h.get(q("xs"))).box.h);
    try testing.expectEqual(@as(f32, 36), (try h.get(q("lg"))).box.h);
    // 链接：没有最小高度、没有左右内边距：17.5 + 3.5 × 2 + 2 = 26.5（文档站 24.8×26.5，宽度差在字形）。
    // 排版把盒子取整到物理像素（无头工具缩放 1 → 27；这台机器 200% 缩放时是正好 53），浏览器保留小数、绘制时再对齐
    const link = try h.get(q("link"));
    try testing.expectEqual(@as(f32, 27), link.box.h);
    try testing.expectEqual(@as(f32, 4 * 7 + 2), link.box.w);
    const gear = try h.get(q("设置"));
    try testing.expectEqual(@as(f32, 32), gear.box.w);
    try testing.expectEqual(@as(f32, 32), gear.box.h);
    // 图标 1em
    const icon = try h.get(.{ .component = "button", .part = "icon" });
    try testing.expectEqual(@as(f32, 14), icon.box.w);
}

test "按钮：外观（outline 中性的悬停是填充悬停色、图标按钮默认 ghost 中性、在按钮组里用强调色）" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    const cancel = (try h.get(q("取消"))).node.props;
    try testing.expectEqual(ui.Color.transparent, cancel.look.background);
    try testing.expectEqual(ui.Color.fill_hover, cancel.states.hover.background);
    try testing.expectEqual(ui.Color.neutral_border, cancel.look.border.color);
    const gear = (try h.get(q("设置"))).node.props;
    try testing.expectEqual(ui.Color.neutral_text, gear.look.foreground);
    try testing.expectEqual(ui.Color.transparent, gear.look.background);
    try testing.expectEqualStrings("设置", gear.a11y.label.?);
    try testing.expectEqual(ui.Color.accent_text, (try h.get(q("更多"))).node.props.look.foreground);
}

test "按钮：键盘（Enter 按下触发、空格松开触发且按着时是按下状态）、不可用（不能聚焦 / 可聚焦但点了无效、光标 not-allowed）" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    try h.press(.tab);
    try testing.expectEqualStrings("取消", h.focused().?.node.text);
    try h.press(.enter);
    try testing.expectEqual(@as(u32, 1), d.clicks);
    try h.frameWith(.{ .space_down = true });
    try testing.expectEqual(@as(u32, 1), d.clicks);
    try testing.expect((try h.get(q("取消"))).node.flags.pressed);
    try h.frameWith(.{ .space_up = true });
    try testing.expectEqual(@as(u32, 2), d.clicks);
    // Tab 跳过原生不可用的"提交"，停在可聚焦的"注销"上，并画焦点环
    try h.press(.tab);
    try testing.expectEqualStrings("注销", h.focused().?.node.text);
    const soft = try h.get(q("注销"));
    try testing.expect(soft.node.flags.focus_visible and soft.node.flags.disabled);
    try testing.expectEqual(ui.Color.accent, soft.node.props.lookFor(soft.node.flags).ring);
    try h.press(.enter);
    try h.click(q("提交"));
    try testing.expectEqual(@as(u32, 0), d.blocked);
    try h.hover(q("提交"));
    try testing.expectEqual(ui.Cursor.not_allowed, h.core().cursor());
    try h.hover(q("取消"));
    try testing.expectEqual(ui.Cursor.pointer, h.core().cursor());
}

test "按钮：加载中点击无效、立即忙碌；转圈 0.2 秒后出现、至少显示 0.5 秒，转圈时内容透明" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    d.loading = true;
    try h.advance(0.1);
    const save = try h.get(q("保存"));
    try testing.expectEqual(ui.Switch.on, save.node.props.a11y.busy);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "button", .part = "spinner_icon" }));
    try h.click(q("保存"));
    try testing.expectEqual(@as(u32, 0), d.clicks);
    // 从 t = 0.1 开始加载：0.25 时还没到 0.2 秒，0.35 时出现
    try h.advance(0.15);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "button", .part = "spinner_icon" }));
    try h.advance(0.1);
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "button", .part = "spinner_icon" }));
    try testing.expectEqual(ui.Opacity.hidden, (try h.get(.{ .component = "button", .part = "label", .text = "保存" })).node.props.look.opacity);
    // 0.1 秒后加载完：转圈还要留到出现后 0.5 秒
    d.loading = false;
    try h.advance(0.1);
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "button", .part = "spinner_icon" }));
    try testing.expect(h.core().wake_at != null);
    try h.advance(0.5);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "button", .part = "spinner_icon" }));
}

test "按钮作用域：内容写在 content 里，读屏名称用给的 label，图标在内容两侧" {
    const ScopeDemo = struct {
        fn build(g: *Gui, _: *u8) void {
            const b = g.buttonScope("搜索", .{ .icon = &lucide.search, .variant = .surface, .tone = .neutral });
            defer b.end();
            _ = g.text("搜索", .{});
            g.kbd("Ctrl K", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, ScopeDemo.build, .{ .width = 400, .height = 100 });
    try h.frame();
    const root = try h.get(.{ .component = "button", .part = "root" });
    try std.testing.expectEqualStrings("搜索", root.node.props.a11y.label.?);
    const content = try h.get(.{ .component = "button", .part = "content" });
    const key = try h.get(.{ .component = "kbd" });
    try std.testing.expectEqual(content.index, key.node.parent);
    const icon = try h.get(.{ .component = "button", .part = "icon" });
    try std.testing.expect(icon.box.x < content.box.x);
}
