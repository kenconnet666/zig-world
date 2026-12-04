//! 菜单（WAI-ARIA 的 Menu Button 模式）：按钮弹出一列操作；右键菜单（contextMenu）是从指针位置弹出的同一套菜单。
//! 对照 vue-tsx-pro overlay/Menu、ContextMenu。
//!
//!   const r = g.button("操作", .{ .icon_end = &kit.lucide.chevron_down });
//!   if (g.menu(r, .{})) |m| {                       // 写在触发器后面，传触发器的返回值
//!       defer m.end();
//!       if (m.item("编辑", .{ .icon = &kit.lucide.pencil })) edit();
//!       if (m.item("复制", .{ .shortcut = "Ctrl+D" })) duplicate();
//!       m.separator();
//!       m.groupLabel("视图");
//!       _ = m.checkboxItem("显示网格", &app.grid, .{});
//!       _ = m.radioItem("按名称", &app.sort, .name, .{});
//!       if (m.item("删除", .{ .tone = .danger })) remove();
//!       _ = m.linkItem("帮助文档", "https://example.com/docs", .{});    // 链接项：系统浏览器打开
//!       if (m.sub("移动到", .{ .icon = &kit.lucide.folder_input })) |s| {   // 子菜单
//!           defer s.end();
//!           if (s.item("设计稿", .{})) move(0);
//!       }
//!   }
//!   if (g.contextMenu(area.id(), .{})) |m| { defer m.end(); ... }   // 右键菜单：area 是弹出范围的节点
//!
//! 键盘同对面：触发器上 Enter / 空格 / ↓ 打开并聚焦第一项，↑ 打开并聚焦最后一项；菜单里 ↑↓ 移动（到头绕回），Home / End 到本级首尾，名称前缀定位、重复字符轮换，Enter / 空格执行，
//! Esc 关闭并回到触发器，Tab 关闭、焦点照常往后走；点外面关闭。执行普通项、单选项后关闭菜单并把焦点还给触发器，
//! 复选项默认不关（常连续勾选几项），都可以用 close_on_select 改。
//! 子菜单：指针停在那一项上 0.1 秒打开，移到同一层别的项上 按离开点与子菜单近边形成的安全三角判断，最多宽限 0.4 秒；
//! → / Enter / 空格打开并聚焦第一项，子菜单里 ← / Esc 关闭并回到那一项；子菜单里执行的项关掉整个菜单。
//! 右键菜单：在范围里点右键从指针处弹出，焦点在范围里的元素上时按 Shift+F10 或菜单键从它的左下角弹出；
//! 关闭后焦点回到原处。
//! 外观：浮起的表面（同 Popover）、内边距 xs、最小宽 12em、正文行高；菜单项是一行（图标、文字、快捷键），悬停浅底，
//! 危险项是危险色、悬停浅红底；复选、单选的标记占一列，没勾上时只占位。
//!
//! 绑命令的项：`m.command(cmds, "file.save")` 从命令表（overlay/command.zig）取图标、文字、右边的快捷键，不可用时灰掉，
//! 点了把命令放进队列（调用方在 `cmds.ran` 里执行）；快捷键由命令表认，菜单关着也生效。
//!
//! 和 vue-tsx-pro 的不同：触发器先建、菜单按它的返回值开关（立即模式）；菜单项是作用域上的方法，返回这一帧执行了没有。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const placement = @import("placement.zig");
const options = @import("../input/options.zig");
const icon_mod = @import("../base/icon.zig");
const link = @import("../base/link.zig");

pub const Part = enum {
    root,
    item,
    icon,
    content,
    label,
    description,
    indicator,
    shortcut,
    chevron,
    /// 链接项右端的外链图标（由浏览器打开的地址）
    external,
    group_label,
    /// 子菜单的弹层（外观同根）
    submenu,
    pub const component = "menu";
};

pub const Placement = placement.Placement;
pub const Tone = enum { neutral, danger };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { placement: Placement = .bottom_start, size: Size = .inherit };

pub const Own = struct {
    placement: ?Placement = null,
    size: ?Size = null,
    /// 打开状态（受控）；不传时按触发器存在内核里
    open: ?*bool = null,
};

