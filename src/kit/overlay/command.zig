//! 命令表：菜单、工具栏、命令面板和快捷键共用一份命令。命令是数据（名字、显示的文字、图标、快捷键），执行什么由调用方在
//! `ran` 里决定（立即模式：每帧问一遍）。对照 vue-tsx-pro utils/dom/hotkeys 和 CommandPalette 的命令列表。
//!
//!   const cmds = [_]kit.Command{
//!       .{ .id = "file.save", .label = "保存", .icon = &kit.lucide.save, .hotkey = .parse("Ctrl+S") },
//!       .{ .id = "edit.delete", .label = "删除", .hotkey = .parse("Delete") },
//!   };
//!   const c = g.commands(&cmds, .{ .disabled = if (dirty) &.{} else &.{"file.save"} });
//!   if (c.ran("file.save")) save();          // 按了 Ctrl+S，或点了绑着它的菜单项 / 按钮 / 命令面板的一项
//!   if (c.ran("edit.delete")) remove();
//!   ...
//!   _ = m.command(c, "file.save");           // 菜单项：图标、文字、右边的 Ctrl+S，不可用时灰掉
//!   _ = g.commandButton(c, "file.save", .{}); // 工具栏的图标按钮，提示“保存 Ctrl+S”
//!
//! - 快捷键在哪里都生效（菜单关着也是）；焦点在输入框、代码编辑器里时默认不触发（`in_inputs` 改，同对面 inInputs）。
//!   不可用的命令快捷键不触发。同一个快捷键绑了几个命令时只认表里第一个可用的。
//! - 菜单项、按钮、面板是在建的时候知道自己被点了：它们 `run(id)` 把命令放进队列，这一帧后面的 `ran` 认得到，
//!   这一帧已经问过了就在下一帧认（只认一次；两帧都没人问就丢掉）。
//!
//! 和 vue-tsx-pro 的不同：对面没有统一的命令表（useHotkeys 的表、Menu 的 shortcut 文字、CommandPalette 的项各写各的）；
//! 这边一份数据给几处用，快捷键的显示文字从同一个 ui.Hotkey 来（不会写的和绑的对不上）。序列键（"G I"）没做。
//! 编辑器在它上面加插件登记、按焦点所在区域生效的上下文（Z12）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Command = struct {
    /// 唯一的名字（"file.save"）：ran / 菜单项 / 按钮按它找
    id: []const u8,
    /// 显示的文字（菜单项、按钮的读屏名称和提示、命令面板的一行）
    label: []const u8,
    icon: ?*const ui.Vector = null,
    hotkey: ?ui.Hotkey = null,
    /// 命令面板里的分组、一行说明
    group: ?[]const u8 = null,
    description: ?[]const u8 = null,
    /// 焦点在输入框里时快捷键也触发（默认不：那时的 Delete、Ctrl+A 是编辑文字）
    in_inputs: bool = false,
};

pub const Options = struct {
    /// 这一帧不可用的命令（菜单项、按钮灰掉，快捷键不触发，面板里不列）
    disabled: []const []const u8 = &.{},
    /// 快捷键只在焦点在这个节点（或它的子树）里时生效（编辑器、表格的局部命令，同对面 target）；0 是整个窗口
    scope: u64 = 0,
    /// 命令表的身份（放队列的状态按它存）：表是每帧现拼的（IDE 从插件的登记里拼）时给一个固定的数；0 是按表的地址
    key: u64 = 0,
};

/// 跨帧：菜单项 / 按钮 / 面板放进来、还没被 ran 认走的命令（名字的散列和放进来的时刻）
pub const State = struct {
    queue: [8]Queued = undefined,
    len: u8 = 0,
    const Queued = struct { id: u64, at: f64 };
};

/// 这一帧的命令表：`g.commands(&list, .{})`
pub const Commands = struct {
    g: *Gui,
    list: []const Command,
    o: Options,
    s: *State,

    pub fn find(c: Commands, id: []const u8) ?*const Command {
        for (c.list) |*x| if (std.mem.eql(u8, x.id, id)) return x;
        return null;
    }

    pub fn enabled(c: Commands, id: []const u8) bool {
        for (c.o.disabled) |d| if (std.mem.eql(u8, d, id)) return false;
        return true;
    }

    /// 这一帧要执行：按了它的快捷键，或菜单项 / 按钮 / 面板把它放进了队列（只认一次）
    pub fn ran(c: Commands, id: []const u8) bool {
        const key = std.hash.Wyhash.hash(0, id);
        for (c.s.queue[0..c.s.len], 0..) |q, i| if (q.id == key) {
            std.mem.copyForwards(State.Queued, c.s.queue[i .. c.s.len - 1], c.s.queue[i + 1 .. c.s.len]);
            c.s.len -= 1;
            return true;
        };
        const cmd = c.find(id) orelse return false;
        const h = cmd.hotkey orelse return false;
        if (!c.g.core.hotkey(h) or !c.enabled(id)) return false;
        const in = c.g.input();
        if (in.focus_in_text and !cmd.in_inputs) return false;
        if (c.o.scope != 0 and !c.g.core.focusWithin(c.o.scope)) return false;
        // 同一个快捷键只认表里第一个可用的
        for (c.list) |*x| {
            if (x == cmd) break;
            if (x.hotkey) |o| if (o.eql(h) and c.enabled(x.id)) return false;
        }
        return true;
    }

    /// 放进队列：这一帧后面或下一帧的 ran 认得到（菜单项、按钮、面板被点了时调）
    pub fn run(c: Commands, id: []const u8) void {
        if (!c.enabled(id)) return;
        const now = c.g.input().time;
        // 两帧都没人认的丢掉（没有对应的 ran）
        var n: u8 = 0;
        for (c.s.queue[0..c.s.len]) |q| if (now - q.at < 0.1) {
            c.s.queue[n] = q;
            n += 1;
        };
        c.s.len = n;
        if (c.s.len == c.s.queue.len) return;
        c.s.queue[c.s.len] = .{ .id = std.hash.Wyhash.hash(0, id), .at = now };
        c.s.len += 1;
        c.g.core.wakeAt(now);
    }

    /// 快捷键的显示文字（“Ctrl+S”）；没有快捷键是 null
    pub fn hotkeyText(c: Commands, cmd: *const Command) ?[]const u8 {
        const h = cmd.hotkey orelse return null;
        return c.g.core.fmt("{f}", .{h});
    }

    /// 给命令面板的选项：可用的命令，值是命令名（面板 picked 之后 `run(picked)`）
    pub fn paletteOptions(c: Commands) []const kit.ListOption([]const u8) {
        const a = c.g.core.arena();
        var out = std.ArrayList(kit.ListOption([]const u8)).initCapacity(a, c.list.len) catch return &.{};
        for (c.list) |*x| if (c.enabled(x.id)) out.appendAssumeCapacity(.{
            .value = x.id,
            .label = x.label,
            .icon = x.icon,
            .description = x.description,
            .group = x.group,
            .keywords = x.id,
        });
        return out.items;
    }
};

