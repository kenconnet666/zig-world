//! 属性层层合并的测试：主题 → provider（外到内）→ 调用方 → 部件透传到子组件。
const std = @import("std");
const ui = @import("ui");
const kit = @import("root.zig");
const expectEqual = std.testing.expectEqual;

fn find(g: *kit.Gui, component: []const u8, part: []const u8, text: []const u8) *const ui.Node {
    for (g.nodes()) |*n| if (std.mem.eql(u8, n.component, component) and std.mem.eql(u8, n.part, part) and std.mem.eql(u8, n.text, text)) return n;
    std.debug.panic("没找到 {s}.{s}「{s}」", .{ component, part, text });
}

/// 跑一帧：build 是 `fn(*Gui, Ctx) void`
fn frame(g: *kit.Gui, ctx: anytype, comptime build: anytype) void {
    g.beginFrame(.{});
    build(g, ctx);
    g.endFrame();
}

const theme: kit.Theme = .{ .button = .{ .radius = .full, .layout = .{ .padding = .{ .x = .sm } } } };

const Form = struct {
    name: std.ArrayList(u8) = .empty,
    saved: u32 = 0,

    fn build(g: *kit.Gui, f: *Form) void {
        var c = g.card(.{ .title = "表单" });
        defer c.end();
        _ = g.textField("名称", &f.name, .{ .clearable = true });
        if (g.button("保存", .{}).clicked) f.saved += 1;
    }
};

