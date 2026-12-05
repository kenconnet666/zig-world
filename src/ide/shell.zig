//! IDE 的外壳（工作台），布局和习惯同 IntelliJ IDEA 新界面（用户 2026-12-04 定）：
//! - 标题栏：logo、菜单（登记的命令按 group 分成菜单，顺序同 IDEA）、标题和拖动区、主工具栏（插件登记，如运行小部件）、窗口按钮；
//! - 左边的工具窗口条：上面一组开关侧栏里的左侧窗口，下面一组开关编辑区下面的底部窗口；工具窗口可以有 Alt+数字的快捷键；
//! - 编辑区（打开的文档是标签，有改动的标题前有圆点）、状态栏；查找动作（Ctrl+Shift+A）列出全部命令。
//! 快捷键由登记的命令、工具窗口和外壳自己的命令一起认（一张命令表）。
//!
//!   var shell: ide.Shell = .{ .gpa = gpa };
//!   defer shell.deinit(&registry);
//!   try shell.open(&registry, "src/main.zig", bytes);   // 宿主读文件，按扩展名选编辑器
//!   ide.shell(g, &registry, &shell);                    // 每帧
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const reg_mod = @import("registry.zig");
const file_icon = @import("file_icon.zig");
const jetbrains_theme = @import("jetbrains_theme.zig");
const Registry = reg_mod.Registry;
const Document = reg_mod.Document;

/// 外壳自己的命令（和登记的一起进命令表）。快捷键同 IntelliJ IDEA 的 Windows 默认键位（用户 2026-12-04 定：界面按 IDEA 的习惯）
const builtin_commands = [_]kit.Command{
    .{ .id = "workbench.palette", .label = "查找动作", .icon = &kit.lucide.search, .hotkey = .parse("Ctrl+Shift+A"), .group = "帮助", .in_inputs = true },
    .{ .id = "workbench.hide_tool_windows", .label = "隐藏所有工具窗口", .icon = &kit.lucide.panel_bottom, .hotkey = .parse("Ctrl+Shift+F12"), .group = "窗口", .in_inputs = true },
    .{ .id = "workbench.save", .label = "保存", .icon = &kit.lucide.save, .hotkey = .parse("Ctrl+S"), .group = "文件", .in_inputs = true },
    .{ .id = "workbench.close_editor", .label = "关闭标签页", .icon = &kit.lucide.x, .hotkey = .parse("Ctrl+F4"), .group = "窗口", .in_inputs = true },
    // 标签页操作（同 IDEA 标签上的右键菜单）：命令表里的作用于当前标签，右键菜单作用于点的那个
    .{ .id = "workbench.close_others", .label = "关闭其他标签页", .group = "窗口", .in_inputs = true },
    .{ .id = "workbench.close_all", .label = "关闭所有标签页", .group = "窗口", .in_inputs = true },
    .{ .id = "workbench.close_unmodified", .label = "关闭未修改标签页", .group = "窗口", .in_inputs = true },
    .{ .id = "workbench.close_left", .label = "关闭左侧标签页", .group = "窗口", .in_inputs = true },
    .{ .id = "workbench.close_right", .label = "关闭右侧标签页", .group = "窗口", .in_inputs = true },
    .{ .id = "workbench.pin_tab", .label = "固定 / 取消固定标签页", .icon = &kit.lucide.pin, .group = "窗口", .in_inputs = true },
    .{ .id = "workbench.reopen_closed", .label = "重新打开关闭的标签页", .icon = &kit.lucide.rotate_ccw, .hotkey = .parse("Ctrl+Shift+T"), .group = "窗口", .in_inputs = true },
    .{ .id = "workbench.copy_path", .label = "复制路径", .icon = &kit.lucide.copy, .hotkey = .parse("Ctrl+Shift+C"), .group = "编辑", .in_inputs = false },
    .{ .id = "workbench.copy_name", .label = "复制文件名", .group = "编辑", .in_inputs = true },
    // 导航（同 IDEA 的 Windows 默认键位）：后退 / 前进是 Ctrl+Alt+← / →（方向键不进快捷键表，外壳从编辑键里认）
    .{ .id = "workbench.recent", .label = "最近的文件", .icon = &kit.lucide.clock, .hotkey = .parse("Ctrl+E"), .group = "视图", .in_inputs = true },
    .{ .id = "workbench.goto_line", .label = "转到行:列…", .icon = &kit.lucide.corner_down_right, .hotkey = .parse("Ctrl+G"), .group = "导航", .in_inputs = true },
    .{ .id = "workbench.back", .label = "后退（Ctrl+Alt+←）", .icon = &kit.lucide.arrow_left, .group = "导航", .in_inputs = true },
    .{ .id = "workbench.forward", .label = "前进（Ctrl+Alt+→）", .icon = &kit.lucide.arrow_right, .group = "导航", .in_inputs = true },
    // IDEA 在“视图 | 快速切换方案”里换主题
    .{ .id = "workbench.theme", .label = "切换主题…", .icon = &kit.lucide.palette, .group = "视图", .in_inputs = true },
};

