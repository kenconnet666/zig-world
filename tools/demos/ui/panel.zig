//! 桌面文档站的界面（单独的模块 `panel`）：左边按分类的组件导航，右边当前页（每页一个文件，在 pages/）。
//! 用户 2026-12-01 定：和 vue-tsx-pro 的文档站一样，只用组件库的组件搭，不自己画基础组件和样式；缺的组件先临时凑、记下来：
//! - 导航项暂时是 ghost 按钮（选中的是 soft 强调色），等 NavList 对照好换掉；
//! - 属性表暂时是 Flex 排的三列文字，等 DataTable 对照好换掉；
//! - 侧栏宽度、属性表的列宽是应用层的像素宽度（raw，组件库里不许用），等 AsideLayout / 表格的列宽做好换掉。
//!
//! `zig build run-ui-demo -Dhot=true` 时由 plugin.zig 编成 DLL（改了这个模块、组件库的代码，后台增量编译、换库，
//! 状态按字段名搬过去）；不开热重载时直接编进程序。两种方式都走 `update`。`zw ui` 也用这里的页面（无头、截图、对照）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");

const pages = struct {
    const material = @import("pages/material.zig");
    const button = @import("pages/button.zig");
    const icon = @import("pages/icon.zig");
    const layout = @import("pages/layout.zig");
};

/// 文档站的页
pub const Page = enum { material, button, icon, layout };

/// vue: vue-tsx-pro 文档站里对应的页（`zw ui diff` 逐像素对照用）
const Info = struct { title: []const u8, group: []const u8, desc: []const u8, vue: ?[]const u8 = null };

/// 每页的标题、分组、一句说明（导航按分组的先后排）
const info = std.enums.EnumArray(Page, Info).init(.{
    .material = .{ .title = "材质面板（演示）", .group = "演示", .desc = "Z6 的验收演示：输入框、按钮组、提示浮层、折叠、属性表、数据表拼成的一块编辑器面板。" },
    .button = .{ .title = "Button 按钮", .group = "基础", .desc = "触发一个操作：提交表单、打开对话框、删除一项。只有图标时用 IconButton；几个相关的按钮连成一条用 ButtonGroup。", .vue = "/components/button" },
    .icon = .{ .title = "Icon 图标", .group = "基础", .desc = "渲染 lucide 格式的矢量图标：默认 1em 见方、跟随所在文字的大小和颜色。加载中的旋转指示用 Spinner。", .vue = "/components/icon" },
    .layout = .{ .title = "Flex 布局与文字", .group = "布局", .desc = "一维布局 Flex、分隔线 Separator、滚动区域 ScrollArea，以及标题 Heading 和正文 Text。", .vue = "/components/flex" },
});

const groups = [_][]const u8{ "基础", "布局", "演示" };

/// 这一页在 vue-tsx-pro 文档站里的路径（没有对应页时是 null）
pub fn vuePath(p: Page) ?[]const u8 {
    return info.get(p).vue;
}

/// 宿主每帧传进来的上下文（它的形状决定新编的 DLL 能不能换上）
pub const Ctx = struct {
    ui: *kit.Gui,
    /// `--tip`：一直显示提示（截图看浮层用）
    force_tip: bool = false,
    /// `--page <名字>`：一开始显示哪一页
    page: Page = .material,

    /// 热重载卸旧插件之前（宿主调）：清掉界面内核里指着插件代码和常量的东西
    pub fn pluginUnloading(c: *Ctx) void {
        c.ui.core.forgetPluginData();
    }
};

/// 文档站的状态（每个字段都要有默认值：换库时新字段用默认值）
pub const App = struct {
    /// 在导航里选过的页（没选过用 Ctx.page）
    page: ?Page = null,
    material: pages.material.State = .{},
};

