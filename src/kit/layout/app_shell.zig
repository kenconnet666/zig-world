//! 应用外壳：顶栏、左侧栏（导航）、正文、右侧栏（本页目录），文档站与工具类应用的整窗骨架。对照 vue-tsx-pro patterns/AppShell。
//!
//!   var shell = g.appShell(.{});
//!   defer shell.end();
//!   {
//!       const b = shell.brand();         // 品牌格：有侧栏时和侧栏同宽，竖线接到顶
//!       defer b.end();
//!       _ = g.appShellBrand("zig-world", &kit.lucide.box, .{});
//!   }
//!   { const h = shell.header(); defer h.end(); ... }                   // 顶栏的其余内容：搜索、主题切换……
//!   if (shell.sidebar()) |s| { defer s.end(); ... }                    // 窄于 64rem 时返回 null（不显示）
//!   { const m = shell.main(); defer m.end(); ... }                     // 正文：自己滚动
//!   if (shell.aside()) |a| { defer a.end(); ... }                      // 窄于 80rem 时返回 null
//!
//! 各区按上面的顺序写（品牌、顶栏、侧栏、正文、右栏，不要的省掉）。尺寸同 vue-tsx-pro：顶栏 3rem、侧栏 16rem、右栏 14rem，
//! rem 是所在范围的基准字号（`text.rem`，默认 16px），响应式的断点也按它（`Core.viewportAtLeast`）。
//!
//! 和 vue-tsx-pro 的不同（桌面）：整个窗口就是外壳，页面不滚动，两侧栏和正文各自滚动（都是浮层滚动条）；顶栏不盖在正文上，
//! 半透明底色照样用（毛玻璃没有意义）。没做的（记下，用到时做）：窄屏时侧栏收进抽屉和打开它的按钮（等 Drawer）、
//! 侧栏收起成图标栏、全屏按钮（桌面上对应窗口全屏）、页脚、顶栏里的导航（NavBar）。
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");

pub const Part = enum {
    root,
    header,
    brand,
    header_content,
    body,
    sidebar,
    main,
    aside,
    pub const component = "app_shell";
};

/// 左侧栏现在显示不显示（组件按有没有侧栏和窗口宽度定，不是参数）
pub const Rail = enum { shown, hidden };

pub const Look = struct { rail: Rail = .shown };

pub const Own = struct {
    /// 有左侧栏（品牌格和侧栏同宽、竖线接到顶）
    sidebar: ?bool = null,
};

pub const docs = .{
    .sidebar = "有没有左侧栏（默认有）：有时品牌格和侧栏同宽、竖线一直接到顶栏顶端，顶栏的内容和正文的起始边对齐",
};

pub const Props = ui.PropsOf(@This());

/// 一条细边框（只画在某一边）
fn line(comptime sides: ui.Sides) ui.Border {
    return .{ .width = .xxs, .color = .border, .sides = sides };
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 整窗的界面基准文字：md、正文行高
        .root = .{ .layout = .{ .direction = .column, .width = .fill, .height = .fill }, .look = .{ .foreground = .text }, .text = .{ .size = .md, .line_height = .normal } },
        .header = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .md, .height = .bar, .shrink = .off, .padding = .{ .x = .lg } },
            .look = .{ .background = .surface_translucent, .border = line(.bottom) },
            .a11y = .{ .role = .banner },
        },
        .brand = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .shrink = .off, .min_width = .none } },
        .header_content = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .md, .grow = .on, .min_width = .none } },
        .body = .{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none } },
        .sidebar = .{
            .layout = .{ .direction = .column, .width = .sidebar, .shrink = .off, .overflow = .scroll_y, .padding = .{ .y = .xl, .x = .md } },
            .look = .{ .border = line(.right) },
            .a11y = .{ .role = .navigation },
        },
        .main = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .overflow = .scroll_y, .padding = .{ .all = .xl } }, .a11y = .{ .role = .main } },
        .aside = .{ .layout = .{ .direction = .column, .width = .aside, .shrink = .off, .overflow = .scroll_y, .padding = .{ .y = .xl, .x = .lg } }, .a11y = .{ .role = .complementary } },
    },
    .variants = .{
        // 有侧栏时：品牌格贴着起始边、和侧栏同宽，结束边的竖线和侧栏的接上；品牌格和顶栏内容之间隔开正文的内边距
        .rail = .{ .shown = .{
            .header = .{ .layout = .{ .padding = .{ .left = .none }, .gap = .xl } },
            .brand = .{ .layout = .{ .align_self = .stretch, .width = .sidebar, .padding = .{ .x = .lg } }, .look = .{ .border = line(.right) } },
        } },
    },
};

