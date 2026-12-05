//! IDE 核心（docs/design/ide.md）：贡献点的登记表（命令、视图、编辑器、状态栏项，挂在插件作用域上）和工作台外壳。
//! 只依赖 core（kernel）、ui、kit；不碰窗口和 GPU，可以无头测试。
const registry = @import("registry.zig");
const shell_mod = @import("shell.zig");

pub const Registry = registry.Registry;
/// kernel 插件：提供 Registry 服务
pub const RegistryPlugin = registry.Plugin;
pub const Command = registry.Command;
pub const View = registry.View;
pub const Editor = registry.Editor;
pub const StatusItem = registry.StatusItem;
pub const ToolbarItem = registry.ToolbarItem;
pub const Tick = registry.Tick;
pub const Problem = registry.Problem;
pub const ProblemSource = registry.ProblemSource;
pub const ProblemQuery = registry.ProblemQuery;
pub const LibraryRoot = registry.LibraryRoot;
pub const Document = registry.Document;
pub const lfOnly = registry.lfOnly;
pub const Place = registry.Place;
pub const PlacePick = registry.PlacePick;
pub const OpenRequest = registry.OpenRequest;
pub const Draw = registry.Draw;
pub const Action = registry.Action;
pub const Bound = registry.Bound;
pub const Shell = shell_mod.Shell;
pub const shell = shell_mod.shell;
/// 文件类型图标（项目树、标签页、改动列表共用）
pub const file_icon = @import("file_icon.zig");
/// JetBrains 主题（Rider 主题包）→ 组件库的主题
pub const jetbrains_theme = @import("jetbrains_theme.zig");

// ───────────── 测试 ─────────────

const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const Scope = @import("core").kernel.Scope;
const testing = std.testing;

test {
    _ = file_icon;
    _ = jetbrains_theme;
}

/// 测试用的插件：一个命令、一个左侧视图、一个纯文本编辑器、一个状态栏项
const Fake = struct {
    runs: u32 = 0,
    closed: u32 = 0,
    const Text = struct { bytes: []u8 };

    fn refresh(self: *Fake, _: void) void {
        self.runs += 1;
    }
    fn outline(_: *Fake, g: *kit.Gui) void {
        _ = g.text("大纲内容", .{});
    }
    fn output(_: *Fake, g: *kit.Gui) void {
        _ = g.text("输出内容", .{});
    }
    fn status(_: *Fake, g: *kit.Gui) void {
        _ = g.text("第 1 行", .{ .size = .sm });
    }
    fn open(_: *anyopaque, gpa: std.mem.Allocator, _: []const u8, bytes: []const u8) anyerror!*anyopaque {
        const t = try gpa.create(Text);
        t.* = .{ .bytes = try gpa.dupe(u8, bytes) };
        return t;
    }
    fn draw(_: *anyopaque, g: *kit.Gui, doc: *Document) void {
        const t: *Text = @ptrCast(@alignCast(doc.state));
        // 同真的编辑器：取走要跳的位置、写下光标的行
        if (doc.takeGoto()) |p| doc.line = p[0];
        _ = g.text(t.bytes, .{});
        if (g.button("改一下", .{}).clicked) doc.dirty = true;
    }
    fn close(ctx: *anyopaque, gpa: std.mem.Allocator, state: *anyopaque) void {
        const self: *Fake = @ptrCast(@alignCast(ctx));
        self.closed += 1;
        const t: *Text = @ptrCast(@alignCast(state));
        gpa.free(t.bytes);
        gpa.destroy(t);
    }
};

