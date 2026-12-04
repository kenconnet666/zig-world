//! IDE 的外壳（工作台）：菜单栏（登记的命令按 group 分成菜单）、活动栏（左侧视图的图标，点了开关侧栏）、侧栏、
//! 编辑区（打开的文档是标签，有改动的标题前有圆点）、底栏（底部视图）、状态栏；命令面板列出全部命令。
//! 快捷键由登记的命令和外壳自己的命令一起认（一张命令表）。
//!
//!   var shell: ide.Shell = .{ .gpa = gpa };
//!   defer shell.deinit(&registry);
//!   try shell.open(&registry, "src/main.zig", bytes);   // 宿主读文件，按扩展名选编辑器
//!   ide.shell(g, &registry, &shell);                    // 每帧
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const reg_mod = @import("registry.zig");
const Registry = reg_mod.Registry;
const Document = reg_mod.Document;

/// 外壳自己的命令（和登记的一起进命令表）
const builtin_commands = [_]kit.Command{
    .{ .id = "workbench.palette", .label = "显示所有命令", .icon = &kit.lucide.search, .hotkey = .parse("Ctrl+Shift+P"), .group = "视图", .in_inputs = true },
    .{ .id = "workbench.toggle_bottom", .label = "切换底栏", .hotkey = .parse("Ctrl+J"), .group = "视图", .in_inputs = true },
    .{ .id = "workbench.save", .label = "保存", .icon = &kit.lucide.save, .hotkey = .parse("Ctrl+S"), .group = "文件", .in_inputs = true },
    .{ .id = "workbench.close_editor", .label = "关闭编辑器", .hotkey = .parse("Ctrl+W"), .group = "文件", .in_inputs = true },
};

pub const Shell = struct {
    gpa: std.mem.Allocator,
    docs: std.ArrayList(Document) = .empty,
    /// 当前的文档（docs 的下标）
    active: usize = 0,
    /// 开着的左侧视图、底部视图（视图 id；null 是收起来）
    left: ?[]const u8 = null,
    bottom: ?[]const u8 = null,
    palette: bool = false,
    /// 侧栏宽（逻辑像素）
    side_width: f32 = 260,
    /// 要保存的文档（保存命令给的）：宿主取走、用编辑器的 contents 写盘、成功后清 dirty
    save_request: ?usize = null,
    /// 窗口标题栏（宿主自绘窗口边框时画，用户 2026-12-04 定）：菜单放在标题栏里（同 VS Code）
    window: Window = .{},

    pub const Window = struct {
        title: []const u8 = "zig-world",
        icon: *const ui.Vector = &kit.lucide.box,
        /// 宿主每帧填：要不要画标题栏（全屏时不画）、最大化了没有、能不能调大小
        draw: bool = false,
        maximized: bool = false,
        resizable: bool = true,
        /// 这一帧给宿主的：标题栏的节点（平台按它的拖动区、最大化按钮）、点了哪个窗口按钮
        chrome_root: ?u32 = null,
        action: ?kit.title_bar.Action = null,
    };

    /// 取走要保存的文档
    pub fn takeSave(s: *Shell) ?*Document {
        const i = s.save_request orelse return null;
        s.save_request = null;
        return if (i < s.docs.items.len) &s.docs.items[i] else null;
    }

    pub fn deinit(s: *Shell, reg: *Registry) void {
        while (s.docs.items.len > 0) s.close(reg, s.docs.items.len - 1);
        s.docs.deinit(s.gpa);
    }

    /// 已经开着就切过去（返回 true）；at 是要跳到的行列
    pub fn focus(s: *Shell, path: []const u8, at: ?[2]u32) bool {
        for (s.docs.items, 0..) |*d, i| if (std.mem.eql(u8, d.path, path)) {
            s.active = i;
            if (at) |p| d.goto = p;
            return true;
        };
        return false;
    }

    /// 打开一个文件（内容由宿主读好）：已经开着的切过去，否则按扩展名选编辑器、开一个新标签
    pub fn open(s: *Shell, reg: *Registry, path: []const u8, bytes: []const u8) !void {
        if (s.focus(path, null)) return;
        const e = reg.editorFor(path) orelse return error.NoEditor;
        const state = try e.open(e.ctx, s.gpa, path, bytes);
        errdefer e.close(e.ctx, s.gpa, state);
        const owned = try s.gpa.dupe(u8, path);
        errdefer s.gpa.free(owned);
        try s.docs.append(s.gpa, .{ .path = owned, .title = std.Io.Dir.path.basename(owned), .editor = e.id, .state = state });
        s.active = s.docs.items.len - 1;
    }

    /// 关掉一个文档（编辑器已经卸掉时只丢标签）
    pub fn close(s: *Shell, reg: *Registry, index: usize) void {
        const d = s.docs.orderedRemove(index);
        if (reg.editor(d.editor)) |e| e.close(e.ctx, s.gpa, d.state);
        s.gpa.free(d.path);
        if (s.active >= s.docs.items.len and s.active > 0) s.active = s.docs.items.len - 1;
    }
};