/// 外壳的作用域：各区按顺序打开（`var shell = g.appShell(.{}); defer shell.end();`）
pub const Shell = struct {
    g: *Gui,
    root: ui.El(Self),
    /// 现在开着的那一层（顶栏或主体）
    open: ?ui.El(Self) = null,
    stage: enum { start, header, body } = .start,
    wide: bool,
    main_id: u64 = 0,

    /// 顶栏里的品牌格
    pub fn brand(s: *Shell) ui.Scope(Self) {
        return s.section(.header, .brand);
    }

    /// 顶栏的其余内容（占满剩下的宽度）
    pub fn header(s: *Shell) ui.Scope(Self) {
        return s.section(.header, .header_content);
    }

    /// 左侧栏：窗口窄于 64rem 时不显示，返回 null（里面的代码不执行）
    pub fn sidebar(s: *Shell) ?ui.Scope(Self) {
        if (!s.wide) return null;
        return s.section(.body, .sidebar);
    }

    /// 正文：自己滚动
    pub fn main(s: *Shell) ui.Scope(Self) {
        const sc = s.section(.body, .main);
        s.main_id = sc.el.id();
        return sc;
    }

    /// 正文这个滚动容器的节点 id（本页目录按它算当前节、点了滚它）；`main()` 之后才有
    pub fn mainId(s: *const Shell) u64 {
        return s.main_id;
    }

    /// 右侧栏：窗口窄于 80rem 时不显示，返回 null
    pub fn aside(s: *Shell) ?ui.Scope(Self) {
        if (!s.g.core.viewportAtLeast(.page_xl)) return null;
        return s.section(.body, .aside);
    }

    pub fn end(s: *Shell) void {
        if (s.open) |o| o.close();
        s.root.close();
    }

    /// 切到这一层（顶栏 / 主体，没开就开、开着别的就先关），在里面开部件 p。
    /// 各区按部件名定 id：前面的区内容变了，后面的区的滚动位置、状态不受影响
    fn section(s: *Shell, comptime stage: @TypeOf(s.stage), comptime p: Part) ui.Scope(Self) {
        if (s.stage != stage) {
            if (s.open) |o| o.close();
            _ = s.g.core.key(@intFromEnum(if (stage == .header) Part.header else Part.body));
            s.open = s.root.child(if (stage == .header) .header else .body, "");
            s.stage = stage;
        }
        _ = s.g.core.key(@intFromEnum(p));
        return s.open.?.child(p, "").scope();
    }
};

const Self = @This();

pub fn appShell(g: *Gui, o: Props) Shell {
    const m = g.resolve(@This(), o);
    // 侧栏在 64rem 以上常驻（同 vue-tsx-pro breakpoints.lg）
    const wide = (m.sidebar orelse true) and g.core.viewportAtLeast(.page_lg);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .rail = if (wide) .shown else .hidden }));
    return .{ .g = g, .root = el, .wide = wide };
}

/// 顶栏的品牌：品牌色的标志（装饰）和产品名，点了回首页（返回的 clicked）。放在 AppShell 的品牌格里
pub const Brand = struct {
    pub const Part = enum {
        root,
        mark,
        label,
        pub const component = "app_shell_brand";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{ .base = .{
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .shrink = .off },
            .look = .{ .foreground = .text, .radius = .{ .all = .sm } },
            .text = .{ .weight = .semibold, .size = .lg, .wrap = .off },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .link },
            .states = .{ .focus = .{ .ring = .accent } },
        },
        .mark = mark: {
            var d = icon_mod.box;
            d.look.foreground = .accent_text;
            break :mark d;
        },
        .label = .{},
    } };
};