/// 菜单栏的顺序（同 IDEA）；不在表里的组接在后面，按第一次出现的顺序
pub const menu_order = [_][]const u8{ "文件", "编辑", "视图", "导航", "代码", "重构", "构建", "运行", "工具", "Git", "窗口", "帮助" };

/// 视图的快捷键拼成的命令：id 是这个前缀加视图 id
const view_command_prefix = "view.toggle:";

pub const Shell = struct {
    gpa: std.mem.Allocator,
    docs: std.ArrayList(Document) = .empty,
    /// 当前的文档（docs 的下标）
    active: usize = 0,
    /// 开着的左侧视图、底部视图（视图 id；null 是收起来）
    left: ?[]const u8 = null,
    bottom: ?[]const u8 = null,
    palette: bool = false,
    /// 侧栏宽、底部工具窗口高（逻辑像素）
    side_width: f32 = 280,
    bottom_height: f32 = 300,
    /// 正在拖的工具窗口边：哪一条、按下时的尺寸和指针位置（逻辑像素）
    drag: ?Drag = null,
    /// 要保存的文档（保存命令给的）：宿主取走、用编辑器的 contents 写盘、成功后清 dirty
    save_request: ?usize = null,
    /// 窗口标题栏（宿主自绘窗口边框时画，用户 2026-12-04 定）：菜单放在标题栏里（同 VS Code）
    window: Window = .{},
    /// 界面主题（JetBrains 主题包，jetbrains_theme.zig）：null 是默认主题（跟随系统的亮 / 暗）。应用每帧交给宿主（ctx.loaded_theme）
    theme: ?*kit.LoadedTheme = null,
    /// 当前主题的名字（"" 是默认）；换了主题的那一帧 theme_changed 为真（应用记进设置）
    theme_name: []const u8 = "",
    theme_changed: bool = false,
    theme_picker: bool = false,
    /// 换下来的主题晚一帧释放（宿主这一帧画画还用着它的调色板）
    theme_retired: ?*kit.LoadedTheme = null,
    /// 主题包的列表（第一次用到时读，名字在自己的 arena 里）
    theme_list: ?ThemeList = null,
    /// 导航历史（IDEA 的后退 / 前进）：跳转（跳到定义、点问题、切标签……）之前的位置进 nav_back
    nav_back: std.ArrayList(Spot) = .empty,
    nav_forward: std.ArrayList(Spot) = .empty,
    /// 上一帧光标在哪（当前文档和行列）
    here: ?Spot = null,
    /// 这次跳转是后退 / 前进自己发起的：不再记进历史
    navigating: bool = false,
    /// 最近看过的文件（新的在前，Ctrl+E）
    recent: std.ArrayList([]u8) = .empty,
    /// 跳转框（插件的 Registry.pickPlace、最近的文件）：开着时的标题和项（内容在登记表的 pick_arena 里）
    place_open: bool = false,
    place: ?reg_mod.PlacePick = null,
    /// 转到行（Ctrl+G）：对话框开着、填的“行[:列]”
    goto_open: bool = false,
    goto_text: std.ArrayList(u8) = .empty,
    /// 关掉的标签（新的在后）：「重新打开关闭的标签页」按原来的位置打开
    closed_tabs: std.ArrayList(Spot) = .empty,

    pub const Spot = struct { path: []u8, line: u32, column: u32 };
    const recent_max = 30;
    const nav_max = 100;

    const ThemeList = struct { arena: std.heap.ArenaAllocator, entries: []const jetbrains_theme.Entry };

    /// 主题包里的主题
    pub fn themes(s: *Shell) []const jetbrains_theme.Entry {
        if (s.theme_list == null) {
            var arena: std.heap.ArenaAllocator = .init(s.gpa);
            const entries = jetbrains_theme.list(arena.allocator()) catch &.{};
            s.theme_list = .{ .arena = arena, .entries = entries };
        }
        return s.theme_list.?.entries;
    }

    /// 换主题：名字是主题包里的（"Rider Dark"），"" 是默认主题；没有这个名字是 error.UnknownTheme
    pub fn setTheme(s: *Shell, name: []const u8) !void {
        var next: ?*kit.LoadedTheme = null;
        var next_name: []const u8 = "";
        if (name.len > 0) {
            const e = for (s.themes()) |e| {
                if (std.mem.eql(u8, e.name, name)) break e;
            } else return error.UnknownTheme;
            next = try jetbrains_theme.load(s.gpa, e.index);
            next_name = e.name;
        }
        if (s.theme_retired) |r| r.destroy();
        s.theme_retired = s.theme;
        s.theme = next;
        s.theme_name = next_name;
        s.theme_changed = true;
    }

    pub const Window = struct {
        title: []const u8 = "zig-world",
        /// 应用的 logo（Lucide 的 square-code，品牌色）
        icon: *const ui.Vector = &kit.lucide.square_code,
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
        if (s.theme) |t| t.destroy();
        if (s.theme_retired) |t| t.destroy();
        if (s.theme_list) |*l| l.arena.deinit();
        for ([_]*std.ArrayList(Spot){ &s.nav_back, &s.nav_forward }) |list| {
            for (list.items) |sp| s.gpa.free(sp.path);
            list.deinit(s.gpa);
        }
        if (s.here) |h| s.gpa.free(h.path);
        for (s.recent.items) |p| s.gpa.free(p);
        s.recent.deinit(s.gpa);
        s.goto_text.deinit(s.gpa);
        for (s.closed_tabs.items) |sp| s.gpa.free(sp.path);
        s.closed_tabs.deinit(s.gpa);
    }

    /// 标签页操作（右键菜单和命令表共用）
    pub const TabOp = enum { close, close_others, close_all, close_unmodified, close_left, close_right, pin, copy_path, copy_name, reopen };

    /// 对第 index 个标签做 op。批量关闭不关固定的和有改动的（自己定的：免得丢掉没存的修改）
    pub fn tabOp(s: *Shell, reg: *Registry, core: *ui.Core, op: TabOp, index: usize) void {
        if (op == .reopen) return s.reopenClosed(reg);
        if (index >= s.docs.items.len) return;
        switch (op) {
            .close => return s.close(reg, index),
            .pin => return s.togglePin(index),
            .copy_path => return core.copyText(s.docs.items[index].path),
            .copy_name => return core.copyText(std.Io.Dir.path.basename(s.docs.items[index].path)),
            else => {},
        }
        // 批量关闭：记住目标和当前文档的指针身份（路径），关完按路径找回当前的
        const target_path = s.docs.items[index].path;
        const active_path = s.docs.items[s.active].path;
        var keep_active = true;
        var i = s.docs.items.len;
        while (i > 0) {
            i -= 1;
            const d = &s.docs.items[i];
            if (d.pinned or d.dirty) continue;
            const is_target = d.path.ptr == target_path.ptr;
            const go = switch (op) {
                .close_others => !is_target,
                .close_all, .close_unmodified => true,
                .close_left => i < index,
                .close_right => i > index,
                else => unreachable,
            };
            if (!go) continue;
            if (d.path.ptr == active_path.ptr) keep_active = false;
            s.closeAt(reg, i);
        }
        // 当前文档还在就留在它上面，不在了就落到目标上（目标也关了就是最后一个）
        const want = if (keep_active) active_path else target_path;
        s.active = for (s.docs.items, 0..) |d, k| {
            if (d.path.ptr == want.ptr) break k;
        } else s.docs.items.len -| 1;
    }

    /// 固定 / 取消固定：固定的挪到已固定的后面，取消的挪到未固定的最前面（同 IDEA）
    fn togglePin(s: *Shell, index: usize) void {
        const active_path = s.docs.items[s.active].path;
        var d = s.docs.orderedRemove(index);
        d.pinned = !d.pinned;
        var at: usize = 0;
        while (at < s.docs.items.len and s.docs.items[at].pinned) at += 1;
        s.docs.insertAssumeCapacity(at, d);
        for (s.docs.items, 0..) |x, k| if (x.path.ptr == active_path.ptr) {
            s.active = k;
        };
    }

    /// 打开最近关掉的标签（按关时的行列）
    fn reopenClosed(s: *Shell, reg: *Registry) void {
        const sp = s.closed_tabs.pop() orelse return;
        defer s.gpa.free(sp.path);
        reg.requestOpenAt(sp.path, .{ sp.line, sp.column });
    }

    /// 后退 / 前进：从一边的历史取一个位置跳过去，现在的位置放进另一边
    fn navigate(s: *Shell, reg: *Registry, back: bool) void {
        const from = if (back) &s.nav_back else &s.nav_forward;
        const to = if (back) &s.nav_forward else &s.nav_back;
        const spot = from.pop() orelse return;
        defer s.gpa.free(spot.path);
        if (s.here) |h| if (s.gpa.dupe(u8, h.path)) |p| {
            to.append(s.gpa, .{ .path = p, .line = h.line, .column = h.column }) catch s.gpa.free(p);
        } else |_| {};
        s.navigating = true;
        reg.requestOpenAt(spot.path, .{ spot.line, spot.column });
    }

    /// 跳转之前：上一帧的位置记进后退历史（和最后一条一样就不记），前进的清掉
    fn recordJump(s: *Shell) void {
        const h = s.here orelse return;
        if (s.nav_back.items.len > 0) {
            const last = s.nav_back.items[s.nav_back.items.len - 1];
            if (std.mem.eql(u8, last.path, h.path) and last.line == h.line) return;
        }
        if (s.nav_back.items.len >= nav_max) s.gpa.free(s.nav_back.orderedRemove(0).path);
        const p = s.gpa.dupe(u8, h.path) catch return;
        s.nav_back.append(s.gpa, .{ .path = p, .line = h.line, .column = h.column }) catch s.gpa.free(p);
        for (s.nav_forward.items) |sp| s.gpa.free(sp.path);
        s.nav_forward.clearRetainingCapacity();
    }

    /// 这一帧光标在哪；换了文件就记进最近的文件
    fn setHere(s: *Shell, d: *const Document) void {
        if (s.here) |*h| if (std.mem.eql(u8, h.path, d.path)) {
            h.line = d.line;
            h.column = d.column;
            return;
        };
        const p = s.gpa.dupe(u8, d.path) catch return;
        if (s.here) |h| s.gpa.free(h.path);
        s.here = .{ .path = p, .line = d.line, .column = d.column };
        for (s.recent.items, 0..) |r, i| if (std.mem.eql(u8, r, d.path)) {
            s.gpa.free(s.recent.orderedRemove(i));
            break;
        };
        if (s.recent.items.len >= recent_max) s.gpa.free(s.recent.pop().?);
        const q = s.gpa.dupe(u8, d.path) catch return;
        s.recent.insert(s.gpa, 0, q) catch s.gpa.free(q);
    }

    /// 最近的文件（Ctrl+E）：除了当前这个，新的在前，用跳转框列出来
    fn showRecent(s: *Shell, reg: *Registry, a: std.mem.Allocator) void {
        var places: std.ArrayList(reg_mod.Place) = .empty;
        for (s.recent.items) |p| {
            if (s.here) |h| if (std.mem.eql(u8, h.path, p)) continue;
            places.append(a, .{ .label = std.Io.Dir.path.basename(p), .detail = std.Io.Dir.path.dirname(p) orelse "", .path = p }) catch return;
        }
        reg.pickPlace("最近的文件", places.items);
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
        // CRLF 的文件在编辑器里是 LF（见 Document.crlf）
        const lf = try reg_mod.lfOnly(s.gpa, bytes);
        defer if (lf) |x| s.gpa.free(x);
        const state = try e.open(e.ctx, s.gpa, path, lf orelse bytes);
        errdefer e.close(e.ctx, s.gpa, state);
        const owned = try s.gpa.dupe(u8, path);
        errdefer s.gpa.free(owned);
        try s.docs.append(s.gpa, .{ .path = owned, .title = std.Io.Dir.path.basename(owned), .editor = e.id, .state = state, .crlf = lf != null, .readonly = reg.inLibrary(owned) });
        s.active = s.docs.items.len - 1;
    }

    /// 开 / 关一个工具窗口（左侧的放侧栏，底部的放编辑区下面；同一个位置只开一个）
    pub fn toggle(s: *Shell, v: *const reg_mod.View) void {
        const slot = switch (v.location) {
            .left => &s.left,
            .bottom => &s.bottom,
        };
        const on = if (slot.*) |id| std.mem.eql(u8, id, v.id) else false;
        slot.* = if (on) null else v.id;
    }

    /// 关掉一个文档（编辑器已经卸掉时只丢标签）；当前标签在它右边时跟着左移，仍是同一个文档
    pub fn close(s: *Shell, reg: *Registry, index: usize) void {
        s.closeAt(reg, index);
        if (index < s.active) s.active -= 1;
        if (s.active >= s.docs.items.len and s.active > 0) s.active = s.docs.items.len - 1;
    }

    /// 关掉、记进「关掉的标签」（路径的所有权交过去，最多留 30 个）；不动 active
    fn closeAt(s: *Shell, reg: *Registry, index: usize) void {
        const d = s.docs.orderedRemove(index);
        if (reg.editor(d.editor)) |e| e.close(e.ctx, s.gpa, d.state);
        // 路径是外壳 open 时复制的（Document 里存成 const）
        s.closed_tabs.append(s.gpa, .{ .path = @constCast(d.path), .line = d.line, .column = d.column }) catch {
            s.gpa.free(d.path);
            return;
        };
        if (s.closed_tabs.items.len > recent_max) s.gpa.free(s.closed_tabs.orderedRemove(0).path);
    }
};