test "IDE 外壳：拖工具窗口的边改侧栏宽和底部窗口高" {
    const gpa = testing.allocator;
    var reg: Registry = .init(gpa);
    defer reg.deinit();
    var fake: Fake = .{};
    var scope: Scope = .init(gpa, "fake");
    defer scope.deinit();
    try reg.addView(&scope, .{ .id = "outline", .title = "大纲", .draw = .of(&fake, Fake.outline) });
    try reg.addView(&scope, .{ .id = "output", .title = "输出", .location = .bottom, .draw = .of(&fake, Fake.output) });
    const D = struct {
        reg: *Registry,
        shell: Shell,
        fn build(g: *kit.Gui, d: *@This()) void {
            shell(g, d.reg, &d.shell);
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .reg = &reg, .shell = .{ .gpa = gpa, .left = "outline", .bottom = "output" } };
    defer d.shell.deinit(&reg);
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{ .width = 1000, .height = 700 });
    for (0..2) |_| try h.frame();
    // 两条拖动的边：横向拖的压在侧栏右边，纵向拖的压在底部窗口上边
    const Edges = struct {
        fn find(hh: anytype, cursor: ui.Cursor) ui.Box {
            for (hh.core().nodes.items, 0..) |n, i| if (n.props.input.cursor == cursor) return hh.arranged.?.boxes[i];
            unreachable;
        }
    };
    const side = Edges.find(&h, .resize_x);
    try testing.expectApproxEqAbs(@as(f32, 40 + 280), side.x + side.w / 2, 0.5);
    h.pointer.x, h.pointer.y = .{ side.x + side.w / 2, side.y + 100 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += 60;
    try h.frame();
    try testing.expectApproxEqAbs(@as(f32, 340), d.shell.side_width, 0.5);
    try h.release();
    const bottom = Edges.find(&h, .resize_y);
    h.pointer.x, h.pointer.y = .{ bottom.x + 300, bottom.y + bottom.h / 2 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.y -= 50;
    try h.frame();
    try testing.expectApproxEqAbs(@as(f32, 350), d.shell.bottom_height, 0.5);
    try h.release();
    // 太窄的夹在最小值
    const side2 = Edges.find(&h, .resize_x);
    h.pointer.x, h.pointer.y = .{ side2.x + side2.w / 2, side2.y + 100 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.x -= 900;
    try h.frame();
    try testing.expectApproxEqAbs(@as(f32, 120), d.shell.side_width, 0.5);
    try h.release();
}

test "IDE 外壳：导航历史（跳转前的位置进后退、Ctrl+Alt+← / →）、最近的文件、插件的跳转框、转到行" {
    const gpa = testing.allocator;
    var reg: Registry = .init(gpa);
    defer reg.deinit();
    var fake: Fake = .{};
    var scope: Scope = .init(gpa, "fake");
    defer scope.deinit();
    try reg.addEditor(&scope, .{ .id = "text", .ctx = &fake, .open = Fake.open, .draw = Fake.draw, .close = Fake.close });
    const D = struct {
        reg: *Registry,
        shell: Shell,
        fn build(g: *kit.Gui, d: *@This()) void {
            // 宿主的活：打开插件要的文件（测试里内容就是路径）
            const reqs = d.reg.takeOpenRequests();
            defer {
                for (reqs) |r| d.reg.gpa.free(r.path);
                d.reg.gpa.free(reqs);
            }
            for (reqs) |r| {
                if (!d.shell.focus(r.path, r.at)) {
                    d.shell.open(d.reg, r.path, r.path) catch {};
                    d.shell.docs.items[d.shell.active].goto = r.at;
                }
            }
            shell(g, d.reg, &d.shell);
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .reg = &reg, .shell = .{ .gpa = gpa } };
    defer d.shell.deinit(&reg);
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{ .width = 1000, .height = 700 });
    try d.shell.open(&reg, "a.txt", "a");
    try h.frame();
    // 在 a 的第 5 行（编辑器写的行列），跳到 b 的第 9 行
    d.shell.docs.items[0].line = 5;
    try h.frame();
    reg.requestOpenAt("b.txt", .{ 9, 1 });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), d.shell.nav_back.items.len);
    try testing.expectEqualStrings("a.txt", d.shell.nav_back.items[0].path);
    try testing.expectEqual(@as(u32, 5), d.shell.nav_back.items[0].line);
    // Ctrl+Alt+←：回到 a 的第 5 行；前进的历史里是 b
    try h.frameWith(.{ .edits = &.{.{ .key = .left, .word = true }}, .alt = true });
    try h.frame();
    try testing.expectEqualStrings("a.txt", d.shell.docs.items[d.shell.active].path);
    try testing.expectEqual(@as(usize, 1), d.shell.nav_forward.items.len);
    try testing.expectEqual(@as(usize, 0), d.shell.nav_back.items.len);
    try h.frameWith(.{ .edits = &.{.{ .key = .right, .word = true }}, .alt = true });
    try h.frame();
    try testing.expectEqualStrings("b.txt", d.shell.docs.items[d.shell.active].path);
    // 最近的文件：新的在前；Ctrl+E 弹出跳转框（不列当前这个）
    try testing.expectEqualStrings("b.txt", d.shell.recent.items[0]);
    try h.frameWith(.{ .hotkeys = &.{.parse("Ctrl+E")} });
    try h.frame();
    try testing.expect(d.shell.place_open);
    try testing.expectEqual(@as(usize, 1), d.shell.place.?.places.len);
    try testing.expectEqualStrings("a.txt", d.shell.place.?.places[0].path);
    // 插件的跳转框：选一项就打开并跳过去
    d.shell.place_open = false;
    try h.frame();
    reg.pickPlace("文件结构", &.{.{ .label = "main", .path = "c.txt", .line = 3 }});
    try h.frame();
    try h.frame();
    try h.click(.{ .role = .option, .text = "main" });
    try h.frame();
    try h.frame();
    try testing.expectEqualStrings("c.txt", d.shell.docs.items[d.shell.active].path);
    // 转到行：Ctrl+G 打开时焦点在输入框里，直接打“12:4”，确定后当前文档要跳到 12:4
    try h.frameWith(.{ .hotkeys = &.{.parse("Ctrl+G")} });
    try h.frame();
    try testing.expect(d.shell.goto_open);
    try h.typeText("12:4");
    try testing.expectEqualStrings("12:4", d.shell.goto_text.items);
    try h.click(.{ .role = .button, .text = "确定" });
    try testing.expect(!d.shell.goto_open);
    try testing.expectEqual([2]u32{ 12, 4 }, d.shell.docs.items[d.shell.active].goto.?);
}

test "IDE 外壳：工具窗口条开关左侧和底部窗口、Alt+数字；登记的命令按 IDEA 的顺序进菜单栏、快捷键触发；打开的文档是标签、有改动时标题前有圆点、Ctrl+F4 关掉；状态栏；插件作用域关了登记就撤掉" {
    const gpa = testing.allocator;
    var reg: Registry = .init(gpa);
    defer reg.deinit();
    var fake: Fake = .{};
    var scope: Scope = .init(gpa, "fake");
    defer scope.deinit();
    try reg.addCommand(&scope, .{ .command = .{ .id = "outline.refresh", .label = "刷新大纲", .group = "大纲", .hotkey = .parse("Ctrl+R") }, .run = .of(&fake, Fake.refresh) });
    try reg.addView(&scope, .{ .id = "outline", .title = "大纲", .icon = &kit.lucide.list_tree, .hotkey = .parse("Alt+7"), .draw = .of(&fake, Fake.outline) });
    try reg.addView(&scope, .{ .id = "output", .title = "输出", .icon = &kit.lucide.square_terminal, .location = .bottom, .draw = .of(&fake, Fake.output) });
    try reg.addEditor(&scope, .{ .id = "text", .ctx = &fake, .open = Fake.open, .draw = Fake.draw, .close = Fake.close });
    try reg.addStatus(&scope, .{ .id = "cursor", .side = .right, .draw = .of(&fake, Fake.status) });
    try testing.expectError(error.DuplicateContribution, reg.addView(&scope, .{ .id = "outline", .title = "x", .draw = .of(&fake, Fake.outline) }));

    const D = struct {
        reg: *Registry,
        shell: Shell,
        fn build(g: *kit.Gui, d: *@This()) void {
            shell(g, d.reg, &d.shell);
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .reg = &reg, .shell = .{ .gpa = gpa } };
    defer d.shell.deinit(&reg);
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{ .width = 1000, .height = 700 });
    try h.frame();
    // 没有文档：空状态；状态栏有登记的项；菜单栏有“大纲”“视图”“文件”
    _ = try h.get(.{ .component = "empty" });
    _ = try h.get(.{ .component = "text", .text = "第 1 行" });
    _ = try h.get(.{ .component = "button", .part = "root", .text = "大纲" });
    _ = try h.get(.{ .component = "button", .part = "root", .text = "视图" });
    // 活动栏：点“大纲”开侧栏，再点收起
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "text", .text = "大纲内容" }));
    try h.click(.{ .role = .button, .text = "大纲", .nth = 1 });
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "text", .text = "大纲内容" }));
    // 快捷键：登记的命令；工具窗口的 Alt+7 收起、再按打开
    try h.frameWith(.{ .hotkeys = &.{.parse("Ctrl+R")} });
    try testing.expectEqual(@as(u32, 1), fake.runs);
    try h.frameWith(.{ .hotkeys = &.{.parse("Alt+7")} });
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "text", .text = "大纲内容" }));
    try h.frameWith(.{ .hotkeys = &.{.parse("Alt+7")} });
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "text", .text = "大纲内容" }));
    // 工具窗口条下面一组是底部窗口：点了在编辑区下面打开，标题行的“隐藏”收起
    try h.click(.{ .role = .button, .text = "输出" });
    try h.frame();
    _ = try h.get(.{ .component = "text", .text = "输出内容" });
    try h.click(.{ .role = .button, .text = "隐藏", .nth = 1 });
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "text", .text = "输出内容" }));
    // 打开文档：标签是文件名，编辑器画内容；改了之后标题前有圆点
    try d.shell.open(&reg, "notes/a.txt", "你好");
    try h.frame();
    _ = try h.get(.{ .component = "text", .text = "你好" });
    _ = try h.get(.{ .role = .tab, .text = "a.txt" });
    try h.click(.{ .component = "button", .part = "root", .text = "改一下" });
    try h.frame();
    _ = try h.get(.{ .role = .tab, .text = "● a.txt" });
    // Ctrl+F4 关掉（同 IDEA）：编辑器的 close 被调
    try h.frameWith(.{ .hotkeys = &.{.parse("Ctrl+F4")} });
    try h.frame();
    try testing.expectEqual(@as(u32, 1), fake.closed);
    try testing.expectEqual(@as(usize, 0), d.shell.docs.items.len);
    // 宿主自绘窗口边框：菜单在标题栏里，标题栏的图标和活动栏的按钮上下对齐（中心同一个 x）
    d.shell.window.draw = true;
    try h.frame();
    try h.frame();
    try testing.expect(d.shell.window.chrome_root != null);
    const slot = try h.get(.{ .component = "title_bar", .part = "lead_icon" });
    const rail_button = try h.get(.{ .role = .button, .text = "大纲", .nth = 1 });
    try testing.expectApproxEqAbs(slot.box.x + slot.box.w / 2, rail_button.box.x + rail_button.box.w / 2, 0.5);
    // 长文档：编辑区的面板不被内容撑高（编辑器自己滚动），底边在窗口里
    const long = try gpa.alloc(u8, 400 * 2);
    defer gpa.free(long);
    for (0..400) |i| @memcpy(long[i * 2 ..][0..2], "x\n");
    try d.shell.open(&reg, "long.txt", long);
    try h.frame();
    try h.frame();
    const panel = try h.get(.{ .role = .tabpanel });
    try testing.expect(panel.box.y + panel.box.h <= 700);
    d.shell.close(&reg, d.shell.active);
    // 插件卸载：登记全部撤掉
    scope.close();
    try testing.expectEqual(@as(usize, 0), reg.commands.items.len + reg.views.items.len + reg.editors.items.len + reg.status.items.len + reg.toolbar.items.len);
    try h.frame();
}