pub const docs = .{
    .placement = "弹出位置；空间不够时自动翻转。默认 bottom-start",
    .size = "字号档位，菜单项随之缩放；inherit 跟着上下文",
    .open = "打开状态（受控）；不传时组件自己记",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

/// 一项的选项
pub const Item = struct {
    icon: ?*const ui.Vector = null,
    /// 右侧显示的快捷键（如 "Ctrl+D"；只显示，按键由命令系统负责）
    shortcut: ?[]const u8 = null,
    /// 名称下方的一行说明（小一号、次要色；读屏作为描述念）
    description: ?[]const u8 = null,
    tone: Tone = .neutral,
    disabled: bool = false,
    /// 执行后关不关菜单；不写时普通项、单选项关，复选项不关
    close_on_select: ?bool = null,
};

/// 菜单的弹层（根和子菜单一样）：浮起的表面、内边距 xs、最小宽 12em、正文行高；方向键在里面移动、到头绕回
const panel_div: ui.KitDiv = .{
    .layout = .{ .layer = .overlay, .direction = .column, .overflow = .scroll_y, .padding = .{ .all = .xs } },
    .look = .{ .background = .surface_raised, .foreground = .text, .radius = .{ .all = .lg }, .shadow = .lg, .border = .{ .width = .xxs, .color = .border } },
    .text = .{ .weight = .regular, .family = .ui, .@"align" = .start, .line_height = .normal },
    .input = .{ .arrow_nav = .vertical, .arrow_loop = .on },
    .a11y = .{ .role = .menu },
    .motion = .{ .enter = .scale, .duration = .fast, .easing = .enter },
    .raw = .{ .min_width_em = 12 },
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = panel_div,
        // 子菜单贴着那一项的右侧、和它顶部对齐
        .submenu = blk: {
            var d = panel_div;
            d.layout.placement = .right_start;
            break :blk d;
        },
        // 一行：图标、文字、快捷键横排（同对面 itemStyles.row）；方向键在菜单里移动，Tab 不停在项上
        .item = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .width = .fill, .shrink = .off, .min_height = .control, .padding = .{ .y = .xs, .x = .sm } },
            .look = .{ .radius = .{ .all = .sm }, .foreground = .text },
            .text = .{ .line_height = .normal },
            .input = .{ .focusable = .on, .cursor = .pointer, .tab_stop = .skip },
            .a11y = .{ .role = .menuitem },
            // 按下的波纹（同对面菜单项的 useRipple）；全站关掉在主题里写 menu.parts.item.motion.ripple = off
            .motion = .{ .transition = .colors, .duration = .fast, .ripple = .on },
            .states = .{ .hover = .{ .background = .fill_hover }, .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
        },
        .icon = icon_mod.box,
        // 名称和说明竖排、占满剩余宽度
        .content = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none } },
        .label = .{ .layout = .{ .grow = .on, .min_width = .none } },
        .description = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        .chevron = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off }, .look = .{ .foreground = .text_muted }, .a11y = .{ .hidden = .on } },
        .external = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off }, .look = .{ .foreground = .text_muted }, .a11y = .{ .hidden = .on } },
        // 复选、单选的标记占一列，有没有勾都对齐
        .indicator = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off }, .a11y = .{ .hidden = .on } },
        .shortcut = .{ .layout = .{ .shrink = .off, .margin = .{ .left = .lg } }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        // 分组标题：小一号、次要色、中等字重（同对面 MenuGroup 的标题）
        .group_label = .{ .layout = .{ .padding = .{ .y = .xs, .x = .sm } }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm, .weight = .medium } },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", Size) },
};

const Self = @This();

/// 一个菜单（或子菜单）的状态：按触发器（右键菜单按范围、子菜单按那一项）存
const State = struct {
    open: bool = false,
    /// 打开后要聚焦哪一项（下一帧生效）
    focus_on_open: enum { none, first, last } = .none,
    /// 上一帧焦点在菜单里（焦点移出去了：Tab 关闭）
    focus_inside: bool = false,
    /// 这一帧已经建了几项（菜单项按次序给 key）
    count: u32 = 0,
    /// 每次进入触发项只启动一个定时器。键盘收起后，停在原处的指针不会把它再次打开。
    over_trigger: bool = false,
    open_at: ?f64 = null,
    grace: ?struct { point: [2]f32, until: f64 } = null,
    panel_id: u64 = 0,
    /// 开着的子菜单是哪一项的（同一层只开一个）
    sub_open: u64 = 0,
    /// 右键菜单：弹出的位置、关闭后焦点回到哪
    point: [2]f32 = .{ 0, 0 },
    return_focus: u64 = 0,
    search: options.Typeahead = .{},

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.search.deinit(gpa);
    }
};

/// 指针停在子菜单那一项上多久打开、停在同一层别的项上多久关闭（秒）
const sub_open_delay = 0.1;
const sub_close_delay = 0.4;