test "组件状态：这一帧没取的在帧末释放（先调 deinit）；热重载清理后状态还在、接着用" {
    const Owned = struct {
        list: std.ArrayList(u8) = .empty,
        var freed: u32 = 0;
        pub fn deinit(s: *@This(), gpa: std.mem.Allocator) void {
            s.list.deinit(gpa);
            freed += 1;
        }
    };
    const D = struct {
        show: bool = true,
        fn build(g: *kit.Gui, d: *@This()) void {
            if (!d.show) return;
            const s = g.state(Owned, 0x51A7E, .{});
            if (s.list.items.len == 0) s.list.appendSlice(g.core.gpa, "已经写过") catch {};
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    frame(&g, &d, D.build);
    frame(&g, &d, D.build);
    try expectEqual(@as(u32, 1), g.core.states.count());
    // 热重载：状态和里面的数据都留着
    g.core.forgetPluginData();
    frame(&g, &d, D.build);
    try expectEqual(@as(u32, 1), g.core.states.count());
    try expectEqual(@as(u32, 0), Owned.freed);
    // 不再建：帧末释放、调了 deinit（testing.allocator 没有报泄漏）
    d.show = false;
    frame(&g, &d, D.build);
    try expectEqual(@as(u32, 0), g.core.states.count());
    try expectEqual(@as(u32, 1), Owned.freed);
}

test "记忆化子树：依赖没变时不执行、节点一样；悬停进来和离开的那一帧重建；里面的状态不被淘汰、按钮照样能点；依赖变了重建" {
    const D = struct {
        label: []const u8 = "保存",
        builds: u32 = 0,
        clicks: u32 = 0,
        fn build(g: *kit.Gui, d: *@This()) void {
            var c = g.card(.{});
            defer c.end();
            if (g.memo(.{d.label})) |m| {
                defer m.end();
                d.builds += 1;
                _ = g.state(u32, 0x3E3_7E57, 7);
                for (0..20) |i| _ = g.key(i).button("静态", .{});
                if (g.button(d.label, .{}).clicked) d.clicks += 1;
            }
            _ = g.text("外面", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 1200 });
    try h.frame();
    const nodes = g.nodes().len;
    const states = g.core.states.count();
    try h.frame();
    try h.frame();
    try expectEqual(@as(u32, 1), d.builds);
    try expectEqual(nodes, g.nodes().len);
    // 没执行的帧里子树的状态（按钮的延迟显示、自己的）照样留着
    try expectEqual(states, g.core.states.count());
    // 悬停到里面的按钮：重建；点一下：点击照样处理
    try h.click(.{ .component = "button", .text = "保存" });
    try expectEqual(@as(u32, 1), d.clicks);
    try std.testing.expect(d.builds > 1);
    // 在子树外面点一下（焦点也走了）：离开的那一帧重建，之后又复用
    const outside = try h.get(.{ .component = "text", .text = "外面" });
    h.pointer.x, h.pointer.y = outside.center();
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try h.frame();
    const settled = d.builds;
    try h.frame();
    try h.frame();
    try expectEqual(settled, d.builds);
    // 依赖变了：重建，文字是新的
    d.label = "提交";
    try h.frame();
    try expectEqual(settled + 1, d.builds);
    _ = try h.get(.{ .component = "button", .text = "提交" });
    try expectEqual(states, g.core.states.count());
}

test "无障碍树：按钮名字取自文字、里面的文字不重复进树；输入框有名字和值；焦点和变化" {
    const gpa = std.testing.allocator;
    var g: kit.Gui = .init(gpa, &theme, &kit.zh_cn);
    defer g.deinit();
    var form: Form = .{};
    defer form.name.deinit(gpa);
    var h = ui.Harness(kit.Gui, *Form).init(&g, &form, Form.build, .{});
    try h.frame();
    const trees: [2]*ui.a11y.Tree = .{ try .create(gpa), try .create(gpa) };
    defer for (trees) |tr| tr.release();
    try ui.a11y.build(trees[0], h.core(), &h.arranged.?, .{ 800, 600 }, h.interaction.focused);
    const tr = trees[0];

    const save_id = (try h.get(.{ .component = "button", .part = "root", .text = "保存" })).id();
    const save = tr.get(save_id).?;
    try expectEqual(.button, save.role);
    try std.testing.expectEqualStrings("保存", save.name);
    try std.testing.expect(save.actions.click and save.actions.focus);
    try expectEqual(ui.a11y.none, save.first_child); // 按钮里的文字并进了名字
    // 根是窗口，按钮挂在它下面（卡片、按钮组这些纯布局的容器折叠掉或者是 group）
    try expectEqual(.window, tr.root().?.role);
    var p = save.parent;
    var depth: usize = 1;
    while (p != 0) : (depth += 1) p = tr.nodes.items[p].parent;
    try std.testing.expect(depth <= 3);

    const input_id = (try h.get(.{ .component = "text_field", .part = "input" })).id();
    const input = tr.get(input_id).?;
    try expectEqual(.textbox, input.role);
    try std.testing.expectEqualStrings("名称", input.name);
    try std.testing.expectEqualStrings("", input.value.?);
    try std.testing.expect(input.actions.set_value and !input.actions.click);
    try expectEqual(@as(?u64, null), tr.focus);
    // 命中：按钮中心落在按钮上
    const c = (try h.get(.{ .component = "button", .part = "root", .text = "保存" })).center();
    try expectEqual(@as(?u64, save_id), tr.hitTest(c[0], c[1]));

    // 点输入框打字：焦点到输入框、值变了，多出清除按钮
    try h.click(.{ .component = "text_field", .part = "input" });
    try h.typeText("玄武岩");
    try h.frame();
    try ui.a11y.build(trees[1], h.core(), &h.arranged.?, .{ 800, 600 }, h.interaction.focused);
    try std.testing.expectEqualStrings("玄武岩", trees[1].get(input_id).?.value.?);
    try expectEqual(@as(?u64, input_id), trees[1].focus);
    var changes: std.ArrayList(ui.a11y.Change) = .empty;
    defer changes.deinit(gpa);
    try ui.a11y.diff(trees[0], trees[1], gpa, &changes);
    var saw_value = false;
    var saw_added = false;
    var saw_focus = false;
    for (changes.items) |ch| switch (ch) {
        .updated => |x| if (x.id == input_id and x.what.value) {
            saw_value = true;
        },
        .added => saw_added = true,
        .focus => |f| saw_focus = f.to == input_id,
        .removed => {},
    };
    try std.testing.expect(saw_value and saw_added and saw_focus);
    // 没变就没有变化
    changes.clearRetainingCapacity();
    try ui.a11y.diff(trees[1], trees[1], gpa, &changes);
    try expectEqual(@as(usize, 0), changes.items.len);
}

test "同标签的兄弟（两个没有标签的按钮组）id 不同、跨帧不变；无障碍树里按 id 都找得到" {
    const gpa = std.testing.allocator;
    var g: kit.Gui = .init(gpa, &theme, &kit.zh_cn);
    defer g.deinit();
    var h = ui.Harness(kit.Gui, void).init(&g, {}, struct {
        fn f(x: *kit.Gui, _: void) void {
            var c = x.card(.{ .title = "岩石材质" });
            defer c.end();
            {
                const group = x.buttonGroup(.{ .variant = .outline, .tone = .neutral });
                defer group.end();
                _ = x.button("保存", .{ .variant = .solid, .tone = .accent });
                _ = x.button("导出", .{ .loading = true });
            }
            _ = x.text("已保存", .{});
            {
                const group = x.buttonGroup(.{});
                defer group.end();
                _ = x.button("删除", .{});
            }
        }
    }.f, .{});
    try h.frame();
    const g1 = (try h.get(.{ .component = "button_group" })).id();
    const g2 = (try h.get(.{ .component = "button_group", .nth = 1 })).id();
    try std.testing.expect(g1 != g2);
    try h.frame();
    try expectEqual(g1, (try h.get(.{ .component = "button_group" })).id());
    try expectEqual(g2, (try h.get(.{ .component = "button_group", .nth = 1 })).id());
    const tr = try ui.a11y.Tree.create(gpa);
    defer tr.release();
    try ui.a11y.build(tr, h.core(), &h.arranged.?, .{ 800, 600 }, 0);
    try std.testing.expectEqualStrings("保存", tr.nodes.items[tr.get(g1).?.first_child].name);
    try std.testing.expectEqualStrings("删除", tr.nodes.items[tr.get(g2).?.first_child].name);
}

test "无头测试：点按钮、点输入框打字、Tab 到按钮用空格激活、点清除" {
    const gpa = std.testing.allocator;
    var g: kit.Gui = .init(gpa, &theme, &kit.zh_cn);
    defer g.deinit();
    var form: Form = .{};
    defer form.name.deinit(gpa);
    var h = ui.Harness(kit.Gui, *Form).init(&g, &form, Form.build, .{});
    try h.frame();
    try h.click(.{ .component = "button", .text = "保存" });
    try expectEqual(@as(u32, 1), form.saved);
    // 悬停在按钮上：按钮根标记了 hovered
    try std.testing.expect((try h.get(.{ .component = "button", .text = "保存" })).node.flags.hovered);

    try h.click(.{ .component = "text_field", .part = "input" });
    try h.typeText("玄武岩");
    try std.testing.expectEqualStrings("玄武岩", form.name.items);
    // 有字了才出现清除按钮
    try h.frame();
    try expectEqual(@as(usize, 1), h.count(.{ .component = "button", .part = "root", .text = "清空" }));

    // Tab：输入框 → 清除 → 保存；空格等于点击
    try h.press(.tab);
    try h.press(.tab);
    try std.testing.expectEqualStrings("保存", h.focused().?.node.text);
    try h.press(.space);
    try expectEqual(@as(u32, 2), form.saved);

    try h.click(.{ .component = "button", .text = "清空" });
    try expectEqual(@as(usize, 0), form.name.items.len);
}

test "主题 < provider < 调用方，provider 嵌套时内层盖外层，作用域结束后恢复" {
    var g: kit.Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    frame(&g, {}, struct {
        fn f(x: *kit.Gui, _: void) void {
            const outer = x.provider(.{ .button = .{ .variant = .ghost, .layout = .{ .padding = .{ .x = .xl } } } });
            {
                const inner = x.provider(.{ .button = .{ .tone = .danger } });
                defer inner.end();
                _ = x.button("内层", .{});
                _ = x.button("显式", .{ .variant = .solid, .layout = .{ .padding = .{ .all = .none } } });
            }
            _ = x.button("外层", .{});
            outer.end();
            _ = x.button("之后", .{});
        }
    }.f);
    const a = find(&g, "button", "root", "内层").props;
    try expectEqual(ui.Color.danger_text, a.look.foreground); // ghost（外层）+ danger（内层）
    try expectEqual(ui.Color.transparent, a.look.background);
    try expectEqual(ui.Radius.full, a.look.radius.all); // 主题
    try expectEqual(ui.Space.xl, a.layout.padding.get(.left)); // provider 盖过主题的 sm
    const b = find(&g, "button", "root", "显式").props;
    try expectEqual(ui.Color.danger, b.look.background); // 显式 solid + 内层 danger
    try expectEqual(ui.Space.none, b.layout.padding.get(.left)); // 显式的 all 盖掉 provider 的 x
    const c = find(&g, "button", "root", "外层").props;
    try expectEqual(ui.Color.accent_text, c.look.foreground); // 内层结束：ghost + 默认 accent
    const d = find(&g, "button", "root", "之后").props;
    try expectEqual(ui.Color.accent, d.look.background); // 外层也结束：回到 solid
    try expectEqual(ui.Space.sm, d.layout.padding.get(.left)); // 主题
    try expectEqual(ui.Role.button, d.a11y.role); // 受管的角色一直在
}

test "按钮组就是 provider：组里的按钮继承外观，自己写的优先，组关闭后不再生效" {
    var g: kit.Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    frame(&g, {}, struct {
        fn f(x: *kit.Gui, _: void) void {
            const group = x.buttonGroup(.{ .variant = .outline, .tone = .neutral });
            _ = x.button("继承", .{});
            _ = x.button("自己写", .{ .tone = .accent });
            group.end();
            _ = x.button("组外", .{});
        }
    }.f);
    try expectEqual(ui.Color.neutral_border, find(&g, "button", "root", "继承").props.look.border.color);
    try expectEqual(ui.Color.accent_border, find(&g, "button", "root", "自己写").props.look.border.color);
    try expectEqual(ui.Color.accent, find(&g, "button", "root", "组外").props.look.background);
}

test "图标和转圈：没有 label 时对读屏隐藏；给了 label 是图片 / 状态；默认 1em 见方、转圈的部件在转" {
    const gpa = std.testing.allocator;
    var g: kit.Gui = .init(gpa, &theme, &kit.zh_cn);
    defer g.deinit();
    var h = ui.Harness(kit.Gui, void).init(&g, {}, struct {
        fn f(x: *kit.Gui, _: void) void {
            x.icon(&kit.lucide.search, .{});
            x.icon(&kit.lucide.trash_2, .{ .label = "删除", .tone = .danger });
            x.spinner(.{ .label = "正在加载" });
        }
    }.f, .{});
    try h.frame();
    const plain = try h.get(.{ .component = "icon" });
    try expectEqual(ui.Switch.on, plain.node.props.a11y.hidden);
    try std.testing.expect(plain.node.vector == &kit.lucide.search);
    // 1em：默认字号 14（无头工具的 scale 是 1）
    try expectEqual(@as(f32, 14), plain.box.w);
    try expectEqual(@as(f32, 14), plain.box.h);
    const named = try h.get(.{ .component = "icon", .text = "删除" });
    try expectEqual(ui.Role.image, named.node.props.a11y.role);
    try expectEqual(ui.Switch.off, named.node.props.a11y.hidden);
    try expectEqual(ui.Color.danger_text, named.node.props.look.foreground);
    const sp = try h.get(.{ .component = "spinner", .part = "root" });
    try expectEqual(ui.Role.status, sp.node.props.a11y.role);
    try std.testing.expectEqualStrings("正在加载", sp.node.props.a11y.label.?);
    const spin = try h.get(.{ .component = "spinner", .part = "icon" });
    try expectEqual(ui.Switch.on, spin.node.props.motion.spin);
    try std.testing.expect(spin.node.vector == &kit.lucide.loader_circle);
}

test "排版和文字：Flex 的 grow / 分布，Separator 一条线和带文字的，Heading 按级别的字号，Text 继承、Strong / Small 的默认" {
    const gpa = std.testing.allocator;
    var g: kit.Gui = .init(gpa, &theme, &kit.zh_cn);
    defer g.deinit();
    var h = ui.Harness(kit.Gui, void).init(&g, {}, struct {
        fn f(x: *kit.Gui, _: void) void {
            const col = x.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .width = .fill } });
            defer col.end();
            _ = x.heading(1, "标题一", .{});
            _ = x.heading(3, "标题三", .{ .size = .lg });
            {
                const row = x.flex(.{ .layout = .{ .justify = .evenly } });
                defer row.end();
                _ = x.text("左", .{});
                _ = x.text("右", .{});
            }
            {
                const row = x.flex(.{});
                defer row.end();
                const filler = x.flex(.{ .grow = true });
                filler.end();
                _ = x.strong("粗", .{});
            }
            x.separator(.{});
            x.separator(.{ .label = "或者" });
            {
                // 父容器写了字号：Text 继承，Small 自己是 xs
                const p = x.flex(.{ .text = .{ .size = .lg } });
                defer p.end();
                _ = x.small("小", .{});
                _ = x.text("继承", .{});
            }
        }
    }.f, .{});
    try h.frame();
    const t = std.testing;
    const arr = h.arranged.?;
    // 字号：H1 30、H3 改成 lg 16；Strong semibold；Small xs 12；Text 继承父容器的 lg 16
    try t.expectEqual(@as(f32, 30), arr.font_px[(try h.get(.{ .component = "heading", .text = "标题一" })).index]);
    try t.expectEqual(@as(f32, 16), arr.font_px[(try h.get(.{ .component = "heading", .text = "标题三" })).index]);
    try t.expectEqual(ui.Role.heading, (try h.get(.{ .component = "heading", .text = "标题一" })).node.props.a11y.role);
    try t.expectEqual(ui.Weight.semibold, (try h.get(.{ .component = "text", .text = "粗" })).node.props.text.weight);
    try t.expectEqual(@as(f32, 12), arr.font_px[(try h.get(.{ .component = "text", .text = "小" })).index]);
    try t.expectEqual(@as(f32, 16), arr.font_px[(try h.get(.{ .component = "text", .text = "继承" })).index]);
    // evenly：三段空隙一样大
    const l = try h.get(.{ .component = "text", .text = "左" });
    const r = try h.get(.{ .component = "text", .text = "右" });
    const row_box = arr.boxes[l.node.parent];
    const gap0 = l.box.x - row_box.x;
    const gap1 = r.box.x - (l.box.x + l.box.w);
    try t.expect(@abs(gap0 - gap1) <= 1);
    // grow：占满剩余，把"粗"推到最右
    const s = try h.get(.{ .component = "text", .text = "粗" });
    try t.expect(@abs((s.box.x + s.box.w) - (arr.boxes[s.node.parent].x + arr.boxes[s.node.parent].w)) <= 1);
    // 分隔线：1 像素高、占满宽、对读屏隐藏；带文字的两段线夹着文字
    const line = try h.get(.{ .component = "separator", .part = "root", .text = "" });
    try t.expectEqual(@as(f32, 1), line.box.h);
    try t.expectEqual(ui.Switch.on, line.node.props.a11y.hidden);
    const labelled = try h.get(.{ .component = "separator", .part = "root", .text = "或者" });
    try t.expect(labelled.box.h > 1);
    const before = try h.get(.{ .component = "separator", .part = "line_before" });
    const label = try h.get(.{ .component = "separator", .part = "label" });
    try t.expectEqual(@as(f32, 1), before.box.h);
    try t.expect(before.box.x + before.box.w <= label.box.x);
}