pub fn update(app: *App, ctx: *Ctx) void {
    const g = ctx.ui;
    const page = app.page orelse ctx.page;
    const shell = g.flex(.{ .layout = .{ .width = .fill, .height = .fill } });
    defer shell.end();
    {
        const side = g.scrollArea(.{ .raw = .{ .width_px = 220 }, .layout = .{ .padding = .{ .all = .md }, .gap = .xxs, .shrink = .off } });
        defer side.end();
        _ = g.strong("zig-world 组件", .{ .layout = .{ .padding = .{ .x = .sm, .y = .xs } } });
        for (groups) |group| {
            _ = g.key(group.ptr).small(group, .{ .weight = .semibold, .tone = .muted, .layout = .{ .padding = .{ .x = .sm, .top = .md, .bottom = .xs } } });
            for (std.enums.values(Page)) |p| {
                if (!std.mem.eql(u8, info.get(p).group, group)) continue;
                const selected = p == page;
                const r = g.key(@intFromEnum(p)).button(info.get(p).title, .{
                    .variant = if (selected) .soft else .ghost,
                    .tone = if (selected) .accent else .neutral,
                    .layout = .{ .width = .fill, .justify = .start },
                });
                if (r.clicked) app.page = p;
            }
        }
    }
    g.separator(.{ .orientation = .vertical });
    {
        const content = g.scrollArea(.{ .layout = .{ .grow = .on, .min_width = .none, .padding = .{ .x = .xl, .y = .lg }, .gap = .lg } });
        defer content.end();
        _ = g.heading(1, info.get(page).title, .{});
        _ = g.text(info.get(page).desc, .{ .tone = .muted });
        switch (page) {
            .material => pages.material.render(&app.material, g, ctx.force_tip),
            .button => pages.button.render(g),
            .icon => pages.icon.render(g),
            .layout => pages.layout.render(g),
        }
    }
}

pub fn deinit(app: *App, ctx: *Ctx) void {
    pages.material.deinit(&app.material, ctx.ui);
}

// ───────────── 页面共用 ─────────────

/// 一节：二级标题 + 一句说明 + 放示例的框（暂时用 Card 当示例框）
pub fn section(g: *kit.Gui, title: []const u8, desc: []const u8) ui.Scope(kit.card) {
    _ = g.heading(2, title, .{});
    if (desc.len > 0) _ = g.text(desc, .{ .tone = .muted });
    return g.card(.{ .layout = .{ .padding = .{ .all = .lg }, .gap = .md, .width = .auto } });
}

/// 一排示例：横排、居中对齐、间距 md、放不下换行（参数里写的盖过这些）
pub fn row(g: *kit.Gui, p: kit.flex.Props) ui.Scope(kit.flex) {
    var q = p;
    if (q.layout.align_items == .unset) q.layout.align_items = .center;
    if (q.layout.gap == .unset) q.layout.gap = .md;
    if (q.layout.wrap == .unset) q.layout.wrap = .on;
    return g.flex(q);
}

/// 组件的属性表：自己的参数逐个列出（名字、类型、说明，取自组件的 Own 和 docs），透传的分组一行
pub fn propsTable(g: *kit.Gui, comptime C: type, comptime title: []const u8) void {
    _ = g.heading(3, title, .{});
    const tbl = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer tbl.end();
    inline for (@typeInfo(C.Own).@"struct".field_names, @typeInfo(C.Own).@"struct".field_types) |name, T| {
        const r = g.flex(.{ .layout = .{ .gap = .md, .align_items = .start } });
        defer r.end();
        _ = g.strong(name, .{ .raw = .{ .width_px = 180 }, .layout = .{ .shrink = .off } });
        _ = g.text(comptime shortType(T), .{ .tone = .muted, .raw = .{ .width_px = 120 }, .layout = .{ .shrink = .off } });
        _ = g.text(@field(C.docs, name), .{ .layout = .{ .grow = .on, .min_width = .none } });
    }
}

fn shortType(comptime T: type) []const u8 {
    const name = @typeName(T);
    const full = name[0 .. std.mem.indexOfScalar(u8, name, '(') orelse name.len];
    const dot = std.mem.lastIndexOfScalar(u8, full, '.') orelse return full;
    return full[dot + 1 ..];
}