/// 打开着的菜单（或子菜单）：`defer m.end()`；菜单项是它的方法
pub const Menu = struct {
    g: *Gui,
    /// 这一层的弹层
    el: ui.El(Self),
    s: *State,
    /// 整个菜单的开关、关闭后焦点回到哪（触发器，右键菜单是弹出前的焦点）
    open: *bool,
    trigger: u64,
    /// 子菜单：它挂在哪一项上（这一项等子菜单建完才关）
    row_el: ?ui.El(Self) = null,

    /// 普通项：这一帧执行了返回 true（默认随后关闭菜单）
    pub fn item(m: Menu, label: []const u8, o: Item) bool {
        const r = m.row(label, o, null, .menuitem, null);
        if (r and (o.close_on_select orelse true)) m.closeAndReturn();
        return r;
    }

    /// 复选项：执行时切换 checked（默认不关菜单）；返回这一帧切换了没有
    pub fn checkboxItem(m: Menu, label: []const u8, checked: *bool, o: Item) bool {
        const r = m.row(label, o, &kit.lucide.check, .menuitemcheckbox, checked.*);
        if (r) {
            checked.* = !checked.*;
            if (o.close_on_select orelse false) m.closeAndReturn();
        }
        return r;
    }

    /// 单选项：执行时把 value 设成 v（默认关菜单）；返回这一帧选了没有
    pub fn radioItem(m: Menu, label: []const u8, value: anytype, v: @TypeOf(value.*), o: Item) bool {
        const on = std.meta.eql(value.*, v);
        const r = m.row(label, o, &kit.lucide.check, .menuitemradio, on);
        if (r) {
            value.* = v;
            if (o.close_on_select orelse true) m.closeAndReturn();
        }
        return r;
    }

    /// 链接项（同对面 MenuLinkItem）：执行时把 url 交给系统打开（`Core.openUrl`），默认随后关闭菜单；返回这一帧打开了没有。
    /// 由浏览器打开的地址（http / https）右端是外链图标、读屏名称后补“（在浏览器中打开）”，同 Link 的外部链接；
    /// 应用里的跳转用普通项（桌面程序没有站内地址）
    pub fn linkItem(m: Menu, label: []const u8, url: []const u8, o: Item) bool {
        const it = m.openRow(label, o, null, .menuitem, null);
        if (link.opensBrowser(url)) {
            it.vectorLeaf(.external, &kit.lucide.external_link, null);
            it.patchRoot(&.{ .a11y = .{ .label = link.externalName(m.g, label, url) } });
        }
        const r = it.response().clicked;
        it.close();
        if (r) {
            m.g.core.openUrl(url);
            if (o.close_on_select orelse true) m.closeAndReturn();
        }
        return r;
    }

    /// 分隔线（1px、不加上下外边距，同对面菜单里的 Separator）
    pub fn separator(m: Menu) void {
        _ = m.g.key(0x5E9A_0000 + @as(u64, m.s.count)).separator(.{});
        m.s.count += 1;
    }

    /// 分组的标题（小一号、次要色、中等字重，不能聚焦）
    pub fn groupLabel(m: Menu, text: []const u8) void {
        _ = m.g.core.key(0x6A0B_0000 + @as(u64, m.s.count));
        m.el.leaf(.group_label, text);
        m.s.count += 1;
    }

    /// 子菜单：一项（右端带箭头），开着时返回子菜单（`defer s.end()`，里面写菜单项）；关着时是 null
    pub fn sub(m: Menu, label: []const u8, o: Item) ?Menu {
        const g = m.g;
        const in = g.input();
        const now = in.time;
        const it = m.openRow(label, o, null, .menuitem, null);
        it.vectorLeaf(.chevron, &kit.lucide.chevron_right, null);
        const row_id = it.id();
        const ss = g.state(State, row_id ^ 0x5B5B_0000, .{});
        const was_open = ss.open;
        const over = in.hovered == row_id and !o.disabled;
        if (over != ss.over_trigger) {
            ss.over_trigger = over;
            ss.open_at = if (over) now + sub_open_delay else null;
            ss.grace = if (!over and ss.open) .{ .point = in.pointer, .until = now + sub_close_delay } else null;
        }
        if (!o.disabled) {
            if (ss.open_at) |due| {
                if (now >= due) {
                    ss.open = true;
                    ss.open_at = null;
                } else g.core.wakeAt(due);
            }
            // 点击、Enter / 空格：打开（键盘点的把焦点移进去）；焦点在这一项上按 →：打开并移进去
            if (in.expansion.target == row_id) {
                ss.open = in.expansion.open;
                ss.open_at = null;
                ss.grace = null;
                if (!ss.open and ss.focus_inside) g.core.requestFocus(row_id);
            } else if (it.response().clicked) {
                ss.open = true;
                ss.focus_on_open = .first;
            }
            if (in.focused == row_id and in.arrow[0] > 0) {
                ss.open = true;
                ss.focus_on_open = .first;
            }
        } else ss.open = false;
        // 同一层只开一个子菜单。穿过父菜单前往子菜单时，指针在实际弹出一侧的三角形内可继续通过。
        if (ss.open and !was_open) m.s.sub_open = row_id;
        if (ss.open and m.s.sub_open != row_id) ss.open = false;
        if (ss.open) if (ss.grace) |grace| {
            if (g.core.lastRect(ss.panel_id)) |bounds| {
                const pos = in.pointer;
                if (pos[0] >= bounds[0] and pos[0] < bounds[0] + bounds[2] and pos[1] >= bounds[1] and pos[1] < bounds[1] + bounds[3]) {
                    ss.grace = null;
                } else if (now >= grace.until or !towardPanel(grace.point, pos, bounds)) {
                    ss.open = false;
                } else g.core.wakeAt(grace.until);
            } else g.core.wakeAt(grace.until);
        };
        var p: ui.KitDiv = .{ .a11y = .{ .expanded = if (ss.open) .yes else .no } };
        it.patchRoot(&p);
        if (!ss.open) {
            ss.grace = null;
            ss.focus_inside = false;
            if (m.s.sub_open == row_id) m.s.sub_open = 0;
            it.close();
            return null;
        }
        _ = g.core.key(0x5B);
        const panel_el = it.child(.submenu, label);
        ss.panel_id = panel_el.id();
        panel_el.anchorTo(row_id);
        placement.fitHeight(g, panel_el, row_id);
        if (!was_open) ss.search.reset();
        switch (ss.focus_on_open) {
            .none => {},
            .first => g.core.focusFirstIn(panel_el.id()),
            .last => g.core.focusLastIn(panel_el.id()),
        }
        ss.focus_on_open = .none;
        ss.count = 0;
        const r: Menu = .{ .g = g, .el = panel_el, .s = ss, .open = m.open, .trigger = m.trigger, .row_el = it };
        // 子菜单里 Esc 或 ←：关掉它、回到那一项
        if (g.core.takeEscape(panel_el.id())) {
            ss.open = false;
            g.core.requestFocus(row_id);
        }
        return r;
    }

    /// 关闭这一层：根菜单里焦点移出去了（Tab）就关掉（不还焦点：焦点照常往后走）
    pub fn end(m: Menu) void {
        const in = m.g.input();
        const inside = in.focused != 0 and m.el.contains(in.focused);
        const focused_row = if (inside) m.g.core.nodeById(in.focused) else null;
        const owns_focus = if (focused_row) |entry| entry.parent == m.el.index else false;
        if (owns_focus and m.open.*) m.navigate();
        if (m.row_el) |row_el| {
            if (owns_focus and in.arrow[0] < 0) {
                m.s.open = false;
                m.g.core.requestFocus(row_el.id());
            }
            m.s.focus_inside = inside;
            m.el.close();
            row_el.close();
            return;
        }
        if (m.trigger != 0) {
            for (m.g.nodes()[0..m.el.index], 0..) |n, i| if (n.id == m.trigger) {
                m.g.core.tabLeavesPopup(m.el.index, m.el.index, @intCast(i));
                break;
            };
        }
        // 收起子菜单时，旧的焦点项可能已经不在本帧树中；等已请求的父项接住焦点。
        const returning = switch (m.g.core.focus_request) {
            .node => |id| m.el.contains(id),
            else => false,
        };
        if ((in.tab_delta != 0 and in.tab_closed == m.trigger) or (m.s.focus_inside and !inside and in.focused != m.trigger and !returning)) m.open.* = false;
        m.s.focus_inside = inside;
        m.el.close();
    }

    /// 只在需要定位时收集这一层可用项。开放的子菜单有自己的焦点和搜索缓冲。
    fn navigate(m: Menu) void {
        const in = m.g.input();
        if (in.hotkeys.len != 0 or in.ctrl) return;
        var edge: ?ui.text_edit.Key = null;
        for (in.edits) |p| if (!p.word and (p.key == .home or p.key == .end)) {
            edge = p.key;
        };
        if (edge == null and in.typed.len == 0) return;
        const Entry = struct { id: u64, label: []const u8, disabled: bool };
        var rows: std.ArrayList(Entry) = .empty;
        var current: ?usize = null;
        for (m.g.nodes()[m.el.index + 1 ..]) |n| {
            if (n.depth <= m.el.node().depth) break;
            if (n.parent != m.el.index or n.props.input.focusable != .on) continue;
            if (n.id == in.focused) current = rows.items.len;
            rows.append(m.g.core.arena(), .{ .id = n.id, .label = n.text, .disabled = n.flags.disabled or n.flags.inert or n.props.input.disabled == .on }) catch @panic("OOM");
        }
        var target = current orelse return;
        if (edge) |e| {
            for (0..rows.items.len) |i| {
                const k = if (e == .home) i else rows.items.len - 1 - i;
                if (!rows.items[k].disabled) {
                    target = k;
                    break;
                }
            }
        }
        if (m.s.search.find(m.g.gpa(), rows.items, null, target, in.typed, in.time)) |match| target = match;
        if (target != current.?) m.g.core.requestFocus(rows.items[target].id);
    }

    /// 绑命令的一项：图标、文字、快捷键取自命令表，不可用时灰掉；点了 `cmds.run(id)`，返回这一帧点了没有
    pub fn command(m: Menu, cmds: kit.command.Commands, id: []const u8) bool {
        const cmd = cmds.find(id) orelse @panic("menu.command: unknown command");
        const clicked = m.item(cmd.label, .{ .icon = cmd.icon, .shortcut = cmds.hotkeyText(cmd), .description = null, .disabled = !cmds.enabled(id) });
        if (clicked) cmds.run(id);
        return clicked;
    }

    /// 关掉整个菜单，焦点回到触发器（右键菜单回到弹出前的地方）
    pub fn closeAndReturn(m: Menu) void {
        m.open.* = false;
        if (m.trigger != 0) m.g.core.requestFocus(m.trigger);
    }

    /// 一行：标记（复选、单选）+ 图标 + 名称（和说明）+ 快捷键；返回这一帧执行了没有
    fn row(m: Menu, label: []const u8, o: Item, mark: ?*const ui.Vector, role: ui.Role, checked: ?bool) bool {
        const it = m.openRow(label, o, mark, role, checked);
        defer it.close();
        return it.response().clicked;
    }

    /// 建一行的内容（不关：子菜单还要在后面加箭头和弹层）；记下指针停在哪一项上
    fn openRow(m: Menu, label: []const u8, o: Item, mark: ?*const ui.Vector, role: ui.Role, checked: ?bool) ui.El(Self) {
        if (m.g.core.next_key == null) _ = m.g.core.key(@as(u64, m.s.count) + 1);
        m.s.count += 1;
        const it = m.el.child(.item, label);
        var p: ui.KitDiv = .{ .a11y = .{ .role = role, .description = o.description } };
        if (checked) |c| p.a11y.checked = if (c) .yes else .no;
        // 危险操作：红色文字，悬停浅红底
        if (o.tone == .danger) {
            p.look.foreground = .danger_text;
            p.states.hover.background = .danger_soft;
        }
        it.patchRoot(&p);
        it.setDisabled(o.disabled);
        if (mark) |v| it.vectorLeaf(.indicator, v, if (checked orelse false) null else &.{ .look = .{ .opacity = .hidden } });
        if (o.icon) |v| it.vectorLeaf(.icon, v, null);
        if (o.description) |d| {
            const c = it.child(.content, "");
            defer c.close();
            c.leaf(.label, label);
            c.leafWith(.description, d, &.{ .a11y = .{ .hidden = .on } });
        } else it.leaf(.label, label);
        if (o.shortcut) |sc| it.leaf(.shortcut, sc);
        return it;
    }
};