pub fn commands(g: *Gui, list: []const Command, o: Options) Commands {
    return .{ .g = g, .list = list, .o = o, .s = g.state(State, g.core.scopeId(0xC0_77A4D) ^ (if (o.key != 0) o.key else @intFromPtr(list.ptr)), .{}) };
}

/// 工具栏里绑着命令的图标按钮：读屏名称是命令的文字，提示是“文字 快捷键”，不可用时灰掉；点了 run。
/// 命令没有图标时是带文字的按钮
pub fn commandButton(g: *Gui, c: Commands, id: []const u8, o: kit.button.Props) ui.Response {
    const cmd = c.find(id) orelse @panic("commandButton: unknown command");
    var p = o;
    p.disabled = !c.enabled(id);
    const r = if (cmd.icon) |v| g.iconButton(cmd.label, v, p) else g.button(cmd.label, p);
    if (r.clicked) c.run(id);
    const tip = if (c.hotkeyText(cmd)) |k| g.core.fmt("{s} {s}", .{ cmd.label, k }) else cmd.label;
    if (cmd.icon != null) g.tooltip(r, tip, .{});
    return r;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "命令表：快捷键触发、输入框里不触发（in_inputs 除外）、不可用的不触发；菜单项和按钮点了只执行一次；菜单关着也认快捷键" {
    const D = struct {
        const cmds = [_]Command{
            .{ .id = "file.save", .label = "保存", .icon = &kit.lucide.save, .hotkey = .parse("Ctrl+S"), .in_inputs = true },
            .{ .id = "edit.delete", .label = "删除", .hotkey = .parse("Delete") },
            .{ .id = "view.reload", .label = "重新载入", .hotkey = .parse("F5") },
        };
        saves: u32 = 0,
        deletes: u32 = 0,
        reloads: u32 = 0,
        locked: bool = false,
        open: bool = false,
        text: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const c = g.commands(&cmds, .{ .disabled = if (d.locked) &.{"view.reload"} else &.{} });
            // 先问再建菜单：菜单项在后面被点了，下一帧才认
            if (c.ran("file.save")) d.saves += 1;
            if (c.ran("edit.delete")) d.deletes += 1;
            if (c.ran("view.reload")) d.reloads += 1;
            const col = g.flex(.{ .layout = .{ .direction = .column } });
            defer col.end();
            _ = g.textField("名称", &d.text, .{});
            _ = g.commandButton(c, "file.save", .{});
            const r = g.button("更多", .{});
            if (g.menu(r, .{ .open = &d.open })) |m| {
                defer m.end();
                _ = m.command(c, "edit.delete");
                _ = m.command(c, "view.reload");
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 400 });
    try h.frame();
    // 快捷键：菜单关着也触发
    try h.frameWith(.{ .hotkeys = &.{.parse("Delete")} });
    try h.frameWith(.{ .hotkeys = &.{.parse("F5")} });
    try testing.expectEqual(@as(u32, 1), d.deletes);
    try testing.expectEqual(@as(u32, 1), d.reloads);
    // 不可用的不触发
    d.locked = true;
    try h.frameWith(.{ .hotkeys = &.{.parse("F5")} });
    try testing.expectEqual(@as(u32, 1), d.reloads);
    // 焦点在输入框里：Delete 不触发，Ctrl+S（in_inputs）触发
    try h.click(.{ .component = "text_field", .part = "input" });
    try h.frame();
    try h.frameWith(.{ .hotkeys = &.{.parse("Delete")} });
    try testing.expectEqual(@as(u32, 1), d.deletes);
    try h.frameWith(.{ .hotkeys = &.{.parse("Ctrl+S")} });
    try testing.expectEqual(@as(u32, 1), d.saves);
    // 工具栏按钮：读屏名称是命令的文字，点了执行一次
    try h.click(.{ .component = "button", .part = "root", .text = "保存" });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(u32, 2), d.saves);
    // 菜单项：右边是快捷键，不可用的灰掉；点了执行一次
    d.open = true;
    try h.frame();
    try testing.expectEqualStrings("Delete", (try h.get(.{ .component = "menu", .part = "shortcut" })).node.text);
    try testing.expect((try h.get(.{ .component = "menu", .part = "item", .text = "重新载入" })).node.flags.disabled);
    try h.click(.{ .component = "menu", .part = "item", .text = "删除" });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(u32, 2), d.deletes);
}