/// 活动栏的宽（逻辑像素）：标题栏左边放图标的一格也是这么宽，图标和下面的按钮上下对齐
const rail_px: f32 = 40;

/// 侧栏、活动栏的底和分隔线
const side_look: ui.Look = .{ .background = .surface_alt, .border = .{ .width = .xxs, .color = .border_muted, .sides = .right } };

/// 侧栏、底栏顶上的标题
fn panelTitle(g: *kit.Gui, title: []const u8) void {
    const box = g.flex(.{ .layout = .{ .padding = .{ .x = .md, .y = .sm } } });
    defer box.end();
    _ = g.text(title, .{ .size = .sm, .weight = .medium, .tone = .muted });
}

/// 画整个外壳；这一帧执行到的命令在里面调它们的 run
pub fn shell(g: *kit.Gui, reg: *Registry, s: *Shell) void {
    reg.active = if (s.active < s.docs.items.len) &s.docs.items[s.active] else null;
    if (reg.reveal) |id| {
        reg.reveal = null;
        if (reg.view(id)) |v| switch (v.location) {
            .left => s.left = v.id,
            .bottom => s.bottom = v.id,
        };
    }
    for (reg.ticks.items) |t| t.run.call({});
    const a = g.core.arena();
    // 一张命令表：登记的 + 外壳自己的（每帧现拼，身份是固定的 key）
    var list = std.ArrayList(kit.Command).initCapacity(a, reg.commands.items.len + builtin_commands.len) catch @panic("OOM");
    for (reg.commands.items) |c| list.appendAssumeCapacity(c.command);
    list.appendSliceAssumeCapacity(&builtin_commands);
    const cmds = g.commands(list.items, .{ .key = 0x1DE_5E11, .disabled = if (s.docs.items.len == 0) &.{ "workbench.close_editor", "workbench.save" } else &.{} });
    for (reg.commands.items) |c| if (cmds.ran(c.command.id)) c.run.call({});
    if (cmds.ran("workbench.palette")) s.palette = true;
    if (cmds.ran("workbench.toggle_bottom")) s.bottom = if (s.bottom != null) null else firstOf(reg, .bottom);
    if (cmds.ran("workbench.close_editor") and s.docs.items.len > 0) s.close(reg, s.active);
    if (cmds.ran("workbench.save") and s.docs.items.len > 0) s.save_request = s.active;

    const root = g.flex(.{ .layout = .{ .direction = .column, .width = .fill, .height = .fill, .min_height = .none } });
    defer root.end();
    topBar(g, s, cmds);
    {
        const row = g.flex(.{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none, .align_items = .stretch } });
        defer row.end();
        activityBar(g, reg, s);
        if (s.left) |id| if (reg.view(id)) |v| {
            _ = g.core.key(std.hash.Wyhash.hash(0, v.id));
            const side = g.flex(.{ .layout = .{ .direction = .column, .shrink = .off, .min_height = .none, .overflow = .clip }, .look = side_look, .raw = .{ .width_px = s.side_width } });
            defer side.end();
            panelTitle(g, v.title);
            v.draw.call(g);
        };
        editorArea(g, reg, s);
    }
    if (s.bottom) |id| if (reg.view(id)) |v| {
        _ = g.core.key(std.hash.Wyhash.hash(1, v.id));
        const panel = g.flex(.{ .layout = .{ .direction = .column, .shrink = .off, .min_height = .none, .overflow = .clip }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .top } }, .raw = .{ .height_px = 200 } });
        defer panel.end();
        panelTitle(g, v.title);
        v.draw.call(g);
    };
    statusBar(g, reg);
    if (g.commandPalette(&s.palette, cmds.paletteOptions(), .{ .hotkey = .{}, .trigger = false, .label = "命令", .placeholder = "输入命令名" }).picked) |id| cmds.run(id);
}

fn firstOf(reg: *const Registry, loc: reg_mod.Location) ?[]const u8 {
    for (reg.views.items) |v| if (v.location == loc) return v.id;
    return null;
}

/// 顶上一行：宿主自绘窗口边框时是标题栏（图标、菜单、标题和拖动区、窗口按钮），否则（全屏、无头测试）只是菜单栏
fn topBar(g: *kit.Gui, s: *Shell, cmds: kit.command.Commands) void {
    s.window.chrome_root = null;
    s.window.action = null;
    if (!s.window.draw) {
        const bar = g.toolbar("菜单栏", .{ .docked = .top, .variant = .surface, .size = .sm, .gap = .none });
        defer bar.end();
        menus(g, cmds);
        return;
    }
    var bar = g.key("window").titleBar(s.window.title, .{
        .icon = s.window.icon,
        .maximized = s.window.maximized,
        .resizable = s.window.resizable,
        .leading = true,
        .parts = &.{ .lead_icon = .{ .layout = .{ .padding = .{ .x = .none } }, .raw = .{ .width_px = rail_px } } },
    });
    s.window.chrome_root = bar.root.index;
    menus(g, cmds);
    bar.leadEnd();
    s.window.action = bar.end();
}