/// 活动栏的宽（逻辑像素）：标题栏左边放图标的一格也是这么宽，图标和下面的按钮上下对齐
const rail_px: f32 = 40;

/// 侧栏、活动栏的底和分隔线
const side_look: ui.Look = .{ .background = .surface_alt, .border = .{ .width = .xxs, .color = .border_muted, .sides = .right } };

/// 工具窗口顶上的标题行：标题、右边“隐藏”按钮（同 IDEA 的减号）；返回这一帧点了隐藏
fn panelTitle(g: *kit.Gui, title: []const u8) bool {
    const box = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .padding = .{ .left = .md, .right = .xs, .y = .xxs }, .shrink = .off } });
    defer box.end();
    _ = g.text(title, .{ .size = .sm, .weight = .medium, .layout = .{ .grow = .on } });
    const r = g.iconButton("隐藏", &kit.lucide.minus, .{ .variant = .ghost, .size = .sm, .tone = .neutral });
    g.tooltip(r, "隐藏", .{});
    return r.clicked;
}

/// 画整个外壳；这一帧执行到的命令在里面调它们的 run
pub fn shell(g: *kit.Gui, reg: *Registry, s: *Shell) void {
    reg.active = if (s.active < s.docs.items.len) &s.docs.items[s.active] else null;
    if (s.theme_retired) |r| r.destroy();
    s.theme_retired = null;
    s.theme_changed = false;
    if (reg.reveal) |id| {
        reg.reveal = null;
        if (reg.view(id)) |v| switch (v.location) {
            .left => s.left = v.id,
            .bottom => s.bottom = v.id,
        };
    }
    for (reg.ticks.items) |t| t.run.call({});
    const a = g.core.arena();
    // 一张命令表：登记的 + 视图的快捷键（Alt+1 这些）+ 外壳自己的（每帧现拼，身份是固定的 key）
    var list = std.ArrayList(kit.Command).initCapacity(a, reg.commands.items.len + reg.views.items.len + builtin_commands.len) catch @panic("OOM");
    for (reg.commands.items) |c| list.appendAssumeCapacity(c.command);
    for (reg.views.items) |v| if (v.hotkey) |h| list.appendAssumeCapacity(.{
        .id = g.core.fmt(view_command_prefix ++ "{s}", .{v.id}),
        .label = g.core.fmt("工具窗口：{s}", .{v.title}),
        .icon = v.icon,
        .hotkey = h,
        .group = "视图",
        .in_inputs = true,
    });
    list.appendSliceAssumeCapacity(&builtin_commands);
    // 没有文档时标签页操作不可用；没关过标签时「重新打开」不可用
    const no_docs = [_][]const u8{ "workbench.close_editor", "workbench.save", "workbench.close_others", "workbench.close_all", "workbench.close_unmodified", "workbench.close_left", "workbench.close_right", "workbench.pin_tab", "workbench.copy_path", "workbench.copy_name" };
    const disabled: []const []const u8 = if (s.docs.items.len == 0)
        (if (s.closed_tabs.items.len == 0) &(no_docs ++ [_][]const u8{"workbench.reopen_closed"}) else &no_docs)
    else if (s.closed_tabs.items.len == 0) &.{"workbench.reopen_closed"} else &.{};
    const cmds = g.commands(list.items, .{ .key = 0x1DE_5E11, .disabled = disabled });
    inline for (.{
        .{ "workbench.close_others", .close_others },   .{ "workbench.close_all", .close_all },
        .{ "workbench.close_unmodified", .close_unmodified }, .{ "workbench.close_left", .close_left },
        .{ "workbench.close_right", .close_right },     .{ "workbench.pin_tab", .pin },
        .{ "workbench.copy_path", .copy_path },         .{ "workbench.copy_name", .copy_name },
        .{ "workbench.reopen_closed", .reopen },
    }) |c| if (cmds.ran(c[0])) s.tabOp(reg, &g.core, c[1], s.active);
    for (reg.commands.items) |c| if (cmds.ran(c.command.id)) c.run.call({});
    for (reg.views.items) |*v| if (v.hotkey != null and cmds.ran(g.core.fmt(view_command_prefix ++ "{s}", .{v.id}))) s.toggle(v);
    if (cmds.ran("workbench.palette")) s.palette = true;
    if (cmds.ran("workbench.theme")) s.theme_picker = true;
    if (cmds.ran("workbench.hide_tool_windows")) {
        s.left = null;
        s.bottom = null;
    }
    if (cmds.ran("workbench.close_editor") and s.docs.items.len > 0) s.close(reg, s.active);
    if (cmds.ran("workbench.save") and s.docs.items.len > 0) s.save_request = s.active;
    if (cmds.ran("workbench.recent")) s.showRecent(reg, a);
    if (cmds.ran("workbench.goto_line") and s.docs.items.len > 0) {
        s.goto_open = true;
        s.goto_text.clearRetainingCapacity();
    }
    if (cmds.ran("workbench.back") or altArrow(g, .left)) s.navigate(reg, true);
    if (cmds.ran("workbench.forward") or altArrow(g, .right)) s.navigate(reg, false);
    // 插件要弹的跳转框
    if (reg.pick) |p| {
        reg.pick = null;
        s.place = p;
        s.place_open = true;
    }

    const root = g.flex(.{ .layout = .{ .direction = .column, .width = .fill, .height = .fill, .min_height = .none } });
    defer root.end();
    topBar(g, reg, s, cmds);
    {
        const row = g.flex(.{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none, .align_items = .stretch } });
        defer row.end();
        activityBar(g, reg, s);
        if (s.left) |id| if (reg.view(id)) |v| {
            _ = g.core.key(std.hash.Wyhash.hash(0, v.id));
            const side = g.flex(.{ .layout = .{ .direction = .column, .shrink = .off, .min_height = .none, .overflow = .clip }, .look = side_look, .raw = .{ .width_px = s.side_width } });
            defer side.end();
            if (panelTitle(g, v.title)) s.left = null;
            v.draw.call(g);
        };
        // 编辑区和底部工具窗口叠在右边一列（同 IDEA：底部窗口不占左侧工具窗口条和侧栏的位置）
        const main = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none } });
        editorArea(g, reg, s);
        if (s.bottom) |id| if (reg.view(id)) |v| {
            _ = g.core.key(std.hash.Wyhash.hash(1, v.id));
            const panel = g.flex(.{ .layout = .{ .direction = .column, .shrink = .off, .min_height = .none, .overflow = .clip }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .top } }, .raw = .{ .height_px = s.bottom_height } });
            defer panel.end();
            if (panelTitle(g, v.title)) s.bottom = null;
            v.draw.call(g);
        };
        // 工具窗口的边能拖（同 IDEA）：叠在边上的细条，按住拖动改侧栏宽 / 底部窗口高
        if (s.bottom != null) resizeEdge(g, s, .bottom);
        main.end();
        if (s.left != null) resizeEdge(g, s, .side);
    }
    statusBar(g, reg);
    if (g.commandPalette(&s.palette, cmds.paletteOptions(), .{ .hotkey = .{}, .trigger = false, .label = "命令", .placeholder = "输入命令名" }).picked) |id| cmds.run(id);
    themePicker(g, s);
    placePicker(g, reg, s);
    gotoLine(g, s);
}

