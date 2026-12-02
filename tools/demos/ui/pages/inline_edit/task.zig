// 任务卡片里原地改标题与备注：点一下就地编辑，回车保存、Esc 取消；备注是多行的，Ctrl + Enter 保存
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("task.zig");

const State = struct {
    title: std.ArrayList(u8) = .empty,
    note: std.ArrayList(u8) = .empty,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.title.deinit(gpa);
        s.note.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.title.capacity == 0) s.title.appendSlice(g.gpa(), "核对供应商报价") catch {};
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer col.end();
    _ = g.inlineEdit("任务标题", &s.title, .{ .size = .lg });
    _ = g.inlineEdit("备注", &s.note, .{ .placeholder = "添加备注", .multiline = true });
    _ = g.text(g.core.fmt("当前标题：{s}", .{s.title.items}), .{ .size = .sm, .tone = .muted });
}