test "IDE 外壳：标签右键菜单——关闭其他 / 左侧 / 右侧 / 未修改、固定的和有改动的不被批量关、固定的排前面、重新打开关闭的" {
    const gpa = testing.allocator;
    var reg: Registry = .init(gpa);
    defer reg.deinit();
    var scope: Scope = .init(gpa, "test");
    defer scope.deinit();
    const Plain = struct {
        fn open(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const u8) anyerror!*anyopaque {
            return @ptrFromInt(0x10);
        }
        fn draw(_: *anyopaque, _: *kit.Gui, _: *Document) void {}
        fn close(_: *anyopaque, _: std.mem.Allocator, _: *anyopaque) void {}
    };
    var dummy: u8 = 0;
    try reg.addEditor(&scope, .{ .id = "text", .ctx = &dummy, .open = Plain.open, .draw = Plain.draw, .close = Plain.close });
    const D = struct {
        reg: *Registry,
        shell: Shell,
        fn build(g: *kit.Gui, d: *@This()) void {
            shell(g, d.reg, &d.shell);
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .reg = &reg, .shell = .{ .gpa = gpa } };
    defer d.shell.deinit(&reg);
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{ .width = 1200, .height = 700 });
    for ([_][]const u8{ "a.txt", "b.txt", "c.txt", "d.txt", "e.txt" }) |p| try d.shell.open(&reg, p, "");
    const titles = struct {
        fn of(s: *const Shell, buf: []u8) []const u8 {
            var w: std.Io.Writer = .fixed(buf);
            for (s.docs.items) |x| w.writeAll(x.title[0..1]) catch {};
            return w.buffered();
        }
    }.of;
    var buf: [16]u8 = undefined;
    try h.frame();
    // c 上右键：关闭右侧 → a b c
    try h.rightClick(.{ .role = .tab, .text = "c.txt" });
    try h.frame();
    try h.click(.{ .role = .menuitem, .text = "关闭右侧标签页" });
    try h.frame();
    try testing.expectEqualStrings("abc", titles(&d.shell, &buf));
    // 固定 c：排到最前面、没有关闭按钮；b 有改动
    try h.rightClick(.{ .role = .tab, .text = "c.txt" });
    try h.frame();
    try h.click(.{ .role = .menuitem, .text = "固定标签页" });
    try h.frame();
    try testing.expectEqualStrings("cab", titles(&d.shell, &buf));
    d.shell.docs.items[2].dirty = true;
    try h.frame();
    // a 上「关闭其他」：c 固定、b 有改动，都留着
    try h.rightClick(.{ .role = .tab, .text = "a.txt" });
    try h.frame();
    try h.click(.{ .role = .menuitem, .text = "关闭其他标签页" });
    try h.frame();
    try testing.expectEqualStrings("cab", titles(&d.shell, &buf));
    // 「关闭未修改」：只关 a
    d.shell.tabOp(&reg, &g.core, .close_unmodified, 0);
    try testing.expectEqualStrings("cb", titles(&d.shell, &buf));
    // 重新打开关闭的：a 回来（宿主读文件，这里只看请求）
    d.shell.tabOp(&reg, &g.core, .reopen, 0);
    const req = reg.takeOpenRequests();
    defer {
        for (req) |r| gpa.free(r.path);
        gpa.free(req);
    }
    try testing.expectEqual(@as(usize, 1), req.len);
    try testing.expectEqualStrings("a.txt", req[0].path);
    // 关掉当前标签左边的：当前的还是同一个文档
    try d.shell.open(&reg, "z.txt", "");
    d.shell.active = 2;
    d.shell.close(&reg, 1);
    try testing.expectEqualStrings("z.txt", d.shell.docs.items[d.shell.active].title);
    scope.close();
}

