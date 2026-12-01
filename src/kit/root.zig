//! 组件库（L4）：组件登记表、由它生成的主题 / provider 补丁类型、带组件方法的 `Context`（包住内核的 `ui.Core`）。
//! 新组件：加文件、在 `components` 登记、在 `Context` 上挂方法。
//! 现在的组件是原型搬来的（prototypes/ui-sketch），验证内核的合并规则用；正式组件按 docs/components.md 对照 vue-tsx-pro 重写（Z8～Z11）。
const std = @import("std");
const ui = @import("ui");

pub const button = @import("base/button.zig");
pub const button_group = @import("base/button_group.zig");
pub const card = @import("data/card.zig");
pub const text_field = @import("text_field.zig");
pub const collapsible = @import("data/collapsible.zig");
pub const virtual_list = @import("data/virtual_list.zig");
pub const data_table = @import("data/data_table.zig");
pub const property_grid = @import("data/property_grid.zig");
pub const text = @import("base/text.zig");
pub const icon = @import("base/icon.zig");
pub const spinner = @import("base/spinner.zig");
pub const heading = @import("base/heading.zig");
pub const flex = @import("layout/flex.zig");
pub const separator = @import("layout/separator.zig");
/// lucide 图标（生成的，tools/gen/icons）：`ui.icon(&kit.lucide.search, .{})`
pub const lucide = @import("base/lucide.zig");

/// 能在主题和 provider 里定制的组件（数据表按行类型生成，不在这里）
pub const components = .{ button, button_group, card, text_field, collapsible, text, virtual_list, property_grid, icon, spinner, heading, flex, separator };

/// 主题里各组件的定制、provider 补丁：类型由登记表生成，和组件参数是同一种东西
pub const Theme = ui.ThemeOf(components);
pub const Patch = ui.PatchOf(components);

/// 主题文件（jsonc）：token 覆盖 + 组件定制
pub const theme_file = @import("theme_file.zig");
pub const LoadedTheme = theme_file.LoadedTheme;

/// 组件库自己的界面文字
pub const Msg = enum { clear, loading, expand, collapse, empty, sort_ascending, sort_descending };
pub const Lang = ui.Lang(Msg);

pub const zh_cn: Lang = .init(.{
    .clear = "清除",
    .loading = "加载中",
    .expand = "展开",
    .collapse = "收起",
    .empty = "暂无数据",
    .sort_ascending = "升序",
    .sort_descending = "降序",
});

pub const en_us: Lang = .init(.{
    .clear = "Clear",
    .loading = "Loading",
    .expand = "Expand",
    .collapse = "Collapse",
    .empty = "No data",
    .sort_ascending = "Ascending",
    .sort_descending = "Descending",
});

/// 组件库的外观类型：内核 + 主题 + 语言 + 组件方法
pub const Context = struct {
    core: ui.Core,
    theme: *const Theme,
    /// 主题里哪些组件没有定制（换主题时算一次，按登记表的顺序）：没定制时不参与合并
    theme_empty: [components.len]bool = undefined,
    lang: *const Lang,

    // ─── 组件 ───
    pub const button = @import("base/button.zig").button;
    pub const iconButton = @import("base/button.zig").iconButton;
    pub const buttonGroup = button_group.buttonGroup;
    pub const card = @import("data/card.zig").card;
    pub const textField = text_field.textField;
    pub const collapsible = @import("data/collapsible.zig").collapsible;
    pub const virtualList = virtual_list.virtualList;
    pub const dataTable = data_table.dataTable;
    pub const propertyGrid = property_grid.propertyGrid;
    pub const text = @import("base/text.zig").text;
    pub const strong = @import("base/text.zig").strong;
    pub const small = @import("base/text.zig").small;
    pub const heading = @import("base/heading.zig").heading;
    pub const flex = @import("layout/flex.zig").flex;
    pub const separator = @import("layout/separator.zig").separator;
    pub const icon = @import("base/icon.zig").icon;
    pub const spinner = @import("base/spinner.zig").spinner;

    pub fn init(allocator: std.mem.Allocator, theme: *const Theme, lang: *const Lang) Context {
        var u: Context = .{ .core = .init(allocator), .theme = theme, .lang = lang };
        u.setTheme(theme);
        return u;
    }

    pub fn deinit(u: *Context) void {
        u.core.deinit();
    }

    /// 换主题：配方缓存不受影响（主题的定制叠在缓存之后）
    pub fn setTheme(u: *Context, theme: *const Theme) void {
        u.theme = theme;
        inline for (components, 0..) |C, i| u.theme_empty[i] = ui.isEmpty(@field(theme, C.Part.component));
    }

    pub fn beginFrame(u: *Context, frame_input: ui.Input) void {
        u.core.beginFrame(frame_input);
    }

    pub fn endFrame(u: *Context) void {
        u.core.endFrame();
    }

    /// 组件参数的前三层：主题 → provider（外到内）→ 调用方写的
    pub fn resolve(u: *Context, comptime C: type, explicit: C.Props) C.Props {
        return u.core.resolveWith(C, u.themeLayer(C), explicit);
    }

    fn themeLayer(u: *const Context, comptime C: type) ?*const C.Props {
        // 按行类型生成的组件（数据表）不在登记表里
        inline for (components, 0..) |K, i| if (K == C) return if (u.theme_empty[i]) null else &@field(u.theme, C.Part.component);
        return null;
    }

    /// 覆盖一棵子树里组件的属性：`const p = u.provider(.{ .button = .{ .variant = .ghost } }); defer p.end();`
    /// 补丁的写法和主题、组件参数完全一样；嵌套时内层盖外层
    pub fn provider(u: *Context, patch: Patch) ui.ProviderScope {
        const scope = u.core.providerScope();
        inline for (components) |C| {
            if (@field(patch, C.Part.component)) |p| u.core.providePatch(C.Props, p);
        }
        return scope;
    }

    pub fn t(u: *const Context, m: Msg) []const u8 {
        return u.lang.get(m);
    }

    // ─── 转给内核（组件代码用）───

    pub fn open(u: *Context, comptime C: type, label: []const u8, m: *const C.Props, parts: *const std.enums.EnumArray(C.Part, ui.Div)) ui.El(C) {
        return u.core.open(C, label, m, parts);
    }
    pub fn recipeParts(u: *Context, comptime R: type, comptime r: *const R, sel: R.Selection) *const std.enums.EnumArray(R.Part, ui.Div) {
        return u.core.recipeParts(R, r, sel);
    }
    pub fn provide(u: *Context, comptime T: type, value: T) void {
        u.core.provide(T, value);
    }
    pub fn state(u: *Context, comptime T: type, id: u64, init_value: T) *T {
        return u.core.state(T, id, init_value);
    }
    pub fn key(u: *Context, k: anytype) *Context {
        _ = u.core.key(k);
        return u;
    }
    pub fn fmt(u: *Context, comptime f: []const u8, args: anytype) []const u8 {
        return u.core.fmt(f, args);
    }
    pub fn input(u: *const Context) *const ui.Input {
        return &u.core.input;
    }
    pub fn gpa(u: *const Context) std.mem.Allocator {
        return u.core.gpa;
    }
    pub fn nodes(u: *Context) []ui.Node {
        return u.core.nodes.items;
    }
};

test {
    _ = @import("tests.zig");
    _ = theme_file;
    _ = button;
    _ = button_group;
}