/// Ctrl+Alt+← / →（后退 / 前进）：方向键不进快捷键表，从这一帧的编辑键里认（代码编辑器带 Alt 时不按它移光标）
fn altArrow(g: *kit.Gui, key: ui.text_edit.Key) bool {
    const in = g.input();
    if (!in.alt) return false;
    for (in.edits) |p| if (p.key == key and p.word) return true;
    return false;
}

/// 跳转框：插件给的位置（转到文件、文件结构、最近的文件）画成命令面板，边输边筛；选了打开并跳过去
fn placePicker(g: *kit.Gui, reg: *Registry, s: *Shell) void {
    const p = s.place orelse return;
    if (!s.place_open) {
        s.place = null;
        return;
    }
    const opts = g.core.arena().alloc(kit.ListOption(usize), p.places.len) catch @panic("OOM");
    for (p.places, opts, 0..) |pl, *o, i| o.* = .{
        .value = i,
        .label = pl.label,
        .description = if (pl.detail.len > 0) pl.detail else null,
        .icon = pl.icon orelse file_icon.of(std.Io.Dir.path.basename(pl.path)).vector,
    };
    if (g.commandPalette(&s.place_open, opts, .{ .hotkey = .{}, .trigger = false, .label = p.title, .placeholder = p.title }).picked) |i| {
        const pl = p.places[i];
        reg.requestOpenAt(pl.path, if (pl.line > 0) .{ pl.line, @max(pl.column, 1) } else null);
    }
}