/// 从离开点到子菜单近边，按水平进度插值出允许的纵向范围；左右翻转共用同一计算。
fn towardPanel(start: [2]f32, point: [2]f32, panel: [4]f32) bool {
    if (std.meta.eql(start, point)) return true;
    const edge = if (panel[0] >= start[0]) panel[0] else panel[0] + panel[2];
    if (edge == start[0]) return false;
    const t = (point[0] - start[0]) / (edge - start[0]);
    if (t < 0 or t > 1) return false;
    const top = start[1] + t * (panel[1] - start[1]);
    return point[1] >= top and point[1] <= top + t * panel[3];
}

/// 打开弹层后的共同处理：移入焦点、Esc 关闭并还焦点、点外面关闭
fn begin(g: *Gui, el: ui.El(Self), s: *State, open: *bool, back: u64, was_open: bool, outside_also: u64) Menu {
    const id = el.id();
    placement.fitHeight(g, el, outside_also);
    if (!was_open) s.search.reset();
    switch (s.focus_on_open) {
        .none => {},
        .first => g.core.focusFirstIn(id),
        .last => g.core.focusLastIn(id),
    }
    s.focus_on_open = .none;
    s.count = 0;
    if (!was_open) s.focus_inside = false;
    const result: Menu = .{ .g = g, .el = el, .s = s, .open = open, .trigger = back };
    // Esc 关闭并回到触发器；点外面关闭（焦点移出去在 end 里看：那时菜单项已经建了）
    if (g.core.takeEscape(id)) {
        result.closeAndReturn();
    } else if (g.core.pressedOutside(&.{ id, outside_also })) {
        open.* = false;
    }
    return result;
}