pub fn appShellBrand(g: *Gui, name: []const u8, mark: ?*const ui.Vector, o: Brand.Props) ui.Response {
    const m = g.resolve(Brand, o);
    const el = g.open(Brand, name, &m, g.recipeParts(@TypeOf(Brand.recipe), &Brand.recipe, .{}));
    defer el.close();
    const d: ui.KitDiv = .{ .a11y = .{ .label = name } };
    el.patchRoot(&d);
    if (mark) |v| el.vectorLeaf(.mark, v, null);
    el.leaf(.label, name);
    return el.response();
}

// ───────────── 测试 ─────────────

const std = @import("std");
const testing = std.testing;

const Demo = struct {
    /// 外壳这一范围换的基准字号（rem）
    rem: ui.TextSize = .unset,

    fn build(g: *Gui, d: *Demo) void {
        var shell = g.appShell(.{ .text = .{ .rem = d.rem } });
        defer shell.end();
        {
            const b = shell.brand();
            defer b.end();
            _ = g.appShellBrand("zig-world", &kit.lucide.box, .{});
        }
        {
            const h = shell.header();
            defer h.end();
            _ = g.text("搜索", .{});
        }
        if (shell.sidebar()) |s| {
            defer s.end();
            _ = g.text("导航", .{});
        }
        {
            const m = shell.main();
            defer m.end();
            _ = g.text("正文", .{});
        }
        if (shell.aside()) |a| {
            defer a.end();
            _ = g.text("目录", .{});
        }
    }
};

const test_theme: kit.Theme = .{};

test "外壳：顶栏 3rem、侧栏 16rem、右栏 14rem（rem 默认 16px），品牌格和侧栏同宽；窄窗口不显示两侧栏" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 1920, .height = 1080 });
    try h.frame();
    try testing.expectEqual(@as(f32, 48), (try h.get(.{ .component = "app_shell", .part = "header" })).box.h);
    const side = try h.get(.{ .component = "app_shell", .part = "sidebar" });
    try testing.expectEqual(@as(f32, 256), side.box.w);
    try testing.expectEqual(@as(f32, 48), side.box.y);
    try testing.expectEqual(@as(f32, 256), (try h.get(.{ .component = "app_shell", .part = "brand" })).box.w);
    const aside = try h.get(.{ .component = "app_shell", .part = "aside" });
    try testing.expectEqual(@as(f32, 224), aside.box.w);
    try testing.expectEqual(@as(f32, 1920 - 224), aside.box.x);
    const main = try h.get(.{ .component = "app_shell", .part = "main" });
    try testing.expectEqual(@as(f32, 256), main.box.x);
    try testing.expectEqual(@as(f32, 1920 - 256 - 224), main.box.w);
    // 顶栏只有下边线、侧栏只有右边线（占位 1px）
    try testing.expectEqual(ui.Sides.bottom, (try h.get(.{ .component = "app_shell", .part = "header" })).node.props.look.border.sides);
    try testing.expectEqual(ui.Sides.right, side.node.props.look.border.sides);

    // 1000 宽（小于 64rem）：两侧栏都不显示，品牌格不再和侧栏同宽
    var h2 = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 1000, .height = 700 });
    try h2.frame();
    try h2.frame();
    try testing.expectEqual(@as(usize, 0), h2.count(.{ .component = "app_shell", .part = "sidebar" }));
    try testing.expectEqual(@as(usize, 0), h2.count(.{ .component = "app_shell", .part = "aside" }));
    try testing.expectEqual(@as(f32, 0), (try h2.get(.{ .component = "app_shell", .part = "main" })).box.x);

    // 外壳这一范围把 rem 换成 md（14px）：顶栏 3rem = 42、侧栏 16rem = 224（响应式的断点仍按根的 rem）
    var d3: Demo = .{ .rem = .md };
    var h3 = ui.Harness(Gui, *Demo).init(&g, &d3, Demo.build, .{ .width = 1920, .height = 1080 });
    // 断点按上一帧的视口（上一帧是窄窗口）：第二帧才显示侧栏
    try h3.frame();
    try h3.frame();
    try testing.expectEqual(@as(f32, 42), (try h3.get(.{ .component = "app_shell", .part = "header" })).box.h);
    try testing.expectEqual(@as(f32, 224), (try h3.get(.{ .component = "app_shell", .part = "sidebar" })).box.w);
}