/// 转到行（Ctrl+G）：填“行”或“行:列”，确定后当前文档跳过去（同 IDEA 的 Go to Line/Column）
fn gotoLine(g: *kit.Gui, s: *Shell) void {
    if (!s.goto_open) return;
    _ = g.core.key(0x6070_11E);
    const dlg = g.dialog("转到行:列", &s.goto_open, .{ .size = .xs, .confirm = true, .confirm_text = "确定" }) orelse return;
    defer dlg.end();
    const current = if (s.docs.items.len > 0) s.docs.items[s.active] else return;
    // 打开时焦点直接进输入框（对话框打开时聚焦子树里写了 autofocus 的，否则是标题栏的关闭按钮）
    const f = g.textField("行:列", &s.goto_text, .{ .placeholder = g.core.fmt("{d}:{d}", .{ current.line, current.column }), .parts = &.{ .input = .{ .input = .{ .autofocus = .on } } } });
    if (!(dlg.confirmed or f.committed)) return;
    var parts = std.mem.splitScalar(u8, std.mem.trim(u8, s.goto_text.items, " "), ':');
    const line = std.fmt.parseInt(u32, parts.first(), 10) catch return;
    const col = if (parts.next()) |c| std.fmt.parseInt(u32, c, 10) catch 1 else 1;
    s.docs.items[s.active].goto = .{ @max(line, 1), @max(col, 1) };
    s.goto_open = false;
}