/// 菜单：命令按 group 分组，组按第一次出现的顺序；没有 group 的只在命令面板里
fn menus(g: *kit.Gui, cmds: kit.command.Commands) void {
    var seen: [16][]const u8 = undefined;
    var n: usize = 0;
    outer: for (cmds.list) |c| {
        const group = c.group orelse continue;
        for (seen[0..n]) |x| if (std.mem.eql(u8, x, group)) continue :outer;
        if (n == seen.len) break;
        seen[n] = group;
        n += 1;
    }
    for (seen[0..n], 0..) |group, i| {
        _ = g.core.key(i);
        const r = g.button(group, .{ .variant = .ghost, .tone = .neutral, .size = .sm });
        if (g.menu(r, .{})) |m| {
            defer m.end();
            for (cmds.list) |c| if (c.group) |cg| if (std.mem.eql(u8, cg, group)) {
                _ = g.core.key(std.hash.Wyhash.hash(0, c.id));
                _ = m.command(cmds, c.id);
            };
        }
    }
}

/// 活动栏：左侧视图的图标，点了开这个视图，再点收起侧栏
fn activityBar(g: *kit.Gui, reg: *Registry, s: *Shell) void {
    const bar = g.flex(.{ .layout = .{ .direction = .column, .align_items = .center, .gap = .xs, .padding = .{ .y = .xs }, .shrink = .off }, .look = side_look, .a11y = .{ .role = .toolbar, .label = "活动栏" }, .raw = .{ .width_px = rail_px } });
    defer bar.end();
    for (reg.views.items) |v| if (v.location == .left) {
        _ = g.core.key(std.hash.Wyhash.hash(0, v.id));
        const on = if (s.left) |id| std.mem.eql(u8, id, v.id) else false;
        const r = g.iconButton(v.title, v.icon, .{ .variant = if (on) .soft else .ghost, .tone = if (on) .accent else .neutral });
        g.tooltip(r, v.title, .{});
        if (r.clicked) s.left = if (on) null else v.id;
    };
}

/// 编辑区：打开的文档是标签（可关闭，有改动的标题前有圆点），当前标签的编辑器画在下面；没有文档时是空状态
fn editorArea(g: *kit.Gui, reg: *Registry, s: *Shell) void {
    const area = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none } });
    defer area.end();
    if (s.docs.items.len == 0) {
        g.empty(.{ .title = "没有打开的文件", .description = "从侧栏打开一个文件，或按 Ctrl+Shift+P 找命令" }).end();
        return;
    }
    var closed: ?usize = null;
    {
        // 面板的最小高度默认是内容高（同 CSS 的 min-height: auto）：不改的话编辑器被撑成全文高、再被外层裁掉，滚不动
        var t = g.tabs(usize, &s.active, .{ .label = "编辑器", .layout = .{ .grow = .on, .min_height = .none, .gap = .none }, .parts = &.{ .panel = .{ .layout = .{ .min_height = .none } } } });
        defer t.end();
        for (s.docs.items, 0..) |d, i| {
            _ = g.core.key(std.hash.Wyhash.hash(0, d.path));
            _ = t.tab(if (d.dirty) g.core.fmt("● {s}", .{d.title}) else d.title, i, .{ .closable = true });
        }
        if (t.panel(s.active)) |p| {
            defer p.end();
            const d = &s.docs.items[s.active];
            if (reg.editor(d.editor)) |e| e.draw(e.ctx, g, d) else _ = g.text("这个文档的编辑器已经卸载", .{ .tone = .muted });
        }
        closed = t.closed;
    }
    if (closed) |i| if (i < s.docs.items.len) s.close(reg, i);
}

/// 状态栏：左边、右边的项各按优先级从大到小往里排
fn statusBar(g: *kit.Gui, reg: *Registry) void {
    const bar = g.toolbar("状态栏", .{ .docked = .bottom, .variant = .surface, .size = .sm });
    defer bar.end();
    const a = g.core.arena();
    const items = a.dupe(reg_mod.StatusItem, reg.status.items) catch @panic("OOM");
    std.mem.sort(reg_mod.StatusItem, items, {}, struct {
        fn f(_: void, x: reg_mod.StatusItem, y: reg_mod.StatusItem) bool {
            return x.priority > y.priority;
        }
    }.f);
    for ([_]reg_mod.Side{ .left, .right }) |side| {
        if (side == .right) g.flex(.{ .layout = .{ .grow = .on } }).end();
        for (items) |it| if (it.side == side) {
            _ = g.core.key(std.hash.Wyhash.hash(0, it.id));
            it.draw.call(g);
        };
    }
}