test "IDE 外壳：切换主题的面板列出默认和主题包里的，选中就换上、这一帧 theme_changed；换回默认；不认得的名字报错" {
    const gpa = testing.allocator;
    var reg: Registry = .init(gpa);
    defer reg.deinit();
    const D = struct {
        reg: *Registry,
        shell: Shell,
        fn build(g: *kit.Gui, d: *@This()) void {
            shell(g, d.reg, &d.shell);
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .reg = &reg, .shell = .{ .gpa = gpa } };
    defer d.shell.deinit(&reg);
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{ .width = 1000, .height = 700 });
    try h.frame();
    d.shell.theme_picker = true;
    try h.frame();
    try h.frame();
    try testing.expect(h.count(.{ .component = "listbox", .part = "option_label" }) >= 21);
    try h.click(.{ .component = "listbox", .part = "option_label", .text = "Rider Dark" });
    try testing.expect(d.shell.theme != null);
    try testing.expectEqualStrings("Rider Dark", d.shell.theme_name);
    try testing.expectEqual(@as(ui.Rgba, 0x6C95EBFF), d.shell.theme.?.palette.get(.code_keyword));
    try d.shell.setTheme("");
    try testing.expect(d.shell.theme == null and d.shell.theme_changed);
    try h.frame();
    try testing.expect(!d.shell.theme_changed);
    try testing.expectError(error.UnknownTheme, d.shell.setTheme("没有这个"));
}