pub fn menu(g: *Gui, trigger: ui.Response, o: Props) ?Menu {
    const m = g.resolve(@This(), o);
    const s = g.state(State, trigger.id ^ 0x3E2E_0000_0000, .{});
    const open = m.open orelse &s.open;
    const in = g.input();
    const was_open = open.*;
    if (trigger.clicked) {
        open.* = if (in.expansion.target == trigger.id) in.expansion.open else !open.*;
        if (open.*) s.focus_on_open = .first else if (in.expansion.target == trigger.id and s.focus_inside) g.core.requestFocus(trigger.id);
    }
    // 触发器上 ↓ 打开并聚焦第一项、↑ 聚焦最后一项
    if (!open.* and in.focused == trigger.id and in.arrow[1] != 0) {
        open.* = true;
        s.focus_on_open = if (in.arrow[1] > 0) .first else .last;
    }
    defer placement.markTrigger(g, trigger.id, open.*);
    if (!open.*) {
        s.focus_inside = false;
        s.search.reset();
        return null;
    }
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), if (g.core.nodeById(trigger.id)) |n| n.text else "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    el.anchorTo(trigger.id);
    placement.apply(el, look.placement);
    return begin(g, el, s, open, trigger.id, was_open, trigger.id);
}

/// 右键菜单：region 是弹出范围的节点（在它的子树里点右键，或焦点在里面时按 Shift+F10 / 菜单键）。
/// 从指针处（键盘时从焦点元素的左下角）弹出、聚焦第一项；关闭后焦点回到弹出前的地方
pub fn contextMenu(g: *Gui, region: u64, o: Props) ?Menu {
    const m = g.resolve(@This(), o);
    const s = g.state(State, region ^ 0xC0E7_0000_0000, .{});
    const open = m.open orelse &s.open;
    const in = g.input();
    const was_open = open.*;
    if (g.core.contextMenuIn(region)) |pt| {
        if (!open.*) s.return_focus = in.focused;
        open.* = true;
        s.point = pt;
        s.focus_on_open = .first;
    } else if (in.context_path.len > 0) open.* = false;
    if (!open.*) {
        s.focus_inside = false;
        s.search.reset();
        return null;
    }
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    el.anchorAt(s.point);
    placement.apply(el, .bottom_start);
    return begin(g, el, s, open, s.return_focus, was_open, 0);
}