const Drag = struct { edge: Edge, from_size: f32, from: f32 };
const Edge = enum { side, bottom };

/// 拖动工具窗口的边：一条 6px 宽的透明命中区，居中压在边上（绝对定位，不占布局）。
/// 侧栏的在左侧一行里、按工具窗口条和侧栏的宽摆；底部的在右边一列里、按底部窗口的高摆
///（要在各自的父级里、内容之后建：叠在上面）。尺寸夹在合理范围里
fn resizeEdge(g: *kit.Gui, s: *Shell, edge: Edge) void {
    const in = g.input();
    const scale = g.core.media.scale;
    const hit = 6;
    _ = g.core.key(0xED6E_0000 + @as(u64, @intFromEnum(edge)));
    const el = switch (edge) {
        .side => g.flex(.{ .layout = .{ .position = .absolute }, .input = .{ .cursor = .resize_x, .cursor_pressed = .resize_x, .focus_on_press = .off }, .a11y = .{ .hidden = .on }, .raw = .{ .left_pct = 0, .top_pct = 0, .height_pct = 100, .width_px = hit, .translate_px = .{ rail_px + s.side_width - hit / 2, 0 } } }),
        .bottom => g.flex(.{ .layout = .{ .position = .absolute }, .input = .{ .cursor = .resize_y, .cursor_pressed = .resize_y, .focus_on_press = .off }, .a11y = .{ .hidden = .on }, .raw = .{ .left_pct = 0, .top_pct = 100, .width_pct = 100, .height_px = hit, .translate_px = .{ 0, -s.bottom_height - hit / 2 } } }),
    };
    const id = el.el.id();
    el.end();
    if (in.pressed != id) {
        if (s.drag != null and s.drag.?.edge == edge) s.drag = null;
        return;
    }
    const k: usize = if (edge == .side) 0 else 1;
    const at = in.pointer[k] / scale;
    const d = s.drag orelse {
        s.drag = .{ .edge = edge, .from_size = if (edge == .side) s.side_width else s.bottom_height, .from = at };
        return;
    };
    const view = g.core.media.viewport_px[k] / scale;
    switch (edge) {
        .side => s.side_width = std.math.clamp(d.from_size + (at - d.from), 120, @max(120, view - 320)),
        .bottom => s.bottom_height = std.math.clamp(d.from_size - (at - d.from), 80, @max(80, view - 200)),
    }
}

