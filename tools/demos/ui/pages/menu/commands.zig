// 命令表：一份命令给工具栏按钮、菜单项和快捷键共用。按 Ctrl+S、Ctrl+D、Delete（菜单关着也生效），
// 或点工具栏、菜单里的同一个命令，都走 ran 里的同一段代码；没有改动时“保存”不可用，按钮、菜单项灰掉、快捷键不触发
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("commands.zig");

const L = kit.lucide;
const cmds = [_]kit.Command{
    .{ .id = "file.save", .label = "保存", .icon = &L.save, .hotkey = .parse("Ctrl+S"), .in_inputs = true },
    .{ .id = "edit.duplicate", .label = "复制一份", .icon = &L.copy, .hotkey = .parse("Ctrl+D") },
    .{ .id = "edit.delete", .label = "删除", .icon = &L.trash_2, .hotkey = .parse("Delete") },
};

const State = struct { items: u32 = 3, dirty: bool = false, log: [64]u8 = undefined, log_len: usize = 0 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const c = g.commands(&cmds, .{ .disabled = if (s.dirty) &.{} else &.{"file.save"} });
    const say = struct {
        fn f(st: *State, text: []const u8) void {
            st.log_len = @min(text.len, st.log.len);
            @memcpy(st.log[0..st.log_len], text[0..st.log_len]);
        }
    }.f;
    if (c.ran("file.save")) {
        s.dirty = false;
        say(s, "已保存");
    }
    if (c.ran("edit.duplicate")) {
        s.items += 1;
        s.dirty = true;
        say(s, "复制了一份");
    }
    if (c.ran("edit.delete") and s.items > 0) {
        s.items -= 1;
        s.dirty = true;
        say(s, "删除了一份");
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const tb = g.toolbar("文档", .{ .variant = .surface });
        defer tb.end();
        for (cmds) |cmd| _ = g.commandButton(c, cmd.id, .{});
        const r = g.button("更多", .{ .variant = .ghost, .icon_end = &L.chevron_down });
        if (g.menu(r, .{})) |m| {
            defer m.end();
            for (cmds) |cmd| _ = m.command(c, cmd.id);
        }
    }
    _ = g.text(g.core.fmt("{d} 份{s}　{s}", .{ s.items, if (s.dirty) "（有改动）" else "", s.log[0..s.log_len] }), .{ .size = .sm, .tone = .muted });
}