// ───────────── 测试 ─────────────

const Sort = enum { name, date };

const Demo = struct {
    edits: u32 = 0,
    removes: u32 = 0,
    moved: u32 = 0,
    downloads: u32 = 0,
    grid: bool = false,
    sort: Sort = .name,

    fn build(g: *Gui, d: *Demo) void {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md }, .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
        defer col.end();
        const r = g.button("操作", .{});
        if (g.menu(r, .{})) |m| {
            defer m.end();
            if (m.item("编辑", .{ .icon = &kit.lucide.pencil, .shortcut = "Ctrl+E" })) d.edits += 1;
            m.separator();
            m.groupLabel("视图");
            _ = m.checkboxItem("显示网格", &d.grid, .{});
            _ = m.radioItem("按名称", &d.sort, .name, .{});
            _ = m.radioItem("按日期", &d.sort, .date, .{});
            if (m.sub("移动到", .{ .description = "选一个文件夹" })) |s| {
                defer s.end();
                if (s.item("设计稿", .{})) d.moved = 1;
                if (s.item("归档", .{})) d.moved = 2;
            }
            if (m.item("删除", .{ .tone = .danger })) d.removes += 1;
        }
        const area = g.flex(.{ .layout = .{ .padding = .{ .all = .lg } } });
        defer area.end();
        _ = g.button("别处", .{});
        if (g.contextMenu(area.el.id(), .{})) |m| {
            defer m.end();
            if (m.item("下载", .{})) d.downloads += 1;
        }
    }
};

fn harness(g: *Gui, d: *Demo) ui.Harness(Gui, *Demo) {
    return .init(g, d, Demo.build, .{ .width = 600, .height = 500 });
}

test "菜单：点触发器打开、焦点到第一项、贴着下方起始边；点项执行并关闭，焦点回到触发器" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try h.click(.{ .component = "button", .text = "操作" });
    const panel = try h.get(.{ .component = "menu", .part = "root" });
    const trig = try h.get(.{ .component = "button", .text = "操作" });
    try std.testing.expectEqual(ui.Role.menu, panel.node.props.a11y.role);
    try std.testing.expectApproxEqAbs(trig.box.x, panel.box.x, 1);
    try std.testing.expectEqual(ui.Tri.yes, trig.node.props.a11y.expanded);
    try h.frame();
    const edit = try h.get(.{ .component = "menu", .part = "item", .text = "编辑" });
    try std.testing.expectEqual(edit.id(), h.input.focused);
    try std.testing.expectEqual(ui.Switch.on, edit.node.props.motion.ripple);
    try h.click(.{ .component = "menu", .part = "item", .text = "编辑" });
    try std.testing.expectEqual(@as(u32, 1), d.edits);
    try h.frame(); // 关闭从下一帧开始
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
    try h.frame();
    try std.testing.expectEqual(trig.id(), h.input.focused);
}

test "菜单链接项：执行时交给系统打开地址并关闭；浏览器地址有外链图标和读屏提示，邮件地址没有" {
    const Links = struct {
        opened: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const box = g.flex(.{ .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
            defer box.end();
            if (g.menu(g.button("帮助", .{}), .{})) |m| {
                defer m.end();
                if (m.linkItem("文档", "https://ziglang.org/documentation/", .{ .icon = &kit.lucide.book_open })) d.opened += 1;
                _ = m.linkItem("反馈", "mailto:team@example.com", .{});
            }
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: Links = .{};
    var h = ui.Harness(Gui, *Links).init(&g, &d, Links.build, .{ .width = 600, .height = 400 });
    try h.frame();
    try h.click(.{ .component = "button", .text = "帮助" });
    const doc = try h.get(.{ .component = "menu", .part = "item", .text = "文档" });
    try t.expectEqual(ui.Role.menuitem, doc.node.props.a11y.role);
    try t.expectEqualStrings("文档（在浏览器中打开）", doc.node.props.a11y.label.?);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "menu", .part = "external" }));
    const mail = try h.get(.{ .component = "menu", .part = "item", .text = "反馈" });
    try t.expect(mail.node.props.a11y.label == null);
    try h.click(.{ .component = "menu", .part = "item", .text = "文档" });
    try t.expectEqual(@as(u32, 1), d.opened);
    try t.expectEqualStrings("https://ziglang.org/documentation/", g.core.takeOpenUrl().?);
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
}