/// 选主题的面板：默认主题和主题包里的（按亮 / 暗分组，当前的在说明里标出来）
fn themePicker(g: *kit.Gui, s: *Shell) void {
    var opts: []const kit.ListOption([]const u8) = &.{};
    if (s.theme_picker) {
        const entries = s.themes();
        const out = g.core.arena().alloc(kit.ListOption([]const u8), entries.len + 1) catch @panic("OOM");
        out[0] = .{ .value = "", .label = "默认（跟随系统的亮 / 暗）", .description = if (s.theme_name.len == 0) "当前" else null, .group = "内置" };
        for (entries, out[1..]) |e, *o| o.* = .{
            .value = e.name,
            .label = e.name,
            .description = if (std.mem.eql(u8, e.name, s.theme_name)) "当前" else null,
            .group = if (e.dark) "暗色" else "亮色",
        };
        opts = out;
    }
    if (g.commandPalette(&s.theme_picker, opts, .{ .hotkey = .{}, .trigger = false, .label = "主题", .placeholder = "选择界面主题" }).picked) |name| {
        s.setTheme(name) catch |err| std.log.warn("theme {s}: {t}", .{ name, err });
    }
}

/// 顶上一行：宿主自绘窗口边框时是标题栏（图标、菜单、标题和拖动区、窗口按钮），否则（全屏、无头测试）只是菜单栏
fn topBar(g: *kit.Gui, reg: *Registry, s: *Shell, cmds: kit.command.Commands) void {
    s.window.chrome_root = null;
    s.window.action = null;
    if (!s.window.draw) {
        const bar = g.toolbar("菜单栏", .{ .docked = .top, .variant = .surface, .size = .sm, .gap = .none });
        defer bar.end();
        menus(g, cmds);
        g.flex(.{ .layout = .{ .grow = .on } }).end();
        mainToolbar(g, reg);
        return;
    }
    var bar = g.key("window").titleBar(s.window.title, .{
        .icon = s.window.icon,
        .maximized = s.window.maximized,
        .resizable = s.window.resizable,
        .leading = true,
        .parts = &.{ .lead_icon = .{ .layout = .{ .padding = .{ .x = .none } }, .look = .{ .foreground = .accent_text }, .raw = .{ .width_px = rail_px } } },
    });
    s.window.chrome_root = bar.root.index;
    menus(g, cmds);
    bar.leadEnd();
    mainToolbar(g, reg);
    s.window.action = bar.end();
}

/// 主工具栏：插件登记的项（运行小部件……），按优先级从小到大往右排，在窗口按钮左边
fn mainToolbar(g: *kit.Gui, reg: *Registry) void {
    const a = g.core.arena();
    const items = a.dupe(reg_mod.ToolbarItem, reg.toolbar.items) catch @panic("OOM");
    std.mem.sort(reg_mod.ToolbarItem, items, {}, struct {
        fn f(_: void, x: reg_mod.ToolbarItem, y: reg_mod.ToolbarItem) bool {
            return x.priority < y.priority;
        }
    }.f);
    const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .padding = .{ .right = .sm } }, .a11y = .{ .role = .toolbar, .label = "主工具栏" } });
    defer row.end();
    for (items) |it| {
        _ = g.core.key(std.hash.Wyhash.hash(2, it.id));
        it.draw.call(g);
    }
}