test "部件透传到子组件：输入框的 clear 是 Button，能一路改到按钮的 icon 部件" {
    var g: kit.Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(std.testing.allocator);
    try name.appendSlice(std.testing.allocator, "玄武岩");
    frame(&g, &name, struct {
        fn f(x: *kit.Gui, n: *std.ArrayList(u8)) void {
            _ = x.textField("名称", n, .{
                .clearable = true,
                // 输入框给清空按钮的是次要色（同 vue-tsx-pro），调用方要换颜色就直接改它的 look
                .parts = &.{ .clear = .{ .tone = .danger, .look = .{ .foreground = .danger_text }, .parts = &.{ .icon = .{ .look = .{ .foreground = .danger_text } } } } },
            });
        }
    }.f);
    const clear = find(&g, "button", "root", "清空").props;
    try expectEqual(ui.Color.danger_text, clear.look.foreground); // 调用方的 look 盖过输入框给的次要色
    try expectEqual(ui.Color.transparent, clear.look.background); // 组件给的默认：ghost
    try expectEqual(ui.Space.none, clear.layout.padding.get(.left)); // 输入框配方里 clear 部件的 Div 盖过主题的 sm
    try expectEqual(ui.Radius.full, clear.look.radius.all); // 按钮自己的主题照样生效
    try expectEqual(ui.Role.button, clear.a11y.role);
    const icon = find(&g, "button", "icon", "").props;
    try expectEqual(ui.Color.danger_text, icon.look.foreground); // 透传了两层
}