test "菜单：↑↓ 移动到头绕回；空格切换复选项不关菜单；单选项选中后关闭；Esc 关闭回到触发器" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    // 键盘：Tab 到触发器、↑ 打开并聚焦最后一项
    try h.press(.tab);
    try h.press(.up);
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "menu", .part = "item", .text = "删除" })).id(), h.input.focused);
    // ↓ 绕回第一项，再 ↓ 到“显示网格”
    try h.press(.down);
    try std.testing.expectEqual((try h.get(.{ .component = "menu", .part = "item", .text = "编辑" })).id(), h.input.focused);
    try h.press(.down);
    try h.press(.space);
    try std.testing.expect(d.grid);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "menu", .part = "root" }));
    try h.press(.down);
    try h.press(.down);
    try h.press(.enter);
    try std.testing.expectEqual(Sort.date, d.sort);
    try h.frame(); // 关闭从下一帧开始
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
    // 再开，Esc 关闭
    try h.click(.{ .component = "button", .text = "操作" });
    try h.frame();
    try h.press(.escape);
    try h.frame(); // 关闭从下一帧开始
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "button", .text = "操作" })).id(), h.input.focused);
    // 点外面关闭
    try h.click(.{ .component = "button", .text = "操作" });
    try h.click(.{ .component = "button", .text = "别处" });
    try h.frame(); // 关闭从下一帧开始
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
}

test "子菜单：→ 打开并进入、← 回到那一项；悬停 0.1 秒打开、移出安全区后关闭；子菜单里执行的项关掉整个菜单" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    const t = std.testing;
    try h.frame();
    try h.press(.tab);
    try h.press(.up);
    try h.frame();
    // 最后一项是“删除”，往上一项是“移动到”
    try h.press(.up);
    const row = try h.get(.{ .component = "menu", .part = "item", .text = "移动到" });
    const row_id = row.id();
    try t.expectEqual(row_id, h.input.focused);
    try t.expectEqualStrings("选一个文件夹", row.node.props.a11y.description.?);
    try h.press(.right);
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "menu", .part = "submenu" }));
    try t.expectEqual((try h.get(.{ .component = "menu", .part = "item", .text = "设计稿" })).id(), h.input.focused);
    // 子菜单贴着那一项的右侧
    const sub_panel = try h.get(.{ .component = "menu", .part = "submenu" });
    const row_box = (try h.get(.{ .component = "menu", .part = "item", .text = "移动到" })).box;
    try t.expect(sub_panel.box.x >= row_box.x + row_box.w);
    // ← 回到那一项
    try h.press(.left);
    try h.frame();
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "submenu" }));
    try t.expectEqual(row_id, h.input.focused);
    // 指针停在“移动到”上 0.1 秒：打开
    try h.hover(.{ .component = "menu", .part = "item", .text = "移动到" });
    try h.advance(0.12);
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "menu", .part = "submenu" }));
    // 移到“删除”上：立刻还开着，宽限到期后关
    try h.hover(.{ .component = "menu", .part = "item", .text = "删除" });
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "menu", .part = "submenu" }));
    try h.advance(0.41);
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "submenu" }));
    // 再打开、点子菜单里的“归档”：整个菜单关掉
    try h.hover(.{ .component = "menu", .part = "item", .text = "移动到" });
    try h.advance(0.12);
    try h.frame();
    try h.click(.{ .component = "menu", .part = "item", .text = "归档" });
    try t.expectEqual(@as(u32, 2), d.moved);
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
}