/// 菜单：命令按 group 分组，组按 menu_order（同 IDEA），表外的按第一次出现的顺序接在后面；没有 group 的只在命令面板里
fn menus(g: *kit.Gui, cmds: kit.command.Commands) void {
    var seen: [24][]const u8 = undefined;
    var n: usize = 0;
    for (menu_order) |group| for (cmds.list) |c| if (c.group) |cg| if (std.mem.eql(u8, cg, group)) {
        seen[n] = group;
        n += 1;
        break;
    };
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

/// 工具窗口条（同 IDEA 新界面的左侧条）：上面一组是左侧工具窗口，下面一组是底部工具窗口；
/// 点了开这个窗口，再点收起；提示里带快捷键
fn activityBar(g: *kit.Gui, reg: *Registry, s: *Shell) void {
    const bar = g.flex(.{ .layout = .{ .direction = .column, .align_items = .center, .gap = .xs, .padding = .{ .y = .xs }, .shrink = .off }, .look = side_look, .a11y = .{ .role = .toolbar, .label = "工具窗口" }, .raw = .{ .width_px = rail_px } });
    defer bar.end();
    for ([_]reg_mod.Location{ .left, .bottom }) |loc| {
        if (loc == .bottom) g.flex(.{ .layout = .{ .grow = .on } }).end();
        for (reg.views.items) |*v| if (v.location == loc) {
            _ = g.core.key(std.hash.Wyhash.hash(0, v.id));
            const open = if (loc == .left) s.left else s.bottom;
            const on = if (open) |id| std.mem.eql(u8, id, v.id) else false;
            const r = g.iconButton(v.title, v.icon, .{ .variant = if (on) .soft else .ghost, .tone = if (on) .accent else .neutral });
            g.tooltip(r, if (v.hotkey) |h| g.core.fmt("{s}  {f}", .{ v.title, h }) else v.title, .{ .placement = .right });
            if (r.clicked) s.toggle(v);
        };
    }
}

/// 编辑区：打开的文档是标签（可关闭，有改动的标题前有圆点），当前标签的编辑器画在下面；没有文档时是空状态
fn editorArea(g: *kit.Gui, reg: *Registry, s: *Shell) void {
    const area = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none } });
    defer area.end();
    if (s.docs.items.len == 0) {
        g.empty(.{ .title = "没有打开的文件", .description = "从侧栏打开一个文件，或按 Ctrl+Shift+A 查找动作" }).end();
        return;
    }
    var closed: ?usize = null;
    // 每个标签的节点 id（标签组件建完后在外面挂右键菜单）
    const tab_ids = g.core.arena().alloc(u64, s.docs.items.len) catch @panic("OOM");
    {
        // 面板的最小高度默认是内容高（同 CSS 的 min-height: auto）：不改的话编辑器被撑成全文高、再被外层裁掉，滚不动
        var t = g.tabs(usize, &s.active, .{ .label = "编辑器", .layout = .{ .grow = .on, .min_height = .none, .gap = .none }, .parts = &.{ .panel = .{ .layout = .{ .min_height = .none } } } });
        defer t.end();
        for (s.docs.items, 0..) |d, i| {
            _ = g.core.key(std.hash.Wyhash.hash(0, d.path));
            const icon = file_icon.of(std.Io.Dir.path.basename(d.path));
            // 固定的标签没有关闭按钮（同 IDEA），标题前加图钉
            const title = if (d.pinned) g.core.fmt("📌 {s}", .{d.title}) else d.title;
            tab_ids[i] = t.tab(if (d.dirty) g.core.fmt("● {s}", .{title}) else title, i, .{ .closable = !d.pinned, .icon = icon.vector, .icon_color = icon.color }).id;
        }
        if (t.panel(s.active)) |p| {
            defer p.end();
            const d = &s.docs.items[s.active];
            // 导航历史：换了文档或要跳到某处（跳到定义、点问题、转到行）就是一次跳转，跳之前的位置进后退历史
            const jumped = if (s.here) |h| d.goto != null or !std.mem.eql(u8, h.path, d.path) else false;
            if (jumped) {
                if (!s.navigating) s.recordJump();
                s.navigating = false;
            }
            if (reg.editor(d.editor)) |e| e.draw(e.ctx, g, d) else _ = g.text("这个文档的编辑器已经卸载", .{ .tone = .muted });
            s.setHere(d);
            if (d.saved_externally) {
                d.saved_externally = false;
                d.dirty = false;
            }
        }
        closed = t.closed;
    }
    if (closed) |i| if (i < s.docs.items.len) s.close(reg, i);
    // 标签上的右键菜单（同 IDEA）：点哪一项，对右键的那个标签做
    var op: ?struct { Shell.TabOp, usize } = null;
    for (tab_ids, 0..) |id, i| if (i < s.docs.items.len) if (g.contextMenu(id, .{})) |m| {
        defer m.end();
        const d = s.docs.items[i];
        const n = s.docs.items.len;
        const Item = struct { []const u8, Shell.TabOp, ?[]const u8, bool };
        const groups = [_][]const Item{
            &.{
                .{ "关闭", .close, "Ctrl+F4", true },
                .{ "关闭其他标签页", .close_others, null, n > 1 },
                .{ "关闭所有标签页", .close_all, null, true },
                .{ "关闭未修改标签页", .close_unmodified, null, true },
                .{ "关闭左侧标签页", .close_left, null, i > 0 },
                .{ "关闭右侧标签页", .close_right, null, i + 1 < n },
            },
            &.{.{ if (d.pinned) "取消固定标签页" else "固定标签页", .pin, null, true }},
            &.{ .{ "复制路径", .copy_path, "Ctrl+Shift+C", true }, .{ "复制文件名", .copy_name, null, true } },
            &.{.{ "重新打开关闭的标签页", .reopen, "Ctrl+Shift+T", s.closed_tabs.items.len > 0 }},
        };
        for (groups, 0..) |items, gi| {
            if (gi > 0) m.separator();
            for (items) |it| if (m.item(it[0], .{ .shortcut = it[2], .disabled = !it[3] })) {
                op = .{ it[1], i };
            };
        }
    };
    if (op) |o| s.tabOp(reg, &g.core, o[0], o[1]);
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