test "菜单：首尾定位滚动、同级前缀轮换、定向展开和收起、反向 Tab 离开触发器" {
    const D = struct {
        fn build(g: *Gui, _: void) void {
            _ = g.button("之前", .{});
            const trigger = g.button("编辑命令", .{});
            if (g.menu(trigger, .{})) |menu_| {
                defer menu_.end();
                _ = menu_.item("不可用", .{ .disabled = true });
                _ = menu_.item("Export", .{});
                _ = menu_.item("Export all", .{});
                if (menu_.sub("分组", .{})) |sub_| {
                    defer sub_.end();
                    _ = sub_.item("分组第一项", .{});
                    if (sub_.sub("二级", .{})) |deep| {
                        defer deep.end();
                        _ = deep.item("末级操作", .{});
                    }
                    _ = sub_.item("分组末项", .{});
                }
                for (0..20) |i| _ = menu_.item(g.fmt("操作 {d}", .{i}), .{});
                _ = menu_.item("末尾不可用", .{ .disabled = true });
            }
            _ = g.button("之后", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var h = ui.Harness(Gui, void).init(&g, {}, D.build, .{ .width = 500, .height = 220 });
    try h.frame();
    const trigger = (try h.get(.{ .component = "button", .text = "编辑命令" })).id();
    try h.frameWith(.{ .expansion = .{ .target = trigger, .open = true } });
    try h.frame();
    const first = (try h.get(.{ .part = "item", .text = "Export" })).id();
    try std.testing.expectEqual(first, h.input.focused);
    try h.frameWith(.{ .expansion = .{ .target = trigger, .open = true } });
    try h.press(.end);
    try h.frame();
    const last = try h.get(.{ .part = "item", .text = "操作 19" });
    const panel = try h.get(.{ .component = "menu", .part = "root" });
    try std.testing.expectEqual(last.id(), h.input.focused);
    try std.testing.expect(g.core.scrollOffset(panel.id())[1] > 0);
    try std.testing.expect(last.box.y >= panel.box.y and last.box.y + last.box.h <= panel.box.y + panel.box.h);
    try h.press(.home);
    try h.frame();
    try std.testing.expectEqual(first, h.input.focused);
    try h.typeText("e");
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .part = "item", .text = "Export all" })).id(), h.input.focused);
    try h.typeText("E");
    try h.frame();
    try std.testing.expectEqual(first, h.input.focused);
    const subrow = (try h.get(.{ .part = "item", .text = "分组" })).id();
    try h.frameWith(.{ .focus = subrow });
    try h.frameWith(.{ .expansion = .{ .target = subrow, .open = true } });
    try h.press(.down);
    try std.testing.expectEqual((try h.get(.{ .part = "item", .text = "操作 0" })).id(), h.input.focused);
    try h.frameWith(.{ .focus = subrow });
    try h.press(.right);
    try h.frame();
    try h.press(.end);
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .part = "item", .text = "分组末项" })).id(), h.input.focused);
    try h.press(.up);
    const inner = h.input.focused;
    try h.press(.right);
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .part = "item", .text = "末级操作" })).id(), h.input.focused);
    try h.press(.left);
    try h.frame();
    try std.testing.expectEqual(inner, h.input.focused);
    try std.testing.expectEqual(1, h.count(.{ .part = "submenu" }));
    try h.frameWith(.{ .expansion = .{ .target = subrow, .open = false } });
    try h.frame();
    try std.testing.expectEqual(0, h.count(.{ .part = "submenu" }));
    try std.testing.expectEqual(1, h.count(.{ .component = "menu", .part = "root" }));
    try std.testing.expectEqual(subrow, h.input.focused);
    try h.press(.shift_tab);
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "button", .text = "之前" })).id(), h.input.focused);
    try std.testing.expectEqual(0, h.count(.{ .component = "menu", .part = "root" }));
}

test "子菜单安全三角：左右翻转、斜穿兄弟行、反向或越出近边时关闭" {
    const p: [4]f32 = .{ 100, 10, 90, 120 };
    try std.testing.expect(towardPanel(.{ 50, 50 }, .{ 75, 70 }, p));
    try std.testing.expect(!towardPanel(.{ 50, 50 }, .{ 49, 51 }, p));
    try std.testing.expect(!towardPanel(.{ 50, 50 }, .{ 75, 120 }, p));
    try std.testing.expect(towardPanel(.{ 240, 50 }, .{ 215, 70 }, p));
    try std.testing.expect(!towardPanel(.{ 240, 50 }, .{ 245, 60 }, p));
}

test "右键菜单：在范围里点右键从指针处弹出、聚焦第一项；Esc 关闭、焦点回到原处；菜单键从焦点元素弹出" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    const t = std.testing;
    try h.frame();
    try h.rightClick(.{ .component = "button", .text = "别处" });
    try h.frame();
    const panel = try h.get(.{ .component = "menu", .part = "root" });
    // 从指针处弹出：左上角在指针附近
    try t.expect(@abs(panel.box.x - h.pointer.x) <= 8 and panel.box.y >= h.pointer.y and panel.box.y - h.pointer.y <= 10);
    try t.expectEqual((try h.get(.{ .component = "menu", .part = "item", .text = "下载" })).id(), h.input.focused);
    try h.press(.escape);
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "menu", .part = "root" }));
    // 焦点在“别处”上按菜单键：从它的左下角弹出，点“下载”
    try h.click(.{ .component = "button", .text = "别处" });
    try h.press(.context_menu);
    try h.frame();
    const btn = try h.get(.{ .component = "button", .text = "别处" });
    const p2 = try h.get(.{ .component = "menu", .part = "root" });
    try t.expect(@abs(p2.box.x - btn.box.x) <= 8 and p2.box.y >= btn.box.y + btn.box.h);
    try h.press(.enter);
    try t.expectEqual(@as(u32, 1), d.downloads);
    try h.frame();
    try h.frame();
    try t.expectEqual(btn.id(), h.input.focused);
}
